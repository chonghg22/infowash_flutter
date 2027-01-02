"""python -m pipeline.carwash <명령> ...

  collect   원본 수집(개인정보 제외) → raw.json
  existing-from-legacy  scripts/car_wash_public.json → 기존 행 형식(dry-run 기준 데이터)
  export    현재 DB car_wash(+PENDING 제보) → existing.json (읽기만)
  diff      raw + existing → plan.json / report.md / changes.csv
  apply     plan.json 반영(DB 함수 호출). --dry-run 이면 검증만
  decide    보류 항목 일괄 결정(사유 접두어 또는 seq 목록)
  rollback  release 되돌리기
  prep-backfill / prep-dedupe   선행 작업 ①② 검토 CSV·SQL 생성(쓰기 없음)
"""
from __future__ import annotations

import argparse
import collections
import datetime as dt
import json
import os
import sys

from . import apply as apply_mod
from . import collect as collect_mod
from . import prep, report
from .diff import DiffGuardError, Options, compute_plan, missing_gap
from .normalize import normalize_all, strip_pii
from .supabase import Client, SupabaseError, export_existing, export_releases


def _load_json(path):
    with open(path, encoding="utf-8") as f:
        return json.load(f)


def _dump_json(obj, path):
    os.makedirs(os.path.dirname(os.path.abspath(path)), exist_ok=True)
    with open(path, "w", encoding="utf-8") as f:
        json.dump(obj, f, ensure_ascii=False, indent=1, default=str)
        f.write("\n")


def _dump_plan(plan, path):
    """한 action 당 한 줄(리뷰 diff 가 읽히도록)."""
    os.makedirs(os.path.dirname(os.path.abspath(path)), exist_ok=True)
    head = {k: v for k, v in plan.items() if k not in ("actions", "seen_car_wash_ids")}
    j = lambda o: json.dumps(o, ensure_ascii=False, sort_keys=True, default=str)  # noqa: E731
    with open(path, "w", encoding="utf-8") as f:
        f.write("{\n")
        for k, v in head.items():
            f.write(f"{j(k)}: {j(v)},\n")
        f.write('"actions": [\n' + ",\n".join(j(a) for a in plan["actions"]) + "\n],\n")
        f.write(f'"seen_car_wash_ids": {j(plan["seen_car_wash_ids"])}\n}}\n')


def _raw_items(path):
    data = _load_json(path)
    items = data["items"] if isinstance(data, dict) else data
    return [strip_pii(i) for i in items]


def legacy_to_existing(items: list[dict]) -> list[dict]:
    """적재에 쓰인 수집본을 DB 행 형식으로(import_public_to_supabase.build_row 와 같은 매핑).
    id 는 'legacy:<MNG_NO>'. external_id 는 백필(①)이 끝난 상태를 가정해 MNG_NO 로 채운다."""
    rows = []
    for it in items:
        it = strip_pii(it)
        try:
            lat, lng = float(it["WGS84_LAT"]), float(it["WGS84_LOT"])
        except (KeyError, TypeError, ValueError):
            continue
        road = (it.get("LCTN_ROAD_NM_ADDR") or "").strip() or None
        lot = (it.get("LCTN_LOTNO_ADDR") or "").strip() or None
        sgg = (it.get("SGG_NM") or "").strip()
        s, e = (it.get("WKDY_OPER_BGNG_TM") or "").strip(), (it.get("WKDY_OPER_END_TM") or "").strip()

        def f(t):
            t = t.zfill(4)
            return f"{t[:2]}:{t[2:]}"

        rows.append({
            "id": f"legacy:{it['MNG_NO']}", "name": (it.get("BPLC_NM") or "").strip(), "road_address": road,
            "address": lot or sgg or road or "", "lat": lat, "lng": lng,
            "phone": (it.get("CRWSH_TELNO") or "").strip() or None,
            "open_hours": (f"{f(s)}~{f(e)}" if s and e else (s or e or None)),
            "source": "PUBLIC", "status": "ACTIVE", "external_id": it.get("MNG_NO"), "car_wash_type": None,
            "locked_fields": [], "source_missing_months": 0,
        })
    return rows


