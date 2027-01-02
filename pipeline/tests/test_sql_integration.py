"""마이그레이션 + apply/rollback/merge 함수 통합 테스트. PG_DSN(psql 접속 문자열)이 있을 때만 실행(CI)."""
import json
import os
import subprocess
import tempfile
import unittest

from pipeline.carwash.apply import rpc_payload
from pipeline.carwash.diff import compute_plan
from pipeline.carwash.normalize import normalize_all
from pipeline.carwash.prep import dedupe_apply_sql, dedupe_rollback_sql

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
    items = [src(f"F{i}", f"필러셀프{i}", 36.0 + i * 0.05, 128.0, SGG_NM="필러군") for i in range(30)]
    return rows, items


@unittest.skipUnless(DSN, "PG_DSN 없음(CI 에서만 실행)")
class SqlIntegrationTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        psql("drop schema if exists infowash cascade")
        psql(file=os.path.join(ROOT, "pipeline/tests/sql/schema_stub.sql"))
        psql(file=os.path.join(ROOT, "supabase/migrations/20261201000000_carwash_pipeline.sql"))
        psql(file=os.path.join(ROOT, "supabase/migrations/20261202000000_carwash_merge_fix.sql"))
        psql(file=os.path.join(ROOT, "supabase/migrations/20261226000000_carwash_rollback_guard.sql"))
        psql(file=os.path.join(ROOT, "supabase/migrations/20270103000000_carwash_keep_kakao_hidden.sql"))

    def setUp(self):
        q("truncate infowash.review, infowash.favorite, infowash.report, infowash.car_wash_snapshot, "
          "infowash.data_release, infowash.car_wash_merge_log, infowash.car_wash cascade")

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
                "open_hours, source, status, external_id, car_wash_type, locked_fields, source_missing_months, merged_into "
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

    def merge(self, k, d):
        return json.loads(q(f"select infowash.merge_car_wash('{k}','{d}','t')"))

    def test_merge(self):
        k, d = "00000000-0000-0000-0000-0000000000a1", "00000000-0000-0000-0000-0000000000a2"
        q(f"insert into infowash.car_wash (id,name,address,lat,lng,source,external_id,open_hours) "
          f"values ('{k}','가셀프','x',37.5,127,'PUBLIC','A','09:00~18:00')")
        # PUBLIC keep 은 kakao_id 가 없고 KAKAO drop 은 있음 → 예전 함수는 kakao_id 유니크 위반으로 실패
        q(f"insert into infowash.car_wash (id,name,address,lat,lng,source,phone,has_vacuum,kakao_id,place_url,open_hours) "
          f"values ('{d}','가셀프세차장','x',37.5,127,'KAKAO','02-1-2',true,'kk1','http://p/kk1','00:00~24:00')")
        u, u2 = "00000000-0000-0000-0000-0000000000f1", "00000000-0000-0000-0000-0000000000f2"
        q(f"insert into infowash.favorite (user_id, car_wash_id) values ('{u}','{k}'),('{u}','{d}'),('{u2}','{d}')")
        q(f"insert into infowash.review (car_wash_id, content) values ('{d}', 'r')")
        q(f"insert into infowash.report (car_wash_id, type) values ('{d}', 'UPDATE')")
        out = self.merge(k, d)
        self.assertEqual((out["merged"], out["reviews"], out["favorites"], out["favorites_deleted"], out["reports"]),
                         (True, 1, 1, 1, 1))
        self.assertEqual(q(f"select status || '|' || merged_into || '|' || coalesce(kakao_id,'-') "
                           f"from infowash.car_wash where id='{d}'"), f"MERGED|{k}|-")
        # 빈 칸만 채움: phone·kakao_id·place_url·has_vacuum 은 채우고 open_hours·external_id·상호는 keep 값 유지
        self.assertEqual(q(f"select concat_ws('|', name, external_id, phone, has_vacuum, kakao_id, place_url, open_hours) "
                           f"from infowash.car_wash where id='{k}'"),
                         "가셀프|A|02-1-2|t|kk1|http://p/kk1|09:00~18:00")
        self.assertEqual(q(f"select count(*) from infowash.favorite where car_wash_id='{k}'"), "2")
        self.assertEqual(q(f"select count(*) from infowash.review where car_wash_id='{k}'"), "1")
        self.assertEqual(q(f"select count(*) from infowash.report where car_wash_id='{k}'"), "1")
        self.assertEqual(q("select count(*) from infowash.car_wash_merge_log where batch='t'"), "1")
        self.assertEqual(self.merge(k, d), {"merged": False, "reason": "already merged"})

        # 되돌리기: 리뷰·즐겨찾기·제보·kakao_id·채운 칸이 병합 전으로
        back = json.loads(q(f"select infowash.unmerge_car_wash('{d}')"))
        self.assertEqual((back["reviews"], back["favorites"], back["favorites_restored"], back["reports"]), (1, 1, 1, 1))
        self.assertEqual(q(f"select concat_ws('|', status, coalesce(merged_into::text,'-'), kakao_id) "
                           f"from infowash.car_wash where id='{d}'"), "HIDDEN|-|kk1")  # 카카오 행은 숨긴 채로
        self.assertEqual(q(f"select concat_ws('|', coalesce(phone,'-'), has_vacuum, coalesce(kakao_id,'-'), open_hours) "
                           f"from infowash.car_wash where id='{k}'"), "-|f|-|09:00~18:00")
        self.assertEqual(q(f"select count(*) from infowash.favorite where car_wash_id='{d}'"), "2")
        self.assertEqual(q(f"select count(*) from infowash.favorite where car_wash_id='{k}'"), "1")
        self.assertEqual(q(f"select count(*) from infowash.review where car_wash_id='{d}'"), "1")
        self.assertEqual(q(f"select count(*) from infowash.report where car_wash_id='{d}'"), "1")
        with self.assertRaises(subprocess.CalledProcessError):  # 두 번 되돌리기 금지
            q(f"select infowash.unmerge_car_wash('{d}')")
        self.assertFalse(self.merge(k, d)["merged"])  # 숨긴 행은 병합 대상이 아니다

        # 공공 행은 전처럼 보이는 상태로 돌아오고 다시 병합할 수 있다
        q(f"update infowash.car_wash set source='PUBLIC', external_id='B', status='ACTIVE' where id='{d}'")
        self.assertTrue(self.merge(k, d)["merged"])
        q(f"select infowash.unmerge_car_wash('{d}')")
        self.assertEqual(q(f"select status from infowash.car_wash where id='{d}'"), "ACTIVE")
        self.assertTrue(self.merge(k, d)["merged"])

    def test_merge_refuses_non_active(self):
        k, d = "00000000-0000-0000-0000-0000000000b1", "00000000-0000-0000-0000-0000000000b2"
        q(f"insert into infowash.car_wash (id,name,address,lat,lng,source,status) values "
          f"('{k}','가','x',37.5,127,'PUBLIC','ACTIVE'),('{d}','가','x',37.5,127,'PUBLIC','EXCLUDED')")
        self.assertEqual(self.merge(k, d)["merged"], False)
        self.assertEqual(self.merge(d, k)["merged"], False)  # keep 이 ACTIVE 아님
        self.assertEqual(q("select string_agg(status, ',' order by id) from infowash.car_wash"), "ACTIVE,EXCLUDED")
        self.assertEqual(q("select count(*) from infowash.car_wash_merge_log"), "0")

    def test_merged_row_stays_merged_in_next_month_diff(self):
        """병합 → 다음 달 diff·반영: 원본에 둘 다 있어도 drop 은 MERGED 그대로, keep 의 관리번호가 빠져도 사라짐 아님."""
        k, d = "00000000-0000-0000-0000-0000000000c1", "00000000-0000-0000-0000-0000000000c2"
        k2, d2 = "00000000-0000-0000-0000-0000000000c3", "00000000-0000-0000-0000-0000000000c4"
        frows, fitems = filler()
        self.seed([
            dict(id=k, name="서광주셀프", address="지번 K", road_address="도로명 K", lat=35.15, lng=126.85, external_id="K"),
            dict(id=d, name="서광주셀프", address="지번 K", road_address="도로명 K", lat=35.15, lng=126.85, external_id="D"),
            dict(id=k2, name="불독셀프세차", address="지번 K2", road_address="도로명 K2", lat=36.1, lng=128.1,
                 external_id="K2"),
            dict(id=d2, name="불독셀프세차", address="지번 K2", road_address="도로명 K2", lat=36.1, lng=128.1,
                 external_id="D2"),
        ] + frows)
        q(f"insert into infowash.review (car_wash_id, content) values ('{d}', 'r')")
        self.assertTrue(self.merge(k, d)["merged"])
        self.assertTrue(self.merge(k2, d2)["merged"])
        items = [
            src("K", "서광주셀프", 35.15, 126.85, LCTN_ROAD_NM_ADDR="도로명 K", LCTN_LOTNO_ADDR="지번 K"),
            # D 는 원본에 그대로 있고 값도 바뀜 → 무시돼야 함
            src("D", "서광주셀프(바뀐이름)", 35.16, 126.85, CRWSH_TELNO="0299998888"),
            # K2 는 원본에서 빠지고 D2 만 남음 → keep(k2) 은 '원본에 있음'
            src("D2", "불독셀프세차", 36.1, 128.1, LCTN_ROAD_NM_ADDR="도로명 K2", LCTN_LOTNO_ADDR="지번 K2"),
        ] + fitems
        plan, out = self.apply(items, "2027-01")
        r = out["result"]
        self.assertEqual((r["insert"], r["reopen"], r["close"], r["missing"]), (0, 0, 0, 0))
        self.assertEqual([a for a in plan["actions"] if a["car_wash_id"] in (d, d2, k2)], [])
        self.assertEqual(q(f"select concat_ws('|', status, merged_into, name, coalesce(phone,'-')) "
                           f"from infowash.car_wash where id='{d}'"), f"MERGED|{k}|서광주셀프|-")
        self.assertEqual(q(f"select status from infowash.car_wash where id='{d2}'"), "MERGED")
        self.assertEqual(q(f"select status || source_missing_months || (source_last_seen is not null) "
                           f"from infowash.car_wash where id in ('{k}','{k2}') order by id"), "ACTIVE0true\nACTIVE0true")
        self.assertEqual(q("select count(*) from infowash.car_wash where status='ACTIVE' and external_id in ('D','D2')"), "0")
        self.assertEqual(q(f"select count(*) from infowash.review where car_wash_id='{k}'"), "1")

    def test_rollback_refused_after_merge(self):
        """반영 → 중복 병합 → 롤백: 스냅숏 복원이 MERGED 행을 되살리지 않도록 막고, 병합을 되돌리면 롤백된다."""
        k, d = "00000000-0000-0000-0000-0000000000e1", "00000000-0000-0000-0000-0000000000e2"
        frows, fitems = filler()
        self.seed([dict(id=i, name="가셀프", address="지번 " + e, road_address="도로명 " + e, lat=37.5, lng=127.0, external_id=e)
                   for i, e in ((k, "K"), (d, "D"))] + frows)
        self.apply([src("K", "가셀프", 37.5, 127.0), src("D", "가셀프", 37.5, 127.0)] + fitems, "2027-01")
        self.assertTrue(self.merge(k, d)["merged"])
        with self.assertRaises(subprocess.CalledProcessError) as cm:
            q("select infowash.rollback_car_wash_release('2027-01')")
        self.assertIn("중복 병합", cm.exception.stderr)
        self.assertEqual(q(f"select status from infowash.car_wash where id='{d}'"), "MERGED")
        q(f"select infowash.unmerge_car_wash('{d}')")
        q("select infowash.rollback_car_wash_release('2027-01')")
        self.assertEqual(q("select status from infowash.data_release where id='2027-01'"), "ROLLED_BACK")

    def test_rollback_keeps_kakao_rows_hidden(self):
        """반영 → 카카오 행 정리(숨김·병합) → 롤백: 공공 행만 돌아오고 카카오 행은 그대로다. 병합 대상인 새 행은 지우지 않는다."""
        pub, hid, mer = (f"00000000-0000-0000-0000-0000000000c{i}" for i in (1, 2, 3))
        frows, fitems = filler()
        self.seed([dict(id=pub, name="가셀프", address="지번 A", road_address="도로명 A", lat=37.5, lng=127.0, external_id="A")] + frows)
        q(f"insert into infowash.car_wash (id,name,address,lat,lng,source) values ('{hid}','나','x',37.7,127,'KAKAO'), "
          f"('{mer}','다','x',37.8,127,'KAKAO')")
        self.apply([src("A", "가셀프", 37.5, 127.0, CRWSH_TELNO="0212345678"), src("N", "새셀프", 37.9, 127.0),
                    src("M", "헌셀프", 37.95, 127.0)] + fitems, "2027-01")
        new = q("select id from infowash.car_wash where external_id='N'")
        q(f"update infowash.car_wash set status='HIDDEN' where id='{hid}'")
        q(f"update infowash.car_wash set status='MERGED', merged_into='{new}' where id='{mer}'")
        out = json.loads(q("select infowash.rollback_car_wash_release('2027-01')"))
        self.assertEqual((out["deleted"], out["hidden"]), (1, 1))
        self.assertEqual(q(f"select coalesce(phone, '-') from infowash.car_wash where id='{pub}'"), "-")
        self.assertEqual(q(f"select string_agg(status, ',' order by id) from infowash.car_wash where id in ('{hid}','{mer}')"),
                         "HIDDEN,MERGED")
        self.assertEqual(q(f"select status from infowash.car_wash where id='{new}'"), "HIDDEN")

    def test_rollback_does_not_restore_kakao_values_or_locked_fields(self):
        """병합으로 들어간 카카오 전화·도로명을 지우거나 좌표를 고쳐 잠근 뒤 롤백해도 옛 값이 돌아오지 않는다."""
        a, b, c, p = (f"00000000-0000-0000-0000-00000000009{i}" for i in (1, 2, 3, 4))
        frows, fitems = filler()
        self.seed([dict(id=i, name=f"{n}셀프", address=f"지번 {e}", road_address=f"도로명 {e}", lat=lat, lng=127.0, external_id=e)
                   for i, n, e, lat in ((a, "가", "A", 37.5), (b, "나", "B", 37.6), (c, "다", "C", 37.7), (p, "라", "P", 37.8))] + frows)
        q(f"update infowash.car_wash set phone='02-1-1', road_address=case when id='{a}' then '카카오길 1' else road_address end "
          f"where id in ('{a}','{b}'); update infowash.car_wash set phone='02-9-9' where id='{p}'")
        # a, b 의 전화와 a 의 도로명은 예전 병합 때 카카오에서 채운 값. c 는 PUBLIC 에서, p 는 원래 있던 값
        for keep, source, before in ((a, "KAKAO", "{}"), (b, "KAKAO", "{}"), (p, "KAKAO", '{"phone": "02-9-9"}'), (c, "PUBLIC", "{}")):
            q("insert into infowash.car_wash_merge_log (keep_id, drop_id, keep_before, drop_before, merged_at) values "
              f"('{keep}', gen_random_uuid(), '{before}', '{{\"source\": \"{source}\", \"phone\": \"02-1-1\", "
              f"\"road_address\": \"카카오길 1\"}}', now() - interval '30 days')")
        q(f"update infowash.car_wash set phone='02-1-1' where id='{c}'")
        self.apply([src(e, f"{n}셀프", lat, 127.0, LCTN_ROAD_NM_ADDR="" if e == "A" else "도로명 " + e)
                    for n, e, lat in (("가", "A", 37.5), ("나", "B", 37.6), ("다", "C", 37.7), ("라", "P", 37.8))] + fitems, "2027-01")
        q(f"update infowash.car_wash set phone=null, road_address=null where id='{a}'")  # 카카오 값 지우기
        q(f"update infowash.car_wash set phone=null where id in ('{c}','{p}')")
        q(f"update infowash.car_wash set lat=35.1, lng=129.1, locked_fields='{{lat,lng}}' where id='{b}'")
        q("select infowash.rollback_car_wash_release('2027-01')")
        get = "select concat_ws('|', coalesce(phone,'-'), coalesce(road_address,'-'), lat, lng) from infowash.car_wash where id='%s'"
        self.assertEqual(q(get % a), "-|-|37.5|127")
        self.assertEqual(q(get % b), "02-1-1|도로명 B|35.1|129.1")  # 지우지 않은 값은 그대로, 잠근 좌표는 지킨다
        self.assertEqual(q(get % c), "02-1-1|도로명 C|37.7|127")  # 공공 행끼리 병합한 값과 원래 있던 값은 되돌린다
        self.assertEqual(q(get % p), "02-9-9|도로명 P|37.8|127")

    def test_no_visible_kakao_constraint(self):
        path = os.path.join(ROOT, "supabase/manual/carwash_no_visible_kakao.sql")
        ins = "insert into infowash.car_wash (name,address,lat,lng,source,status) values ('x','x',37,127,'%s',%s)"
        q(ins % ("KAKAO", "'ACTIVE'"))
        with self.assertRaises(subprocess.CalledProcessError) as cm:  # 보이는 카카오 행이 있으면 적용되지 않는다
            psql(file=path)
        self.assertIn("정리 SQL", cm.exception.stderr)
        q("update infowash.car_wash set status='HIDDEN'")
        psql(file=path)
        try:
            for bad in (ins % ("KAKAO", "'ACTIVE'"), ins % ("KAKAO", "null"), "update infowash.car_wash set status='ACTIVE'"):
                with self.assertRaises(subprocess.CalledProcessError):
                    q(bad)
            for ok in (("KAKAO", "'MERGED'"), ("PUBLIC", "'ACTIVE'"), ("SBIZ", "'ACTIVE'"), ("USER", "'ACTIVE'")):
                q(ins % ok)
        finally:
            q("alter table infowash.car_wash drop constraint car_wash_no_visible_kakao")

    def test_january_flow_keeps_values_and_twins(self):
        """이전 누락 기록이 있는 상태에서 반영: 빈 원본 값은 안 지우고, 이미 새 행이 있는 옛 행은 닫지 않는다."""
        ids = [f"00000000-0000-0000-0000-0000000000f{i}" for i in range(1, 5)]
        frows, fitems = filler()
        addr = dict(address="서울특별시 중구 1", road_address="서울특별시 중구 가로 1")
        self.seed([dict(id=ids[0], name="대호셀프", lat=0, lng=0.0069, external_id="OLD", source_missing_months=1, **addr),
                   dict(id=ids[1], name="대호셀프", lat=37.5, lng=127.0, external_id="NEW", **addr),
                   dict(id=ids[2], name="사라진셀프", address="x", road_address="서울특별시 중구 나로 2", lat=37.6, lng=127.0,
                        external_id="GONE", source_missing_months=1)] + frows)
        q(f"update infowash.car_wash set phone='02-123-4567' where id='{ids[1]}'")
        items = [src("NEW", "대호셀프", 37.5, 127.0, LCTN_ROAD_NM_ADDR="", LCTN_LOTNO_ADDR="")] + fitems
        _, out = self.apply(items, "2027-01")
        self.assertEqual((out["result"]["close"], out["result"]["insert"]), (1, 0))
        self.assertEqual(q("select string_agg(status, ',' order by id) from infowash.car_wash where id::text like '%0f_'"),
                         "ACTIVE,ACTIVE,CLOSED")
        self.assertEqual(q(f"select concat_ws('|', phone, address, road_address) from infowash.car_wash where id='{ids[1]}'"),
                         "02-123-4567|서울특별시 중구 1|서울특별시 중구 가로 1")

    def test_dedupe_apply_and_rollback_scripts(self):
        """prep-dedupe --tier1 이 만드는 apply.sql(백업 포함)·rollback.sql 을 그대로 실행."""
        ids = [f"00000000-0000-0000-0000-0000000000d{i}" for i in range(1, 5)]
        q(f"insert into infowash.car_wash (id,name,address,lat,lng,source,external_id,kakao_id) values "
          f"('{ids[0]}','가셀프','x',37.5,127,'PUBLIC','A',null),('{ids[1]}','가셀프','x',37.5,127,'KAKAO',null,'k1'),"
          f"('{ids[2]}','나셀프','x',37.6,127,'PUBLIC','B',null),('{ids[3]}','나셀프','x',37.6,127,'PUBLIC','C',null)")
        q(f"insert into infowash.review (car_wash_id, content) values ('{ids[1]}', 'r')")
        pairs = [dict(keep_id=ids[0], drop_id=ids[1]), dict(keep_id=ids[2], drop_id=ids[3])]
        q("drop schema if exists infowash_backup cascade")
        path = os.path.join(tempfile.mkdtemp(), "dedupe.sql")
        with open(path, "w", encoding="utf-8") as f:
            f.write(dedupe_apply_sql(pairs, batch="it", backup_suffix="it"))
        out = json.loads(psql(file=path).splitlines()[-1])
        self.assertEqual((out["merged"], out["reviews"], out["active"]), (2, 1, 2))
        self.assertEqual(q("select count(*) from infowash_backup.car_wash_it"), "4")
        self.assertEqual(q(f"select car_wash_id from infowash_backup.review_it"), ids[1])
        self.assertEqual(q(f"select kakao_id from infowash.car_wash where id='{ids[0]}'"), "k1")
        with self.assertRaises(subprocess.CalledProcessError):  # 두 번 적용 금지(백업 테이블 존재)
            psql(file=path)

        with open(path, "w", encoding="utf-8") as f:
            f.write(dedupe_rollback_sql(batch="it"))
        psql(file=path)
        self.assertEqual(q("select string_agg(status || coalesce(kakao_id, '-'), ',' order by id) from infowash.car_wash"),
                         "ACTIVE-,HIDDENk1,ACTIVE-,ACTIVE-")  # 카카오 행은 숨긴 채 되돌린다
        self.assertEqual(q(f"select count(*) from infowash.review where car_wash_id='{ids[1]}'"), "1")

        # 대상 중 하나라도 ACTIVE 가 아니면 아무것도 안 바뀜
        q(f"update infowash.car_wash set status='EXCLUDED' where id='{ids[3]}'")
        q("drop schema infowash_backup cascade")
        with open(path, "w", encoding="utf-8") as f:
            f.write(dedupe_apply_sql(pairs, batch="it2", backup_suffix="it2"))
        with self.assertRaises(subprocess.CalledProcessError):
            psql(file=path)
        self.assertEqual(q("select count(*) from infowash.car_wash where status='MERGED'"), "0")
        self.assertEqual(q("select count(*) from information_schema.tables where table_schema='infowash_backup'"), "0")

    def test_dedupe_backup_has_no_user_data_and_restores(self):
        """복사본에는 이용자 열이 없고, pipeline/README.md 의 최후 수단 SQL 로 병합 전 상태가 된다."""
        keep, drop = "00000000-0000-0000-0000-0000000000a1", "00000000-0000-0000-0000-0000000000a2"
        u1, u2, gone = (f"00000000-0000-0000-0000-0000000000b{i}" for i in (1, 2, 3))
        q("truncate auth.users")
        q(f"insert into auth.users values ('{u1}'), ('{u2}'), ('{gone}')")
        q(f"insert into infowash.car_wash (id,name,address,lat,lng,source,external_id,kakao_id) values "
          f"('{keep}','가셀프','x',37.5,127,'PUBLIC','A',null),('{drop}','가셀프','x',37.5,127,'KAKAO',null,'k1')")
        q(f"insert into infowash.review (car_wash_id, user_id, content) values ('{drop}', '{u1}', '비밀글'), ('{keep}', '{u2}', '비밀글')")
        q(f"insert into infowash.report (car_wash_id, user_id, type, data) values ('{drop}', '{u1}', 'UPDATE', '{{\"a\": 1}}')")
        # u1 과 gone 은 양쪽을 즐겨찾기(병합이 drop 쪽을 지움), u2 는 drop 만(keep 으로 옮김)
        q(f"insert into infowash.favorite (user_id, car_wash_id) values ('{u1}','{keep}'), ('{u1}','{drop}'), "
          f"('{gone}','{keep}'), ('{gone}','{drop}'), ('{u2}','{drop}')")
        state = ("select json_build_array("
                 "(select json_agg(r order by id) from infowash.review r), (select json_agg(r order by id) from infowash.report r), "
                 "(select json_agg(f order by id) from infowash.favorite f), "
                 "(select json_agg(to_jsonb(c) - 'updated_at' order by id) from infowash.car_wash c))")
        q("drop schema if exists infowash_backup cascade")
        path = os.path.join(tempfile.mkdtemp(), "dedupe.sql")
        with open(path, "w", encoding="utf-8") as f:
            f.write(dedupe_apply_sql([dict(keep_id=keep, drop_id=drop)], batch="b-1", backup_suffix="b_1"))
        before = json.loads(q(state))
        psql(file=path)
        self.assertEqual(q("select string_agg(table_name || '.' || column_name, ',' order by table_name, ordinal_position) "
                           "from information_schema.columns where table_schema = 'infowash_backup' and table_name <> 'car_wash_b_1'"),
                         "favorite_b_1.id,favorite_b_1.car_wash_id,report_b_1.id,report_b_1.car_wash_id,"
                         "review_b_1.id,review_b_1.car_wash_id")
        self.assertEqual(q("select count(*) from infowash.favorite"), "3")

        # 그 사이 gone 이 계정을 삭제하고, 새 리뷰가 달린다
        q(f"delete from infowash.favorite where user_id = '{gone}'")
        q(f"delete from auth.users where id = '{gone}'")
        new = q(f"insert into infowash.review (car_wash_id, user_id, content) values ('{keep}', '{u2}', '병합 뒤') returning id")
        with open(os.path.join(ROOT, "pipeline/README.md"), encoding="utf-8") as f:
            sql = f.read().split("## 중복 병합 되돌리기")[1].split("```sql")[1].split("```")[0]
        with open(path, "w", encoding="utf-8") as f:
            f.write(sql.replace(":suffix", "b_1").replace(":batch", "b-1"))
        psql(file=path)
        after = json.loads(q(state))
        self.assertEqual([r for r in after[0] if r["id"] != new], before[0])
        self.assertEqual([r["car_wash_id"] for r in after[0] if r["id"] == new], [keep])
        self.assertEqual(after[1], before[1])
        self.assertEqual(after[2], [f for f in before[2] if f["user_id"] != gone])
        self.assertEqual(after[3], [{**c, "status": "HIDDEN"} if c["id"] == drop else c for c in before[3]])  # 카카오 행
        self.assertEqual(q("select count(*) from infowash.car_wash_merge_log where unmerged_at is null"), "0")

    def test_status_constraint(self):
        with self.assertRaises(subprocess.CalledProcessError):
            q("insert into infowash.car_wash (name,address,lat,lng,status) values ('x','x',37,127,'BOGUS')")


if __name__ == "__main__":
    unittest.main()
