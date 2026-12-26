import json
import os
import tempfile
import unittest
import urllib.parse
from unittest import mock

from pipeline.carwash import collect as c

KEY = "ab+c/d=="
ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))


class FakeApi:
    """페이지별 응답을 흉내 낸다. script[page] 의 값을 요청마다 하나씩 쓰고, 다 쓰면 정상 응답을 준다.

    값: 정수 = 그 건수만 담긴 정상(200) 응답, (건수, totalCount), 예외 = 발생, bytes = HTTP 500 본문.
    """

    def __init__(self, total, script=None):
        self.total, self.script, self.calls = total, {k: list(v) for k, v in (script or {}).items()}, []

    def __call__(self, url, **_):
        page = int(urllib.parse.parse_qs(urllib.parse.urlparse(url).query)["pageNo"][0])
        self.calls.append(page)
        start = (page - 1) * c.NUM_OF_ROWS
        n, total = max(0, min(c.NUM_OF_ROWS, self.total - start)), self.total
        if self.script.get(page):
            step = self.script[page].pop(0)
            if isinstance(step, Exception):
                raise step
            if isinstance(step, bytes):
                return 500, step
            n, total = step if isinstance(step, tuple) else (step, total)
        rows = [{"MNG_NO": f"M{start + i}", "RPRSV_NM": "홍길동"} for i in range(n)]
        body = {"items": {"item": rows} if rows else "", "totalCount": total}
        return 200, json.dumps({"response": {"header": {"resultCode": "00"}, "body": body}}).encode()


class CollectApiTest(unittest.TestCase):
    def run_api(self, api, **kw):
        self.now, self.sleeps, self.logs = 0.0, [], []

        def sleep(sec):
            self.sleeps.append(sec)
            self.now += sec

        with mock.patch.object(c, "_http_get", api), mock.patch.object(c.time, "sleep", sleep), \
                mock.patch.object(c.time, "monotonic", lambda: self.now):
            return c.collect_api(KEY, log=self.logs.append, **kw)

    def assert_all_rows(self, items, total):
        self.assertEqual([i["MNG_NO"] for i in items], [f"M{i}" for i in range(total)])

    def test_last_page_under_100_is_normal(self):
        api = FakeApi(233)
        items = self.run_api(api)
        self.assert_all_rows(items, 233)
        self.assertNotIn("RPRSV_NM", items[0])
        self.assertEqual(api.calls, [1, 2, 3])

    def test_exact_multiple_of_page_size(self):
        api = FakeApi(200)
        self.assert_all_rows(self.run_api(api), 200)
        self.assertEqual(api.calls, [1, 2])

    def test_empty_page_recovers_and_keeps_order(self):
        api = FakeApi(433, {2: [0], 4: [0, 0]})
        self.assert_all_rows(self.run_api(api), 433)
        self.assertEqual(api.calls, [1, 2, 3, 4, 5, 2, 4, 4])
        self.assertEqual([s for s in self.sleeps if s >= 30], [30, 60])

    def test_partial_first_and_last_page_recover(self):
        api = FakeApi(333, {1: [40], 4: [10]})
        self.assert_all_rows(self.run_api(api), 333)
        self.assertEqual(api.calls, [1, 2, 3, 4, 1, 4])

    def test_still_short_fails_with_pages_and_counts(self):
        api = FakeApi(433, {2: [0] * 9, 4: [70] * 9})
        with self.assertRaises(c.CollectError) as cm:
            self.run_api(api)
        msg = str(cm.exception)
        self.assertIn("303 < totalCount 433", msg)
        self.assertIn("2페이지 0/100건", msg)
        self.assertIn("4페이지 70/100건", msg)
        self.assertEqual(api.calls.count(2), 1 + len(c.SHORT_PAGE_WAITS))

    def test_one_short_page_within_one_percent_still_fails(self):
        # 전에는 1% 이내 부족이면 그냥 통과해 빠진 행이 '사라짐'으로 갔다
        with self.assertRaisesRegex(c.CollectError, "7페이지 0/100건"):
            self.run_api(FakeApi(16333, {7: [0] * 9}))

    def test_total_shrinks_slightly_during_collection(self):
        self.assertEqual(len(self.run_api(FakeApi(233, {3: [(32, 232)]}))), 232)

    def test_empty_last_page_is_not_accepted_even_if_total_says_so(self):
        with self.assertRaisesRegex(c.CollectError, "3페이지 0/33건"):
            self.run_api(FakeApi(233, {3: [(0, 200)] * 9}))

    def test_zero_total_fails(self):
        with self.assertRaisesRegex(c.CollectError, "totalCount"):
            self.run_api(FakeApi(0))

    def test_errors_are_retried_and_key_is_not_logged(self):
        quoted = urllib.parse.quote_plus(KEY)
        api = FakeApi(233, {2: [f"bad {KEY} {quoted}".encode(), ConnectionResetError("reset")]})
        self.assert_all_rows(self.run_api(api), 233)
        out = "\n".join(self.logs)
        self.assertIn("2페이지 오류(1/6)", out)
        self.assertNotIn(KEY, out)
        self.assertNotIn(quoted, out)

    def test_persistent_error_fails_without_key(self):
        with self.assertRaises(c.CollectError) as cm:
            self.run_api(FakeApi(233, {2: [f"bad {KEY}".encode()] * 9}))
        self.assertIn("page 2 실패(6회)", str(cm.exception))
        self.assertNotIn(KEY, str(cm.exception))

    def test_budget_exceeded_reports_short_pages(self):
        with self.assertRaisesRegex(c.CollectError, "시간 초과.*2페이지 0/100건"):
            self.run_api(FakeApi(233, {2: [0] * 9}), budget=50)