def _load_existing(path) -> tuple[list[dict], list[dict] | None]:
    """export 결과({rows, releases}) 또는 행 목록만 있는 예전 형식 → (행, 반영된 release 목록)."""
    data = _load_json(path)
    return (data["rows"], data.get("releases")) if isinstance(data, dict) else (data, None)


def cmd_collect(a):
    used, items = collect_mod.collect(a.source)
    _dump_json({"source": used, "collected_at": dt.datetime.now(dt.timezone.utc).isoformat(), "items": items}, a.out)
    print(f"source={used} items={len(items)} → {a.out}")


def cmd_existing_from_legacy(a):
    rows = legacy_to_existing(_load_json(a.legacy))
    _dump_json(rows, a.out)
    print(f"{len(rows)} rows → {a.out}")


def cmd_export(a):
    c = Client.from_env()
    rows = export_existing(c)
    # 이 파일은 공개 저장소의 실행 산출물로 올라간다. 앱 사용자가 올린 미공개 행은 담지 않는다.
    # 카카오에서 온 행은 앱에 보이는 것만 중복 비교에 쓴다. 숨기거나 병합한 행은 담지 않고, 전화는 비교에 쓰지 않아 뺀다.
    def is_kakao(r):
        return (r.get("source") or "").upper() == "KAKAO"
    rows = [{**r, "phone": None} if is_kakao(r) else r for r in rows
            if r.get("status") == "ACTIVE" or (r.get("source") or "").upper() == "PUBLIC"]
    releases = export_releases(c)
    _dump_json({"rows": rows, "releases": releases}, a.out)
    print(f"car_wash {len(rows)} rows, 반영된 release {None if releases is None else len(releases)} → {a.out}")
    if a.reports_out:
        try:
            reps = c.select_all("report", "id,type", {"status": "eq.PENDING"})
        except SupabaseError as e:
            print(f"[warn] report 조회 실패(리포트에서 생략): {str(e)[:120]}")
            reps = None
        # 제보 내용·대상·시각은 공개하지 않고 종류별 건수만 남긴다
        _dump_json(None if reps is None else dict(collections.Counter(r.get("type") or "?" for r in reps)), a.reports_out)


def cmd_diff(a):
    norm = normalize_all(_raw_items(a.raw))
    existing, releases = _load_existing(a.existing)
    raw_meta = _load_json(a.raw)
    if any(r["id"] == a.release for r in releases or []):
        print(f"[중단] release {a.release} 는 이미 반영됨. 다시 돌리려면 다른 release id 를 쓸 것", file=sys.stderr)
        return 3
    count_missing, gap_note = missing_gap(
        releases, raw_meta.get("collected_at") if isinstance(raw_meta, dict) else None)
    opts = Options(max_gone_ratio=a.max_gone_ratio)
    try:
        plan = compute_plan(existing, norm, release_id=a.release, opts=opts,
                            count_missing=count_missing, gap_note=gap_note)
    except DiffGuardError as e:
        print(f"[중단] {e}", file=sys.stderr)
        return 3
    if isinstance(raw_meta, dict):
        plan["release"]["source"] = raw_meta.get("source")
        plan["release"]["collected_at"] = raw_meta.get("collected_at")
    os.makedirs(a.out_dir, exist_ok=True)
    _dump_plan(plan, os.path.join(a.out_dir, "plan.json"))
    report.write_csv(plan, os.path.join(a.out_dir, "changes.csv"))
    pending = _load_json(a.pending) if a.pending and os.path.exists(a.pending) else None
    md = report.render_markdown(plan, pending_reports=pending, title_note=a.note or "")
    with open(os.path.join(a.out_dir, "report.md"), "w", encoding="utf-8") as f:
        f.write(md)
    print(json.dumps(plan["counts"], ensure_ascii=False))
    return 0


