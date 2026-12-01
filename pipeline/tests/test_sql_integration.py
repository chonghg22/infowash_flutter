"""마이그레이션 + apply/rollback/merge 함수 통합 테스트. PG_DSN(psql 접속 문자열)이 있을 때만 실행(CI)."""
import json
import os
import subprocess
import unittest

from pipeline.carwash.apply import rpc_payload
from pipeline.carwash.diff import compute_plan
from pipeline.carwash.normalize import normalize_all

DSN = os.environ.get("PG_DSN")
ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))


def psql(sql=None, file=None):
    cmd = ["psql", DSN, "-v", "ON_ERROR_STOP=1", "-qAt"]
    cmd += ["-f", file] if file else ["-c", sql]
    res = subprocess.run(cmd, capture_output=True, text=True)
    if res.returncode != 0:
        raise subprocess.CalledProcessError(res.returncode, cmd, res.stdout, res.stderr)
    return res.stdout.strip()


q = psql


def src(mng, name, lat, lng, **kw):
    d = {"MNG_NO": mng, "BPLC_NM": name, "CWS_TYPE": "셀프세차", "BPLC_TPBIZ_NM": "세차장", "WGS84_LAT": str(lat),
         "WGS84_LOT": str(lng), "LCTN_ROAD_NM_ADDR": "도로명 " + mng, "LCTN_LOTNO_ADDR": "지번 " + mng,
         "SGG_NM": "중구", "CTPV_NM": "서울특별시"}
    d.update(kw)
    return d


def filler():
    rows = [dict(id=f"10000000-0000-0000-0000-{i:012d}", name=f"필러셀프{i}", address=f"지번 F{i}",
                 road_address=f"도로명 F{i}", lat=36.0 + i * 0.05, lng=128.0, external_id=f"F{i}") for i in range(30)]
    items = [src(f"F{i}", f"필러셀프{i}", 36.0 + i * 0.05, 128.0) for i in range(30)]
    return rows, items


