"""[2 정리] 원본 레코드 → 정규화 레코드.

진단 보고서 4-3 의 기존 규칙(scripts/collect_public_api.py 와 2026-03 첫 적재 스크립트)을 그대로 재현하고
공백·전화·운영시간 형식을 정규화한다. 개인정보 컬럼(대표자명 RPRSV_NM)은 여기서 버린다.
"""
from __future__ import annotations

import math
import re
from collections import Counter, defaultdict
from dataclasses import dataclass, field
from statistics import median

# 원본(API 키 형식)에서 절대 저장하지 않는 컬럼.
PII_KEYS = frozenset({"RPRSV_NM"})

SELF_WASH_KEYWORDS = ("셀프세차", "셀프", "셀프세차장")
EXCLUDE_KEYWORDS = ("손세차", "자동세차", "기계세차")

# 대한민국 영역(대략). 벗어나면 좌표 오류로 본다.
LAT_RANGE = (33.0, 39.0)
LNG_RANGE = (124.0, 132.0)

# DB(infowash.car_wash)에 동기화하는 필드. 비교·반영은 이 필드만 다룬다.
SYNC_FIELDS = ("name", "road_address", "address", "lat", "lng", "phone", "open_hours", "car_wash_type")


def strip_pii(item: dict) -> dict:
    return {k: v for k, v in item.items() if k not in PII_KEYS}


def clean_text(value) -> str | None:
    if value is None:
        return None
    text = re.sub(r"\s+", " ", str(value)).strip()
    return text or None


# 오너 정리 규칙(2026-12-01 확인): 셀프세차장이 아닌 곳(주유소 부속 세차 등)은 제외.
# 상호가 주유소·충전소인데 상호에 '세차'가 없으면 주유소 부속 세차로 본다.
GAS_STATION_NAME = re.compile(r"주유소|충전소|오일뱅크|S-OIL|에쓰오일|GS칼텍스|SK에너지")
REASON_GAS_STATION = "주유소 부속(셀프세차장 아님)"
REASON_NOT_SELF = "셀프 아님"
REASON_NO_COORD = "좌표 없음/오류"


def is_gas_station(item: dict) -> bool:
    name = item.get("BPLC_NM") or ""
    return bool(GAS_STATION_NAME.search(name)) and "세차" not in name


def is_self_wash(item: dict, *, exclude_gas_station: bool = True) -> bool:
    """기존 규칙: 상호에 '셀프' → 포함, CWS_TYPE 제외어 → 제외, (유형+상호+업종)에 '셀프' → 포함.
    exclude_gas_station=True 면 그 앞에 '주유소 부속' 제외를 먼저 적용(오너 규칙)."""
    cws_type = item.get("CWS_TYPE") or ""
    name = item.get("BPLC_NM") or ""
    biz_type = item.get("BPLC_TPBIZ_NM") or ""
    if exclude_gas_station and is_gas_station(item):
        return False
    if "셀프" in name:
        return True
    if any(kw in cws_type for kw in EXCLUDE_KEYWORDS):
        return False
    return any(kw in cws_type + name + biz_type for kw in SELF_WASH_KEYWORDS)


def in_korea(lat: float, lng: float) -> bool:
    return LAT_RANGE[0] <= lat <= LAT_RANGE[1] and LNG_RANGE[0] <= lng <= LNG_RANGE[1]


def parse_coord(item: dict) -> tuple[float, float] | None:
    try:
        lat = float((item.get("WGS84_LAT") or "").strip())
        lng = float((item.get("WGS84_LOT") or "").strip())
    except (ValueError, AttributeError):
        return None
    if not (math.isfinite(lat) and math.isfinite(lng)):
        return None
    if not in_korea(lat, lng):
        return None
    return round(lat, 7), round(lng, 7)


def normalize_phone(value) -> str | None:
    """숫자만 남겨 국내 형식(02-123-4567, 031-123-4567, 010-1234-5678, 1588-1234)으로. 해석 불가면 원문 정리본."""
    text = clean_text(value)
    if not text:
        return None
    digits = re.sub(r"\D", "", text)
    if not digits:
        return None
    if digits.startswith("02") and len(digits) in (9, 10):
        return f"02-{digits[2:-4]}-{digits[-4:]}"
    if digits.startswith("0") and len(digits) in (10, 11):
        return f"{digits[:3]}-{digits[3:-4]}-{digits[-4:]}"
    if len(digits) == 8 and digits[:2] in ("15", "16", "18"):
        return f"{digits[:4]}-{digits[4:]}"
    return text


