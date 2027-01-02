"""[3 비교] 기존 car_wash 행 ↔ 정규화 원본 → 변경 계획(plan).

기준 키는 external_id(=관리번호 MNG_NO). 다만 실측 결과 관리번호는 지자체 재등록 때 새 번호로 바뀐다
(2026-03 수집본 1,810건 중 약 730건이 같은 좌표·상호로 다른 번호를 가짐). 그래서
  1) 관리번호 일치 → 같은 곳
  2) 남은 기존 행과 남은 원본을 (같은 시군구·도로명 주소) 또는 좌표(≤100m) + 상호 유사도로 1:1 매칭
     → '관리번호 변경'(external_id 갱신)
  3) 그래도 남은 원본 → 신규, 남은 기존 행 → 사라짐(한 달: 확인 필요, 두 달 연속: 폐업)
순서로 판정한다. 확인이 필요한 항목은 decision='hold'(반영 안 함)로 두고, 오너가 PR에서 'apply'로 바꿔야 반영된다.
"""
from __future__ import annotations

import datetime as dt
import math
from collections import defaultdict
from dataclasses import dataclass

from .normalize import (
    REASON_GAS_STATION,
    REASON_NOT_SELF,
    RENAMED_SIGUNGU,
    SYNC_FIELDS,
    Normalized,
    clean_text,
    distance_m,
    in_korea,
    lot_key,
    name_key,
    names_similar,
    normalize_phone,
    org_code,
    road_key,
    sido_key,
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
# locked_fields 에 넣는 표시. 원본의 유형·상호로는 셀프세차장인지 알 수 없지만 사람이 확인을 마친 행이라는 뜻이다.
# '셀프 아님' 보류를 내지 않고 다른 행처럼 갱신한다. 주유소 부속 규칙과 누락·폐업 판정은 그대로 적용한다.
SELF_CONFIRMED = "self_wash"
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
    region_gone_min: int = 3  # 한 지자체에서 이만큼 이상이면서
    region_gone_ratio: float = 0.30  # 기존 행의 이 비율 이상 사라지면 지자체 단위 누락으로 보고 폐업을 보류
    max_no_coord_ratio: float = 0.10  # 좌표 없는 원본 비율(12월 약 1%)이 이보다 크면 원본 오류로 보고 중단
    # 자동 폐업 상한(기존 행 대비). 12월 자료로 돌리면 9개월치가 쌓인 2027-01 이 27곳(1.9%), 그다음 달이 7곳(0.5%).
    # 원본 5%가 고르게 두 달 빠지면 45곳(3.2%)이라 여기서 걸린다. 넘으면 폐업만 전부 보류한다.
    max_close_ratio: float = 0.025
    max_close_min: int = 10  # 이 이하면 비율과 상관없이 상한을 적용하지 않는다
    # 신규 좌표가 시군구 원본 좌표의 중앙값에서 이보다 멀면 좌표 오류로 보고 보류(자치구 / 시·군)
    far_gu_km: float = 15.0
    far_sigun_km: float = 30.0


class DiffGuardError(RuntimeError):
    pass


KST = dt.timezone(dt.timedelta(hours=9))
MIN_RELEASE_GAP_DAYS = 21  # 직전 반영과 이보다 가까우면 '한 달'로 세지 않는다(예: 12월 하순 재실행 → 1월 3일)


def missing_gap(releases: list[dict] | None, collected_at: str | None) -> tuple[bool, str]:
    """직전 반영과 이번 수집이 '다른 달'로 셀 만큼 떨어졌는지 → (누락 횟수를 세어도 되는지, 설명).
    source_missing_months 는 반영할 때마다 1씩 늘므로, 같은 달에 두 번 돌리면 몇 주 만에 폐업이 될 수 있다."""
    def kst(value):
        t = dt.datetime.fromisoformat(value)
        return (t if t.tzinfo else t.replace(tzinfo=dt.timezone.utc)).astimezone(KST)

    dated = [(kst(r.get("collected_at") or r["applied_at"]), r["id"]) for r in releases or []
             if r.get("collected_at") or r.get("applied_at")]
    if not dated or not collected_at:
        return False, "직전 반영 시점을 알 수 없음"
    (last, rid), now = max(dated), kst(collected_at)
    days = (now.date() - last.date()).days
    ok = (now.year, now.month) > (last.year, last.month) and days >= MIN_RELEASE_GAP_DAYS
    return ok, f"직전 반영 {rid}(기준일 {last:%Y-%m-%d})과 {days}일 간격"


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


def _same_road(row: dict, rec: dict) -> bool | None:
    """같은 시군구의 같은 도로명 주소인지. 어느 한쪽에 도로명이 없으면 None."""
    a, b = road_key(row.get("road_address")), road_key(rec.get("road_address"))
    if not a or not b:
        return None
    return a == b and _same_region(row, rec)


def _same_region(row: dict, rec: dict) -> bool:
    """시도와 시군구가 모두 같은지(단어 단위). 중구·남구·북구는 여러 시도에 있고 '북구'는 '강북구'에도 들어 있다."""
    org = org_code(row.get("external_id"))
    same_org = org is not None and org == org_code(rec.get("external_id"))
    sido = sido_key(row.get("road_address")) or sido_key(row.get("address"))
    if sido is None:
        # '우치로 146' 처럼 시도 없이 적힌 기존 행은 관리번호의 지자체 코드로 대신 확인한다
        return same_org
    if sido != sido_key(rec.get("sido")):
        return False
    sigungu = rec.get("sigungu")
    if same_org or not sigungu or sigungu == "없음":  # 세종은 시군구가 '없음'
        return True  # 지자체 코드가 같으면 주소에 시군구가 없거나 옛 이름이어도 같은 지자체다
    words = f"{row.get('road_address') or ''} {row.get('address') or ''}".replace("(", " ").split()
    if any(w.startswith(sigungu) for w in words):  # 원본의 '남양주' ↔ 주소의 '남양주시'
        return True
    renamed = RENAMED_SIGUNGU.get(sido, {})
    # 새 구 이름이 이미 적힌 행은 그 이름만 믿는다(지번 칸에만 옛 이름이 남은 제물포구 행을 영종구로 보지 않게)
    return not any(w in renamed for w in words) and any(w in renamed.get(sigungu, ()) for w in words)


def _same_lot(row: dict, rec: dict) -> bool:
    lots = {lot_key(row.get("address")), lot_key(row.get("road_address"))} - {None}  # 도로명 칸에 지번이 든 행도 있다
    return bool(lots) and lot_key(rec.get("address")) in lots and _same_region(row, rec)


def _address_conflict(row: dict, rec: dict, fields: dict, kept: list[str]) -> str | None:
    """주소를 자동으로 바꾸면 화면과 어긋나거나 다른 곳이 될 수 있는 경우의 설명."""
    old = clean_text(row.get("road_address"))
    if "road_address" in fields and old and road_key(old) and road_key(old) != road_key(rec.get("road_address")):
        return "도로명 주소가 실제로 바뀜(이전 가능)" + (", 지번은 원본이 비어 옛 값" if "address" in kept else "")
    if "address" in fields and "road_address" in kept and not road_key(old):
        return "도로명 칸에 옛 지번이 들어 있어 고친 지번이 앱에 보이지 않음"
    return None


def _field_changes(row: dict, rec: dict, opts: Options, locked: set[str]):
    """→ (fields_to_set, before, changed_names, enrich_names, skipped_locked, kept_names, move_m)"""
    fields, before, changed, enrich, skipped, kept = {}, {}, [], [], [], []
    move = None
    if rec.get("coord_shared"):
        pass  # 임시 좌표로는 거리도 재지 않고 기존 좌표도 덮지 않는다
    elif row.get("lat") is not None and row.get("lng") is not None:
        move = distance_m(float(row["lat"]), float(row["lng"]), rec["lat"], rec["lng"])
    for f in SYNC_FIELDS:
        if f in ("lat", "lng"):
            continue
        old, new = _cmp_value(f, row.get(f)), _cmp_value(f, rec.get(f))
        if old == new:
            continue
        if not new or (f == "address" and old and rec.get("lot_missing")):
            kept.append(f)  # 원본이 비어 있으면 기존 값(중복 병합으로 채운 전화·주소 등)을 지우지 않는다
            continue
        if f in locked:
            skipped.append(f)
            continue
        fields[f], before[f] = rec.get(f), row.get(f)
        (enrich if (f in ENRICH_ONLY_FIELDS and not old) else changed).append(f)
    if not rec.get("coord_shared") and (move is None or move > opts.move_threshold_m):
        if "lat" in locked or "lng" in locked:
            skipped.append("lat/lng")
        else:
            fields["lat"], fields["lng"] = rec["lat"], rec["lng"]
            before["lat"], before["lng"] = row.get("lat"), row.get("lng")
            changed.append("좌표")
    return fields, before, changed, enrich, skipped, kept, move


def compute_plan(existing: list[dict], norm: Normalized, *, release_id: str, opts: Options | None = None,
                 count_missing: bool = True, gap_note: str = "") -> dict:
    """count_missing=False 면 직전 반영과 너무 가까운 실행으로 보고 두 번째 누락을 폐업으로 넘기지 않는다."""
    opts = opts or Options()
    if not existing:
        raise DiffGuardError("기존 세차장 목록이 비어 있음 — DB 읽기 실패 의심(전부 신규로 들어가는 것을 막음)")
    if len(norm.no_coord_records) > norm.source_total * opts.max_no_coord_ratio:
        raise DiffGuardError(f"좌표 없는 원본이 {len(norm.no_coord_records)}/{norm.source_total} — 원본 오류 의심으로 중단")
    actions: list[dict] = []
    seen_ids: list[str] = []
    kept_rows: list[dict] = []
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
    # 숨긴 카카오 행도 뺀다. 되살리지 않을 행이라 새 원본을 중복 의심으로 막을 이유가 없다.
    live = [r for r in existing if _status(r) != "MERGED"
            and not ((r.get("source") or "").upper() == "KAKAO" and _status(r) != "ACTIVE")]
    alias_of = _merged_aliases(existing, merged_rows)
    public_rows = [r for r in live if (r.get("source") or "").upper() == "PUBLIC"]
    other_rows = [r for r in live if (r.get("source") or "").upper() != "PUBLIC"]
    stats["existing_public"] = len(public_rows)
    stats["existing_other"] = len(other_rows)
    stats["existing_merged"] = len(merged_rows)

    row_by_ext = {r["external_id"]: r for r in public_rows if r.get("external_id")}
    src_by_ext = {r["external_id"]: r for r in norm.records}
    # 확인을 마친 행의 원본은 셀프 필터에 걸려도 셀프세차장 원본으로 본다
    src_by_ext.update({r["external_id"]: r for r in norm.excluded_records
                       if _self_confirmed(row_by_ext.get(r["external_id"]), r)})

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

    # ── 2) 주소·좌표+상호 매칭(관리번호 변경 / 백필 안 된 행) ─────────
    owner_by_ext = {r["external_id"]: r["id"] for r in existing if r.get("external_id")}
    grid = _Grid()
    by_road, by_name = defaultdict(list), defaultdict(list)
    excluded_records = [r for r in norm.excluded_records if r["external_id"] not in matched_ext]
    for rec in rest_src + excluded_records:  # 제외 규칙에 걸린 원본도 후보(같은 곳이면 '제외 규칙'으로 판정)
        grid.add(rec["lat"], rec["lng"], rec)
    # 좌표 없는 원본은 도로명·지번·전화·상호로만 견준다
    by_lot, by_phone = defaultdict(list), defaultdict(list)
    for rec in rest_src + excluded_records + norm.no_coord_records:
        by_road[road_key(rec.get("road_address"))].append(rec)
        by_lot[lot_key(rec.get("address"))].append(rec)
        by_phone[rec.get("phone")].append(rec)
        if not rec.get("exclude_reason"):
            by_name[name_key(rec["name"])].append(rec)
    for index in (by_road, by_lot, by_phone):
        index.pop(None, None)
    row_names = defaultdict(list)
    for row in rest_rows:
        row_names[name_key(row.get("name"))].append(row)
    cands = []

    def add_cand(rank, d, row, rec, how):
        # 순위 → 상호 일치 → 셀프세차장 원본 → ACTIVE 행 → 거리 순으로 짝짓는다
        cands.append(((rank, name_key(row.get("name")) != name_key(rec["name"]), bool(rec.get("exclude_reason")),
                       _status(row) != "ACTIVE", d, row["id"], rec["external_id"]), row, rec, how))

    for row in rest_rows:
        if row.get("lat") is None or row.get("lng") is None:
            continue
        # 아직 원본에 같은 관리번호가 있는데 셀프 필터 등으로 빠진 행은 재매칭하지 않는다
        if row.get("external_id") and row["external_id"] in norm.excluded:
            continue
        at = (float(row["lat"]), float(row["lng"]))

        def dist_to(rec):
            return math.inf if rec["lat"] is None else distance_m(*at, rec["lat"], rec["lng"])

        # 도로명 주소와 상호가 같으면 좌표가 멀어도 같은 곳(지자체가 좌표를 새로 넣거나 임시 좌표를 쓴 경우)
        for rec in by_road.get(road_key(row.get("road_address")), ()):
            if _same_road(row, rec) and names_similar(row.get("name"), rec["name"]):
                add_cand(0, dist_to(rec), row, rec, "도로명·상호" if rec["lat"] is None else "same")
        for rec in grid.near(*at):
            d = distance_m(*at, rec["lat"], rec["lng"])
            if d > opts.rekey_radius_m:
                continue
            if rec.get("coord_shared"):
                # 임시 좌표가 같다는 것은 근거가 못 된다. 도로명을 비교할 수 없을 때 상호가 똑같은 경우만 인정
                if _same_road(row, rec) is None and _same_region(row, rec) \
                        and name_key(row.get("name")) == name_key(rec["name"]) != "":
                    add_cand(1, d, row, rec, "same")
            elif names_similar(row.get("name"), rec["name"]):
                add_cand(1, d, row, rec, "same")
            elif d <= opts.same_spot_m:
                add_cand(2, d, row, rec, "spot")
        # 지번이나 전화가 같고 상호가 비슷함 → 같은 곳일 가능성이 크지만 자동 반영하지 않고 확인
        lots = {lot_key(row.get("address")), lot_key(row.get("road_address"))} - {None}
        for basis, recs in (("지번·상호", [r for k in lots for r in by_lot.get(k, ())]),
                            ("전화·상호", by_phone.get(normalize_phone(row.get("phone")), ()))):
            for rec in recs:
                if _same_region(row, rec) and names_similar(row.get("name"), rec["name"]):
                    add_cand(2.5, dist_to(rec), row, rec, basis)
        # 같은 시군구에 상호가 똑같은 곳이 양쪽에 하나씩만 남음 → 이전·주소 정정일 수 있어 폐업+신규로 나누지 않고 확인
        key = name_key(row.get("name"))
        same_name = [r for r in by_name.get(key, ()) if _same_region(row, r)]
        if len(key) >= 2 and len(same_name) == 1 and sum(_same_region(r, same_name[0]) for r in row_names[key]) == 1:
            add_cand(3, dist_to(same_name[0]), row, same_name[0], "상호")
    def add_duplicate(row, owner_id):
        # 관리번호가 바뀐 같은 곳이 이미 다른 행으로 들어와 있음. 폐업으로 닫으면 리뷰·즐겨찾기가 숨은 행에 남는다
        add(CAT_REVIEW, "close", "hold", row=row, fields={"status": "CLOSED"}, before={"status": _status(row)},
            reason="같은 곳이 다른 관리번호로 이미 있음(폐업 아님, 중복 병합 대상)", extra={"duplicate_of": owner_id})

    cands.sort(key=lambda c: c[0])
    used_rows, used_src = set(), set()
    for (*_, d, rid, ext), row, rec, how in cands:
        if rid in used_rows or ext in used_src:
            continue
        used_rows.add(rid)
        used_src.add(ext)
        d = None if math.isinf(d) else d
        owner = owner_by_ext.get(ext)
        if owner not in (None, rid) and _status(row) == "ACTIVE" and _status(live_by_id.get(owner, {"status": "-"})) == "ACTIVE":
            stats["gone_duplicate"] += 1
            add_duplicate(row, owner)
            continue
        if rec.get("exclude_reason") and not _self_confirmed(row, rec):
            if _status(row) == "ACTIVE":
                seen_ids.append(row["id"])
                fields = {"status": "EXCLUDED"}
                if owner_by_ext.get(rec["external_id"], row["id"]) == row["id"]:
                    fields["external_id"] = rec["external_id"]  # 다른 행이 가진 관리번호면 유니크 위반이라 넣지 않는다
                add(CAT_REVIEW, "exclude", "hold", row=row, rec=rec, fields=fields,
                    before={k: row.get(k) for k in fields},
                    reason=f"원본에 있으나 제외 규칙에 걸림: {rec['exclude_reason']}", dist=d)
            continue
        if how == "same":
            matched.append((row, rec, "rekey" if row.get("external_id") else "link"))
        elif _status(row) != "ACTIVE":
            used_src.discard(ext)  # 숨긴 행과 자리·이름만 같은 원본은 신규 판정으로 넘긴다
        elif how != "spot":
            seen_ids.append(rid)
            fields = {"external_id": ext, "road_address": rec["road_address"],
                      "address": None if rec["lot_missing"] and row.get("address") else rec["address"]}
            if not rec.get("coord_shared"):
                fields.update(lat=rec["lat"], lng=rec["lng"])
            fields = {k: v for k, v in fields.items() if v and v != row.get(k)}
            where = "원본에 좌표 없음" if d is None else f"{d/1000:.1f}km"
            add(CAT_REVIEW, "update", "hold", row=row, rec=rec, fields=fields,
                before={k: row.get(k) for k in fields},
                reason=f"같은 시군구에 {how}가 같은 곳이 새 관리번호로 있음(이전·주소 정정 가능, {where})", dist=d)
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
        fields, before, changed, enrich, skipped, kept, move = _field_changes(row, rec, opts, locked)
        stats["skipped_locked"] += len(skipped)
        stats["kept_values"] += len(kept)
        if kept:  # 값은 적지 않는다(공개 저장소)
            kept_rows.append({"external_id": rec["external_id"], "fields": kept})
        if how in ("rekey", "link"):
            fields["external_id"] = rec["external_id"]
            before["external_id"] = row.get("external_id")
            stats[f"matched_{how}"] += 1
        else:
            stats["matched_id"] += 1
        seen_ids.append(row["id"])
        status = _status(row)
        if status != "ACTIVE":
            why = {"CLOSED": "폐업 처리된 곳이 원본에 다시 있음",
                   "EXCLUDED": "제외한 곳이 원본에서 셀프세차장으로 잡힘"}.get(status, f"숨긴 곳({status})이 원본에 있음")
            add(CAT_REVIEW, "reopen", "hold", row=row, rec=rec, fields={**fields, "status": "ACTIVE"},
                before={**before, "status": status}, reason=why, dist=move)
            continue
        if move is not None and move > opts.suspicious_move_m and "좌표" in changed:
            add(CAT_REVIEW, "update", "hold", row=row, rec=rec, fields=fields, before=before,
                reason=(f"좌표가 {move/1000:.1f}km 이동(오류 가능)" if in_korea(float(row["lat"]), float(row["lng"]))
                        else "기존 좌표가 국내가 아님(0,0 등) → 원본 좌표로 바꿈"), dist=move)
            continue
        if not fields:
            continue
        conflict = _address_conflict(row, rec, fields, kept)
        if conflict:
            add(CAT_REVIEW, "update", "hold", row=row, rec=rec, fields=fields, before=before, reason=conflict, dist=move)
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
    def far_note(rec):
        center = norm.region_centers.get((rec.get("sido"), rec.get("sigungu")))
        if center is None or rec.get("coord_shared"):
            return None
        km = distance_m(*center, rec["lat"], rec["lng"]) / 1000
        limit = opts.far_gu_km if (rec["sigungu"] or "").endswith("구") else opts.far_sigun_km
        return f"좌표가 {rec['sigungu']} 중심에서 {km:.0f}km 떨어짐(좌표 오류 의심)" if km > limit else None

    near_grid = _Grid()
    live_by_road = defaultdict(list)
    for r in live:
        if road_key(r.get("road_address")):
            live_by_road[road_key(r["road_address"])].append(r)
        if r.get("lat") is not None and r.get("lng") is not None:
            near_grid.add(float(r["lat"]), float(r["lng"]), r)
    for rec in rest_src:
        dup = None
        for r in live_by_road.get(road_key(rec.get("road_address")), ()):
            if _same_road(r, rec) and names_similar(r.get("name"), rec["name"]):
                d = distance_m(float(r["lat"]), float(r["lng"]), rec["lat"], rec["lng"])
                if dup is None or d < dup[1]:
                    dup = (r, d)
        for r in near_grid.near(rec["lat"], rec["lng"]):
            if rec.get("coord_shared") and _same_road(r, rec) is False:
                continue  # 임시 좌표가 겹친 다른 업소
            d = distance_m(float(r["lat"]), float(r["lng"]), rec["lat"], rec["lng"])
            if d <= opts.duplicate_radius_m and names_similar(r.get("name"), rec["name"]):
                if dup is None or d < dup[1]:
                    dup = (r, d)
        fields = {f: rec.get(f) for f in SYNC_FIELDS}
        fields["external_id"] = rec["external_id"]
        if dup:
            r, d = dup
            add(CAT_REVIEW, "insert", "hold", rec=rec, fields=fields,
                reason=f"기존 행과 중복 의심: {_row_label(r)}와 {d:.0f}m",
                dist=d, extra={"duplicate_of": r.get("id")})
        elif far_note(rec):
            add(CAT_REVIEW, "insert", "hold", rec=rec, fields=fields, reason=f"신규지만 {far_note(rec)}")
        elif rec.get("coord_shared"):
            add(CAT_REVIEW, "insert", "hold", rec=rec, fields=fields,
                reason="신규지만 좌표가 여러 업소와 같음(지자체 임시 좌표 의심, 지도에 엉뚱한 위치로 표시됨)")
        else:
            add(CAT_NEW, "insert", "apply", rec=rec, fields=fields, reason="원본에 새로 있음")

    # ── 남은 기존 PUBLIC 행 → 사라짐 / 셀프 탈락 / 백필 필요 ─────────
    gone = []
    # 원본에 있는 것으로 확인된 ACTIVE 행의 원본 레코드. 사라진 행과 같은 곳이면 폐업이 아니라 중복이다.
    twins_road, twins_name, twins_near = defaultdict(list), defaultdict(list), _Grid()
    for r, rec, _ in matched:
        if _status(r) == "ACTIVE":
            twins_road[road_key(rec.get("road_address"))].append((r, rec))
            twins_name[name_key(rec["name"])].append((r, rec))
            if not rec.get("coord_shared"):
                twins_near.add(rec["lat"], rec["lng"], (r, rec))

    def renamed_at_same_road(row):
        """같은 도로명 주소에 상호만 다른 세차장(주유소 부속 제외)이 원본에 있으면 그 상호(간판 변경일 수 있음)."""
        for rec in wash_by_road.get(road_key(row.get("road_address")), ()):
            if _same_road(row, rec):
                return rec["name"]
        return None

    wash_by_road = defaultdict(list)
    for rec in norm.records + norm.excluded_records + norm.no_coord_records:
        if road_key(rec.get("road_address")) and rec.get("exclude_reason") != REASON_GAS_STATION:
            wash_by_road[road_key(rec["road_address"])].append(rec)

    def find_twin(row):
        for r, rec in twins_road.get(road_key(row.get("road_address")), ()):
            if _same_road(row, rec) and names_similar(row.get("name"), rec["name"]):
                return r
        key = name_key(row.get("name"))
        for r, rec in twins_name.get(key, ()) if len(key) >= 2 else ():
            if _same_road(row, rec) is None and _same_region(row, rec) or _same_lot(row, rec):
                return r
        if row.get("lat") is not None and row.get("lng") is not None:
            for r, rec in twins_near.near(float(row["lat"]), float(row["lng"])):
                d = distance_m(float(row["lat"]), float(row["lng"]), rec["lat"], rec["lng"])
                if d <= opts.duplicate_radius_m and name_key(rec["name"]) == key != "":
                    return r
        return None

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
            seen_ids.append(row["id"])  # 원본에는 있으므로 누락 횟수는 0으로 되돌린다
            # 자동으로 숨기지 않는다. 오너가 decision=apply 로 바꾸면 status='EXCLUDED'(앱 목록·지도에서 빠짐)
            add(CAT_REVIEW, "exclude", "hold", row=row, fields={"status": "EXCLUDED"}, before={"status": status},
                reason=f"원본에 있으나 제외 규칙에 걸림: {norm.excluded[ext]}")
            continue
        twin = find_twin(row)
        if twin is not None:
            stats["gone_duplicate"] += 1
            add_duplicate(row, twin["id"])
            continue
        gone.append(row)
    base = max(1, sum(1 for r in public_rows if r.get("external_id") and (r.get("status") or "ACTIVE") == "ACTIVE"))
    stats["gone"] = len(gone)
    absent = len(gone) + stats["gone_duplicate"]  # 중복으로 뺀 행도 관리번호는 원본에 없으므로 기준에는 그대로 센다
    if public_rows and absent / base > opts.max_gone_ratio:
        raise DiffGuardError(
            f"원본에서 사라진 행이 {absent}/{base} ({absent/base:.0%}) — 부분 수집 의심. "
            f"기준 {opts.max_gone_ratio:.0%} 초과로 중단"
        )
    org_base = defaultdict(int)
    for r in public_rows:
        if r.get("external_id") and _status(r) == "ACTIVE":
            org_base[org_code(r["external_id"])] += 1
    org_gone = defaultdict(int)
    for r in gone:
        org_gone[org_code(r["external_id"])] += 1

    def region_note(row):
        """지자체 단위로 빠진 것으로 보이면 그 설명. 관리번호 형식이 다르면 판단하지 않는다."""
        org = org_code(row["external_id"])
        if org is None:
            return None
        if not norm.org_counts.get(org):
            return "이 지자체 코드의 원본이 0건"
        if org_gone[org] >= opts.region_gone_min and org_gone[org] / org_base[org] >= opts.region_gone_ratio:
            return f"이 지자체 기존 {org_base[org]}곳 중 {org_gone[org]}곳이 한꺼번에 사라짐"
        return None

    for row in gone:
        months = int(row.get("source_missing_months") or 0)
        note = region_note(row)
        if months >= 1 and not count_missing:
            stats["held_gap"] += 1
            add(CAT_REVIEW, "close", "hold", row=row, fields={"status": "CLOSED"}, before={"status": "ACTIVE"},
                reason=f"사라짐이 이어지지만 한 달이 지나지 않아 폐업 보류: {gap_note}")
        elif months >= 1 and note:
            stats["held_region"] += 1
            add(CAT_REVIEW, "close", "hold", row=row, fields={"status": "CLOSED"}, before={"status": "ACTIVE"},
                reason=f"지자체 단위 누락 의심으로 폐업 보류: {note}")
        elif months >= 1 and renamed_at_same_road(row):
            add(CAT_REVIEW, "close", "hold", row=row, fields={"status": "CLOSED"}, before={"status": "ACTIVE"},
                reason=f"같은 주소에 다른 상호의 세차장이 있음(간판 변경 가능): '{renamed_at_same_road(row)}'")
        elif months >= 1:
            add(CAT_CLOSED, "close", "apply", row=row, fields={"status": "CLOSED"}, before={"status": "ACTIVE"},
                reason=f"원본에서 {months + 1}개월 연속 사라짐")
        else:
            add(CAT_REVIEW, "missing", "apply", row=row, fields={"source_missing_months": 1},
                before={"source_missing_months": months},
                reason="이번 달 원본에서 사라짐(다음 달에도 없으면 폐업 처리). 반영 시 상태는 그대로, 누락 횟수만 기록")

    closing = [a for a in actions if a["op"] == "close" and a["decision"] == "apply"]
    close_cap = max(opts.max_close_min, int(base * opts.max_close_ratio))
    if len(closing) > close_cap:
        stats["held_cap"], stats["close_cap"] = len(closing), close_cap
        for a in closing:
            a.update(category=CAT_REVIEW, decision="hold",
                     reason=f"자동 폐업 {len(closing)}곳이 상한 {close_cap}곳을 넘어 전부 보류: {a['reason']}")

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
            "missing_gap": gap_note,
        },
        "counts": dict(counts),
        "stats": dict(stats),
        "options": opts.__dict__,
        "kept": kept_rows,
        "actions": actions,
        "seen_car_wash_ids": sorted(seen_ids),
    }


def _sido_from_address(row: dict) -> str | None:
    addr = clean_text(row.get("road_address")) or clean_text(row.get("address")) or ""
    return addr.split(" ")[0] if addr else None


def _self_confirmed(row: dict | None, rec: dict) -> bool:
    return (row is not None and SELF_CONFIRMED in (row.get("locked_fields") or [])
            and rec.get("exclude_reason") == REASON_NOT_SELF)


def _row_label(row: dict) -> str:
    """보류 사유에 적을 기존 행 이름. 사유는 공개 저장소의 PR 에 실리므로 카카오에서 온 상호는 적지 않는다."""
    source = (row.get("source") or "").upper()
    return f"{source} 행" if source == "KAKAO" else f"{source} '{row.get('name')}'"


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
