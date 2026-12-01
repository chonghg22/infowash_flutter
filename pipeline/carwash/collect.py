"""[1 수집] 행정안전부 세차장정보 원본 수집.

두 경로를 지원하며 결과는 같은 형식(API 키 이름의 dict 목록)이다.
- api : data.go.kr OpenAPI 15155084 (apis.data.go.kr/1741000/car_wash_info/info), 서비스키 필요, 100건씩 전체 페이지.
- file: 같은 원천의 전국 CSV(file.localdata.go.kr, 공공데이터 15075535 의 제공 URL), 키 불필요.

수집본은 개인정보 컬럼(RPRSV_NM)을 뺀 뒤에만 디스크에 쓴다. 한 페이지라도 실패하면 전체를 실패로 처리한다
(부분 수집으로 기존 세차장이 '사라진 것'으로 잘못 판정되는 것을 막기 위해).
"""
from __future__ import annotations

import argparse
import csv
import io
import json
import math
import os
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

from .normalize import strip_pii

API_URL = "https://apis.data.go.kr/1741000/car_wash_info/info"
FILE_URL = "https://file.localdata.go.kr/file/download/car_wash_info/info"
FILE_REFERER = "https://file.localdata.go.kr/file/car_wash_info/info"
NUM_OF_ROWS = 100  # API 최대값
USER_AGENT = "infowash-carwash-pipeline/1.0"
KEY_ENV = "DATA_GO_KR_SERVICE_KEY"

# 전국 CSV 헤더(한글) → API 필드명
CSV_HEADER_MAP = {
    "개방자치단체코드": "OPN_ATMY_GRP_CD",
    "관리번호": "MNG_NO",
    "사업장명": "BPLC_NM",
    "시도명": "CTPV_NM",
    "시군구명": "SGG_NM",
    "사업장업종명": "BPLC_TPBIZ_NM",
    "세차유형": "CWS_TYPE",
    "소재지도로명주소": "LCTN_ROAD_NM_ADDR",
    "소재지지번주소": "LCTN_LOTNO_ADDR",
    "휴무일": "DYOFF_DAY",
    "평일운영시작시각": "WKDY_OPER_BGNG_TM",
    "평일운영종료시각": "WKDY_OPER_END_TM",
    "휴일운영시작시각": "HLDY_OPER_BGNG_HR",
    "휴일운영종료시각": "HLDY_OPER_END_TM",
    "세차요금정보": "CWS_CRG_INFO",
    "대표자명": "RPRSV_NM",
    "세차장전화번호": "CRWSH_TELNO",
    "수질허가번호": "WTQLT_PRMSN_NO",
    "WGS84위도": "WGS84_LAT",
    "WGS84경도": "WGS84_LOT",
    "데이터기준일자": "DAT_CRTR_YMD",
    "데이터갱신구분": "DAT_UPDT_SE",
    "데이터갱신시점": "DAT_UPDT_PNT",
    "최종수정시점": "LAST_MDFCN_PNT",
}


class CollectError(RuntimeError):
    pass


def _http_get(url: str, *, headers: dict | None = None, timeout: int = 60) -> tuple[int, bytes]:
    req = urllib.request.Request(url, headers={"User-Agent": USER_AGENT, **(headers or {})})
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            return resp.status, resp.read()
    except urllib.error.HTTPError as e:  # 4xx/5xx 도 본문을 돌려준다(게이트웨이 도달 여부 판단용)
        return e.code, e.read()


# ── API ────────────────────────────────────────────────────────────────

def _api_page(key: str, page: int) -> tuple[list[dict], int]:
    query = urllib.parse.urlencode(
        {"serviceKey": key, "pageNo": page, "numOfRows": NUM_OF_ROWS, "returnType": "json"}
    )
    status, body = _http_get(f"{API_URL}?{query}")
    if status != 200:
        raise CollectError(f"API page {page}: HTTP {status} {body[:200]!r}")
    data = json.loads(body.decode("utf-8"))
    resp = data.get("response") or {}
    header = resp.get("header") or {}
    if str(header.get("resultCode", "00")) not in ("00", "0"):
        raise CollectError(f"API page {page}: resultCode={header.get('resultCode')} {header.get('resultMsg')}")
    body_ = resp.get("body") or {}
    total = int(body_.get("totalCount") or 0)
    items = (body_.get("items") or {}) or {}
    items = items.get("item", []) if isinstance(items, dict) else items
    if isinstance(items, dict):
        items = [items]
    return [strip_pii(i) for i in items], total


