import copy
import unittest

from pipeline.carwash.apply import PlanError, rpc_payload, set_decisions, validate_plan
from pipeline.carwash.diff import DiffGuardError, Options, compute_plan, missing_gap
from pipeline.carwash.normalize import normalize_all
from pipeline.carwash.prep import backfill, classify_tier1, dedupe_apply_sql, find_duplicates, road_key
from pipeline.carwash.report import render_markdown


def src(mng, name, lat, lng, **kw):
    d = {
        "MNG_NO": mng, "BPLC_NM": name, "CWS_TYPE": "셀프세차", "BPLC_TPBIZ_NM": "세차장",
        "WGS84_LAT": str(lat), "WGS84_LOT": str(lng), "LCTN_ROAD_NM_ADDR": f"{mng} 도로명",
        "LCTN_LOTNO_ADDR": f"{mng} 지번", "SGG_NM": "중구", "CTPV_NM": "서울특별시",
        "CRWSH_TELNO": "", "WKDY_OPER_BGNG_TM": "", "WKDY_OPER_END_TM": "",
    }
    d.update(kw)
    return d


def row(rid, ext, name, lat, lng, **kw):
    d = {
        "id": rid, "external_id": ext, "name": name, "lat": lat, "lng": lng,
        "road_address": f"{ext} 도로명", "address": f"{ext} 지번", "phone": None, "open_hours": None,
        "car_wash_type": "셀프세차", "source": "PUBLIC", "status": "ACTIVE",
        "locked_fields": [], "source_missing_months": 0,
    }
    d.update(kw)
    return d


def by_cat(plan):
    out = {}
    for a in plan["actions"]:
        out.setdefault(a["category"], []).append(a)
    return out


# 사라짐 판정 테스트가 10% 가드에 걸리지 않도록 변화 없는 행을 깔아 둔다
FILLER_ROWS = [row(f"f{i}", f"F{i}", f"필러셀프{i}", 36.0 + i * 0.05, 128.0) for i in range(30)]
FILLER_SRC = [src(f"F{i}", f"필러셀프{i}", 36.0 + i * 0.05, 128.0, SGG_NM="필러군") for i in range(30)]


def plan_for(rows, items, **opt):
    return compute_plan(rows + FILLER_ROWS, normalize_all(items + FILLER_SRC), release_id="T", opts=Options(**opt))


def mng(org, n, year=2022):
    return f"{year}{org}{n:07d}"


