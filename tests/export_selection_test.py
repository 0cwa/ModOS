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

    def test_local_profiles_preserve_device_restrictions(self):
        policy = api.export()["recipes"]
        sony, pixel = (policy["devices"][key] for key in ("pdx235", "shiba"))
        self.assertEqual((sony["preinit"], pixel["preinit"]), ("sda47", "sda10"))
        self.assertEqual(sony["experimentalModules"], ["msd"])
        self.assertEqual(pixel["experimentalModules"], [])
        for device in (sony, pixel):
            self.assertEqual(device["fixedModules"], {"afsr": True, "fsck_sysfs_sepolicy": False})
        self.assertNotIn("msd", sony["defaultModules"])
        self.assertIn("msd", pixel["defaultModules"])
        for key in ("bcr", "microg", "microg_spoof_patch", "exfatprogs_fsck"):
            self.assertNotIn(key, pixel["allowedModules"])
            self.assertIn(key, sony["allowedModules"])
        self.assertEqual(policy["requires"]["microg_spoof_patch"], ["microg"])
        self.assertIn("snatchlock", policy["localOnly"])
        self.assertTrue(sony["compatibleSepolicy"])
        self.assertFalse(pixel["compatibleSepolicy"])

    def test_unreviewed_module_is_not_offered_by_default(self):
        for modes in (None, {}, {"shiba": "selectable"},
                      {"shiba": "selectable", "pdx235": "typo"},
                      {"shiba": "excluded", "pdx235": "excluded", "unknown": "selectable"}):
            with self.subTest(modes=modes), self.assertRaisesRegex(ValueError, "eligibility"):
                api.reviewed_recipes([{"key": "new_module", "recipe": modes}])

    def test_lineage_only_profile_cannot_be_offered_on_shiba(self):
        with self.assertRaisesRegex(ValueError, "LineageOS restriction"):
            api.reviewed_recipes([dict(key="bcr", profile="lineageos-only",
                                       recipe=dict.fromkeys(api.TARGETS, "selectable"))])

    def test_recipe_cannot_override_builder_restrictions(self):
        for key in ("microg", "microg_spoof_patch", "exfatprogs_fsck", "fsck_sysfs_sepolicy"):
            for mode in ("selectable", "experimental", "fixed-on"):
                with self.subTest(key=key, mode=mode), self.assertRaisesRegex(ValueError, "LineageOS"):
                    api.reviewed_recipes([dict(key=key, recipe={"shiba": mode, "pdx235": "excluded"})])

    def test_fixed_module_change_requires_recipe_review(self):
        modules = {"afsr": dict(tomlKey="ADDITIONALS[AFSR]", default=False)}
        recipes = {"afsr": dict.fromkeys(api.TARGETS, "fixed-off")}
        with patch.object(api, "git", return_value='[device]\nDEVICE_NAME="pdx235"\n'
                          'ROM_FAMILY="lineageos"\n[build]\n"ADDITIONALS[AFSR]"=true'):
            with self.assertRaisesRegex(ValueError, "fixed recipe setting"):
                api.recipe_policy(modules, recipes, "HEAD")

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
