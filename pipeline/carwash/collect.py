"""[1 수집] 행정안전부 세차장정보 원본 수집.

두 경로를 지원하며 결과는 같은 형식(API 키 이름의 dict 목록)이다.
- api : data.go.kr OpenAPI 15155084 (apis.data.go.kr/1741000/car_wash_info/info), 서비스키 필요, 100건씩 전체 페이지.
        실패하면(auto) file 경로로 한 번 더 받는다.
- file: 같은 원천의 전국 CSV(file.localdata.go.kr, 공공데이터 15075535 의 제공 URL), 키 불필요.

수집본은 개인정보 컬럼(RPRSV_NM)을 뺀 뒤에만 디스크에 쓴다. 한 페이지라도 실패하면 전체를 실패로 처리한다
(부분 수집으로 기존 세차장이 '사라진 것'으로 잘못 판정되는 것을 막기 위해).
"""
from __future__ import annotations

import argparse
import csv
import glob
import http.client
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
SHORT_PAGE_WAITS = (30, 60, 120, 240)  # 덜 온 페이지를 다시 요청하기 전 대기(초). 회차마다 하나씩
COLLECT_BUDGET_SEC = 70 * 60  # 수집 전체 상한. 워크플로 timeout-minutes 보다 짧아야 실패 원인이 로그에 남는다

RELEASES_DIR = os.path.join("data", "carwash", "releases")
# 원본 전체 건수는 2026-12-01 16,244 → 12-23 16,034 → 12-26 15,997 로 한 달에 1~2% 움직였다. 5% 넘게 줄면 잘린 것으로 본다.
MIN_KEEP_RATIO = 0.95
MIN_SOURCE_TOTAL = 15000  # 직전 release 를 못 찾을 때의 하한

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
    total = 0  # 실패 전에 확인한 API totalCount(모르면 0)


def _http_get(url: str, *, headers: dict | None = None, timeout: int = 60) -> tuple[int, bytes]:
    req = urllib.request.Request(url, headers={"User-Agent": USER_AGENT, **(headers or {})})
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            return resp.status, resp.read()
    except urllib.error.HTTPError as e:  # 4xx/5xx 도 본문을 돌려준다(게이트웨이 도달 여부 판단용)
        return e.code, e.read()


# ── API ────────────────────────────────────────────────────────────────

def _redact(text: str, key: str) -> str:
    """오류 메시지에 서비스키(원문·URL 인코딩)가 섞이지 않게 지운다."""
    for k in {key, urllib.parse.quote_plus(key), urllib.parse.quote(key, safe="")}:
        if k:
            text = text.replace(k, "***")
    return text


def _api_page(key: str, page: int) -> tuple[list[dict], int]:
    query = urllib.parse.urlencode(
        {"serviceKey": key, "pageNo": page, "numOfRows": NUM_OF_ROWS, "returnType": "json"}
    )
    status, body = _http_get(f"{API_URL}?{query}")
    if status != 200:
        raise CollectError(_redact(f"API page {page}: HTTP {status} {body!r}", key)[:300])
    data = json.loads(body.decode("utf-8"))
    resp = data.get("response") or {}
    header = resp.get("header") or {}
    if str(header.get("resultCode", "00")) not in ("00", "0"):
        raise CollectError(_redact(
            f"API page {page}: resultCode={header.get('resultCode')} {header.get('resultMsg')}", key)[:300])
    body_ = resp.get("body") or {}
    total = int(body_.get("totalCount") or 0)
    items = (body_.get("items") or {}) or {}
    items = items.get("item", []) if isinstance(items, dict) else items
    if isinstance(items, dict):
        items = [items]
    return [strip_pii(i) for i in items], total


def _is_complete(page: int, pages: int, total: int, got: int, page_total: int) -> bool:
    if got >= min(NUM_OF_ROWS, total - (page - 1) * NUM_OF_ROWS):
        return True
    # 수집 중 원본 건수가 조금 줄면 마지막 페이지만 짧아진다. 빈 페이지는 여기서도 정상으로 보지 않는다.
    return page == pages and 0 < got == page_total - (page - 1) * NUM_OF_ROWS


def collect_api(key: str, **kw) -> list[dict]:
    """_collect_api 와 같다. 실패하면 그때까지 확인한 totalCount 를 오류에 붙인다(전국 CSV 로 바꿀 때 비교용)."""
    seen = {"total": 0}
    try:
        return _collect_api(key, seen, **kw)
    except CollectError as e:
        e.total = seen["total"]
        raise