class JanuaryReadinessTest(unittest.TestCase):
    """2026-12-23 시험 실행에서 확인한 잘못된 반영 경로."""

    def one(self, plan, rid):
        acts = [a for a in plan["actions"] if a["car_wash_id"] == rid]
        self.assertEqual(len(acts), 1, acts)
        return acts[0]

    def test_empty_source_value_keeps_existing(self):
        r = row("r1", "A", "가셀프", 37.5, 127.0, phone="02-123-4567", open_hours="09:00~18:00",
                address="서울특별시 중구 1-2")
        p = plan_for([r], [src("A", "가셀프", 37.5, 127.0, LCTN_ROAD_NM_ADDR="", LCTN_LOTNO_ADDR="", CWS_TYPE="",
                               BPLC_TPBIZ_NM="셀프")])
        self.assertEqual(p["actions"], [])
        self.assertEqual(p["stats"]["kept_values"], 5)
        self.assertIn("r1", p["seen_car_wash_ids"])

    def shared(self, *extra):
        """지자체가 여러 업소에 같은 임시 좌표를 넣은 원본."""
        return [src(f"S{i}", f"아무정비{i}", 36.36, 127.356, CWS_TYPE="", LCTN_ROAD_NM_ADDR=f"서울특별시 중구 임시로 {i}")
                for i in range(1, 4)] + list(extra)

    def test_shared_coord_does_not_match_other_business(self):
        r = row("r1", "OLD", "대덕특구셀프세차타운", 36.36, 127.356, road_address="서울특별시 중구 금남로 1413")
        p = plan_for([r], self.shared(
            src("N1", "덕명셀프타운", 36.36, 127.356, LCTN_ROAD_NM_ADDR="서울특별시 중구 동서대로 158"),
            src("N2", "대덕특구셀프세차타운", 36.36, 127.356, LCTN_ROAD_NM_ADDR="서울특별시 중구 금남로 1413")))
        a = self.one(p, "r1")
        self.assertEqual((a["op"], a["decision"], a["fields"]["external_id"], a["name"]),
                         ("update", "apply", "N2", "대덕특구셀프세차타운"))
        new = [a for a in p["actions"] if a["external_id"] == "N1"][0]
        self.assertEqual((new["op"], new["decision"]), ("insert", "hold"))
        self.assertIn("임시 좌표", new["reason"])

    def test_shared_coord_never_overwrites_position(self):
        r = row("r1", "A", "가셀프", 36.40, 127.40, road_address="서울특별시 중구 가로 9")
        p = plan_for([r], self.shared(src("A", "가셀프", 36.36, 127.356, LCTN_ROAD_NM_ADDR="서울특별시 중구 가로 9",
                                          LCTN_LOTNO_ADDR="A 지번")))
        self.assertEqual(p["actions"], [])

    def test_same_road_and_name_is_rekey_even_if_far(self):
        r = row("r1", "OLD", "송림셀프세차", 37.4827, 126.6504, road_address="서울특별시 중구 송미로 47(송림동)",
                source_missing_months=1)
        far = src("NEW", "송림셀프세차", 37.4785, 126.6442, LCTN_ROAD_NM_ADDR="서울특별시 중구 송미로 47(송림동)")
        a = self.one(plan_for([r], [far]), "r1")
        self.assertEqual((a["op"], a["decision"], a["fields"]["external_id"]), ("update", "apply", "NEW"))
        a = self.one(plan_for([r], [{**far, "SGG_NM": "남구"}]), "r1")  # 다른 시군구의 같은 도로명은 다른 곳
        self.assertEqual(a["op"], "close")

    def test_moved_same_name_is_held_not_closed_and_inserted(self):
        r = row("r1", "OLD", "톰슨셀프세차", 37.60, 127.04, road_address="서울특별시 중구 월곡로 39", source_missing_months=1)
        p = plan_for([r], [src("NEW", "톰슨셀프세차", 37.61, 127.06, LCTN_ROAD_NM_ADDR="서울특별시 중구 월곡로 37-1")])
        self.assertEqual([(a["op"], a["decision"]) for a in p["actions"]], [("update", "hold")])

    def test_new_with_same_address_as_existing_is_held(self):
        r = row("r1", "A", "형제셀프세차장", 37.34, 126.74, road_address="서울특별시 중구 봉우재로23번길 5 (정왕동)",
                address="A 지번")
        p = plan_for([r], [src("A", "형제셀프세차장", 37.34, 126.74, LCTN_ROAD_NM_ADDR="서울특별시 중구 봉우재로23번길 5 (정왕동)"),
                           src("B", "형제셀프세차장", 37.39, 126.85, LCTN_ROAD_NM_ADDR="서울특별시 중구 봉우재로23번길 5")])
        self.assertEqual([(a["op"], a["decision"], a["duplicate_of"]) for a in p["actions"]], [("insert", "hold", "r1")])

    def test_gone_row_with_live_twin_is_duplicate_not_closed(self):
        """울주군: 12월에 새 관리번호 행이 신규로 들어가고 옛 행(좌표 0,0)이 남은 경우."""
        old = row("old", "OLD", "대호셀프세차장", 0, 0.0069, road_address="서울특별시 중구 읍성로 43-8", source_missing_months=1)
        new = row("new", "NEW", "대호셀프세차장", 35.5, 129.3, road_address="서울특별시 중구 읍성로 43-8", address="NEW 지번")
        p = plan_for([old, new], [src("NEW", "대호셀프세차장", 35.5, 129.3, LCTN_ROAD_NM_ADDR="서울특별시 중구 읍성로 43-8")])
        a = self.one(p, "old")
        self.assertEqual((a["category"], a["decision"], a["duplicate_of"]), ("확인 필요", "hold", "new"))
        self.assertEqual(p["stats"]["gone"], 0)

    def test_excluded_match_does_not_reuse_owned_external_id(self):
        rows = [row("r1", "OLD", "자곡셀프주유소", 37.4, 127.0, road_address="서울특별시 중구 밤고개로 120"),
                row("r2", "X", "자곡셀프주유소", 37.4, 127.0, road_address="서울특별시 중구 밤고개로 120", status="EXCLUDED")]
        p = plan_for(rows, [src("X", "자곡셀프주유소", 37.4, 127.0, LCTN_ROAD_NM_ADDR="서울특별시 중구 밤고개로 120")])
        self.assertEqual(self.one(p, "r1")["fields"], {"status": "EXCLUDED"})  # X 를 넣으면 반영 때 유니크 위반

    def test_excluded_row_back_as_self_wash_is_reported(self):
        p = plan_for([row("r1", "A", "가셀프", 37.5, 127.0, status="EXCLUDED")], [src("A", "가셀프", 37.5, 127.0)])
        a = self.one(p, "r1")
        self.assertEqual((a["op"], a["decision"]), ("reopen", "hold"))

    def test_active_row_wins_over_hidden_row(self):
        rows = [row("a0", "O1", "가셀프", 37.5, 127.0, status="EXCLUDED"), row("b0", "O2", "가셀프", 37.5001, 127.0)]
        p = plan_for(rows, [src("N", "가셀프", 37.5, 127.0)])
        self.assertEqual(self.one(p, "b0")["fields"]["external_id"], "N")

    def test_excluded_by_rule_row_counts_as_seen(self):
        p = plan_for([row("r1", "A", "가셀프", 37.5, 127.0, source_missing_months=1)],
                     [src("A", "가셀프", 37.5, 127.0, WGS84_LAT="")])
        self.assertEqual(self.one(p, "r1")["op"], "exclude")
        self.assertIn("r1", p["seen_car_wash_ids"])  # 다음 달에 처음 사라져도 곧바로 폐업되지 않게

    def test_missing_twice_within_a_month_is_not_closed(self):
        r = row("r1", "A", "가셀프", 37.5, 127.0, source_missing_months=1)
        norm = normalize_all(FILLER_SRC)
        p = compute_plan([r] + FILLER_ROWS, norm, release_id="T", count_missing=False, gap_note="간격")
        self.assertEqual((self.one(p, "r1")["op"], self.one(p, "r1")["decision"]), ("close", "hold"))
        self.assertEqual(rpc_payload(p)["p_plan"]["actions"], [])

    def test_missing_gap(self):
        rel = [{"id": "2026-12", "collected_at": None, "applied_at": "2026-12-02T13:14:00+00:00"}]
        for at, ok in (("2027-01-03T01:00:00+00:00", True), ("2027-01-04T02:00:00+00:00", True),
                       ("2026-12-31T15:30:00+00:00", True),  # 한국 시각으로는 1월 1일
                       ("2026-12-31T14:30:00+00:00", False), ("2026-12-23T12:00:00+00:00", False), (None, False)):
            self.assertEqual(missing_gap(rel, at)[0], ok, at)
        rel.append({"id": "x", "collected_at": "2026-12-23T12:00:00+00:00", "applied_at": "2026-12-24T00:00:00+00:00"})
        self.assertFalse(missing_gap(rel, "2027-01-03T01:00:00+00:00")[0])  # 달은 바뀌었지만 11일
        self.assertTrue(missing_gap([{"id": "2027-02", "collected_at": "2027-02-04T02:00:00+00:00"}],
                                    "2027-03-03T01:00:00+00:00")[0])
        self.assertFalse(missing_gap(None, "2027-01-03T01:00:00+00:00")[0])
        self.assertFalse(missing_gap([], "2027-01-03T01:00:00+00:00")[0])

    def region_plan(self, kept, gone, extra_src=()):
        rows = [row(f"k{i}", mng("3730000", i), f"유지셀프{i}", 35.0 + i * .05, 129.0) for i in range(kept)]
        rows += [row(f"g{i}", mng("3730000", 100 + i), f"사라진{chr(0xAC00 + i * 99)}셀프", 35.0 + i * .05, 128.5,
                     source_missing_months=1) for i in range(gone)]
        items = [src(r["external_id"], r["name"], r["lat"], r["lng"]) for r in rows[:kept]]
        return [a for a in plan_for(rows, items + list(extra_src), max_gone_ratio=.5)["actions"]
                if (a["car_wash_id"] or "").startswith("g")]

    def test_region_dropout_holds_closing(self):
        self.assertEqual({a["decision"] for a in self.region_plan(20, 3)}, {"apply"})
        self.assertEqual({a["decision"] for a in self.region_plan(5, 3)}, {"hold"})  # 8곳 중 3곳
        acts = self.region_plan(0, 2)
        self.assertEqual({a["decision"] for a in acts}, {"hold"})
        self.assertIn("원본이 0건", acts[0]["reason"])

    def test_duplicates_still_count_toward_overall_guard(self):
        rows, items = [], []
        for i in range(6):  # 옛 행 6 + 새 행 6 + 필러 30 → 6/42 > 10%
            road = f"서울특별시 중구 가로 {i + 1}"
            rows += [row(f"o{i}", f"O{i}", f"가{i}셀프", 0, 0, road_address=road),
                     row(f"n{i}", f"N{i}", f"가{i}셀프", 35 + i * .05, 129.0, road_address=road)]
            items.append(src(f"N{i}", f"가{i}셀프", 35 + i * .05, 129.0, LCTN_ROAD_NM_ADDR=road))
        with self.assertRaisesRegex(DiffGuardError, "6/42"):
            plan_for(rows, items)

    def test_source_without_coords_is_stopped(self):
        with self.assertRaisesRegex(DiffGuardError, "좌표 없는 원본"):
            plan_for([], [{**i, "WGS84_LAT": ""} for i in FILLER_SRC[:5]] + [src(f"Z{i}", "가셀프", "", "") for i in range(5)])

    def test_empty_existing_is_stopped(self):
        with self.assertRaises(DiffGuardError):
            compute_plan([], normalize_all(FILLER_SRC), release_id="T")

    def test_report_shows_only_counts_of_user_reports(self):
        md = render_markdown(plan_for([], []), pending_reports={"UPDATE": 2, "CLOSED": 1})
        self.assertIn("앱 제보(PENDING) — 3건", md)
        self.assertNotIn("car_wash_id=", md)


