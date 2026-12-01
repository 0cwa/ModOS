import importlib.util
import json
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch


ROOT = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location(
    "pdx235_output_policy", ROOT / "src/ci/qualify_pdx235_msd_output_policy.py"
)
QUALIFIER = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(QUALIFIER)


class OutputPolicyQualificationTest(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.root = Path(self.temporary.name)

    def tearDown(self):
        self.temporary.cleanup()

    def test_hash_sidecars_may_both_be_absent(self):
        result = QUALIFIER.check_sidecar_pair(self.root / "system.hash", self.root / "odm.hash")
        self.assertEqual(result, {"status": "both_absent"})

    def test_matching_hash_sidecars_use_only_the_first_line(self):
        digest = b"a" * 64
        actual, compiled = self.root / "system.hash", self.root / "odm.hash"
        actual.write_bytes(digest + b"\nignored later line\n")
        compiled.write_bytes(digest + b"\nother later line\n")
        self.assertEqual(QUALIFIER.check_sidecar_pair(actual, compiled), {
            "status": "matched", "sha256": digest.decode()
        })

    def test_one_sided_mismatched_and_invalid_pairs_fail(self):
        actual, compiled = self.root / "system.hash", self.root / "odm.hash"
        actual.write_bytes(b"a" * 64 + b"\n")
        with self.assertRaises(QUALIFIER.QualificationError):
            QUALIFIER.check_sidecar_pair(actual, compiled)
        compiled.write_bytes(b"b" * 64 + b"\n")
        with self.assertRaises(QUALIFIER.QualificationError):
            QUALIFIER.check_sidecar_pair(actual, compiled)
        compiled.write_bytes(b"not-a-digest\n")
        with self.assertRaises(QUALIFIER.QualificationError):
            QUALIFIER.check_sidecar_pair(actual, compiled)

    def test_diagnostics_require_qti_compiled_patch_coverage_without_fallback(self):
        report_path = self.root / "diagnostics.json"
        report_path.write_text(json.dumps({
            "schema": "modos-build-diagnostics-v1",
            "status": "passed_with_warnings",
            "coverage_complete": True,
            "child_exit_code": 0,
            "msd_fallback_count": 0,
            "msd_policy_coverage": {
                "selected": True,
                "complete": True,
                "injections": 2,
                "compiled_policy_patches": 2,
                "covered_injections": 2,
                "direct_cil_fallbacks": 0,
            },
        }))
        self.assertEqual(QUALIFIER.validate_diagnostics(report_path)["status"], "passed_with_warnings")
        data = json.loads(report_path.read_text())
        data["msd_fallback_count"] = 1
        report_path.write_text(json.dumps(data))
        with self.assertRaises(QUALIFIER.QualificationError):
            QUALIFIER.validate_diagnostics(report_path)

    def test_policy_query_failure_includes_tool_output(self):
        failure = subprocess.CompletedProcess(
            ["check-msd-policy"], 1, stdout="Invalid SELinux policy\n", stderr="Policy parser error\n"
        )
        with patch.object(QUALIFIER.subprocess, "run", return_value=failure):
            with self.assertRaises(QUALIFIER.QualificationError) as error:
                QUALIFIER.verify_msd_rules(self.root / "check-msd-policy", self.root / "precompiled_sepolicy")
        self.assertIn("Invalid SELinux policy", str(error.exception))
        self.assertIn("Policy parser error", str(error.exception))


if __name__ == "__main__":
    unittest.main()