def collect_api(key: str, *, retries: int = 6, sleep: float = 0.3, log=print) -> list[dict]:
    first, total = _api_page(key, 1)
    pages = math.ceil(total / NUM_OF_ROWS)
    log(f"API totalCount={total}, pages={pages}")
    items = list(first)
    for page in range(2, pages + 1):
        for attempt in range(1, retries + 1):
            try:
                got, _ = _api_page(key, page)
                break
            except (CollectError, urllib.error.URLError, TimeoutError, json.JSONDecodeError) as e:
                if attempt == retries:
                    raise CollectError(f"page {page} 실패({retries}회): {e}") from e
                time.sleep(5 * attempt)  # 게이트웨이 504(SERVICETIMEOUT) 가 간헐적으로 난다
        items.extend(got)
        if page % 20 == 0:
            log(f"  {page}/{pages} pages, {len(items)} items")
        time.sleep(sleep)
    if len(items) < total * 0.99:
        raise CollectError(f"수집 건수 부족: {len(items)} < totalCount {total}")
    return items


# ── 전국 CSV ───────────────────────────────────────────────────────────

def parse_csv_bytes(raw: bytes) -> list[dict]:
    for enc in ("utf-8-sig", "cp949"):
        try:
            text = raw.decode(enc)
            break
        except UnicodeDecodeError:
            continue
    else:
        raise CollectError("CSV 인코딩을 알 수 없음")
    reader = csv.reader(io.StringIO(text))
    header = next(reader)
    unknown = [h for h in header if h not in CSV_HEADER_MAP]
    if "관리번호" not in header or "사업장명" not in header:
        raise CollectError(f"CSV 헤더가 예상과 다름: {header[:6]}")
    keys = [CSV_HEADER_MAP.get(h, h) for h in header]
    items = [strip_pii(dict(zip(keys, row))) for row in reader if row]
    if unknown:
        print(f"[warn] 알 수 없는 CSV 컬럼(그대로 보관): {unknown}", file=sys.stderr)
    return items


def collect_file(*, retries: int = 3) -> list[dict]:
    last = None
    for attempt in range(1, retries + 1):
        try:
            status, body = _http_get(FILE_URL, headers={"Referer": FILE_REFERER}, timeout=180)
            if status == 200 and body[:15].lower().find(b"<html") < 0 and b"<!DOCTYPE" not in body[:50]:
                return parse_csv_bytes(body)
            last = f"HTTP {status} {body[:120]!r}"
        except (urllib.error.URLError, TimeoutError) as e:
            last = repr(e)
        time.sleep(3 * attempt)
    raise CollectError(f"전국 CSV 다운로드 실패: {last}")


def collect(source: str = "auto", *, log=print) -> tuple[str, list[dict]]:
    key = os.environ.get(KEY_ENV, "").strip()
    if source == "auto":
        source = "api" if key else "file"
    if source == "api":
        if not key:
            raise CollectError(f"{KEY_ENV} 가 없습니다")
        return "api", collect_api(key, log=log)
    return "file", collect_file()


# ── 접근 시험(해외 러너 IP 차단 여부) ─────────────────────────────────

def probe() -> int:
    """게이트웨이 도달 여부를 출력. 키 값·응답 본문 값은 출력하지 않는다."""
    ok = True
    status, body = _http_get(f"{API_URL}?pageNo=1&numOfRows=1&returnType=json", timeout=30)
    reached = b"SERVICE_KEY" in body or b"OpenAPI_ServiceResponse" in body or status == 200
    print(f"[api/no-key] HTTP {status} gateway_reached={reached}")
    ok &= reached
    key = os.environ.get(KEY_ENV, "").strip()
    if key:
        try:
            items, total = _api_page(key, 1)
            print(f"[api/key] OK totalCount={total} item_keys={sorted(items[0].keys()) if items else []}")
        except Exception as e:  # noqa: BLE001
            print(f"[api/key] FAIL {type(e).__name__}: {str(e)[:200]}")
            ok = False
    else:
        print(f"[api/key] skipped ({KEY_ENV} not set)")
    try:
        req = urllib.request.Request(
            FILE_URL, headers={"User-Agent": USER_AGENT, "Referer": FILE_REFERER, "Range": "bytes=0-2047"}
        )
        with urllib.request.urlopen(req, timeout=60) as resp:
            head = resp.read(2048)
            print(f"[file] HTTP {resp.status} type={resp.headers.get('Content-Type')} csv={b',' in head and b'<html' not in head.lower()}")
    except Exception as e:  # noqa: BLE001
        print(f"[file] FAIL {type(e).__name__}: {str(e)[:200]}")
        ok = False
    return 0 if ok else 1


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description="세차장 원본 수집")
    ap.add_argument("--probe", action="store_true", help="접근 시험만")
    ap.add_argument("--source", choices=["auto", "api", "file"], default="auto")
    ap.add_argument("--out", help="수집본 저장 경로(JSON, 개인정보 제외)")
    args = ap.parse_args(argv)
    if args.probe:
        return probe()
    used, items = collect(args.source)
    print(f"source={used} items={len(items)}")
    if args.out:
        with open(args.out, "w", encoding="utf-8") as f:
            json.dump({"source": used, "items": items}, f, ensure_ascii=False)
    return 0


if __name__ == "__main__":
    sys.exit(main())
