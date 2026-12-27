"""선행(1회) 작업 ①·② 스크립트. DB 에 쓰지 않고 검토용 CSV 와 적용용 SQL 만 만든다.

① external_id 백필: 기존 PUBLIC 행(external_id 없음) ↔ 적재 원본(scripts/car_wash_public.json)을
   상호+좌표로 1:1 매칭해 MNG_NO·CWS_TYPE 을 채우는 UPDATE 문 생성.
② 중복 정리: PUBLIC↔KAKAO(및 같은 출처끼리) 근접(≤100m)+상호 유사 쌍을 찾아
   확실한 쌍은 infowash.merge_car_wash(keep, drop) 호출문, 나머지는 검토 목록으로.
"""
from __future__ import annotations

import csv

from .diff import _Grid
from .normalize import clean_text, distance_m, name_key, names_similar, normalize_phone, road_key, strip_pii


def _sql_str(v) -> str:
    if v is None:
        return "NULL"
    return "'" + str(v).replace("'", "''") + "'"


def backfill(existing: list[dict], legacy_items: list[dict]) -> tuple[list[dict], list[dict]]:
    """→ (matches, unmatched_rows). match: {id, external_id, car_wash_type, how, distance_m, db_name, src_name}"""
    rows = [r for r in existing if (r.get("source") or "").upper() == "PUBLIC" and not r.get("external_id")]
    taken_ext = {r["external_id"] for r in existing if r.get("external_id")}
    grid = _Grid()
    for raw in legacy_items:
        it = strip_pii(raw)
        try:
            lat, lng = float(it["WGS84_LAT"]), float(it["WGS84_LOT"])
        except (KeyError, TypeError, ValueError):
            continue
        if it.get("MNG_NO") and it["MNG_NO"] not in taken_ext:
            grid.add(lat, lng, (lat, lng, it))
    cands = []
    for r in rows:
        if r.get("lat") is None:
            continue
        for lat, lng, it in grid.near(float(r["lat"]), float(r["lng"])):
            d = distance_m(float(r["lat"]), float(r["lng"]), lat, lng)
            if d > 100:
                continue
            exact = clean_text(r.get("name")) == clean_text(it.get("BPLC_NM")) and d < 1
            if exact or names_similar(r.get("name"), it.get("BPLC_NM")):
                cands.append((0 if exact else 1, d, r["id"], it["MNG_NO"], r, it, exact))
    cands.sort(key=lambda c: c[:4])
    used_r, used_e, out = set(), set(), []
    for _, d, rid, ext, r, it, exact in cands:
        if rid in used_r or ext in used_e:
            continue
        used_r.add(rid)
        used_e.add(ext)
        out.append({
            "id": rid, "external_id": ext, "car_wash_type": clean_text(it.get("CWS_TYPE")),
            "how": "exact" if exact else "similar", "distance_m": round(d, 1),
            "db_name": r.get("name"), "src_name": it.get("BPLC_NM"),
        })
    unmatched = [r for r in rows if r["id"] not in used_r]
    return out, unmatched


def backfill_sql(matches: list[dict], *, include_similar: bool = False) -> str:
    lines = [
        "-- 선행 작업 ①: external_id 백필 (pipeline.carwash prep backfill 생성). 운영 적용은 오너 승인 후.",
        "begin;",
    ]
    for m in matches:
        if m["how"] != "exact" and not include_similar:
            lines.append(f"-- 검토 필요(similar {m['distance_m']}m): {m['db_name']} ~ {m['src_name']}")
            prefix = "-- "
        else:
            prefix = ""
        lines.append(
            f"{prefix}update infowash.car_wash set external_id = {_sql_str(m['external_id'])}, "
            f"car_wash_type = coalesce(car_wash_type, {_sql_str(m['car_wash_type'])}) "
            f"where id = {_sql_str(m['id'])} and external_id is null;"
        )
    lines += ["commit;", ""]
    return "\n".join(lines)


def find_duplicates(existing: list[dict], *, radius_m: float = 100.0) -> list[dict]:
    rows = [r for r in existing if (r.get("status") or "ACTIVE").upper() == "ACTIVE" and r.get("lat") is not None]
    grid = _Grid()
    for r in rows:
        grid.add(float(r["lat"]), float(r["lng"]), r)
    seen, out = set(), []
    for a in rows:
        for b in grid.near(float(a["lat"]), float(a["lng"])):
            if a["id"] >= b["id"] or (a["id"], b["id"]) in seen:
                continue
            d = distance_m(float(a["lat"]), float(a["lng"]), float(b["lat"]), float(b["lng"]))
            if d > radius_m or not names_similar(a.get("name"), b.get("name")):
                continue
            seen.add((a["id"], b["id"]))
            keep, drop = _pick_keeper(a, b)
            strong = d <= 50 and (name_key(a.get("name")) == name_key(b.get("name"))
                                  or name_key(a.get("name")) in name_key(b.get("name"))
                                  or name_key(b.get("name")) in name_key(a.get("name")))
            out.append({
                "keep_id": keep["id"], "drop_id": drop["id"], "keep_source": keep.get("source"),
                "drop_source": drop.get("source"), "keep_name": keep.get("name"), "drop_name": drop.get("name"),
                "distance_m": round(d, 1), "confidence": "high" if strong else "review",
            })
    # 한 행이 여러 쌍에 걸리면 high 라도 검토로 낮춘다(연쇄 병합 방지)
    from collections import Counter

    c = Counter([p["keep_id"] for p in out] + [p["drop_id"] for p in out])
    for p in out:
        if c[p["keep_id"]] > 1 or c[p["drop_id"]] > 1:
            p["confidence"] = "review"
    return sorted(out, key=lambda p: (p["confidence"], p["distance_m"]))