class RegionAndRoadTest(unittest.TestCase):
    """PR #9 리뷰 1번: 시도가 다른 같은 이름의 구, 글자만 겹치는 구, 띄어 쓴 번길을 같은 곳으로 보지 않는다."""

    def ops(self, r, *items):
        return [(a["op"], a["decision"], a["car_wash_id"]) for a in plan_for([r], list(items))["actions"]]

    def test_same_gu_name_in_other_sido_is_not_same_place(self):
        r = row("r1", "OLD", "현대셀프세차장", 35.13, 129.08, road_address="부산광역시 남구 중앙로 10",
                address="부산광역시 남구 대연동 1", source_missing_months=1)
        ulsan = dict(CTPV_NM="울산광역시", SGG_NM="남구")
        others = [src(f"S{i}", f"딴집{i}", 35.5, 129.3, CWS_TYPE="손세차", LCTN_ROAD_NM_ADDR=f"울산광역시 남구 다른로 {i}", **ulsan)
                  for i in range(1, 4)]
        new = src("NEW", "현대셀프세차장", 35.5, 129.3, LCTN_ROAD_NM_ADDR="울산광역시 남구 중앙로 10", **ulsan)
        self.assertEqual(self.ops(r, new, *others), [("insert", "hold", None), ("close", "apply", "r1")])

    def test_gu_name_inside_other_gu_name_is_not_same_region(self):
        r = row("r1", "OLD", "현대셀프세차장", 37.63, 127.02, road_address="서울특별시 강북구 도봉로 10", address="강북구",
                source_missing_months=1)
        new = src("NEW", "현대셀프세차장", 35.9, 128.6, LCTN_ROAD_NM_ADDR="대구광역시 북구 칠곡로 77", CTPV_NM="대구광역시", SGG_NM="북구")
        self.assertEqual(self.ops(r, new), [("insert", "apply", None), ("close", "apply", "r1")])

    def test_spaced_beongil_keeps_road_name(self):
        r = row("r1", "OLD", "현대셀프세차장", 37.260, 127.0, road_address="경기도 수원시 중앙로 131번길 15", address="수원시",
                source_missing_months=1)
        gg = dict(CTPV_NM="경기도", SGG_NM="수원시")
        other = src("NEW", "현대셀프세차장", 37.265, 127.002, LCTN_ROAD_NM_ADDR="경기도 수원시 시장로 77번길 15", **gg)
        # 상호가 같고 시군구에 하나뿐이라 자동 반영이 아니라 '이전 가능' 보류로 남는다
        self.assertEqual(self.ops(r, other), [("update", "hold", "r1")])
        joined = src("NEW", "현대셀프세차장", 37.265, 127.002, LCTN_ROAD_NM_ADDR="경기도 수원시 중앙로131번길 15", **gg)
        self.assertEqual(self.ops(r, joined), [("update", "apply", "r1")])

    def pair(self, old, new, *, org="", new_org=""):
        """같은 상호·도로명·번호, 새 관리번호, 약 550m 떨어진 좌표. (시도, 시군구, 도로명 주소)끼리 짝짓는지."""
        sido, sigungu, road = new
        r = row("r1", mng(org, 1, 2020) if org else "OLD", "현대셀프세차장", 37.500, 127.0, road_address=old,
                address="옛동 1-2", source_missing_months=1)
        rec = src(mng(new_org, 2, 2026) if new_org else "NEW", "현대셀프세차장", 37.505, 127.0, CTPV_NM=sido, SGG_NM=sigungu,
                  LCTN_ROAD_NM_ADDR=road, LCTN_LOTNO_ADDR="")
        around = [src(mng(o, 90 + i, 2021), f"딴집{o}", 37.9, 127.5 + i * .1, CWS_TYPE="손세차", CTPV_NM=sido, SGG_NM=sigungu)
                  for i, o in enumerate({org, new_org} - {""})]  # 지자체 단위 누락 보류에 걸리지 않게
        return self.ops(r, rec, *around)

    SAME = [("update", "apply", "r1")]
    OTHER = [("insert", "apply", None), ("close", "apply", "r1")]

    def test_gu_word_inside_other_gu_in_same_sido(self):
        for sido, gu, other in (("부산광역시", "강서구", "서구"), ("대구광역시", "달서구", "서구")):
            old = f"{sido} {gu} 가로 10"
            self.assertEqual(self.pair(old, (sido, other, f"{sido} {other} 가로 10")), self.OTHER, gu)
            self.assertEqual(self.pair(old, (sido, gu, old)), self.SAME, gu)

    def test_address_without_sido_uses_org_code(self):
        new = ("전남광주통합특별시", "북구", "전남광주통합특별시 북구 우치로 146(동림동)")
        self.assertEqual(self.pair("우치로 146(동림동)", new, org="5820000", new_org="5820000"), self.SAME)
        self.assertEqual(self.pair("우치로 146(동림동)", new, org="5810000", new_org="5820000"), self.OTHER)
        self.assertEqual(self.pair("우치로 146(동림동)", new), self.OTHER)  # 관리번호 형식이 달라 코드를 모름
        # 시군구가 적혀 있어도 시도가 없으면 코드가 같아야 한다
        self.assertEqual(self.pair("북구 우치로 146", new, org="5810000", new_org="5820000"), self.OTHER)

    def test_address_without_sigungu_uses_org_code(self):
        old, new = "인천광역시 가로 10", ("인천광역시", "미추홀구", "인천광역시 미추홀구 가로 10")
        self.assertEqual(self.pair(old, new, org="3510500", new_org="3510500"), self.SAME)
        self.assertEqual(self.pair(old, new, org="3530000", new_org="3510500"), self.OTHER)

    def test_same_org_code_does_not_override_other_sido(self):
        self.assertEqual(self.pair("울산광역시 남구 가로 10", ("부산광역시", "남구", "부산광역시 남구 가로 10"),
                                   org="3310000", new_org="3310000"), self.OTHER)

    def test_renamed_sido(self):
        for old, new, sigungu in (("전라북도", "전북특별자치도", "군산시"), ("광주광역시", "전남광주통합특별시", "광산구"),
                                  ("전라남도", "전남광주통합특별시", "순천시"), ("강원도", "강원특별자치도", "춘천시")):
            self.assertEqual(self.pair(f"{old} {sigungu} 가로 10", (new, sigungu, f"{new} {sigungu} 가로 10")), self.SAME, old)
        self.assertEqual(self.pair("강원도 고성군 가로 10", ("경상남도", "고성군", "경상남도 고성군 가로 10")), self.OTHER)

    def test_renamed_incheon_gu(self):
        def pair(old, new, **kw):
            return self.pair(old, ("인천광역시", new, f"인천광역시 {new} 가로 10"), **kw)
        for old, new in (("서구", "서해구"), ("서구", "검단구"), ("중구", "제물포구"), ("동구", "제물포구"), ("중구", "영종구")):
            self.assertEqual(pair(f"인천광역시 {old} 가로 10", new), self.SAME, (old, new))
        for old, new in (("동구", "영종구"), ("중구", "서해구"), ("서구", "제물포구"), ("남동구", "제물포구"),
                         ("서해구", "검단구"), ("제물포구", "영종구")):
            self.assertEqual(pair(f"인천광역시 {old} 가로 10", new), self.OTHER, (old, new))
        # 옛 이름이 다른 칸에만 남아 있으면 새 이름을 믿는다
        self.assertEqual(pair("인천광역시 제물포구 가로 10 (중구 신흥동)", "영종구"), self.OTHER)
        # 별칭은 인천에만 쓴다
        self.assertEqual(self.pair("부산광역시 서구 가로 10", ("인천광역시", "서해구", "인천광역시 서해구 가로 10")), self.OTHER)
        self.assertEqual(self.pair("부산광역시 서구 가로 10", ("부산광역시", "서해구", "부산광역시 서해구 가로 10")), self.OTHER)