def _fmt_time(value) -> str | None:
    text = clean_text(value)
    if not text:
        return None
    digits = re.sub(r"\D", "", text)
    if not digits or len(digits) > 4:
        return text
    digits = digits.zfill(4) if len(digits) > 2 else digits.zfill(2) + "00"
    hh, mm = int(digits[:2]), int(digits[2:])
    if hh > 24 or mm > 59:
        return text
    return f"{hh:02d}:{mm:02d}"


def format_open_hours(start, end) -> str | None:
    """기존 규칙: 'HH:MM~HH:MM'. 한쪽만 있으면 그 값."""
    s, e = _fmt_time(start), _fmt_time(end)
    if s and e:
        return f"{s}~{e}"
    return s or e


@dataclass
class Normalized:
    records: list[dict] = field(default_factory=list)  # 셀프세차장 정규화 레코드
    # 셀프가 아니거나 좌표/상호가 없어 빠진 원본: external_id → 사유 (기존 행 판정용)
    excluded: dict[str, str] = field(default_factory=dict)
    # 셀프 필터로 빠졌지만 상호·좌표는 있는 원본(관리번호가 바뀐 기존 행을 '제외 규칙'으로 판정하기 위해)
    excluded_records: list[dict] = field(default_factory=list)
    duplicate_ids: int = 0
    no_id: int = 0  # 관리번호 없는 셀프세차장(기준 키가 없어 반영하지 않음)
    source_total: int = 0
    org_counts: Counter = field(default_factory=Counter)  # 지자체 코드 → 원본 전체 건수(셀프 아닌 곳 포함)
    # 좌표 없는 원본. 위치를 몰라 넣거나 갱신하지는 않고, 사라진 행이 새 번호로 남아 있는지 볼 때만 쓴다
    no_coord_records: list[dict] = field(default_factory=list)
    region_centers: dict = field(default_factory=dict)  # (시도, 시군구) → 원본 좌표 중앙값


# 한 좌표에 도로명 주소가 이만큼 다르게 몰려 있으면 지자체가 넣은 임시 좌표(시청 위치·소수점 버림 등)로 본다.
SHARED_COORD_MIN_ROADS = 3


def org_code(external_id: str | None) -> str | None:
    """관리번호(연도 4 + 지자체 코드 7 + 일련번호)에서 지자체 코드."""
    return external_id[4:11] if external_id and len(external_id) == 18 and external_id.isdigit() else None


MIN_CENTER_POINTS = 5  # 이보다 적으면 중앙값을 믿지 않는다


def _region_centers(items: list[dict], shared: set) -> dict:
    points = defaultdict(list)
    for it in items:
        coord = parse_coord(it)
        if coord and coord not in shared:
            points[(clean_text(it.get("CTPV_NM")), clean_text(it.get("SGG_NM")))].append(coord)
    return {k: (median(p[0] for p in v), median(p[1] for p in v))
            for k, v in points.items() if len(v) >= MIN_CENTER_POINTS}


def _shared_coords(items: list[dict]) -> set[tuple[float, float]]:
    roads = defaultdict(set)
    for it in items:
        coord, road = parse_coord(it), road_key(it.get("LCTN_ROAD_NM_ADDR"))
        if coord and road:
            roads[coord].add(road)
    return {c for c, r in roads.items() if len(r) >= SHARED_COORD_MIN_ROADS}


def fill_region(addr: str | None, sido: str | None, sigungu: str | None) -> str | None:
    """시도 없이 적힌 주소('용봉동 12-3', '고성군 거류면 …') 앞을 원본의 시도·시군구 칸으로 채운다.
    길이나 지번이 있고 첫 낱말이 길·동 이름이나 그 시군구일 때만 채운다. 그 밖(깨진 시도 이름 등)은 그대로 둔다."""
    if not addr or not sido_key(sido) or not sigungu or sido_key(addr) or not (road_key(addr) or lot_key(addr)):
        return addr
    head, parts = addr.split(" ")[0], sigungu.split(" ")
    if head in parts:
        return " ".join([sido, *parts[:parts.index(head)], addr])
    if any(len(name) > 2 and head.startswith(name) for name in _SIDO) or not re.search(r"(?:읍|면|동|리|가|로|길)$", head):
        return addr
    return f"{sido} {sigungu} {addr}"


