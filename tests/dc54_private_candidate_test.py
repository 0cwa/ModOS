#!/usr/bin/env python3
"""Exercise private-candidate rejection cases without firmware or signing secrets."""

import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
import sys
import zipfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "src/ci"))
import build_dc54_private_candidate as candidate

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "src"))
from bootstrap_io import ensure_private_directory


class CandidateTest(unittest.TestCase):
    def test_bootstrap_path_under_shared_runner_temp(self):
        class BootstrapReached(Exception):
            pass

        def run(*args, **kwargs):
            if args[0] == "git":
                return candidate.HELPER_COMMIT.encode() if args[3] == "rev-parse" else b""
            bootstrap = Path(args[args.index("--workdir") + 1])
            self.assertEqual(bootstrap.parent, Path("/tmp"))
            ensure_private_directory(bootstrap)
            raise BootstrapReached

        with tempfile.TemporaryDirectory(dir="/tmp") as work:
            runner_temp = Path(work) / "runner-temp"
            runner_temp.mkdir()
            runner_temp.chmod(0o755)
            staging = runner_temp / "dc54"
            staging.mkdir(mode=0o700)
            fake_env = dict.fromkeys(("AVB_KEY", "OTA_KEY", "CERT_OTA",
                                      "PASSPHRASE_AVB", "PASSPHRASE_OTA"), "test-fixture")
            with patch.dict(os.environ, fake_env, clear=True), \
                 patch.object(candidate, "check_input"), patch.object(candidate, "run", side_effect=run):
                with self.assertRaises(BootstrapReached):
                    candidate.build(None, None, staging, staging / "artifact")

    def test_only_one_new_physical_partition_name(self):
        base = sorted(candidate.PARTITIONS)
        candidate.require_partition_sets(base, [*base, "modem"])
        for bad in (base, [*base, "modem", "modem"], [*base[:-1], "modem", "modemst1"]):
            with self.assertRaises(ValueError):
                candidate.require_partition_sets(base, bad)

    def test_metadata_preserves_eligibility_not_offsets(self):
        with tempfile.TemporaryDirectory() as work:
            ota = Path(work) / "fixture.zip"
            for extra, valid in (("ota-property-files=new-offsets\n", True),
                                 ("post-timestamp=456\n", False)):
                with zipfile.ZipFile(ota, "w") as archive:
                    archive.writestr("META-INF/com/android/metadata",
                                     "pre-device=XQ-DC72\npost-build=base\npost-timestamp=123\n" + extra)
                if valid:
                    self.assertEqual(candidate.eligibility(ota)["post-timestamp"], "123")
                    self.assertNotIn("ota-property-files", candidate.eligibility(ota))
                else:
                    with self.assertRaises(ValueError):
                        candidate.eligibility(ota)

    def test_artifact_contains_only_plain_ota_and_receipt(self):
        with tempfile.TemporaryDirectory() as work:
            root = Path(work)
            ota = root / "candidate.zip"
            ota.write_bytes(b"fixture ZIP")
            (root / "modem.img").write_bytes(b"never uploaded")
            candidate.stage_verified_artifact(root / "stage", ota, {"test": True})
            paths = sorted(p.name for p in (root / "stage").iterdir())
            self.assertEqual(paths, ["XQ-DC54-EU-UK-TEST-ONLY.zip", "verification.json"])
            self.assertEqual((root / "stage" / paths[0]).read_bytes(), b"fixture ZIP")
            self.assertFalse(ota.exists())

    def test_wrong_modem_cannot_reach_signer(self):
        with tempfile.TemporaryDirectory() as work:
            bogus = Path(work) / "modem.img"
            bogus.write_bytes(b"not the Sony modem")
            check = candidate.check_input
            with patch.dict(os.environ, {}, clear=True), patch.object(candidate, "run") as run:
                with patch.object(candidate, "check_input", side_effect=lambda *a: check(*a) if len(a) == 4 else None):
                    with self.assertRaisesRegex(ValueError, "Sony DC54"):
                        candidate.build(None, bogus, None, None)
                run.assert_not_called()


if __name__ == "__main__":
    unittest.main()