class SourceTraceTest(unittest.TestCase):
    """PR #9 리뷰 2·4·5·6번."""
    GONE = dict(source_missing_months=1)

    def one(self, plan, rid):
        acts = [a for a in plan["actions"] if a["car_wash_id"] == rid]
        self.assertEqual(len(acts), 1, acts)
        return acts[0]

    def held(self, r, *items):
        a = self.one(plan_for([r], list(items)), "r1")
        self.assertEqual(a["decision"], "hold", a)
        return a

    def test_reregistered_without_coord_is_held(self):
        for kw in (dict(road_address="서울특별시 중구 동일로 285"),              # 도로명
                   dict(road_address=None, address="서울특별시 중구 신당동 12-3"),  # 지번
                   dict(road_address="서울특별시 중구 마장로 280")):              # 상호만
            for months in (0, 1):  # 폐업도, 누락 기록도 아니어야 한다
                r = row("r1", "OLD", "인성셀프세차장", 37.55, 127.0, source_missing_months=months, **kw)
                p = plan_for([r], [src("NEW", "인성셀프세차장", "", "", LCTN_ROAD_NM_ADDR="서울특별시 중구 동일로 285",
                                       LCTN_LOTNO_ADDR="서울특별시 중구 신당동 12-3 외 1필지")])
                a = self.one(p, "r1")
                self.assertEqual((a["op"], a["decision"], a["fields"]["external_id"]), ("update", "hold", "NEW"))
                self.assertNotIn("lat", a["fields"])
                self.assertIn("r1", p["seen_car_wash_ids"])

    def test_reregistered_without_coord_and_owned_is_duplicate(self):
        old = row("r1", "OLD", "서연셀프세차장", 37.8, 126.9, address="서울특별시 중구 입암리 399-1 , 입암리 399-15")
        new = row("r2", "NEW", "서연셀프세차장", 37.8, 126.9, address="서울특별시 중구 입암리 399-1")
        p = plan_for([old, new], [src("NEW", "서연셀프세차장", "", "", LCTN_ROAD_NM_ADDR="",
                                      LCTN_LOTNO_ADDR="서울특별시 중구 입암리 399-1")])
        a = self.one(p, "r1")
        self.assertEqual((a["op"], a["decision"], a["duplicate_of"]), ("close", "hold", "r2"))

    def test_same_phone_and_name_not_self_is_held(self):
        r = row("r1", "OLD", "수세차카페", 37.80, 127.08, phone="031-842-8450", road_address="서울특별시 중구 고덕로355번길 28-9")
        a = self.held(r, src("NEW", "수세차카페", 37.802, 127.08, CWS_TYPE="", CRWSH_TELNO="0318428450",
                             LCTN_ROAD_NM_ADDR="서울특별시 중구 고덕로355번길 28-43"))
        self.assertEqual(a["op"], "exclude")

    def test_other_name_at_same_road_holds_closing(self):
        r = row("r1", "OLD", "듀오프리미엄셀프", 35.2, 128.9, road_address="서울특별시 중구 대저로 13", **self.GONE)
        a = self.held(r, src("NEW", "컴인워시", 35.3, 128.9, CWS_TYPE="", LCTN_ROAD_NM_ADDR="서울특별시 중구 대저로 13"))
        self.assertIn("간판 변경", a["reason"])

    def test_too_many_closings_are_held(self):
        def closing(n):
            rows = [row(f"g{i}", f"G{i}", f"사라진{chr(0xAC00 + i * 99)}셀프", 35.0 + i * .05, 129.5, **self.GONE) for i in range(n)]
            p = plan_for(rows, [], max_gone_ratio=.9)
            return {a["decision"] for a in p["actions"]}, p["counts"].get("폐업", 0), p["stats"].get("held_cap")
        self.assertEqual(closing(10), ({"apply"}, 10, None))
        self.assertEqual(closing(11), ({"hold"}, 0, 11))

    def test_report_tells_how_to_release_held_closings(self):
        def plan(n):
            rows = [row(f"g{i}", f"G{i}", f"사라진{chr(0xAC00 + i * 99)}셀프", 35.0 + i * .05, 129.5, **self.GONE) for i in range(n)]
            return plan_for(rows, [], max_gone_ratio=.9)
        p = plan(11)
        md = render_markdown(p)
        for text in ("11곳으로 상한 10곳", "다음 달에도 다시 세어지므로", "releases/T/plan.json --decision apply --seq", '--reason-prefix "자동 폐업"'):
            self.assertIn(text, md)
        # 안내한 접두어로 승인하면 실제로 폐업 11건이 반영 대상이 된다
        self.assertEqual(set_decisions(p, decision="apply", reason_prefix="자동 폐업"), 11)
        self.assertEqual([a["op"] for a in rpc_payload(p)["p_plan"]["actions"]], ["close"] * 11)
        self.assertNotIn("상한 초과 — 사람이", render_markdown(plan(10)))

    def test_new_far_from_its_region_is_held(self):
        guri = dict(CTPV_NM="경기도", SGG_NM="구리시")
        around = [src(f"E{i}", f"딴집{i}", 37.6 + i * .002, 127.13, CWS_TYPE="손세차", **guri) for i in range(5)]
        rows = [row("x", "X", "아무셀프", 33.4, 126.5)]
        same = src("X", "아무셀프", 33.4, 126.5, SGG_NM="제주")
        for lng, want in ((127.15, "apply"), (127.82, "hold")):
            p = plan_for(rows, around + [same, src("N", "워시존셀프", 37.6, lng, **guri)])
            a = [a for a in p["actions"] if a["external_id"] == "N"][0]
            self.assertEqual((a["op"], a["decision"]), ("insert", want), a["reason"])

    def test_real_road_change_and_lot_in_road_field_are_held(self):
        r = row("r1", "A", "가셀프", 37.260, 127.0, road_address="서울특별시 중구 중앙로 10", address="서울특별시 중구 팔달동 5")
        a = self.held(r, src("A", "가셀프", 37.263, 127.0, LCTN_ROAD_NM_ADDR="서울특별시 중구 새길 99", LCTN_LOTNO_ADDR=""))
        self.assertIn("옛 값", a["reason"])
        r = row("r1", "A", "가셀프", 37.260, 127.0, road_address="서울특별시 중구 봉화리 84-22", address="서울특별시 중구 봉화리 84-22")
        a = self.held(r, src("A", "가셀프", 37.260, 127.0, LCTN_ROAD_NM_ADDR="", LCTN_LOTNO_ADDR="서울특별시 중구 동화리 84-22"))
        self.assertIn("도로명 칸", a["reason"])
        # 표기만 다른 도로명은 지금처럼 자동 반영
        r = row("r1", "A", "가셀프", 37.260, 127.0, road_address="서울특별시 중구 원동로 131번길 15-15", address="A 지번")
        p = plan_for([r], [src("A", "가셀프", 37.260, 127.0, LCTN_ROAD_NM_ADDR="서울특별시 중구 원동로131번길 15-15 (신당동)")])
        self.assertEqual(self.one(p, "r1")["decision"], "apply")

    def test_report_lists_kept_fields_without_values(self):
        p = plan_for([row("r1", "A", "가셀프", 37.5, 127.0, phone="02-987-6543")], [src("A", "가셀프", 37.5, 127.0)])
        self.assertEqual(p["kept"], [{"external_id": "A", "fields": ["phone"]}])
        md = render_markdown(p)
        self.assertIn("| A | 전화 |", md)
        self.assertNotIn("987-6543", md)


