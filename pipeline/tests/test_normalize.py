import unittest

from pipeline.carwash.collect import parse_csv_bytes
from pipeline.carwash.normalize import (
    REASON_GAS_STATION,
    REASON_NOT_SELF,
    fill_region,
    format_open_hours,
    is_self_wash,
    names_similar,
    normalize_all,
    normalize_item,
    normalize_phone,
)


def item(**kw):
    base = {
        "MNG_NO": "M1", "BPLC_NM": "해피셀프세차장", "CWS_TYPE": "셀프세차", "BPLC_TPBIZ_NM": "세차장",
        "WGS84_LAT": "37.5", "WGS84_LOT": "127.0", "LCTN_ROAD_NM_ADDR": "서울특별시 중구 세종대로 1",
        "LCTN_LOTNO_ADDR": "", "SGG_NM": "중구", "CTPV_NM": "서울특별시", "CRWSH_TELNO": "0212345678",
        "WKDY_OPER_BGNG_TM": "0900", "WKDY_OPER_END_TM": "18:00", "RPRSV_NM": "홍길동",
        "LAST_MDFCN_PNT": "2026-11-01 10:00:00",
    }
    base.update(kw)
    return base


class SelfFilterTest(unittest.TestCase):
    """진단 4-3 의 기존 규칙 재현 + 오너 규칙(주유소 부속 제외)."""

    def test_name_with_self_included_even_if_type_excluded(self):
        self.assertTrue(is_self_wash(item(BPLC_NM="대박셀프", CWS_TYPE="손세차")))

    def test_excluded_type_without_self_in_name(self):
        self.assertFalse(is_self_wash(item(BPLC_NM="대박세차", CWS_TYPE="손세차")))
        self.assertFalse(is_self_wash(item(BPLC_NM="대박세차", CWS_TYPE="자동세차", BPLC_TPBIZ_NM="셀프세차장")))

    def test_keyword_in_biz_type(self):
        self.assertTrue(is_self_wash(item(BPLC_NM="워터파크", CWS_TYPE="", BPLC_TPBIZ_NM="셀프세차장")))
        self.assertFalse(is_self_wash(item(BPLC_NM="워터파크", CWS_TYPE="", BPLC_TPBIZ_NM="세차장")))

    def test_gas_station_excluded_unless_name_says_car_wash(self):
        gas = item(BPLC_NM="옥계셀프주유소", CWS_TYPE="셀프세차", BPLC_TPBIZ_NM="주유소")
        self.assertFalse(is_self_wash(gas))
        self.assertTrue(is_self_wash(gas, exclude_gas_station=False))  # 기존 규칙에서는 포함됐었다
        self.assertTrue(is_self_wash(item(BPLC_NM="금남주유소세차장", CWS_TYPE="셀프세차")))
        self.assertEqual(normalize_item(gas)[1], REASON_GAS_STATION)