def normalize_item(item: dict, *, exclude_gas_station: bool = True) -> tuple[dict | None, str | None]:
    """원본 1건 → (레코드, 제외 사유).
    포함: (레코드, None). 셀프 필터 제외·좌표 없음: (레코드, 사유) — 기존 행 매칭용. 상호 없음: (None, 사유).
    좌표 없는 레코드는 lat/lng 가 None 이고 not_self 에 셀프 필터 사유가 따로 들어간다."""
    name = clean_text(item.get("BPLC_NM"))
    if not name:
        return None, "상호 없음"
    coord = parse_coord(item)
    reason = None
    if exclude_gas_station and is_gas_station(item):
        reason = REASON_GAS_STATION
    elif not is_self_wash(item, exclude_gas_station=False):
        reason = REASON_NOT_SELF
    sido, sgg = clean_text(item.get("CTPV_NM")), clean_text(item.get("SGG_NM"))
    road = fill_region(clean_text(item.get("LCTN_ROAD_NM_ADDR")), sido, sgg)
    lot = fill_region(clean_text(item.get("LCTN_LOTNO_ADDR")), sido, sgg)
    record = {
        "external_id": clean_text(item.get("MNG_NO")),
        "name": name,
        "road_address": road,
        "address": lot or sgg or road or "",
        "lat": coord[0] if coord else None,
        "lng": coord[1] if coord else None,
        "phone": normalize_phone(item.get("CRWSH_TELNO")),
        "open_hours": format_open_hours(item.get("WKDY_OPER_BGNG_TM"), item.get("WKDY_OPER_END_TM")),
        "car_wash_type": clean_text(item.get("CWS_TYPE")),
        # 아래는 리포트·메타용(동기화 대상 아님)
        "sido": sido,
        "sigungu": sgg,
        "lot_missing": lot is None,  # address 가 시군구·도로명으로 대신 채워짐
        "source_modified_at": clean_text(item.get("LAST_MDFCN_PNT")),
    }
    if coord is None:
        record["not_self"] = reason
        reason = REASON_NO_COORD
    return record, reason


def normalize_all(items: list[dict], *, exclude_gas_station: bool = True) -> Normalized:
    """전체 원본을 정규화. 같은 MNG_NO 가 여러 번 오면 최종수정시점이 가장 늦은 것만 남긴다."""
    out = Normalized(source_total=len(items))
    by_id: dict[str, dict] = {}
    no_id: list[dict] = []
    shared = _shared_coords(items)
    out.region_centers = _region_centers(items, shared)
    for raw in items:
        item = strip_pii(raw)
        record, reason = normalize_item(item, exclude_gas_station=exclude_gas_station)
        ext = clean_text(item.get("MNG_NO"))
        for org in {org_code(ext), clean_text(item.get("OPN_ATMY_GRP_CD"))} - {None}:
            out.org_counts[org] += 1
        if record is not None:
            record["coord_shared"] = (record["lat"], record["lng"]) in shared
        if reason is not None:
            if ext:
                out.excluded.setdefault(ext, reason)
            if record is not None and ext and record["lat"] is None:
                not_self = record.pop("not_self")
                out.no_coord_records.append({**record, "exclude_reason": not_self} if not_self else record)
            elif record is not None and ext:
                out.excluded_records.append({**record, "exclude_reason": reason})
            continue
        if not ext:
            no_id.append(record)
            continue
        prev = by_id.get(ext)
        if prev is not None:
            out.duplicate_ids += 1
            if (record["source_modified_at"] or "") < (prev["source_modified_at"] or ""):
                continue
        by_id[ext] = record
    for ext in by_id:
        out.excluded.pop(ext, None)
    out.excluded_records = [r for r in out.excluded_records if r["external_id"] not in by_id]
    out.no_coord_records = [r for r in out.no_coord_records if r["external_id"] not in by_id]
    out.records = sorted(by_id.values(), key=lambda r: r["external_id"])
    out.no_id = len(no_id)
    return out


# ── 비교용 정규화(기존 DB 값도 같은 규칙으로 맞춰 형식 차이만으로 '변경'이 나오지 않게) ──

_NAME_NOISE = re.compile(r"\(주\)|주식회사|㈜|셀프세차장|셀프세차|세차장|셀프|[\s\-_.,·()\[\]&]")


def name_key(name: str | None) -> str:
    return _NAME_NOISE.sub("", (name or "").lower())


