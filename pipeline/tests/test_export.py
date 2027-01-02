import contextlib
import io
import json
import os
import tempfile
import unittest
import urllib.error
from unittest import mock

from pipeline.carwash import __main__ as cli
from pipeline.carwash import supabase as s


def car(i, **kw):
    return {"id": f"{i:04d}", "source": "PUBLIC", "status": "ACTIVE", **kw}


class FakeClient(s.Client):
    def __init__(self, tables, total=None):
        super().__init__("http://x", "k")
        self.tables, self.total = tables, total

    def _request(self, method, path, *, params=None, headers=None, **_):
        rows = self.tables[path]
        if isinstance(rows, Exception):
            raise rows
        if "Prefer" in headers:
            return 200, {"Content-Range": f"0-0/{len(rows) if self.total is None else self.total}"}, rows[:1]
        a, b = map(int, headers["Range"].split("-"))
        return 200, {}, rows[a:b + 1]


class ExportTest(unittest.TestCase):
    def test_partial_or_empty_read_fails(self):
        self.assertEqual(len(s.export_existing(FakeClient({"car_wash": [car(i) for i in range(2500)]}))), 2500)
        with self.assertRaisesRegex(s.SupabaseError, "500행 / 전체 2649행"):
            s.export_existing(FakeClient({"car_wash": [car(i) for i in range(500)]}, total=2649))
        with self.assertRaises(s.SupabaseError):
            s.export_existing(FakeClient({"car_wash": []}))

    def test_public_artifact_has_no_user_content(self):
        client = FakeClient({
            "car_wash": [car(1), car(2, source="USER", status="PENDING", name="미공개"), car(3, source="KAKAO", phone="02-1-2"),
                         car(4, source="KAKAO", status="HIDDEN"), car(5, source="KAKAO", status="MERGED"),
                         car(6, status="MERGED"), car(7, source="SBIZ")],
            "data_release": [{"id": "2026-12", "applied_at": "2026-12-02T00:00:00+00:00", "collected_at": None}],
            "report": [{"id": "r1", "type": "UPDATE"}, {"id": "r2", "type": "UPDATE"}],
        })
        with tempfile.TemporaryDirectory() as d, mock.patch.object(s.Client, "from_env", return_value=client), \
                contextlib.redirect_stdout(io.StringIO()):
            ex, rep = os.path.join(d, "e.json"), os.path.join(d, "r.json")
            cli.main(["export", "--out", ex, "--reports-out", rep])
            data = json.load(open(ex, encoding="utf-8"))
            self.assertEqual([r["id"] for r in data["rows"]], ["0001", "0003", "0006", "0007"])
            self.assertIsNone(data["rows"][1]["phone"])
            self.assertEqual(data["releases"][0]["id"], "2026-12")
            self.assertEqual(json.load(open(rep, encoding="utf-8")), {"UPDATE": 2})

    def test_unreadable_releases_become_none(self):
        with contextlib.redirect_stdout(io.StringIO()):
            self.assertIsNone(s.export_releases(FakeClient({"data_release": s.SupabaseError("401")})))

    def test_get_is_retried_but_write_is_not(self):
        ok = mock.MagicMock()
        ok.__enter__.return_value = mock.Mock(status=200, headers={}, read=lambda: b"[]")
        client = s.Client("http://x", "k")
        with mock.patch.object(s.time, "sleep"), \
                mock.patch.object(s.urllib.request, "urlopen", side_effect=[urllib.error.URLError("reset"), ok]):
            self.assertEqual(client.select_all("t"), [])
        with mock.patch.object(s.time, "sleep"), \
                mock.patch.object(s.urllib.request, "urlopen", side_effect=urllib.error.URLError("reset")) as op:
            with self.assertRaises(s.SupabaseError):
                client.rpc("apply_car_wash_release", {})
            self.assertEqual(op.call_count, 1)


class DiffCommandTest(unittest.TestCase):
    def run_diff(self, release):
        rows = [{"id": f"r{i}", "external_id": f"F{i}", "name": f"필러셀프{i}", "lat": 36 + i * .05, "lng": 128.0,
                 "address": "x", "source": "PUBLIC", "status": "ACTIVE"} for i in range(3)]
        items = [{"MNG_NO": f"F{i}", "BPLC_NM": f"필러셀프{i}", "WGS84_LAT": str(36 + i * .05), "WGS84_LOT": "128.0"}
                 for i in range(3)]
        with tempfile.TemporaryDirectory() as d:
            raw, ex = os.path.join(d, "raw.json"), os.path.join(d, "ex.json")
            json.dump({"source": "api", "collected_at": "2027-01-03T01:20:00+00:00", "items": items}, open(raw, "w"))
            json.dump({"rows": rows, "releases": [{"id": "2026-12", "applied_at": "2026-12-02T13:00:00+00:00"}]},
                      open(ex, "w"))
            with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
                code = cli.main(["diff", "--raw", raw, "--existing", ex, "--release", release, "--out-dir", d + "/o"])
            return code, os.path.exists(d + "/o/plan.json")

    def test_applied_release_id_is_refused(self):
        self.assertEqual(self.run_diff("2026-12"), (3, False))
        self.assertEqual(self.run_diff("2027-01"), (0, True))


if __name__ == "__main__":
    unittest.main()
