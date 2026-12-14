"""[3 비교] 기존 car_wash 행 ↔ 정규화 원본 → 변경 계획(plan).

기준 키는 external_id(=관리번호 MNG_NO). 다만 실측 결과 관리번호는 지자체 재등록 때 새 번호로 바뀐다
(2026-03 수집본 1,810건 중 약 730건이 같은 좌표·상호로 다른 번호를 가짐). 그래서
  1) 관리번호 일치 → 같은 곳
  2) 남은 기존 행과 남은 원본을 좌표(≤100m)+상호 유사도로 1:1 매칭 → '관리번호 변경'(external_id 갱신)
  3) 그래도 남은 원본 → 신규, 남은 기존 행 → 사라짐(한 달: 확인 필요, 두 달 연속: 폐업)
순서로 판정한다. 확인이 필요한 항목은 decision='hold'(반영 안 함)로 두고, 오너가 PR에서 'apply'로 바꿔야 반영된다.
"""
from __future__ import annotations

import math
from collections import defaultdict
from dataclasses import dataclass

from .normalize import (
    SYNC_FIELDS,
    Normalized,
    clean_text,
    distance_m,
    names_similar,
    normalize_phone,
)

CAT_NEW = "신규"
CAT_CLOSED = "폐업"
CAT_CHANGED = "변경"
CAT_REVIEW = "확인 필요"
CAT_ENRICH = "보강"  # 비어 있던 메타 필드만 채움(car_wash_type 등). 화면 영향 없음

# 앱 제보·오너 수동 입력 필드. 원본에 없으므로 파이프라인은 절대 쓰지 않는다.
PROTECTED_ALWAYS = frozenset(
    {"has_vacuum", "has_air_gun", "has_mat_wash", "has_toilet", "has_waiting", "bay_count", "price_info", "images"}
)
# 비어 있던 값을 채우는 것만으로는 '변경'으로 세지 않는 필드
ENRICH_ONLY_FIELDS = frozenset({"car_wash_type"})


@dataclass
class Options:
    move_threshold_m: float = 50.0  # 이보다 많이 움직이면 좌표 변경
    suspicious_move_m: float = 1000.0  # 이보다 많이 움직이면 확인 필요
    rekey_radius_m: float = 100.0  # 관리번호가 바뀐 같은 곳으로 볼 최대 거리
    same_spot_m: float = 30.0  # 상호가 달라도 같은 자리로 의심할 거리
    duplicate_radius_m: float = 50.0  # 신규가 기존(카카오 등) 행과 겹친다고 볼 거리
    max_gone_ratio: float = 0.10  # 사라진 행 비율이 이보다 크면 부분 수집으로 보고 중단


class DiffGuardError(RuntimeError):
    pass


def _cmp_value(field: str, value):
    if field == "phone":
        return normalize_phone(value)
    if field in ("lat", "lng"):
        return None if value is None else float(value)
    return clean_text(value)


class _Grid:
    """위경도 격자(약 1km)로 근접 후보를 찾는다."""

    def __init__(self, cell: float = 0.01):
        self.cell = cell
        self.cells: dict[tuple[int, int], list] = defaultdict(list)

    def _key(self, lat, lng):
        return int(math.floor(lat / self.cell)), int(math.floor(lng / self.cell))

    def add(self, lat, lng, obj):
        self.cells[self._key(lat, lng)].append(obj)

    def near(self, lat, lng):
        ki, kj = self._key(lat, lng)
        for di in (-1, 0, 1):
            for dj in (-1, 0, 1):
                yield from self.cells.get((ki + di, kj + dj), ())


def _field_changes(row: dict, rec: dict, opts: Options, locked: set[str]):
    """→ (fields_to_set, before, changed_names, enrich_names, skipped_locked, move_m)"""
    fields, before, changed, enrich, skipped = {}, {}, [], [], []
    move = None
    if row.get("lat") is not None and row.get("lng") is not None:
        move = distance_m(float(row["lat"]), float(row["lng"]), rec["lat"], rec["lng"])
    for f in SYNC_FIELDS:
        if f in ("lat", "lng"):
            continue
        old, new = _cmp_value(f, row.get(f)), _cmp_value(f, rec.get(f))
        if f == "address" and not new:
            continue  # 주소는 NOT NULL 로 가정, 빈 값으로 덮지 않음
        if old == new:
            continue
        if f in locked:
            skipped.append(f)
            continue
        fields[f], before[f] = rec.get(f), row.get(f)
        (enrich if (f in ENRICH_ONLY_FIELDS and not old) else changed).append(f)
    if move is None or move > opts.move_threshold_m:
        if "lat" in locked or "lng" in locked:
            skipped.append("lat/lng")
        else:
            fields["lat"], fields["lng"] = rec["lat"], rec["lng"]
            before["lat"], before["lng"] = row.get("lat"), row.get("lng")
            changed.append("좌표")
    return fields, before, changed, enrich, skipped, move