def _pick_keeper(a: dict, b: dict):
    """PUBLIC(관리번호 기준 갱신 가능) 우선, 같은 출처면 정보가 많은 쪽."""
    def score(r):
        return ((r.get("source") or "").upper() == "PUBLIC", bool(r.get("external_id")),
                sum(1 for k in ("phone", "open_hours", "road_address") if r.get(k)), str(r["id"]))
    return (a, b) if score(a) >= score(b) else (b, a)


def dedupe_sql(pairs: list[dict]) -> str:
    lines = ["-- 선행 작업 ②: 중복 정리 (high 만 실행문, review 는 주석). 운영 적용은 오너 승인 후.", "begin;"]
    for p in pairs:
        prefix = "" if p["confidence"] == "high" else "-- "
        lines.append(
            f"{prefix}select infowash.merge_car_wash({_sql_str(p['keep_id'])}, {_sql_str(p['drop_id'])});"
            f"  -- {p['keep_source']} '{p['keep_name']}' <= {p['drop_source']} '{p['drop_name']}' {p['distance_m']}m"
            .replace("\n", " ")
        )
    lines += ["commit;", ""]
    return "\n".join(lines)


# ── ② 중복 정리 1차 범위 ──────────────────────────────────────────
# high 후보 중 '좌표 같음(0m) 또는 상호 일치 또는 전화 일치'만 1차. 20~50m·상호 불일치 등은 보류.
def classify_tier1(pairs: list[dict], existing: list[dict]) -> list[dict]:
    by_id = {r["id"]: r for r in existing}
    out = []
    for p in pairs:
        k, d = by_id[p["keep_id"]], by_id[p["drop_id"]]
        kn, dn = name_key(k.get("name")), name_key(d.get("name"))
        name_match = (bool(kn) and kn == dn) or clean_text(k.get("name")) == clean_text(d.get("name"))
        kp, dp = normalize_phone(k.get("phone")), normalize_phone(d.get("phone"))
        phone_match = bool(kp) and kp == dp
        same_spot = p["distance_m"] == 0
        basis = [b for b, ok in (("0m", same_spot), ("상호 일치", name_match), ("전화 일치", phone_match)) if ok]
        active = all((r.get("status") or "ACTIVE").upper() == "ACTIVE" for r in (k, d))
        kr, dr = road_key(k.get("road_address")), road_key(d.get("road_address"))
        if not active:
            hold = "ACTIVE 아님"
        elif p["confidence"] != "high":
            hold = "high 아님"
        elif not basis:
            hold = "0m 아님·상호·전화 불일치"
        elif basis == ["0m"] and (not kr or kr != dr):
            # 좌표만 같고 상호·전화가 다르며 도로명 주소도 다름 → 좌표 오류로 겹친 다른 업소일 수 있음
            hold = "0m 이지만 상호·전화·도로명 주소 다름"
        else:
            hold = ""
        out.append({
            **p, "tier": "보류" if hold else "1차", "basis": "+".join(basis), "hold_reason": hold,
            "type": f"{(k.get('source') or '').upper()}-{(d.get('source') or '').upper()}",
            "keep_address": clean_text(k.get("road_address")) or clean_text(k.get("address")),
            "drop_address": clean_text(d.get("road_address")) or clean_text(d.get("address")),
            "keep_phone": kp, "drop_phone": dp,
        })
    return out


# 병합 직전에 복사해 두는 열. 이용자가 쓴 글과 계정 식별값은 복사하지 않는다. 계정을 삭제해도 복사본에 남기 때문이다.
# 되돌릴 때는 어느 행이 어느 세차장에 있었는지만 있으면 된다(되돌리는 SQL: pipeline/README.md).
# 병합이 지운 즐겨찾기 행은 car_wash_merge_log.deleted_favorites 에 남으므로 여기에 또 복사하지 않는다.
BACKUP_COLUMNS = {
    "car_wash": "*",
    "review": "id, car_wash_id",
    "favorite": "id, car_wash_id",
    "report": "id, car_wash_id",
}


