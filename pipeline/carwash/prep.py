"""선행(1회) 작업 ①·② 스크립트. DB 에 쓰지 않고 검토용 CSV 와 적용용 SQL 만 만든다.

① external_id 백필: 기존 PUBLIC 행(external_id 없음) ↔ 적재 원본(scripts/car_wash_public.json)을
   상호+좌표로 1:1 매칭해 MNG_NO·CWS_TYPE 을 채우는 UPDATE 문 생성.
② 중복 정리: PUBLIC↔KAKAO(및 같은 출처끼리) 근접(≤100m)+상호 유사 쌍을 찾아
   확실한 쌍은 infowash.merge_car_wash(keep, drop) 호출문, 나머지는 검토 목록으로.
"""
from __future__ import annotations

import csv

from .diff import _Grid
from .normalize import clean_text, distance_m, name_key, names_similar, strip_pii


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


def write_rows_csv(rows: list[dict], path: str) -> None:
    if not rows:
        open(path, "w", encoding="utf-8-sig").close()
        return
    with open(path, "w", encoding="utf-8-sig", newline="") as f:
        w = csv.DictWriter(f, fieldnames=list(rows[0].keys()))
        w.writeheader()
        w.writerows(rows)