class KeyTest(unittest.TestCase):
    def test_road_key(self):
        for a, b in (("경기도 수원시 중앙로 131번길 15", "중앙로131번길 15"), ("경기도 수원시 중앙로131번길 15", "중앙로131번길 15"),
                     ("서울특별시 서초구 남부순환로 323길 30, 1층", "남부순환로323길 30"), ("대전 중구 계룡로 904번안길 14 (문화동)", "계룡로904번안길 14"),
                     ("서울 중구 중앙로 10 길동빌딩", "중앙로 10"), ("창원시 3·15대로 57", "3.15대로 57"),
                     ("울산광역시 울주군 범서읍 장검1길 11", "장검1길 11"), ("포항시 북구 봉화리 84-22", None), (None, None)):
            self.assertEqual(road_key(a), b, a)


class DiffTest(unittest.TestCase):
    def test_new_and_unchanged(self):
        p = plan_for([row("r1", "A", "가셀프", 37.5, 127.0)],
                     [src("A", "가셀프", 37.5, 127.0), src("B", "나셀프", 37.6, 127.1)])
        c = by_cat(p)
        self.assertEqual([a["external_id"] for a in c["신규"]], ["B"])
        self.assertEqual(c["신규"][0]["op"], "insert")
        self.assertNotIn("변경", c)
        self.assertIn("r1", p["seen_car_wash_ids"])

    def test_field_change_and_small_move_ignored(self):
        p = plan_for([row("r1", "A", "가셀프", 37.5, 127.0, phone="02-111-2222")],
                     [src("A", "가셀프 본점", 37.5001, 127.0, CRWSH_TELNO="0233334444")])  # 11m 이동
        (a,) = by_cat(p)["변경"]
        self.assertEqual(set(a["fields"]), {"name", "phone"})
        self.assertEqual(a["before"]["phone"], "02-111-2222")

    def test_phone_format_only_is_not_change(self):
        p = plan_for([row("r1", "A", "가셀프", 37.5, 127.0, phone="0212345678")],
                     [src("A", "가셀프", 37.5, 127.0, CRWSH_TELNO="02-1234-5678")])
        self.assertNotIn("변경", by_cat(p))

    def test_big_move_is_review(self):
        p = plan_for([row("r1", "A", "가셀프", 37.5, 127.0)], [src("A", "가셀프", 37.6, 127.0)])  # 11km
        (a,) = by_cat(p)["확인 필요"]
        self.assertEqual(a["decision"], "hold")

    def test_locked_fields_not_overwritten(self):
        p = plan_for([row("r1", "A", "오너가고친이름", 37.5, 127.0, locked_fields=["name"])],
                     [src("A", "원본이름셀프", 37.5, 127.0)])
        self.assertNotIn("변경", by_cat(p))
        self.assertEqual(p["stats"]["skipped_locked"], 1)

    def test_rekey_same_place_new_mng_no(self):
        p = plan_for([row("r1", "OLD", "세진셀프세차", 37.5, 127.0, road_address="NEW 도로명", address="NEW 지번")],
                     [src("NEW", "세진 셀프세차장", 37.5002, 127.0)])
        c = by_cat(p)
        self.assertNotIn("신규", c)
        (a,) = c["변경"] if "변경" in c else c["보강"]
        self.assertEqual(a["fields"]["external_id"], "NEW")
        self.assertEqual(a["car_wash_id"], "r1")
        self.assertEqual(p["stats"]["matched_rekey"], 1)

    def test_same_spot_different_name_is_review(self):
        p = plan_for([row("r1", "OLD", "NEW CGV 셀프세차장", 37.5, 127.0)],
                     [src("NEW", "워터골드 셀프세차장", 37.5, 127.0)])
        c = by_cat(p)
        self.assertNotIn("신규", c)
        self.assertEqual(c["확인 필요"][0]["decision"], "hold")

    def test_missing_once_then_closed(self):
        rows = [row("r1", "A", "가셀프", 37.5, 127.0)]
        p1 = plan_for(rows, [])
        (a,) = by_cat(p1)["확인 필요"]
        self.assertEqual((a["op"], a["decision"]), ("missing", "apply"))
        rows[0]["source_missing_months"] = 1
        p2 = plan_for(rows, [])
        (b,) = by_cat(p2)["폐업"]
        self.assertEqual((b["op"], b["fields"]), ("close", {"status": "CLOSED"}))

    def test_reappear_resets_and_closed_reopen_is_review(self):
        p = plan_for([row("r1", "A", "가셀프", 37.5, 127.0, source_missing_months=1)], [src("A", "가셀프", 37.5, 127.0)])
        self.assertIn("r1", p["seen_car_wash_ids"])
        p = plan_for([row("r1", "A", "가셀프", 37.5, 127.0, status="CLOSED")], [src("A", "가셀프", 37.5, 127.0)])
        (a,) = by_cat(p)["확인 필요"]
        self.assertEqual((a["op"], a["decision"]), ("reopen", "hold"))

    def test_now_excluded_by_rule_is_review_not_closed(self):
        p = plan_for([row("r1", "A", "옥계셀프주유소", 37.5, 127.0)],
                     [src("A", "옥계셀프주유소", 37.5, 127.0, BPLC_TPBIZ_NM="주유소")])
        (a,) = by_cat(p)["확인 필요"]
        self.assertEqual((a["op"], a["decision"], a["fields"]["status"]), ("exclude", "hold", "EXCLUDED"))
        self.assertNotIn("폐업", by_cat(p))

    def test_excluded_with_new_mng_no_matched_by_place(self):
        p = plan_for([row("r1", "OLD", "옥계셀프주유소", 37.5, 127.0)],
                     [src("NEW", "옥계셀프주유소", 37.5, 127.0)])
        (a,) = by_cat(p)["확인 필요"]
        self.assertEqual(a["op"], "exclude")

    def test_self_confirmed_row_is_not_held(self):
        def washed(ext, name="가워시", **kw):
            return src(ext, name, 37.5, 127.0, CWS_TYPE="", LCTN_ROAD_NM_ADDR="서울특별시 중구 중앙로 1",
                       LCTN_LOTNO_ADDR="서울특별시 중구 가동 1", **kw)

        def r(**kw):
            return row("r1", "A", "가워시", 37.5, 127.0, road_address="서울특별시 중구 중앙로 1",
                       address="서울특별시 중구 가동 1", car_wash_type=None, **kw)

        ok = {"locked_fields": ["self_wash"]}
        self.assertEqual([a["op"] for a in plan_for([r()], [washed("A")])["actions"]], ["exclude"])  # 표시가 없으면 그대로 보류
        p = plan_for([r(**ok)], [washed("A")])
        self.assertEqual(p["actions"], [])
        self.assertIn("r1", p["seen_car_wash_ids"])
        # 값이 바뀌면 갱신하고, 관리번호가 바뀌어도 이어진다
        (a,) = plan_for([r(**ok)], [washed("A", CRWSH_TELNO="0212345678")])["actions"]
        self.assertEqual((a["op"], a["decision"], a["fields"]), ("update", "apply", {"phone": "02-1234-5678"}))
        (a,) = plan_for([r(**ok)], [washed("B")])["actions"]
        self.assertEqual((a["op"], a["decision"], a["fields"]), ("update", "apply", {"external_id": "B"}))
        # 주유소 부속이 되거나 원본에서 사라지면 평소처럼 다룬다
        (a,) = plan_for([r(**ok)], [washed("A", name="가워시주유소")])["actions"]
        self.assertEqual((a["op"], a["decision"]), ("exclude", "hold"))
        (a,) = plan_for([r(source_missing_months=1, **ok)], [])["actions"]
        self.assertEqual((a["op"], a["decision"]), ("close", "apply"))

    def test_new_near_kakao_row_is_review(self):
        kakao = row("k1", None, "가셀프세차장", 37.5, 127.0, source="KAKAO")
        p = plan_for([kakao], [src("A", "가셀프", 37.5001, 127.0)])
        (a,) = by_cat(p)["확인 필요"]
        self.assertEqual((a["op"], a["decision"], a["duplicate_of"]), ("insert", "hold", "k1"))
        self.assertNotIn("가셀프세차장", a["reason"])  # 사유는 공개 PR 에 실린다
        self.assertIn("KAKAO 행", a["reason"])
        p = plan_for([{**kakao, "source": "SBIZ"}], [src("A", "가셀프", 37.5001, 127.0)])
        self.assertIn("SBIZ '가셀프세차장'", by_cat(p)["확인 필요"][0]["reason"])

    def test_hidden_kakao_row_does_not_block_new(self):
        for status in ("HIDDEN", "MERGED"):
            kakao = row("k1", None, "가셀프세차장", 37.5, 127.0, source="KAKAO", status=status)
            p = plan_for([kakao], [src("A", "가셀프", 37.5001, 127.0)])
            (a,) = p["actions"]
            self.assertEqual((a["category"], a["op"], a["decision"]), ("신규", "insert", "apply"))

    def test_other_source_is_never_closed(self):
        """상가정보 등 행안부 원본이 아닌 행은 원본에 없어도 누락·폐업으로 세지 않는다."""
        other = row("s1", "SBIZ:1", "가셀프", 37.5, 127.0, source="SBIZ", source_missing_months=5)
        p = plan_for([other], [])
        self.assertEqual(p["actions"], [])
        self.assertNotIn("s1", p["seen_car_wash_ids"])

    def test_unbackfilled_rows_are_linked(self):
        p = plan_for([row("r1", None, "가셀프", 37.5, 127.0, road_address="A 도로명", address="A 지번")],
                     [src("A", "가셀프", 37.5, 127.0)])
        (a,) = by_cat(p)["보강"]
        self.assertEqual(a["fields"]["external_id"], "A")
        self.assertEqual(p["stats"]["matched_link"], 1)

    def test_guard_partial_collection(self):
        rows = [row(f"r{i}", f"A{i}", f"가셀프{i}", 37.0 + i * 0.01, 127.0) for i in range(20)]
        with self.assertRaises(DiffGuardError):
            compute_plan(rows, normalize_all([]), release_id="T")


