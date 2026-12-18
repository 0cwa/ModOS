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


class CandidateTest(unittest.TestCase):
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

    def test_missing_or_invalid_recipient_never_runs_signer(self):
        with patch.dict(os.environ, {"DC54_RECIPIENT": "not-a-public-certificate"}, clear=True):
            with patch.object(candidate, "run") as run:
                with self.assertRaises(ValueError):
                    candidate.build(None, None, None, None)
                run.assert_not_called()

    def test_wrong_modem_cannot_reach_signer(self):
        with tempfile.TemporaryDirectory() as work:
            bogus = Path(work) / "modem.img"
            bogus.write_bytes(b"not the Sony modem")
            check = candidate.check_input
            with patch.dict(os.environ, {"DC54_RECIPIENT": "validated-by-fixture"}):
                with patch.object(candidate, "validate_recipient"), patch.object(candidate, "run") as run:
                    with patch.object(candidate, "check_input", side_effect=lambda *a: check(*a) if len(a) == 4 else None):
                        with self.assertRaisesRegex(ValueError, "Sony DC54"):
                            candidate.build(None, bogus, None, None)
                    run.assert_not_called()


if __name__ == "__main__":
    unittest.main()
