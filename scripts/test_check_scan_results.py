"""Tests for check-scan-results.py. Run with: python3 -m unittest discover -s scripts -p 'test_*.py'"""

import json
import pathlib
import subprocess
import sys
import tempfile
import unittest

SCRIPT = pathlib.Path(__file__).resolve().parent / "check-scan-results.py"
FINDING = {
    "ruleId": "swift/secret-rule",
    "message": {"text": "secret message"},
    "locations": [{"physicalLocation": {"artifactLocation": {"uri": "Sources/Secret.swift"}}}],
}


class ScanResultsTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = pathlib.Path(folder.name)

    def write(self, content, name="swift.sarif"):
        text = content if isinstance(content, str) else json.dumps(content)
        (self.folder / name).write_text(text, encoding="utf-8")

    def check(self, folder=None):
        result = subprocess.run(
            [sys.executable, SCRIPT, folder or self.folder], capture_output=True, text=True
        )
        return result.returncode, result.stdout + result.stderr

    def test_a_scan_that_found_nothing_passes(self):
        self.write({"runs": [{"results": []}]})
        self.assertEqual(self.check(), (0, "CodeQL found nothing.\n"))

    def test_any_finding_in_any_file_or_run_fails(self):
        self.write({"runs": [{"results": []}, {"results": [FINDING]}]})
        self.write({"runs": [{"results": [FINDING]}]}, name="other.sarif")
        status, output = self.check()
        self.assertEqual(status, 1)
        self.assertIn("findings: 2.", output)

    def test_the_log_does_not_say_what_was_found(self):
        self.write({"runs": [{"results": [FINDING]}]})
        self.assertNotIn("secret", self.check()[1].lower())
        self.write('{"runs": [{"results": "secret"')
        status, output = self.check()
        self.assertEqual(status, 1)
        self.assertNotIn("secret", output.lower())

    def test_a_missing_or_unfinished_scan_fails(self):
        self.assertEqual(self.check()[0], 1)
        self.assertEqual(self.check(self.folder / "none")[0], 1)
        broken = ["", "[]", "null", {}, {"runs": None}, {"runs": []}, {"runs": [{}]}, {"runs": [{"results": None}]}]
        for content in [*broken, {"runs": [{"results": "none"}]}, {"runs": ["none"]}]:
            with self.subTest(content):
                self.write(content)
                status, output = self.check()
                self.assertEqual(status, 1)
                self.assertNotIn("Traceback", output)


if __name__ == "__main__":
    unittest.main()
