"""저장소에 둔 수집 원본과 수집 스크립트가 쓰지 않는 칸을 담지 않는지 확인한다."""
import importlib.util
import json
import os
import sys
import tempfile
import types
import unittest
from pathlib import Path
from unittest import mock

from pipeline.carwash.normalize import PII_KEYS

ROOT = Path(__file__).resolve().parents[2]


def load_script(name, env):
    """requests·dotenv 없이 scripts/ 아래 파일을 불러온다(네트워크를 쓰지 않는다)."""
    stubs = {"requests": types.ModuleType("requests"), "dotenv": types.ModuleType("dotenv")}
    stubs["dotenv"].load_dotenv = lambda *a, **k: None
    spec = importlib.util.spec_from_file_location(name, ROOT / "scripts" / f"{name}.py")
    mod = importlib.util.module_from_spec(spec)
    with mock.patch.dict(sys.modules, stubs), mock.patch.dict(os.environ, env):
        spec.loader.exec_module(mod)
    return mod


class PublicSourceTest(unittest.TestCase):
    def test_committed_source_has_no_dropped_keys(self):
        items = json.loads((ROOT / "scripts" / "car_wash_public.json").read_text(encoding="utf-8"))
        self.assertTrue(items)
        self.assertEqual([k for i in items for k in PII_KEYS if k in i], [])

    def test_collect_script_does_not_save_dropped_keys(self):
        mod = load_script("collect_public_api", {"PUBLIC_API_KEY": "test"})
        self.assertEqual(set(mod.DROP_KEYS), set(PII_KEYS))
        item = {"MNG_NO": "M1", "BPLC_NM": "가셀프세차장", "WGS84_LAT": "37.5", "WGS84_LOT": "127.0", "RPRSV_NM": "값"}
        with tempfile.TemporaryDirectory() as d:
            mod.OUTPUT_FILE = os.path.join(d, "out.json")
            mod.fetch_page = lambda page: ([dict(item)], 1)
            with mock.patch("builtins.print"):
                mod.main()
            with open(mod.OUTPUT_FILE, encoding="utf-8") as f:
                saved = json.load(f)
        self.assertEqual(saved, [{k: v for k, v in item.items() if k not in PII_KEYS}])


if __name__ == "__main__":
    unittest.main()
