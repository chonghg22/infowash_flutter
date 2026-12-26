"""Supabase(PostgREST) 접근. 표준 라이브러리만 사용한다.

환경변수: SUPABASE_URL, 그리고 읽기는 SUPABASE_ANON_KEY(또는 SUPABASE_SERVICE_KEY), 반영은 SUPABASE_SERVICE_KEY.
키 값은 로그에 남기지 않는다.
"""
from __future__ import annotations

import http.client
import json
import os
import time
import urllib.error
import urllib.parse
import urllib.request

SCHEMA = "infowash"
PAGE = 1000  # PostgREST 기본 max-rows 와 같게
READ_RETRY_WAITS = (5, 15, 45)  # 읽기 요청이 실패했을 때 다시 보내기 전 대기(초)


class SupabaseError(RuntimeError):
    pass


class Client:
    def __init__(self, url: str, key: str, schema: str = SCHEMA):
        if not url or not key:
            raise SupabaseError("SUPABASE_URL / 키가 없습니다")
        self.base = url.rstrip("/") + "/rest/v1"
        self.key = key
        self.schema = schema

    @classmethod
    def from_env(cls, *, write: bool = False) -> "Client":
        url = os.environ.get("SUPABASE_URL", "")
        if write:
            key = os.environ.get("SUPABASE_SERVICE_KEY", "")
        else:
            key = os.environ.get("SUPABASE_ANON_KEY", "") or os.environ.get("SUPABASE_SERVICE_KEY", "")
        return cls(url, key)

    def _request(self, method: str, path: str, *, params=None, body=None, headers=None, timeout=120):
        url = f"{self.base}/{path}"
        if params:
            url += "?" + urllib.parse.urlencode(params, safe=",.()*:")
        h = {
            "apikey": self.key,
            "Authorization": f"Bearer {self.key}",
            "Accept-Profile": self.schema,
            "Content-Profile": self.schema,
            "Content-Type": "application/json",
            **(headers or {}),
        }
        data = json.dumps(body, ensure_ascii=False).encode("utf-8") if body is not None else None
        req = urllib.request.Request(url, data=data, method=method, headers=h)
        # 읽기만 다시 시도한다. 쓰기(rpc)는 응답을 못 받아도 반영됐을 수 있어 한 번만 보낸다.
        waits = READ_RETRY_WAITS if method == "GET" else ()
        for wait in (*waits, None):
            try:
                with urllib.request.urlopen(req, timeout=timeout) as resp:
                    raw = resp.read()
                    return resp.status, dict(resp.headers), (json.loads(raw) if raw else None)
            except urllib.error.HTTPError as e:
                err = SupabaseError(f"{method} {path}: HTTP {e.code} {e.read()[:300]!r}")
                if e.code < 500 and e.code != 429:
                    raise err from None
            except (OSError, http.client.HTTPException, ValueError) as e:
                err = SupabaseError(f"{method} {path}: {type(e).__name__}: {e}")
            if wait is None:
                raise err from None
            time.sleep(wait)
        raise AssertionError("unreachable")

    def select_all(self, table: str, select: str = "*", filters: dict | None = None, order: str = "id") -> list[dict]:
        """Range 헤더로 페이지를 넘겨 전체 행을 읽는다(1,000행 상한 회피)."""
        rows: list[dict] = []
        start = 0
        while True:
            params = {"select": select, "order": order, **(filters or {})}
            _, _, page = self._request(
                "GET", table, params=params, headers={"Range-Unit": "items", "Range": f"{start}-{start + PAGE - 1}"}
            )
            rows.extend(page or [])
            if not page or len(page) < PAGE:
                return rows
            start += PAGE

    def count(self, table: str, filters: dict | None = None) -> int:
        _, headers, _ = self._request(
            "GET",
            table,
            params={"select": "id", **(filters or {})},
            headers={"Prefer": "count=exact", "Range-Unit": "items", "Range": "0-0"},
        )
        cr = headers.get("Content-Range") or headers.get("content-range") or "*/0"
        return int(cr.split("/")[-1])

    def rpc(self, fn: str, args: dict, timeout: int = 300):
        _, _, out = self._request("POST", f"rpc/{fn}", body=args, timeout=timeout)
        return out


EXPORT_COLUMNS_BASE = (
    "id,name,road_address,address,lat,lng,phone,open_hours,source,status,external_id,car_wash_type"
)
EXPORT_COLUMNS_PIPELINE = EXPORT_COLUMNS_BASE + ",locked_fields,source_missing_months,merged_into"


def export_existing(client: Client) -> list[dict]:
    """비교 기준이 되는 현재 car_wash 행. 파이프라인 컬럼이 아직 없으면(선행 마이그레이션 전) 기본 컬럼만."""
    try:
        rows = client.select_all("car_wash", EXPORT_COLUMNS_PIPELINE)
    except SupabaseError as e:
        if not any(k in str(e) for k in ("locked_fields", "source_missing_months", "merged_into", "42703")):
            raise
        rows = client.select_all("car_wash", EXPORT_COLUMNS_BASE)
    # 일부만 읽힌 채로 비교하면 빠진 행이 전부 '신규'로 들어간다
    total = client.count("car_wash")
    if not rows or len(rows) != total:
        raise SupabaseError(f"car_wash 를 다 읽지 못함: {len(rows)}행 / 전체 {total}행")
    return rows


def export_releases(client: Client) -> list[dict] | None:
    """반영된 release 목록(plan 은 읽지 않음). 못 읽으면 None → 누락 횟수를 세지 않고 폐업을 보류한다."""
    try:
        return client.select_all("data_release", "id,collected_at,applied_at", {"status": "eq.APPLIED"})
    except SupabaseError as e:
        print(f"[warn] data_release 조회 실패(이번에는 폐업을 보류함): {str(e)[:120]}")
        return None
