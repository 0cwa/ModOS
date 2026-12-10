#!/usr/bin/env python3
"""Ensure the reviewed Termux signature and index independently bind the package."""

import json
from pathlib import Path
import shutil
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "src/ci"))
import check_exfatprogs_artifact as checker


class TermuxSnapshotTest(unittest.TestCase):
    def setUp(self):
        self.provenance = json.loads(checker.PROVENANCE_PATH.read_text())

    def test_signed_entry_rejects_a_different_binary(self):
        wrong_package = {**self.provenance["package"], "sha256": "0" * 64}
        with self.assertRaisesRegex(ValueError, "signed Termux Packages entry"):
            checker.verify_apt_snapshot(self.provenance, wrong_package)

    def test_reviewed_key_is_required(self):
        with tempfile.TemporaryDirectory() as scratch, patch.object(checker, "SIGNER", "0" * 40):
            with self.assertRaisesRegex(ValueError, "reviewed autobuild signing key"):
                checker.signed_release(Path(scratch), checker.EVIDENCE_DIR / "InRelease")

    def test_signed_release_rejects_another_index_even_if_provenance_agrees(self):
        with tempfile.TemporaryDirectory() as scratch:
            directory = Path(scratch)
            shutil.copyfile(checker.EVIDENCE_DIR / "InRelease", directory / "InRelease")
            substitute = directory / "Packages.gz"
            substitute.write_bytes(b"unsigned substitute")
            self.provenance["repository"].update(
                packages_index_sha256=checker.sha256(substitute),
                packages_index_size=substitute.stat().st_size,
            )
            with patch.object(checker, "EVIDENCE_DIR", directory):
                with self.assertRaisesRegex(ValueError, "signed Termux Release does not match"):
                    checker.verify_apt_snapshot(self.provenance, self.provenance["package"])


if __name__ == "__main__":
    unittest.main()