class NormalizeTest(unittest.TestCase):
    def test_mapping_and_pii_removed(self):
        rec, reason = normalize_item(item())
        self.assertIsNone(reason)
        self.assertEqual(rec["external_id"], "M1")
        self.assertEqual(rec["phone"], "02-1234-5678")
        self.assertEqual(rec["open_hours"], "09:00~18:00")
        self.assertEqual(rec["address"], "중구")  # 지번 없으면 시군구(기존 규칙)
        self.assertNotIn("RPRSV_NM", rec)
        self.assertNotIn("홍길동", repr(rec))

    def test_region_filled_from_source_columns(self):
        """시도 없이 적힌 주소는 원본의 시도·시군구 칸으로 앞을 채운다. 확실하지 않으면 그대로 둔다."""
        gj, gs = ("전남광주통합특별시", "북구"), ("경상남도", "고성군")
        for addr, region, want in [
            ("가나대로 12(다라동)", gj, "전남광주통합특별시 북구 가나대로 12(다라동)"),
            ("다라동 12-3, 12-4", gj, "전남광주통합특별시 북구 다라동 12-3, 12-4"),
            ("고성군 가나면 다라리 1", gs, "경상남도 고성군 가나면 다라리 1"),
            ("덕양구 가나로 1", ("경기도", "고양시 덕양구"), "경기도 고양시 덕양구 가나로 1"),
            ("광주광역시 북구 가나대로 12", gj, "광주광역시 북구 가나대로 12"),
            ("충청북도?영동군?영동읍?가나리 1-2", ("충청북도", "영동군"), "충청북도?영동군?영동읍?가나리 1-2"),
            ("경기도고양시 덕양구 가나로 3", ("경기도", "고양시"), "경기도고양시 덕양구 가나로 3"),
            ("북구", gj, "북구"),
            ("가나대로 12", (None, "북구"), "가나대로 12"),
            (None, gj, None),
        ]:
            self.assertEqual(fill_region(addr, *region), want)
        rec, _ = normalize_item(item(CTPV_NM="전남광주통합특별시", SGG_NM="북구", LCTN_ROAD_NM_ADDR="가나대로 12", LCTN_LOTNO_ADDR=""))
        self.assertEqual((rec["road_address"], rec["address"]), ("전남광주통합특별시 북구 가나대로 12", "북구"))

    def test_bad_coords_and_no_name(self):
        rec, reason = normalize_item(item(WGS84_LAT=""))
        self.assertEqual((rec["lat"], reason), (None, "좌표 없음/오류"))
        self.assertIsNone(normalize_item(item(WGS84_LAT="0", WGS84_LOT="0"))[0]["lat"])  # 국외
        self.assertEqual(normalize_item(item(BPLC_NM="  "))[1], "상호 없음")

    def test_open_hours_formats(self):
        self.assertEqual(format_open_hours("0900", "1800"), "09:00~18:00")
        self.assertEqual(format_open_hours("09:00", "24:00"), "09:00~24:00")
        self.assertEqual(format_open_hours("9", ""), "09:00")
        self.assertIsNone(format_open_hours("", None))

    def test_phone_formats(self):
        self.assertEqual(normalize_phone("031 123 4567"), "031-123-4567")
        self.assertEqual(normalize_phone("010-1234-5678"), "010-1234-5678")
        self.assertEqual(normalize_phone("15881234"), "1588-1234")
        self.assertIsNone(normalize_phone("  "))

    def test_duplicate_ids_keep_latest_and_excluded_tracking(self):
        items = [
            item(MNG_NO="A", BPLC_NM="옛이름셀프", LAST_MDFCN_PNT="2026-01-01"),
            item(MNG_NO="A", BPLC_NM="새이름셀프", LAST_MDFCN_PNT="2026-06-01"),
            item(MNG_NO="B", BPLC_NM="손세차집", CWS_TYPE="손세차"),
            item(MNG_NO="C", WGS84_LAT=""),
        ]
        n = normalize_all(items)
        self.assertEqual([r["name"] for r in n.records], ["새이름셀프"])
        self.assertEqual(n.duplicate_ids, 1)
        self.assertEqual(n.excluded, {"B": REASON_NOT_SELF, "C": "좌표 없음/오류"})
        self.assertEqual([r["external_id"] for r in n.excluded_records], ["B"])

    def test_names_similar(self):
        self.assertTrue(names_similar("세진셀프세차", "세진 셀프세차장"))
        self.assertTrue(names_similar("워시파크셀프세차장(신대점)", "워시파크 신대점"))
        self.assertFalse(names_similar("NEW CGV 셀프세차장", "워터골드 셀프세차장"))


class CsvParseTest(unittest.TestCase):
    def test_cp949_csv_mapped_and_pii_dropped(self):
        text = "관리번호,사업장명,대표자명,WGS84위도,WGS84경도\nX1,가셀프,홍길동,37.1,127.1\n"
        items = parse_csv_bytes(text.encode("cp949"))
        self.assertEqual(items, [{"MNG_NO": "X1", "BPLC_NM": "가셀프", "WGS84_LAT": "37.1", "WGS84_LOT": "127.1"}])


if __name__ == "__main__":
    unittest.main()