class PlanTest(unittest.TestCase):
    def setUp(self):
        self.plan = plan_for([row("r1", "A", "가셀프", 37.5, 127.0, phone="02-111-2222"),
                              row("r2", "C", "옥계셀프주유소", 37.7, 127.0)],
                             [src("A", "가셀프", 37.5, 127.0, CRWSH_TELNO="0233334444"), src("B", "나셀프", 37.6, 127.1),
                              src("C", "옥계셀프주유소", 37.7, 127.0)])

    def test_payload_only_apply(self):
        payload = rpc_payload(self.plan)["p_plan"]
        ops = sorted(a["op"] for a in payload["actions"])
        self.assertEqual(ops, ["insert", "update"])  # exclude 는 hold
        self.assertEqual(set(payload["actions"][0]), {"seq", "category", "op", "car_wash_id", "external_id", "fields"})

    def test_decide_by_reason(self):
        n = set_decisions(self.plan, decision="apply", reason_prefix="원본에 있으나 제외 규칙")
        self.assertEqual(n, 1)
        self.assertIn("exclude", [a["op"] for a in validate_plan(self.plan)])

    def test_rejects_unknown_field(self):
        bad = copy.deepcopy(self.plan)
        bad["actions"][0]["fields"]["has_vacuum"] = True
        with self.assertRaises(PlanError):
            validate_plan(bad)

    def test_report_renders(self):
        md = render_markdown(self.plan)
        self.assertIn("| 신규 | 1 |", md)


