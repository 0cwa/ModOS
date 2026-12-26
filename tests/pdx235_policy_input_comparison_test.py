#!/usr/bin/env python3
"""Hermetic fixtures for offline policy input receipts."""
import hashlib
from pathlib import Path
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "src" / "ci"))
import compare_pdx235_policy_inputs as audit


class PolicyComparisonTests(unittest.TestCase):
    def test_inventory_and_comparison(self):
        with tempfile.TemporaryDirectory() as tmp:
            tree = Path(tmp)
            (tree / "etc/selinux").mkdir(parents=True)
            policy = tree / "etc/selinux/precompiled_sepolicy"
            policy.write_bytes(b"fixture policy")
            original = audit.inventory(tree, "etc/selinux")
            policy.write_bytes(b"changed fixture policy")
            candidate = audit.inventory(tree, "etc/selinux")
            self.assertNotEqual(original, candidate)
            source = {p: {} for p in audit.PARTITIONS}
            output = {p: {} for p in audit.PARTITIONS}
            source["odm"] = original
            output["odm"] = candidate | {"new.cil": "fixture"}
            self.assertEqual(audit.compare(source, output)["odm"], {
                "unchanged": [], "changed": ["precompiled_sepolicy"],
                "added": ["new.cil"], "removed": [],
            })
            self.assertEqual(audit.compare(output, source)["odm"]["removed"], ["new.cil"])

    def test_symlink_and_identity_mismatch_fail(self):
        with tempfile.TemporaryDirectory() as tmp:
            tree = Path(tmp)
            (tree / "etc/selinux").mkdir(parents=True)
            policy = tree / "policy"
            policy.write_bytes(b"fixture")
            good = hashlib.sha256(b"fixture").hexdigest()
            self.assertEqual(audit.require_identity(policy, good), good)
            with self.assertRaises(audit.QualificationError):
                audit.require_identity(policy, "0" * 64)
            (tree / "etc/selinux/policy.cil").symlink_to(policy)
            with self.assertRaises(audit.QualificationError):
                audit.inventory(tree, "etc/selinux")

    def test_missing_optional_inventory_is_explicit_empty(self):
        with tempfile.TemporaryDirectory() as tmp:
            self.assertEqual(audit.inventory(Path(tmp), "etc/selinux"), {})


if __name__ == "__main__":
    unittest.main()
