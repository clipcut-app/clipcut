"""Tests for when CodeQL runs, and that no release goes out without it.
Run with: python3 -m unittest discover -s scripts -p 'test_*.py'"""

import itertools
import os
import pathlib
import re
import subprocess
import textwrap
import unittest

WORKFLOWS = pathlib.Path(__file__).resolve().parents[1] / ".github/workflows"
RESULTS = ("success", "failure", "cancelled", "skipped", "")
SCAN = "\n    uses: $/.github/workflows/swift-scan.yml\n"
AT_NIGHT_OR_BY_HAND = "github.event_name == 'schedule' || github.event_name == 'workflow_dispatch'"


def jobs(workflow):
    """The text of each job, by its id."""
    parts = re.split(r"\n  ([\w-]+):\n", "\n" + (WORKFLOWS / workflow).read_text().split("\njobs:\n")[1])
    return {name: f"\n{text}\n" for name, text in zip(parts[1::2], parts[2::2])}


def condition(job):
    """A job's `if:`, on one line."""
    found = re.search(r"\n    if: (?:>-\n((?:      .*\n)+)|(.+)\n)", job)
    return " ".join((found[1] or found[2]).split()) if found else None


class SwiftScanTests(unittest.TestCase):
    def test_a_release_is_signed_only_after_its_own_scan_passed(self):
        release = jobs("release.yml")
        self.assertIn(SCAN, release["scan"])
        # Without a status function in `if:`, GitHub wants every job in `needs` to have succeeded.
        self.assertIn("\n    needs: [build, scan]\n", release["sign"])
        self.assertEqual(condition(release["sign"]), "github.ref == 'refs/heads/main'")
        self.assertIn("\n    needs: sign\n", release["check"])
        self.assertIn("\n    needs: [build, sign, check]\n", release["draft"])
        for name in ("check", "draft"):
            self.assertIsNone(condition(release[name]))
        for name, job in release.items():
            with self.subTest(name):
                self.assertNotIn("continue-on-error", job)
                # Another commit would not be the one that was scanned.
                self.assertNotRegex(job, r"\n          ref:")

    def test_the_scan_fails_on_a_finding_and_looks_at_the_commit_of_the_run(self):
        text = (WORKFLOWS / "swift-scan.yml").read_text()
        self.assertEqual(re.search(r"\non:\n((?:  .*\n)+)", text)[1], "  workflow_call:\n")
        scan = jobs("swift-scan.yml")
        self.assertEqual(list(scan), ["codeql"])
        steps = scan["codeql"].split("\n    steps:\n")[1]
        order = [steps.index(part) for part in (
            "codeql-action/init@", "run: swift build\n", "codeql-action/analyze@",
            'run: python3 scripts/check-scan-results.py "$RESULTS"\n',
        )]
        self.assertEqual(order, sorted(order))
        self.assertIn("RESULTS: ${{ steps.analyze.outputs.sarif-output }}\n", steps)
        self.assertNotRegex(scan["codeql"], r"\n +(- )?(if|continue-on-error|ref):")

    def test_it_runs_every_night_and_by_hand(self):
        text = (WORKFLOWS / "security.yml").read_text()
        self.assertRegex(text, r'\n  schedule:\n    - cron: "\d+ \d+ \* \* \*"\n  workflow_dispatch:\n')
        security = jobs("security.yml")
        self.assertIn(SCAN, security["scan"])
        self.assertEqual(condition(security["scan"]), AT_NIGHT_OR_BY_HAND)
        self.assertIn(SCAN, security["scan-again"])
        self.assertIn("\n    needs: scan\n", security["scan-again"])
        self.assertEqual(
            condition(security["scan-again"]), "${{ !cancelled() && needs.scan.result == 'cancelled' }}"
        )

    def test_the_check_main_requires_is_there_and_judges_both_tries(self):
        check = jobs("security.yml")["codeql"]
        self.assertIn("\n    name: CodeQL (Swift)\n", check)
        self.assertIn("\n    needs: [scan, scan-again]\n", check)
        self.assertEqual(condition(check), f"${{{{ always() && ({AT_NIGHT_OR_BY_HAND}) }}}}")
        self.assertNotIn("continue-on-error", check)
        self.assertNotIn("\n        if:", check)
        environment, script = check.split("        env:\n")[1].split("        run: |\n")
        self.assertEqual(
            textwrap.dedent(environment).splitlines(),
            ["FIRST: ${{ needs.scan.result }}", "SECOND: ${{ needs.scan-again.result }}"],
        )
        # As GitHub runs a step with `shell: bash`.
        command = ["bash", "--noprofile", "--norc", "-eo", "pipefail", "-c", textwrap.dedent(script)]
        for first, second in itertools.product(RESULTS, RESULTS):
            with self.subTest(first=first, second=second):
                given = {**os.environ, "FIRST": first, "SECOND": second}
                status = subprocess.run(command, env=given, capture_output=True).returncode
                self.assertEqual(status == 0, first == "success" or (first, second) == ("cancelled", "success"))

    def test_a_night_without_a_good_scan_is_reported(self):
        report = jobs("security.yml")["nightly-report"]
        self.assertIn("\n    needs: [secrets, workflows, codeql]\n", report)
        self.assertEqual(
            condition(report),
            "${{ always() && github.event_name == 'schedule' && (needs.secrets.result != 'success' || "
            "needs.workflows.result != 'success' || needs.codeql.result != 'success') }}",
        )


if __name__ == "__main__":
    unittest.main()