def dedupe_apply_sql(pairs: list[dict], *, batch: str, backup_suffix: str) -> str:
    """1차 쌍을 한 트랜잭션으로 병합. 직전 car_wash 와, review·favorite·report 의 id·car_wash_id 를
    infowash_backup 에 복사하고, 대상이 모두 ACTIVE 가 아니거나 병합이 하나라도 건너뛰어지면 전체를 취소한다."""
    if not pairs:
        raise ValueError("병합할 쌍이 없음")
    n = len(pairs)
    values = ",\n".join(f"  ({_sql_str(p['keep_id'])}::uuid, {_sql_str(p['drop_id'])}::uuid, {i})"
                         for i, p in enumerate(pairs, 1))
    backup = "\n".join(f"create table infowash_backup.{t}_{backup_suffix} as select {cols} from infowash.{t};"
                       for t, cols in BACKUP_COLUMNS.items())
    return f"""-- 중복 정리 {batch}: {n}쌍 병합 (pipeline.carwash prep-dedupe --tier1 생성). 운영 적용은 오너 승인 후.
-- 선행: supabase/migrations/20261202000000_carwash_merge_fix.sql. 되돌리기: 같은 폴더 rollback.sql
begin;

-- 0) 직전 백업(같은 트랜잭션). 이미 있으면 여기서 실패 → 두 번 적용 방지
create schema if not exists infowash_backup;
revoke all on schema infowash_backup from public, anon, authenticated;
{backup}

-- 1) 대상 확인: {n}쌍 모두 양쪽 ACTIVE 여야 함
create temp table _dedupe_pairs (keep_id uuid, drop_id uuid, seq int) on commit drop;
insert into _dedupe_pairs values
{values};
do $$
declare v int;
begin
  select count(*) into v from _dedupe_pairs p
    join infowash.car_wash k on k.id = p.keep_id and k.status = 'ACTIVE'
    join infowash.car_wash d on d.id = p.drop_id and d.status = 'ACTIVE';
  if v <> {n} then raise exception '양쪽 ACTIVE 인 쌍이 %/{n} — DB 가 바뀜. prep-dedupe 를 다시 돌릴 것', v; end if;
end $$;

-- 2) 병합(하나라도 건너뛰면 전체 취소)
do $$
declare r record; v jsonb;
begin
  for r in select * from _dedupe_pairs order by seq loop
    v := infowash.merge_car_wash(r.keep_id, r.drop_id, {_sql_str(batch)});
    if not coalesce((v ->> 'merged')::boolean, false) then
      raise exception 'seq % 병합 안 됨: %', r.seq, v;
    end if;
  end loop;
end $$;

-- 3) 확인
do $$
declare v int;
begin
  select count(*) into v from infowash.car_wash_merge_log where batch = {_sql_str(batch)} and unmerged_at is null;
  if v <> {n} then raise exception '병합 기록 %/{n}', v; end if;
  select count(*) into v from infowash.car_wash c join _dedupe_pairs p on p.drop_id = c.id
   where c.status = 'MERGED' and c.merged_into = p.keep_id;
  if v <> {n} then raise exception 'MERGED %/{n}', v; end if;
end $$;
select jsonb_build_object(
  'merged', (select count(*) from infowash.car_wash_merge_log where batch = {_sql_str(batch)}),
  'reviews', (select coalesce(sum(cardinality(review_ids)), 0) from infowash.car_wash_merge_log where batch = {_sql_str(batch)}),
  'favorites', (select coalesce(sum(cardinality(favorite_ids)), 0) from infowash.car_wash_merge_log where batch = {_sql_str(batch)}),
  'reports', (select coalesce(sum(cardinality(report_ids)), 0) from infowash.car_wash_merge_log where batch = {_sql_str(batch)}),
  'active', (select count(*) from infowash.car_wash where status = 'ACTIVE')) as result;

commit;
"""


def dedupe_rollback_sql(*, batch: str) -> str:
    return f"""-- 중복 정리 {batch} 되돌리기: 이 batch 의 병합을 나중 것부터 unmerge_car_wash 로 하나씩 되돌린다.
-- 리뷰·즐겨찾기·제보는 원래 세차장으로, drop 은 ACTIVE·kakao_id 복원, keep 은 병합이 채운 칸만 원래 값으로.
-- 병합 뒤 그 행들이 다시 병합·삭제됐으면 실패하고 아무것도 바뀌지 않는다 → pipeline/README.md 의 '중복 병합 되돌리기' 참고.
begin;
do $$
declare r record; n int := 0;
begin
  for r in select drop_id from infowash.car_wash_merge_log
           where batch = {_sql_str(batch)} and unmerged_at is null order by id desc loop
    perform infowash.unmerge_car_wash(r.drop_id);
    n := n + 1;
  end loop;
  raise notice 'unmerged %', n;
end $$;
select count(*) as still_merged from infowash.car_wash_merge_log where batch = {_sql_str(batch)} and unmerged_at is null;
commit;
"""


def write_rows_csv(rows: list[dict], path: str) -> None:
    if not rows:
        open(path, "w", encoding="utf-8-sig").close()
        return
    with open(path, "w", encoding="utf-8-sig", newline="") as f:
        w = csv.DictWriter(f, fieldnames=list(rows[0].keys()))
        w.writeheader()
        w.writerows(rows)
