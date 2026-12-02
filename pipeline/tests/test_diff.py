import copy
import unittest

from pipeline.carwash.apply import PlanError, rpc_payload, set_decisions, validate_plan
from pipeline.carwash.diff import DiffGuardError, Options, compute_plan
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
FILLER_SRC = [src(f"F{i}", f"필러셀프{i}", 36.0 + i * 0.05, 128.0) for i in range(30)]


def plan_for(rows, items, **opt):
    return compute_plan(rows + FILLER_ROWS, normalize_all(items + FILLER_SRC), release_id="T", opts=Options(**opt))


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

    def test_new_near_kakao_row_is_review(self):
        kakao = row("k1", None, "가셀프세차장", 37.5, 127.0, source="KAKAO")
        p = plan_for([kakao], [src("A", "가셀프", 37.5001, 127.0)])
        (a,) = by_cat(p)["확인 필요"]
        self.assertEqual((a["op"], a["decision"], a["duplicate_of"]), ("insert", "hold", "k1"))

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
        self.assertEqual(road_key("부산광역시 동래구 여고로 129(사직동)"), "여고로 129")
        self.assertEqual(road_key("부산 동래구 여고로 129"), "여고로 129")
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
        self.assertIn("create table infowash_backup.review_b1", sql)
        self.assertIn("if v <> 3 then", sql)
        with self.assertRaises(ValueError):
            dedupe_apply_sql([], batch="b", backup_suffix="b")


if __name__ == "__main__":
    unittest.main()