def names_similar(a: str | None, b: str | None, threshold: float = 0.6) -> bool:
    from difflib import SequenceMatcher

    ka, kb = name_key(a), name_key(b)
    if not ka or not kb:
        # 잡음어만 있는 이름(예: '셀프세차장')은 원문 비교
        return clean_text(a) == clean_text(b)
    if ka == kb or ka in kb or kb in ka:
        return True
    return SequenceMatcher(None, ka, kb).ratio() >= threshold


# '중앙로 131번길 15' 처럼 띄어 쓴 번길·길을 '중앙로131번길 15' 로 붙인다. '중앙로 10 길동' 은 뒤가 숫자가 아니라 그대로 둔다.
_SPLIT_ROAD = re.compile(r"(로|길)\s*(\d+)\s*(번[안가-하]?|[가-하])?\s*길(?=\s*\d)")
_ROAD = re.compile(r"(\S+(?:로|길))\s*(\d+(?:-\d+)?)")


def road_key(addr: str | None) -> str | None:
    """'울산광역시 울주군 범서읍 장검1길 11' → '장검1길 11'(시도 표기·괄호 동명 차이 무시). 도로명이 없으면 None."""
    text = re.sub(r"\([^)]*\)", " ", addr or "").replace("·", ".").replace("ㆍ", ".")
    m = _ROAD.findall(_SPLIT_ROAD.sub(lambda g: f"{g[1]}{g[2]}{g[3] or ''}길", text))
    return " ".join(m[-1]) if m else None


_LOT = re.compile(r"(\S+(?:동|리|가))\s*(?:산\s*)?(\d+(?:-\d+)?)")


def lot_key(addr: str | None) -> str | None:
    """'경기도 양주시 남면 입암리 399-1 , 입암리 399-15' → '입암리 399-1'(첫 지번). 도로명 주소면 None."""
    text = re.sub(r"\([^)]*\)", " ", addr or "")
    m = None if road_key(text) else _LOT.search(text)
    return " ".join(m.groups()) if m else None


# 시도 이름은 바뀌거나 줄여 쓴다. 같은 시도면 같은 값으로 맞춘다(2026년 광주·전남 통합 포함).
_SIDO = {alias: names[0] for names in (
    ("서울", "서울특별시", "서울시"), ("부산", "부산광역시", "부산시"), ("대구", "대구광역시", "대구시"),
    ("인천", "인천광역시", "인천시"), ("대전", "대전광역시", "대전시"), ("울산", "울산광역시", "울산시"),
    ("세종", "세종특별자치시", "세종시"), ("경기", "경기도"), ("강원", "강원도", "강원특별자치도"),
    ("충북", "충청북도"), ("충남", "충청남도"), ("전북", "전라북도", "전북특별자치도"),
    ("전남광주", "전남광주통합특별시", "광주", "광주광역시", "전남", "전라남도"),
    ("경북", "경상북도"), ("경남", "경상남도"), ("제주", "제주도", "제주특별자치도"),
) for alias in names}


# 이름이 바뀐 시군구: 맞춘 시도 → {새 이름: 옛 이름들}. 옛 이름이 남은 기존 행을 새 이름의 원본과 견줄 때 쓴다.
# 인천은 2026-07-01 에 중구 내륙·동구 → 제물포구, 중구 섬 지역 → 영종구, 서구 → 서해구·검단구로 바뀌었다
# (인천시 행정체제 개편 안내 https://www.incheon.go.kr/IC01070101). 원본에도 옛 이름은 남아 있지 않다.
RENAMED_SIGUNGU = {"인천": {"제물포구": ("중구", "동구"), "영종구": ("중구",), "서해구": ("서구",), "검단구": ("서구",)}}


def sido_key(value: str | None) -> str | None:
    """시도명 또는 시도로 시작하는 주소 → 맞춘 시도. 시도로 시작하지 않으면 None."""
    head = (clean_text(value) or "").split(" ")[0]
    return _SIDO.get(head)


def distance_m(lat1: float, lng1: float, lat2: float, lng2: float) -> float:
    r = 6371000.0
    p1, p2 = math.radians(lat1), math.radians(lat2)
    dp, dl = p2 - p1, math.radians(lng2 - lng1)
    a = math.sin(dp / 2) ** 2 + math.cos(p1) * math.cos(p2) * math.sin(dl / 2) ** 2
    return 2 * r * math.asin(math.sqrt(a))