@unittest.skipUnless(DSN, "PG_DSN 없음(CI 에서만 실행)")
class SqlIntegrationTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        psql("drop schema if exists infowash cascade")
        psql(file=os.path.join(ROOT, "pipeline/tests/sql/schema_stub.sql"))
        psql(file=os.path.join(ROOT, "supabase/migrations/20261201000000_carwash_pipeline.sql"))

    def setUp(self):
        q("truncate infowash.review, infowash.favorite, infowash.report, infowash.car_wash_snapshot, "
          "infowash.data_release, infowash.car_wash cascade")

    def seed(self, rows):
        for r in rows:
            ext = "'%s'" % r["external_id"] if r["external_id"] else "null"
            locked = "{" + ",".join(r.get("locked_fields", [])) + "}"
            q("insert into infowash.car_wash (id, name, address, road_address, lat, lng, source, external_id, "
              "source_missing_months, locked_fields) values ('%s', '%s', '%s', '%s', %s, %s, 'PUBLIC', %s, %s, '%s')"
              % (r["id"], r["name"], r["address"], r["road_address"], r["lat"], r["lng"], ext,
                 r.get("source_missing_months", 0), locked))

    def existing(self):
        out = q("select coalesce(json_agg(c), '[]') from (select id, name, road_address, address, lat, lng, phone, "
                "open_hours, source, status, external_id, car_wash_type, locked_fields, source_missing_months "
                "from infowash.car_wash) c")
        return json.loads(out)

    def apply(self, items, rid):
        plan = compute_plan(self.existing(), normalize_all(items), release_id=rid)
        payload = json.dumps(rpc_payload(plan)["p_plan"], ensure_ascii=False).replace("'", "''")
        return plan, json.loads(q(f"select infowash.apply_car_wash_release('{payload}'::jsonb)"))

    def test_apply_and_rollback(self):
        ids = ["00000000-0000-0000-0000-00000000000%d" % i for i in range(1, 5)]
        frows, fitems = filler()
        self.seed([
            dict(id=ids[0], name="가셀프", address="지번 A", road_address="도로명 A", lat=37.5, lng=127.0, external_id="A"),
            dict(id=ids[1], name="나셀프", address="지번 B", road_address="도로명 B", lat=37.51, lng=127.0,
                 external_id="B", source_missing_months=1),
            dict(id=ids[2], name="다셀프", address="지번 C", road_address="도로명 C", lat=37.52, lng=127.0, external_id="C"),
            dict(id=ids[3], name="오너이름", address="지번 D", road_address="도로명 D", lat=37.53, lng=127.0,
                 external_id="D", locked_fields=["name"]),
        ] + frows)
        q(f"insert into infowash.review (car_wash_id, content) values ('{ids[1]}', 'r')")
        items = [
            src("A2", "가 셀프", 37.5, 127.0, LCTN_ROAD_NM_ADDR="도로명 A", LCTN_LOTNO_ADDR="지번 A"),  # 관리번호 변경
            src("D", "원본이름셀프", 37.53, 127.0, CRWSH_TELNO="0212345678"),  # name 보호, phone 변경
            src("N", "새셀프", 37.6, 127.1),
        ] + fitems
        _, out = self.apply(items, "2026-12")
        r = out["result"]
        self.assertEqual((r["insert"], r["close"], r["missing"]), (1, 1, 1))
        self.assertEqual(q(f"select external_id from infowash.car_wash where id='{ids[0]}'"), "A2")
        self.assertEqual(q(f"select status from infowash.car_wash where id='{ids[1]}'"), "CLOSED")  # 2개월째 → 폐업
        self.assertEqual(q(f"select source_missing_months from infowash.car_wash where id='{ids[2]}'"), "1")
        self.assertEqual(q(f"select name || '|' || phone from infowash.car_wash where id='{ids[3]}'"),
                         "오너이름|02-1234-5678")
        self.assertEqual(q("select count(*) from infowash.car_wash where external_id='N' and location is not null"), "1")
        self.assertEqual(q("select status from infowash.data_release where id='2026-12'"), "APPLIED")
        self.assertEqual(q("select count(*) from infowash.car_wash_snapshot where release_id='2026-12'"), "34")
        with self.assertRaises(subprocess.CalledProcessError):  # 같은 release 재반영 금지
            self.apply(items, "2026-12")

        back = json.loads(q("select infowash.rollback_car_wash_release('2026-12')"))
        self.assertEqual(back["deleted"], 1)
        self.assertEqual(q(f"select external_id || status from infowash.car_wash where id='{ids[0]}'"), "AACTIVE")
        self.assertEqual(q(f"select status from infowash.car_wash where id='{ids[1]}'"), "ACTIVE")
        self.assertEqual(q(f"select coalesce(phone, '') from infowash.car_wash where id='{ids[3]}'"), "")
        self.assertEqual(q("select count(*) from infowash.car_wash where external_id='N'"), "0")
        self.assertEqual(q(f"select count(*) from infowash.review where car_wash_id='{ids[1]}'"), "1")
        self.assertEqual(q("select status from infowash.data_release where id='2026-12'"), "ROLLED_BACK")

    def test_failed_apply_changes_nothing(self):
        frows, _ = filler()
        self.seed(frows)
        bad = json.dumps({"release": {"id": "bad"}, "actions": [{"seq": 1, "op": "bogus", "fields": {}}],
                          "seen_car_wash_ids": []})
        with self.assertRaises(subprocess.CalledProcessError):
            q(f"select infowash.apply_car_wash_release('{bad}'::jsonb)")
        self.assertEqual(q("select count(*) from infowash.data_release"), "0")
        self.assertEqual(q("select count(*) from infowash.car_wash_snapshot"), "0")

    def test_merge(self):
        k, d = "00000000-0000-0000-0000-0000000000a1", "00000000-0000-0000-0000-0000000000a2"
        q(f"insert into infowash.car_wash (id,name,address,lat,lng,source,external_id) "
          f"values ('{k}','가셀프','x',37.5,127,'PUBLIC','A')")
        q(f"insert into infowash.car_wash (id,name,address,lat,lng,source,phone,has_vacuum) "
          f"values ('{d}','가셀프세차장','x',37.5,127,'KAKAO','02-1-2',true)")
        u = "00000000-0000-0000-0000-0000000000f1"
        q(f"insert into infowash.favorite (user_id, car_wash_id) values ('{u}','{k}'),('{u}','{d}')")
        q(f"insert into infowash.review (car_wash_id, content) values ('{d}', 'r')")
        q(f"select infowash.merge_car_wash('{k}','{d}')")
        self.assertEqual(q(f"select status || '|' || merged_into from infowash.car_wash where id='{d}'"), f"MERGED|{k}")
        self.assertEqual(q(f"select phone || '|' || has_vacuum from infowash.car_wash where id='{k}'"), "02-1-2|true")
        self.assertEqual(q(f"select count(*) from infowash.favorite where car_wash_id='{k}'"), "1")
        self.assertEqual(q(f"select count(*) from infowash.review where car_wash_id='{k}'"), "1")

    def test_status_constraint(self):
        with self.assertRaises(subprocess.CalledProcessError):
            q("insert into infowash.car_wash (name,address,lat,lng,status) values ('x','x',37,127,'BOGUS')")


if __name__ == "__main__":
    unittest.main()