class AutoFallbackTest(unittest.TestCase):
    def collect(self, api_error, csv_rows, last=1000):
        with mock.patch.dict(c.os.environ, {c.KEY_ENV: KEY}), \
                mock.patch.object(c, "_collect_api", side_effect=api_error), \
                mock.patch.object(c, "last_source_total", return_value=last), \
                mock.patch.object(c, "collect_file", return_value=[{}] * csv_rows):
            return c.collect("auto")

    def fail_after_total(self, total):
        def run(key, seen, **_):
            seen["total"] = total
            raise c.CollectError("부족")
        return run

    def test_csv_used_when_api_fails(self):
        used, items = self.collect(self.fail_after_total(1000), 995)
        self.assertEqual((used, len(items)), ("file", 995))

    def test_short_csv_still_fails(self):
        with self.assertRaisesRegex(c.CollectError, "전국 CSV 도 부족함: 900 < totalCount 1000"):
            self.collect(self.fail_after_total(1000), 900)

    def test_first_page_failure_checks_csv_against_last_release(self):
        """첫 페이지부터 실패하면 totalCount 를 모른다. 그래도 잘린 CSV 는 통과하면 안 된다."""
        with self.assertRaisesRegex(c.CollectError, "15000 < 하한 15432"):
            self.collect(self.fail_after_total(0), 15000, last=16244)
        self.assertEqual(self.collect(self.fail_after_total(0), 15997, last=16244)[0], "file")
        with self.assertRaisesRegex(c.CollectError, "하한 15000"):
            self.collect(self.fail_after_total(0), 14999, last=0)

    def test_file_source_is_checked_too(self):
        with mock.patch.object(c, "last_source_total", return_value=16244), \
                mock.patch.object(c, "collect_file", return_value=[]), self.assertRaises(c.CollectError):
            c.collect("file")

    def test_last_source_total_reads_newest_release(self):
        with tempfile.TemporaryDirectory() as d:
            for rid, body in (("2026-12", '{"release": {"id": "2026-12", "source_total": 16244}}'),
                              ("2027-01", '{"release": {"id": "2027-01", "source_total": 15990}}'), ("2027-02", "깨진 파일")):
                os.makedirs(os.path.join(d, rid))
                with open(os.path.join(d, rid, "plan.json"), "w", encoding="utf-8") as f:
                    f.write(body)
            self.assertEqual(c.last_source_total(d), 15990)
            self.assertEqual(c.last_source_total(os.path.join(d, "none")), 0)
        self.assertGreater(c.last_source_total(os.path.join(ROOT, c.RELEASES_DIR)), 15000)  # 실제 저장소

    def test_explicit_api_does_not_fall_back(self):
        with mock.patch.dict(c.os.environ, {c.KEY_ENV: KEY}), \
                mock.patch.object(c, "_collect_api", side_effect=c.CollectError("x")), \
                mock.patch.object(c, "collect_file") as f, self.assertRaises(c.CollectError):
            c.collect("api")
        f.assert_not_called()


if __name__ == "__main__":
    unittest.main()
