"""Offline Git fixtures for the advisory report."""
from contextlib import redirect_stdout
import io
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools/compat"))
import fork_drift as drift


class ForkDrift(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        root = patch.object(drift, "ROOT", self.root)
        root.start()
        self.addCleanup(root.stop)
        self.git("init", "-q")
        self.git("config", "user.email", "test@example.invalid")
        self.git("config", "user.name", "Test")
        self.up = self.save({"shared": "a", "removed": "a", "mode": "a",
                             "src/declarations.sh": 'VERSION[AFSR]="${VERSION[AFSR]:-1.0}"'})
        self.base = self.save({drift.BASELINE: json.dumps({"reviewed": self.up}),
                               "shared": "b", "local": "a",
                               "locks/executable-tools-v1.json":
                               '{"tools":[{"id":"afsr","version":"2.0"}]}'})

    def git(self, *args):
        return subprocess.check_output(["git", *args], cwd=self.root, text=True).strip()

    def save(self, files):
        for path, value in files.items():
            f = self.root / path
            f.parent.mkdir(exist_ok=True, parents=True)
            if value is None:
                f.unlink()
            else:
                f.write_text(value)
        self.git("add", "-A")
        self.git("-c", "commit.gpgsign=false", "commit", "-qm", "fixture")
        return self.git("rev-parse", "HEAD")

    def test_pr_uses_trusted_checkout_and_tracks_modes(self):
        (self.root / "mode").chmod(0o755)
        head = self.save({"shared": "a", "removed": None, "local": "b",
                          "odd\n@name": "a", drift.BASELINE: "{}"})
        self.git("checkout", "-q", self.base)
        report = drift.report(self.base, head, None)
        for text in ["Baseline file changed", "restored to upstream", "removed upstream path",
                     'new divergence  "mode"', "local edited", r'odd\n\u0040name']:
            self.assertIn(text, report)

    def test_target_branch_changes_are_not_charged_to_pr(self):
        head = self.save({"proposed": "a"})
        self.git("checkout", "-q", self.base)
        target = self.save({"target-only": "b"})
        report = drift.report(target, head, None)
        self.assertIn("common ancestor", report)
        self.assertIn("proposed", report)
        self.assertNotIn("target-only", report)

    def test_incoming_versions_and_overlap(self):
        self.git("checkout", "-q", self.up)
        latest = self.save({"shared": "c", "local": "a", "added": "a",
                            "src/declarations.sh": 'VERSION[AFSR]="${VERSION[AFSR]:-2.0}"'})
        self.git("checkout", "-q", self.base)
        output = drift.report(self.base, None, latest)
        for text in ['both changed  "shared"', 'already matches  "local"',
                     'upstream only  "added"', "AFSR  1.0 -> 2.0  ModOS 2.0  version matches"]:
            self.assertIn(text, output)

    def test_module_versions_across_layouts(self):
        old = self.save({"src/declarations.sh": 'VERSION[BCR]="${VERSION[BCR]:-3.11}"'})
        latest = self.save({"src/declarations.sh": 'VERSION[BCR]="${VERSION[BCR]:-3.12}"'})
        local = self.save({"src/declarations.sh": 'VERSION[AVBROOT_SETUP]="' + 'a' * 40 + '"',
                           "src/modules/versions.sh": 'VERSION[BCR]="${VERSION[BCR]:-3.12}"\n'
                                                      'VERSION[MICROG]="v0.3.19.252432"'})
        self.assertIn('BCR  3.11 -> 3.12  ModOS 3.12  version matches',
                      '\n'.join(drift.compare_versions(old, latest, local)))
        self.assertEqual(drift.versions(local)["MICROG"], "v0.3.19.252432")
        self.assertEqual(drift.versions(local)["AVBROOT_SETUP"], 'a' * 40)

    def test_unrelated_history_refused(self):
        self.git("checkout", "--orphan", "other", "-q")
        ref = self.save({"other": "a"})
        with self.assertRaises(subprocess.CalledProcessError):
            drift.report(self.base, None, ref)

    def test_missing_revision_is_unknown(self):
        output = io.StringIO()
        with patch.object(sys, "argv", ["report", "--head", "missing"]), redirect_stdout(output):
            self.assertEqual(drift.main(), 1)
        self.assertIn("unknown", output.getvalue())

    def test_summary_is_bounded(self):
        rows = [("local added", "automation", str(i)) for i in range(120)]
        result = "\n".join(drift.table(rows))
        self.assertIn("| 120 |", result)
        self.assertIn("40 more paths omitted", result)


if __name__ == "__main__":
    unittest.main()