class PrepTest(unittest.TestCase):
    def test_backfill_exact_and_similar(self):
        existing = [row("r1", None, "가셀프", 37.5, 127.0), row("r2", None, "다셀프세차장", 37.6, 127.0),
                    row("r3", None, "없는곳셀프", 35.0, 128.0)]
        legacy = [src("A", "가셀프", 37.5, 127.0, RPRSV_NM="홍길동"), src("B", "다 셀프세차", 37.6003, 127.0)]
        matches, unmatched = backfill(existing, legacy)
        got = {m["id"]: (m["external_id"], m["how"]) for m in matches}
        self.assertEqual(got, {"r1": ("A", "exact"), "r2": ("B", "similar")})
        self.assertEqual([r["id"] for r in unmatched], ["r3"])

    def test_dedupe_prefers_public(self):
        existing = [row("p1", "A", "가셀프세차장", 37.5, 127.0), row("k1", None, "가셀프세차장", 37.5001, 127.0, source="KAKAO"),
                    row("p2", "B", "먼곳셀프", 37.6, 127.0)]
        (pair,) = find_duplicates(existing)
        self.assertEqual((pair["keep_id"], pair["drop_id"], pair["confidence"]), ("p1", "k1", "high"))


class MergedRowsTest(unittest.TestCase):
    """중복 병합(MERGED) 행이 다음 달 diff 에서 되살아나지 않는다."""

    def test_merged_row_seen_in_source_is_not_revived(self):
        rows = [row("k", "K", "가셀프", 37.5, 127.0),
                row("d", "D", "가셀프세차장", 37.5, 127.0, status="MERGED", merged_into="k", phone="02-1-2")]
        p = plan_for(rows, [src("K", "가셀프", 37.5, 127.0),
                            src("D", "가셀프세차장(새이름)", 37.51, 127.0, CRWSH_TELNO="0299998888")])
        touched = [a for a in p["actions"] if a["car_wash_id"] == "d" or a["external_id"] == "D"]
        self.assertEqual(touched, [])  # update/reopen/insert 모두 없음
        self.assertNotIn("d", p["seen_car_wash_ids"])
        self.assertIn("k", p["seen_car_wash_ids"])
        self.assertEqual(p["stats"]["merged_alias_seen"], 1)
        self.assertNotIn("신규", by_cat(p))

    def test_keep_counts_as_seen_through_merged_alias(self):
        # keep 의 관리번호가 원본에서 빠져도 병합된 행의 관리번호가 있으면 사라짐/폐업 아님
        rows = [row("k", "K", "가셀프", 37.5, 127.0, source_missing_months=1),
                row("d", "D", "가셀프", 37.5, 127.0, status="MERGED", merged_into="k")]
        p = plan_for(rows, [src("D", "가셀프", 37.5, 127.0)])
        self.assertEqual([a for a in p["actions"] if a["car_wash_id"] in ("k", "d")], [])
        self.assertIn("k", p["seen_car_wash_ids"])

    def test_merged_into_kakao_keep_and_chain(self):
        rows = [row("kk", None, "가셀프", 37.5, 127.0, source="KAKAO"),
                row("d1", "D1", "가셀프", 37.5, 127.0, status="MERGED", merged_into="d2"),
                row("d2", "D2", "가셀프", 37.5, 127.0, status="MERGED", merged_into="kk")]
        p = plan_for(rows, [src("D1", "가셀프", 37.5, 127.0), src("D2", "가셀프", 37.5, 127.0)])
        self.assertEqual([a for a in p["actions"] if a["external_id"] in ("D1", "D2")], [])
        self.assertIn("kk", p["seen_car_wash_ids"])

    def test_merged_row_missing_from_source_is_ignored(self):
        rows = [row("k", "K", "가셀프", 37.5, 127.0),
                row("d", "D", "가셀프", 37.5, 127.0, status="MERGED", merged_into="k")]
        p = plan_for(rows, [src("K", "가셀프", 37.5, 127.0)])
        self.assertEqual([a for a in p["actions"] if a["car_wash_id"] == "d"], [])

    def test_merged_row_with_unknown_target_not_inserted(self):
        rows = [row("d", "D", "가셀프", 37.5, 127.0, status="MERGED", merged_into="gone")]
        p = plan_for(rows, [src("D", "가셀프", 37.5, 127.0)])
        self.assertEqual([a for a in p["actions"] if a["external_id"] == "D"], [])

    def test_rekeyed_merged_source_does_not_match_merged_row(self):
        # 병합된 행의 관리번호가 바뀌어 새 번호로 오면 MERGED 행이 아니라 keep 과 중복 의심(보류)
        rows = [row("k", "K", "가셀프", 37.5, 127.0),
                row("d", "D", "가셀프", 37.5, 127.0, status="MERGED", merged_into="k")]
        p = plan_for(rows, [src("K", "가셀프", 37.5, 127.0), src("D2", "가셀프", 37.5, 127.0)])
        self.assertEqual([a for a in p["actions"] if a["car_wash_id"] == "d"], [])
        (a,) = [a for a in p["actions"] if a["external_id"] == "D2"]
        self.assertEqual((a["op"], a["decision"], a["duplicate_of"]), ("insert", "hold", "k"))


