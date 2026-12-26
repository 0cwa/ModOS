import os
from pathlib import Path
import sys
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools/modules"))
import export_selection as api


class ExportTest(unittest.TestCase):
    def test_public_defaults_ignore_caller(self):
        with patch.dict(os.environ, ADDITIONALS_AFSR="false", PIXENEOS_CONFIG_SCHEMA_LOADED="true"):
            snapshot = api.export()
        self.assertEqual(snapshot["outputScope"], "local-unpublished")
        modules = snapshot["modules"]
        self.assertEqual(set(modules), {m["key"] for m in api.read("tools/modules/selection.json")["modules"]})
        self.assertTrue(modules["afsr"]["default"])
        self.assertFalse(modules["snatchlock"]["default"])
        self.assertEqual(modules["bcr"]["profile"], "lineageos-only")
        self.assertEqual(modules["shizuku"]["tomlKey"], "ADDITIONALS[SHIZUKU]")
        self.assertEqual(modules["exfatprogs_fsck"]["helperId"], "exfatprogs-fsck")
        self.assertEqual(len({m["tomlKey"] for m in modules.values()}), len(modules))
        self.assertEqual({t["id"] for t in snapshot["tools"]}, {"afsr", "avbroot", "custota-tool"})

    def test_stale_helper_refused(self):
        read = api.read

        def stale(path):
            data = read(path)
            if path.endswith("compat.json"):
                data["revision"] = "0" * 40
            return data

        with patch.object(api, "read", stale), self.assertRaisesRegex(ValueError, "pin disagree"):
            api.export()


if __name__ == "__main__":
    unittest.main()
