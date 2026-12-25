"""Tests for the required checks that may pass on a second Mac, and for what starts one.
Run with: python3 -m unittest discover -s scripts -p 'test_*.py'"""

import dataclasses
import importlib.util
import itertools
import os
import pathlib
import re
import subprocess
import textwrap
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]
RESULTS = ("success", "failure", "cancelled", "skipped", "")

spec = importlib.util.spec_from_file_location("mac_stopped", ROOT / "scripts/mac-stopped.py")
mac_stopped = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mac_stopped)


@dataclasses.dataclass
class Check:
    workflow: str
    # Job ids: the one main requires, the first try and the second.
    required: str
    first: str
    second: str
    # When the second try starts, and when the required job runs.
    starts: str
    runs: str
    # The YAML anchor of the steps, and one that must be among them.
    steps: str
    real: str

    def job(self, name):
        """The text of one job."""
        text = (ROOT / ".github/workflows" / self.workflow).read_text()
        return re.split(r"\n  (?=[\w-]+:\n)", text.split(f"\n  {name}:\n")[1])[0] + "\n"


CHECKS = (
    Check(
        "security.yml", "codeql", "scan", "scan-again",
        "!cancelled() && needs.scan.result == 'cancelled'",
        "always() && github.event_name != 'pull_request'",
        "scan-steps", "python3 scripts/check-scan-results.py",
    ),
    Check(
        "ci.yml", "macos-passed", "macos", "macos-again",
        "!cancelled() && needs.macos-stopped.outputs.again == 'true'",
        "always()",
        "mac-steps", "swift test --skip-build",
    ),
)


class RequiredCheckTests(unittest.TestCase):
    def test_only_a_try_that_passed_or_nothing_to_do_passes(self):
        for check in CHECKS:
            with self.subTest(check.required):
                script = textwrap.dedent(check.job(check.required).split("        run: |\n")[1])
                # As GitHub runs a step with `shell: bash`.
                command = ["bash", "--noprofile", "--norc", "-eo", "pipefail", "-c", script]
                for first, second, changes, code in itertools.product(RESULTS, RESULTS, RESULTS, ("true", "false", "")):
                    expected = (
                        first == "success"
                        or (first, second) == ("cancelled", "success")
                        or (first, changes, code) == ("skipped", "success", "false")
                    )
                    environment = {**os.environ, "CHANGES": changes, "CODE": code, "FIRST": first, "SECOND": second}
                    with self.subTest(first=first, second=second, changes=changes, code=code):
                        status = subprocess.run(command, env=environment, capture_output=True).returncode
                        self.assertEqual(status == 0, expected)

    def test_it_reads_the_results_of_both_tries(self):
        for check in CHECKS:
            with self.subTest(check.required):
                job = check.job(check.required)
                self.assertIn(f"\n    needs: [changes, {check.first}, {check.second}]\n", job)
                environment = textwrap.dedent(job.split("        env:\n")[1].split("        run: |\n")[0])
                self.assertEqual(
                    environment.splitlines(),
                    [
                        "CHANGES: ${{ needs.changes.result }}",
                        "CODE: ${{ needs.changes.outputs.code }}",
                        f"FIRST: ${{{{ needs.{check.first}.result }}}}",
                        f"SECOND: ${{{{ needs.{check.second}.result }}}}",
                    ],
                )

    def test_it_is_never_skipped_where_it_counts(self):
        # GitHub counts a skipped job as passing.
        for check in CHECKS:
            with self.subTest(check.required):
                self.assertIn(f"\n    if: ${{{{ {check.runs} }}}}\n", check.job(check.required))

    def test_the_second_try_runs_the_same_steps(self):
        for check in CHECKS:
            with self.subTest(check.required):
                first, second = check.job(check.first), check.job(check.second)
                self.assertIn(check.real, first.split(f"\n    steps: &{check.steps}\n")[1])
                self.assertTrue(second.rstrip().endswith(f"\n    steps: *{check.steps}"), second)
                self.assertIn(f"\n    if: ${{{{ {check.starts} }}}}\n", second)
                for job in (first, second):
                    self.assertNotIn("continue-on-error", job)


def step(name, status="completed", conclusion="success"):
    return {"name": name, "status": status, "conclusion": conclusion}


class MacStoppedTests(unittest.TestCase):
    PENDING = [step(mac_stopped.TESTS_BEGIN, "pending", None), step("Test", "pending", None)]

    def again(self, *steps, status="completed", conclusion="cancelled", name="Mac", others=()):
        job = {"name": name, "status": status, "conclusion": conclusion, "steps": list(steps)}
        return mac_stopped.verdict({"jobs": [job, *others]}, "Mac")[0]

    def test_a_mac_that_never_came_gets_a_second_try(self):
        self.assertTrue(self.again())

    def test_a_mac_that_stopped_before_the_tests_does(self):
        self.assertTrue(self.again(step("Set up job", "in_progress", None)))
        self.assertTrue(self.again(step("Set up job"), step("Build", "in_progress", None), *self.PENDING))

    def test_a_mac_that_stopped_during_or_after_the_tests_does_not(self):
        begun = [step("Build"), step(mac_stopped.TESTS_BEGIN)]
        self.assertFalse(self.again(*begun, step("Test", "in_progress", None)))
        self.assertFalse(self.again(*begun, step("Test", conclusion="failure"), step("Keep", "in_progress", None)))
        self.assertFalse(self.again(step("Build"), step(mac_stopped.TESTS_BEGIN, "in_progress", None)))

    def test_a_mac_that_worked_until_the_limit_does_not(self):
        self.assertFalse(self.again(step("Build", conclusion="cancelled"), step("Complete job")))
        self.assertFalse(self.again(step("Build"), *self.PENDING))

    def test_a_failure_does_not(self):
        self.assertFalse(self.again(step("Build", conclusion="failure"), step("Post", "in_progress", None)))
        for conclusion in ("failure", "success", "timed_out", "skipped", None):
            with self.subTest(conclusion):
                self.assertFalse(self.again(conclusion=conclusion))
        self.assertFalse(self.again(status="in_progress"))

    def test_another_job_or_two_of_the_name_do_not(self):
        self.assertFalse(self.again(name="Other"))
        twin = {"name": "Mac", "status": "completed", "conclusion": "cancelled", "steps": []}
        self.assertFalse(self.again(others=[twin]))

    def test_the_workflow_has_the_names_it_looks_for(self):
        check = CHECKS[1]
        first = check.job(check.first)
        name = re.search(r"^    name: (.+)$", first, re.MULTILINE)[1]
        self.assertIn(f'mac-stopped.py "$RUNNER_TEMP/jobs.json" "{name}"', check.job("macos-stopped"))
        before, after = first.split(f"      - name: {mac_stopped.TESTS_BEGIN}\n")
        self.assertNotIn("swift test", before)
        self.assertIn("swift test", after)


if __name__ == "__main__":
    unittest.main()