def cmd_apply(a):
    plan = _load_json(a.plan)
    payload = apply_mod.rpc_payload(plan)
    collected = plan["release"].get("collected_at")
    if collected and a.max_age_days > 0:
        age = dt.datetime.now(dt.timezone.utc) - dt.datetime.fromisoformat(collected)
        if age.days > a.max_age_days:
            print(f"[중단] plan 이 {age.days}일 전 수집본 기준(>{a.max_age_days}일). 새로 diff 를 만들 것", file=sys.stderr)
            return 4
    n = len(payload["p_plan"]["actions"])
    print(f"release={plan['release']['id']} apply actions={n} seen={len(payload['p_plan']['seen_car_wash_ids'])}")
    if a.dry_run:
        print("dry-run: 검증만 하고 DB 에 쓰지 않음")
        return 0
    out = Client.from_env(write=True).rpc("apply_car_wash_release", payload)
    print(json.dumps(out, ensure_ascii=False))
    return 0


def cmd_decide(a):
    plan = _load_json(a.plan)
    seqs = {int(x) for x in a.seq.split(",")} if a.seq else None
    n = apply_mod.set_decisions(plan, decision=a.decision, reason_prefix=a.reason_prefix, seqs=seqs)
    apply_mod.validate_plan(plan)
    _dump_plan(plan, a.plan)
    out_dir = os.path.dirname(os.path.abspath(a.plan))
    report.write_csv(plan, os.path.join(out_dir, "changes.csv"))
    print(f"{n}건 decision → {a.decision}")


def cmd_rollback(a):
    out = Client.from_env(write=True).rpc("rollback_car_wash_release", {"p_release_id": a.release})
    print(json.dumps(out, ensure_ascii=False))


def cmd_prep_backfill(a):
    existing, _ = _load_existing(a.existing)
    matches, unmatched = prep.backfill(existing, _load_json(a.legacy))
    os.makedirs(a.out_dir, exist_ok=True)
    prep.write_rows_csv(matches, os.path.join(a.out_dir, "backfill_matches.csv"))
    prep.write_rows_csv([{k: r.get(k) for k in ("id", "name", "road_address", "lat", "lng")} for r in unmatched],
                        os.path.join(a.out_dir, "backfill_unmatched.csv"))
    with open(os.path.join(a.out_dir, "backfill.sql"), "w", encoding="utf-8") as f:
        f.write(prep.backfill_sql(matches))
    if a.write_existing:
        # ① 적용 후 상태를 가정한 기존 행(첫 diff 미리보기용). exact 매칭만 반영
        by_id = {m["id"]: m for m in matches if m["how"] == "exact"}
        after = [{**r, "external_id": by_id[r["id"]]["external_id"],
                  "car_wash_type": r.get("car_wash_type") or by_id[r["id"]]["car_wash_type"]}
                 if r.get("id") in by_id else r for r in existing]
        _dump_json(after, a.write_existing)
    exact = sum(1 for m in matches if m["how"] == "exact")
    print(f"백필 매칭 {len(matches)} (exact {exact}, similar {len(matches) - exact}), 미매칭 {len(unmatched)}")