def compute_plan(existing: list[dict], norm: Normalized, *, release_id: str, opts: Options | None = None) -> dict:
    opts = opts or Options()
    actions: list[dict] = []
    seen_ids: list[str] = []
    stats = defaultdict(int)

    def add(category, op, decision, *, row=None, rec=None, fields=None, before=None, reason="", dist=None, extra=None):
        base = rec or row or {}
        a = {
            "seq": len(actions) + 1,
            "category": category,
            "op": op,
            "decision": decision,
            "car_wash_id": (row or {}).get("id"),
            "external_id": (rec or {}).get("external_id") or (row or {}).get("external_id"),
            "name": base.get("name"),
            "sido": (rec or {}).get("sido") or _sido_from_address(base),
            "fields": fields or {},
            "before": before or {},
            "reason": reason,
            "distance_m": None if dist is None else round(dist, 1),
        }
        if extra:
            a.update(extra)
        actions.append(a)

    # MERGED(중복 병합으로 숨긴 행)는 비교 대상에서 뺀다. 그 관리번호가 원본에 다시 보여도 되살리거나
    # 신규로 넣지 않고, 병합 대상(merged_into, 연쇄면 끝까지)이 '원본에 있음'으로 본다.
    merged_rows = [r for r in existing if _status(r) == "MERGED"]
    live = [r for r in existing if _status(r) != "MERGED"]
    alias_of = _merged_aliases(existing, merged_rows)
    public_rows = [r for r in live if (r.get("source") or "").upper() == "PUBLIC"]
    other_rows = [r for r in live if (r.get("source") or "").upper() != "PUBLIC"]
    stats["existing_public"] = len(public_rows)
    stats["existing_other"] = len(other_rows)
    stats["existing_merged"] = len(merged_rows)

    src_by_ext = {r["external_id"]: r for r in norm.records}
    row_by_ext = {r["external_id"]: r for r in public_rows if r.get("external_id")}

    matched: list[tuple[dict, dict, str]] = []  # (row, rec, how)
    for ext, row in row_by_ext.items():
        if ext in src_by_ext:
            matched.append((row, src_by_ext[ext], "id"))
    matched_ext = {rec["external_id"] for _, rec, _ in matched}
    matched_row_ids = {row["id"] for row, _, _ in matched}

    rest_src = [r for r in norm.records if r["external_id"] not in matched_ext]
    rest_rows = [r for r in public_rows if r["id"] not in matched_row_ids]

    # 병합된 행의 관리번호 → 병합 대상 행이 원본에 있는 것으로 처리(누락·폐업 판정에서 뺌)
    live_by_id = {r["id"]: r for r in live}
    alias_seen: set[str] = set()
    for rec in rest_src:
        if rec["external_id"] not in alias_of:
            continue
        target = alias_of[rec["external_id"]]
        alias_seen.add(rec["external_id"])
        stats["merged_alias_seen"] += 1
        if target is not None and target in live_by_id and target not in matched_row_ids:
            matched_row_ids.add(target)
            seen_ids.append(target)
    rest_src = [r for r in rest_src if r["external_id"] not in alias_seen]
    rest_rows = [r for r in rest_rows if r["id"] not in matched_row_ids]

    # ── 2) 좌표+상호 매칭(관리번호 변경 / 백필 안 된 행) ─────────────
    grid = _Grid()
    for rec in rest_src:
        grid.add(rec["lat"], rec["lng"], rec)
    for rec in norm.excluded_records:  # 제외 규칙에 걸린 원본도 후보(같은 곳이면 '제외 규칙'으로 판정)
        grid.add(rec["lat"], rec["lng"], rec)
    cands = []
    for row in rest_rows:
        if row.get("lat") is None or row.get("lng") is None:
            continue
        # 아직 원본에 같은 관리번호가 있는데 셀프 필터 등으로 빠진 행은 재매칭하지 않는다
        if row.get("external_id") and row["external_id"] in norm.excluded:
            continue
        for rec in grid.near(float(row["lat"]), float(row["lng"])):
            d = distance_m(float(row["lat"]), float(row["lng"]), rec["lat"], rec["lng"])
            if d > opts.rekey_radius_m:
                continue
            sim = names_similar(row.get("name"), rec["name"])
            if sim or d <= opts.same_spot_m:
                cands.append((0 if sim else 1, d, row["id"], rec["external_id"], row, rec, sim))
    cands.sort(key=lambda c: c[:4])
    used_rows, used_src = set(), set()
    for _, d, rid, ext, row, rec, sim in cands:
        if rid in used_rows or ext in used_src:
            continue
        used_rows.add(rid)
        used_src.add(ext)
        if rec.get("exclude_reason"):
            if (row.get("status") or "ACTIVE").upper() == "ACTIVE":
                add(CAT_REVIEW, "exclude", "hold", row=row, rec=rec,
                    fields={"status": "EXCLUDED", "external_id": rec["external_id"]},
                    before={"status": row.get("status"), "external_id": row.get("external_id")},
                    reason=f"원본에 있으나 제외 규칙에 걸림: {rec['exclude_reason']}", dist=d)
            continue
        if sim:
            matched.append((row, rec, "rekey" if row.get("external_id") else "link"))
        else:
            add(
                CAT_REVIEW, "update", "hold", row=row, rec=rec,
                fields={"external_id": rec["external_id"], "name": rec["name"]},
                before={"external_id": row.get("external_id"), "name": row.get("name")},
                reason=f"같은 자리 다른 상호: '{row.get('name')}' → '{rec['name']}' ({d:.0f}m, 업주 변경/재개업 가능)",
                dist=d,
            )
    rest_src = [r for r in rest_src if r["external_id"] not in used_src]
    rest_rows = [r for r in rest_rows if r["id"] not in used_rows]

    # ── 매칭된 쌍: 필드 변경 ─────────────────────────────────────
    for row, rec, how in matched:
        locked = set(row.get("locked_fields") or []) | PROTECTED_ALWAYS
        fields, before, changed, enrich, skipped, move = _field_changes(row, rec, opts, locked)
        stats["skipped_locked"] += len(skipped)
        if how in ("rekey", "link"):
            fields["external_id"] = rec["external_id"]
            before["external_id"] = row.get("external_id")
            stats[f"matched_{how}"] += 1
        else:
            stats["matched_id"] += 1
        seen_ids.append(row["id"])
        status = (row.get("status") or "ACTIVE").upper()
        if status == "CLOSED":
            add(CAT_REVIEW, "reopen", "hold", row=row, rec=rec, fields={**fields, "status": "ACTIVE"},
                before={**before, "status": status}, reason="폐업 처리된 곳이 원본에 다시 있음", dist=move)
            continue
        if move is not None and move > opts.suspicious_move_m and "좌표" in changed:
            add(CAT_REVIEW, "update", "hold", row=row, rec=rec, fields=fields, before=before,
                reason=f"좌표가 {move/1000:.1f}km 이동(오류 가능)", dist=move)
            continue
        if not fields:
            continue
        if changed:
            label = ", ".join(changed)
            if how == "rekey":
                label = "관리번호 변경" + (f" + {label}" if label else "")
            add(CAT_CHANGED, "update", "apply", row=row, rec=rec, fields=fields, before=before,
                reason=label + (f" / 보호 필드 건너뜀: {','.join(skipped)}" if skipped else ""), dist=move)
        else:
            # 화면에 보이는 값은 그대로이고 관리번호·빈 메타 필드만 바뀜
            parts = {"rekey": ["관리번호 변경(같은 곳 재등록)"], "link": ["관리번호 연결"]}.get(how, [])
            if enrich:
                parts.append(f"빈 값 보강({','.join(enrich)})")
            add(CAT_ENRICH, "update", "apply", row=row, rec=rec, fields=fields, before=before,
                reason=" + ".join(parts), dist=move)

    # ── 3) 남은 원본 → 신규 (기존 다른 출처 행과 겹치면 확인 필요) ─────
    near_grid = _Grid()
    for r in live:
        if r.get("lat") is not None and r.get("lng") is not None:
            near_grid.add(float(r["lat"]), float(r["lng"]), r)
    for rec in rest_src:
        dup = None
        for r in near_grid.near(rec["lat"], rec["lng"]):
            d = distance_m(float(r["lat"]), float(r["lng"]), rec["lat"], rec["lng"])
            if d <= opts.duplicate_radius_m and names_similar(r.get("name"), rec["name"]):
                if dup is None or d < dup[1]:
                    dup = (r, d)
        fields = {f: rec.get(f) for f in SYNC_FIELDS}
        fields["external_id"] = rec["external_id"]
        if dup:
            r, d = dup
            add(CAT_REVIEW, "insert", "hold", rec=rec, fields=fields,
                reason=f"기존 행과 중복 의심: {r.get('source')} '{r.get('name')}'와 {d:.0f}m",
                dist=d, extra={"duplicate_of": r.get("id")})
        else:
            add(CAT_NEW, "insert", "apply", rec=rec, fields=fields, reason="원본에 새로 있음")

    # ── 남은 기존 PUBLIC 행 → 사라짐 / 셀프 탈락 / 백필 필요 ─────────
    gone = []
    for row in rest_rows:
        status = (row.get("status") or "ACTIVE").upper()
        ext = row.get("external_id")
        if status != "ACTIVE":
            continue
        if not ext:
            stats["needs_backfill"] += 1
            add(CAT_REVIEW, "none", "hold", row=row, reason="원본과 매칭 안 됨: external_id 없음(선행 작업 ① 대상)")
            continue
        if ext in norm.excluded:
            # 자동으로 숨기지 않는다. 오너가 decision=apply 로 바꾸면 status='EXCLUDED'(앱 목록·지도에서 빠짐)
            add(CAT_REVIEW, "exclude", "hold", row=row, fields={"status": "EXCLUDED"}, before={"status": status},
                reason=f"원본에 있으나 제외 규칙에 걸림: {norm.excluded[ext]}")
            continue
        gone.append(row)
    base = max(1, sum(1 for r in public_rows if r.get("external_id") and (r.get("status") or "ACTIVE") == "ACTIVE"))
    stats["gone"] = len(gone)
    if public_rows and len(gone) / base > opts.max_gone_ratio:
        raise DiffGuardError(
            f"원본에서 사라진 행이 {len(gone)}/{base} ({len(gone)/base:.0%}) — 부분 수집 의심. "
            f"기준 {opts.max_gone_ratio:.0%} 초과로 중단"
        )
    for row in gone:
        months = int(row.get("source_missing_months") or 0)
        if months >= 1:
            add(CAT_CLOSED, "close", "apply", row=row, fields={"status": "CLOSED"}, before={"status": "ACTIVE"},
                reason=f"원본에서 {months + 1}개월 연속 사라짐")
        else:
            add(CAT_REVIEW, "missing", "apply", row=row, fields={"source_missing_months": 1},
                before={"source_missing_months": months},
                reason="이번 달 원본에서 사라짐(다음 달에도 없으면 폐업 처리). 반영 시 상태는 그대로, 누락 횟수만 기록")

    counts = defaultdict(int)
    for a in actions:
        counts[a["category"]] += 1
    return {
        "version": 1,
        "release": {
            "id": release_id,
            "source_total": norm.source_total,
            "self_total": len(norm.records),
            "source_duplicate_ids": norm.duplicate_ids,
            "source_no_id": norm.no_id,
        },
        "counts": dict(counts),
        "stats": dict(stats),
        "options": opts.__dict__,
        "actions": actions,
        "seen_car_wash_ids": sorted(seen_ids),
    }


def _sido_from_address(row: dict) -> str | None:
    addr = clean_text(row.get("road_address")) or clean_text(row.get("address")) or ""
    return addr.split(" ")[0] if addr else None


def _status(row: dict) -> str:
    return (row.get("status") or "ACTIVE").upper()


def _merged_aliases(existing: list[dict], merged_rows: list[dict]) -> dict[str, str]:
    """MERGED 행의 external_id → 최종 병합 대상 id(merged_into 를 따라가 MERGED 가 아닌 행). 못 찾으면 None
    (그래도 신규로 넣지는 않는다 — external_id 가 MERGED 행에 남아 있어 insert 가 어차피 건너뛰어짐)."""
    by_id = {r["id"]: r for r in existing}
    out = {}
    for r in merged_rows:
        if not r.get("external_id"):
            continue
        cur, hops = r, 0
        while cur is not None and _status(cur) == "MERGED" and hops < 20:
            cur, hops = by_id.get(cur.get("merged_into")), hops + 1
        out[r["external_id"]] = cur["id"] if cur is not None and _status(cur) != "MERGED" else None
    return out