def _collect_api(key: str, seen: dict, *, retries: int = 6, sleep: float = 0.3, log=None,
                 short_waits=SHORT_PAGE_WAITS, budget: float = COLLECT_BUDGET_SEC) -> list[dict]:
    """전체 페이지를 순차로 받는다.

    오류 응답은 그 자리에서 다시 요청한다. 정상 응답인데 예상보다 적게 온 페이지(빈 목록 포함)는 모아 두었다가
    끝까지 돈 뒤 간격을 늘려 가며 그 페이지만 다시 요청한다. 그래도 부족하면 전체를 실패시킨다.
    """
    log = log or (lambda m: print(m, flush=True))  # 파이프 출력에서도 바로 보이게
    start = time.monotonic()
    got: dict[int, list[dict]] = {}
    totals: dict[int, int] = {}  # 페이지별 응답의 totalCount
    total = pages = errors = 0

    def short_pages() -> list[int]:
        return [p for p in sorted(got) if not _is_complete(p, pages, total, len(got[p]), totals[p])]

    def describe(ps: list[int]) -> str:
        return ", ".join(
            f"{p}페이지 {len(got[p])}/{min(NUM_OF_ROWS, total - (p - 1) * NUM_OF_ROWS)}건"
            f"(응답 totalCount={totals[p]})" for p in ps)

    def check_budget(wait: float = 0) -> None:
        elapsed = time.monotonic() - start
        if elapsed + wait > budget:
            raise CollectError(f"수집 시간 초과: {elapsed:.0f}초 경과(상한 {budget:.0f}초), "
                               f"{len(got)}/{pages} 페이지 받음, 부족한 페이지: {describe(short_pages()) or '없음'}")

    def fetch(page: int) -> tuple[list[dict], int]:
        nonlocal errors
        for attempt in range(1, retries + 1):
            check_budget()
            try:
                items, page_total = _api_page(key, page)
                if page == 1 and page_total <= 0:
                    raise CollectError("API page 1: totalCount 가 없거나 0")
                return items, page_total
            except (CollectError, OSError, http.client.HTTPException, ValueError) as e:
                errors += 1
                msg = _redact(f"{type(e).__name__}: {e}", key)
                if attempt == retries:
                    raise CollectError(f"page {page} 실패({retries}회): {msg}") from None
                log(f"  {page}페이지 오류({attempt}/{retries}), 다시 요청: {msg}")
                check_budget(5 * attempt)
                time.sleep(5 * attempt)  # 게이트웨이 504(SERVICETIMEOUT) 가 간헐적으로 난다
        raise AssertionError("unreachable")

    first, total = fetch(1)
    got[1], totals[1] = first, total
    seen["total"] = total
    pages = math.ceil(total / NUM_OF_ROWS)
    log(f"API totalCount={total}, pages={pages}")
    for page in range(2, pages + 1):
        time.sleep(sleep)
        got[page], totals[page] = fetch(page)
        if page % 20 == 0:
            log(f"  {page}/{pages} pages, {sum(map(len, got.values()))} items, "
                f"{time.monotonic() - start:.0f}s, 오류 재시도 {errors}회")

    for n, wait in enumerate(short_waits, 1):
        short = short_pages()
        if not short:
            break
        log(f"  덜 온 페이지 {len(short)}개, {wait}초 뒤 다시 요청({n}/{len(short_waits)}): {describe(short)}")
        check_budget(wait)
        time.sleep(wait)
        for page in short:
            items, page_total = fetch(page)
            if len(items) >= len(got[page]):
                got[page], totals[page] = items, page_total
            time.sleep(sleep)

    items = [i for p in sorted(got) for i in got[p]]
    short = short_pages()
    if short:
        raise CollectError(f"수집 건수 부족: {len(items)} < totalCount {total}, "
                           f"{len(short_waits)}회 다시 요청해도 부족한 페이지: {describe(short)}")
    if len(items) < total * 0.99:
        raise CollectError(f"수집 건수 부족: {len(items)} < totalCount {total}")
    log(f"  수집 완료 {len(items)}건, {time.monotonic() - start:.0f}s, 오류 재시도 {errors}회")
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
        except (OSError, http.client.HTTPException) as e:  # 중간에 끊긴 응답(IncompleteRead)도 다시 받는다
            last = repr(e)
        time.sleep(3 * attempt)
    raise CollectError(f"전국 CSV 다운로드 실패: {last}")


def last_source_total(root: str = RELEASES_DIR) -> int:
    """저장소에 있는 가장 최근 release(id 순)의 원본 전체 건수. 없으면 0."""
    best = ("", 0)
    for path in glob.glob(os.path.join(root, "*", "plan.json")):
        try:
            with open(path, encoding="utf-8") as f:
                rel = json.load(f)["release"]
            best = max(best, (str(rel["id"]), int(rel["source_total"])))
        except (OSError, ValueError, KeyError, TypeError):
            continue
    return best[1]


def _check_floor(items: list[dict]) -> None:
    """전국 CSV 에는 전체 건수가 없어 잘린 파일을 알 수 없다. 직전 release 건수와 견준다."""
    last = last_source_total()
    floor = math.ceil(last * MIN_KEEP_RATIO) if last else MIN_SOURCE_TOTAL
    if len(items) < floor:
        raise CollectError(f"전국 CSV 건수 부족: {len(items)} < 하한 {floor}(직전 release {last or '없음'})")


def collect(source: str = "auto", *, log=None) -> tuple[str, list[dict]]:
    key = os.environ.get(KEY_ENV, "").strip()
    if source == "auto" and key:
        try:
            return "api", collect_api(key, log=log)
        except CollectError as e:
            # 같은 원천의 전국 CSV 로 한 번 더. 이것도 실패하거나 원본이 줄어 있으면 전체 실패
            print(f"[warn] API 수집 실패, 전국 CSV 로 다시 받음: {e}", flush=True)
            items = collect_file()
            if len(items) < e.total * 0.99:
                raise CollectError(f"전국 CSV 도 부족함: {len(items)} < totalCount {e.total}. API 오류: {e}") from None
            _check_floor(items)
            return "file", items
    if source == "auto":
        source = "file"
    if source == "api":
        if not key:
            raise CollectError(f"{KEY_ENV} 가 없습니다")
        return "api", collect_api(key, log=log)
    items = collect_file()
    _check_floor(items)
    return "file", items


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