class Tier1Test(unittest.TestCase):
    def test_road_key(self):
        self.assertEqual(road_key("부산광역시 동래구 가나로 129(사직동)"), "가나로 129")
        self.assertEqual(road_key("부산 동래구 가나로 129"), "가나로 129")
        self.assertEqual(road_key("경기 용인시 기흥구 포은대로512번길 26 (보정동)"), "포은대로512번길 26")
        self.assertIsNone(road_key("경기도 화성시 향남읍 화리현리 230-14"))

    def test_classify(self):
        ex = [
            row("p1", "A", "가나셀프", 37.5, 127.0), row("k1", None, "가나셀프세차장", 37.5001, 127.0, source="KAKAO"),
            # 0m, 상호 다름, 도로명 같음 → 1차
            row("p2", "B", "블루셀프", 37.6, 127.0, road_address="울산 장검1길 11"),
            row("p3", "C", "블루24시", 37.6, 127.0, road_address="울산광역시 장검1길 11"),
            # 0m, 상호 다름, 도로명 다름 → 보류
            row("p4", "D", "세진셀프", 37.7, 127.0, road_address="온산로 352"),
            row("p5", "E", "행복세진셀프", 37.7, 127.0, road_address="상남길 65-18"),
            # 30m, 상호 다름, 전화 같음 → 1차
            row("p6", "F", "용산셀프", 37.8, 127.0, phone="02-111-2222"),
            row("k6", None, "용산 더워시점", 37.80027, 127.0, source="KAKAO", phone="021112222"),
            # 30m, 상호 다름(유사), 전화 다름 → 보류
            row("p7", "G", "대림셀프", 37.9, 127.0), row("k7", None, "대림24시셀프", 37.90027, 127.0, source="KAKAO"),
        ]
        pairs = [
            dict(keep_id=a, drop_id=b, distance_m=dist, confidence="high")
            for a, b, dist in (("p1", "k1", 11.1), ("p2", "p3", 0.0), ("p4", "p5", 0.0), ("p6", "k6", 30.0),
                               ("p7", "k7", 30.0))
        ]
        got = {p["keep_id"]: (p["tier"], p["basis"]) for p in classify_tier1(pairs, ex)}
        self.assertEqual(got, {"p1": ("1차", "상호 일치"), "p2": ("1차", "0m"), "p4": ("보류", "0m"),
                               "p6": ("1차", "전화 일치"), "p7": ("보류", "")})
        review = classify_tier1([dict(pairs[0], confidence="review")], ex)[0]
        self.assertEqual((review["tier"], review["hold_reason"]), ("보류", "high 아님"))
        sql = dedupe_apply_sql([p for p in classify_tier1(pairs, ex) if p["tier"] == "1차"],
                               batch="b1", backup_suffix="b1")
        self.assertIn("create table infowash_backup.car_wash_b1 as select * from infowash.car_wash;", sql)
        for t in ("review", "favorite", "report"):  # 이용자의 글과 계정 식별값은 복사하지 않는다
            self.assertIn(f"create table infowash_backup.{t}_b1 as select id, car_wash_id from infowash.{t};", sql)
        self.assertIn("if v <> 3 then", sql)
        with self.assertRaises(ValueError):
            dedupe_apply_sql([], batch="b", backup_suffix="b")


if __name__ == "__main__":
    unittest.main()