def cmd_prep_dedupe(a):
    existing, _ = _load_existing(a.existing)
    pairs = prep.find_duplicates(existing, radius_m=a.radius)
    os.makedirs(a.out_dir, exist_ok=True)
    prep.write_rows_csv(pairs, os.path.join(a.out_dir, "dedupe_pairs.csv"))
    with open(os.path.join(a.out_dir, "dedupe.sql"), "w", encoding="utf-8") as f:
        f.write(prep.dedupe_sql(pairs))
    high = sum(1 for p in pairs if p["confidence"] == "high")
    print(f"중복 후보 {len(pairs)} (high {high}, review {len(pairs) - high})")
    if a.tier1:
        rows = prep.classify_tier1(pairs, existing)
        t1 = [p for p in rows if p["tier"] == "1차"]
        prep.write_rows_csv(t1, os.path.join(a.out_dir, "tier1_pairs.csv"))
        prep.write_rows_csv([p for p in rows if p["confidence"] == "high" and p["tier"] != "1차"],
                            os.path.join(a.out_dir, "hold_pairs.csv"))
        suffix = a.tier1.replace("-", "_").lower()
        with open(os.path.join(a.out_dir, "apply.sql"), "w", encoding="utf-8") as f:
            f.write(prep.dedupe_apply_sql(t1, batch=a.tier1, backup_suffix=suffix))
        with open(os.path.join(a.out_dir, "rollback.sql"), "w", encoding="utf-8") as f:
            f.write(prep.dedupe_rollback_sql(batch=a.tier1))
        print(f"1차 {len(t1)} / high 중 보류 {high - len(t1)} → apply.sql, rollback.sql (batch={a.tier1})")


def main(argv=None):
    ap = argparse.ArgumentParser(prog="python -m pipeline.carwash")
    sub = ap.add_subparsers(dest="cmd", required=True)
    p = sub.add_parser("collect"); p.add_argument("--source", choices=["auto", "api", "file"], default="auto"); p.add_argument("--out", required=True); p.set_defaults(fn=cmd_collect)
    p = sub.add_parser("existing-from-legacy"); p.add_argument("--legacy", default="scripts/car_wash_public.json"); p.add_argument("--out", required=True); p.set_defaults(fn=cmd_existing_from_legacy)
    p = sub.add_parser("export"); p.add_argument("--out", required=True); p.add_argument("--reports-out"); p.set_defaults(fn=cmd_export)
    p = sub.add_parser("diff")
    p.add_argument("--raw", required=True); p.add_argument("--existing", required=True)
    p.add_argument("--release", default=dt.date.today().strftime("%Y-%m")); p.add_argument("--out-dir", required=True)
    p.add_argument("--pending"); p.add_argument("--note"); p.add_argument("--max-gone-ratio", type=float, default=0.10)
    p.set_defaults(fn=cmd_diff)
    p = sub.add_parser("apply"); p.add_argument("--plan", required=True); p.add_argument("--dry-run", action="store_true"); p.add_argument("--max-age-days", type=int, default=31); p.set_defaults(fn=cmd_apply)
    p = sub.add_parser("decide"); p.add_argument("--plan", required=True); p.add_argument("--decision", choices=["apply", "hold"], required=True); p.add_argument("--reason-prefix"); p.add_argument("--seq", help="쉼표로 구분한 seq 목록"); p.set_defaults(fn=cmd_decide)
    p = sub.add_parser("rollback"); p.add_argument("--release", required=True); p.set_defaults(fn=cmd_rollback)
    p = sub.add_parser("prep-backfill"); p.add_argument("--existing", required=True); p.add_argument("--legacy", default="scripts/car_wash_public.json"); p.add_argument("--out-dir", required=True); p.add_argument("--write-existing", help="① 적용 후 기존 행 JSON 경로"); p.set_defaults(fn=cmd_prep_backfill)
    p = sub.add_parser("prep-dedupe"); p.add_argument("--existing", required=True); p.add_argument("--radius", type=float, default=100.0); p.add_argument("--out-dir", required=True); p.add_argument("--tier1", metavar="BATCH", help="1차 범위(0m·상호·전화 일치) apply.sql/rollback.sql 생성. 예: dedupe-2026-12-tier1"); p.set_defaults(fn=cmd_prep_dedupe)
    a = ap.parse_args(argv)
    return a.fn(a) or 0


if __name__ == "__main__":
    sys.exit(main())
