"""Tests for the job in security.yml that main requires as "CodeQL (Swift)".
Run with: python3 -m unittest discover -s scripts -p 'test_*.py'"""

import itertools
import os
import pathlib
import subprocess
import textwrap
import unittest

WORKFLOW = pathlib.Path(__file__).resolve().parents[1] / ".github/workflows/security.yml"
RESULTS = ("success", "failure", "cancelled", "skipped", "")


def gate():
    """The job, and the script of its one step."""
    job = WORKFLOW.read_text().split("\n  codeql:\n")[1]
    return job, textwrap.dedent(job.split("        run: |\n")[1])


class ScanGateTests(unittest.TestCase):
    def passes(self, first, second="skipped", changes="success", code="true"):
        environment = {**os.environ, "CHANGES": changes, "CODE": code, "FIRST": first, "SECOND": second}
        # As GitHub runs a step with `shell: bash`.
        command = ["bash", "--noprofile", "--norc", "-eo", "pipefail", "-c", gate()[1]]
        return subprocess.run(command, env=environment, capture_output=True).returncode == 0

    def test_only_a_scan_that_passed_or_nothing_to_scan_passes(self):
        for first, second, changes, code in itertools.product(RESULTS, RESULTS, RESULTS, ("true", "false", "")):
            expected = (
                first == "success"
                or (first, second) == ("cancelled", "success")
                or (first, changes, code) == ("skipped", "success", "false")
            )
            with self.subTest(first=first, second=second, changes=changes, code=code):
                self.assertEqual(self.passes(first, second, changes, code), expected)

    def test_a_second_try_does_not_stand_in_for_a_finding(self):
        self.assertFalse(self.passes("failure", "success"))

    def test_it_is_never_skipped_outside_pull_requests(self):
        # GitHub counts a skipped job as passing.
        self.assertIn("    if: ${{ always() && github.event_name != 'pull_request' }}\n", gate()[0])
        self.assertIn("    needs: [changes, scan, scan-again]\n", gate()[0])


if __name__ == "__main__":
    unittest.main()
