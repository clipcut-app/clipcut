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
    # The required job's step that judges the two tries, and its condition if it has one.
    judge: str
    judged: str | None = None

    def job(self, name):
        """The text of one job."""
        text = (ROOT / ".github/workflows" / self.workflow).read_text()
        return re.split(r"\n  (?=[\w-]+:\n)", text.split(f"\n  {name}:\n")[1])[0] + "\n"

    def judging(self):
        """The text of the step that judges the two tries."""
        return self.job(self.required).split(f"      - name: {self.judge}\n")[1].split("\n      - ")[0]


CHECKS = (
    Check(
        "security.yml", "codeql", "scan", "scan-again",
        "!cancelled() && needs.scan.result == 'cancelled'",
        "always() && github.event_name != 'pull_request'",
        "scan-steps", "python3 scripts/check-scan-results.py",
        "A scan passed, or there was nothing to scan",
    ),
    Check(
        "ci.yml", "macos-passed", "macos", "macos-again",
        "!cancelled() && needs.macos-stopped.outputs.again == 'true'",
        "always()",
        "mac-steps", "swift test --skip-build",
        "The build and tests passed, or there was nothing to build",
    ),
    Check(
        "ci.yml", "macos-passed", "swift-62", "swift-62-again",
        "!cancelled() && needs.swift-62.result == 'cancelled'",
        "always()",
        "swift-62-steps", "scripts/build-app.sh release",
        "The app builds with Swift 6.2, or there was nothing to build",
        "github.event_name != 'pull_request'",
    ),
)


class RequiredCheckTests(unittest.TestCase):
    def test_only_a_try_that_passed_or_nothing_to_do_passes(self):
        for check in CHECKS:
            with self.subTest(check.first):
                script = textwrap.dedent(check.judging().split("        run: |\n")[1])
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
            with self.subTest(check.first):
                judged = [job for other in CHECKS if other.required == check.required for job in (other.first, other.second)]
                self.assertIn(f"\n    needs: [{', '.join(['changes', *judged])}]\n", check.job(check.required))
                environment = textwrap.dedent(check.judging().split("        env:\n")[1].split("        run: |\n")[0])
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
            with self.subTest(check.first):
                self.assertIn(f"\n    if: ${{{{ {check.runs} }}}}\n", check.job(check.required))
                conditions = re.findall(r"^        if: (.+)$", check.judging(), re.MULTILINE)
                self.assertEqual(conditions, [check.judged] if check.judged else [])
                self.assertNotIn("continue-on-error", check.job(check.required))

    def test_only_a_pull_request_that_changes_nothing_about_the_app_may_leave_it_out(self):
        check = CHECKS[1]
        job = check.job(check.required)
        step = job.split("      - name: The app was made, signed and launched, or there was nothing to build\n")[1]
        step = step.split("\n      - ")[0]
        self.assertNotRegex(step, r"(?m)^        if:")
        environment, script = step.split("        env:\n")[1].split("        run: |\n")
        self.assertEqual(
            textwrap.dedent(environment).splitlines(),
            [
                "EVENT: ${{ github.event_name }}",
                "CHANGES: ${{ needs.changes.result }}",
                "CODE: ${{ needs.changes.outputs.code }}",
                "APP: ${{ needs.changes.outputs.app }}",
                "FIRST: ${{ needs.macos.result }}",
                "FIRST_APP: ${{ needs.macos.outputs.app }}",
                "SECOND: ${{ needs.macos-again.result }}",
                "SECOND_APP: ${{ needs.macos-again.outputs.app }}",
            ],
        )
        command = ["bash", "--noprofile", "--norc", "-eo", "pipefail", "-c", textwrap.dedent(script)]
        cases = itertools.product(
            ("pull_request", "merge_group", ""), RESULTS, ("true", "false"), ("success", "skipped"),
            ("true", ""), ("success", "failure"), ("true", "false"), ("true", "false", ""),
        )
        for event, first, first_app, second, second_app, changes, code, app in cases:
            expected = (
                # The step before judges the build and tests of a pull request let off here.
                (event, changes, app) == ("pull_request", "success", "false")
                or (first, first_app) == ("success", "true")
                or (first, second, second_app) == ("cancelled", "success", "true")
                or (first, changes, code) == ("skipped", "success", "false")
            )
            given = {
                "EVENT": event, "FIRST": first, "FIRST_APP": first_app, "SECOND": second, "SECOND_APP": second_app,
                "CHANGES": changes, "CODE": code, "APP": app,
            }
            with self.subTest(**given):
                status = subprocess.run(command, env={**os.environ, **given}, capture_output=True).returncode
                self.assertEqual(status == 0, expected)

    def test_the_app_counts_as_made_only_if_each_of_its_steps_ran(self):
        first, second = CHECKS[1].job("macos"), CHECKS[1].job("macos-again")
        output = " ".join(first.split("      app: >-\n")[1].split("    steps: ")[0].split())
        made = {"make-app": "build-app.sh", "check-app": "check-app.sh", "sign-app": "test-release-signing.sh"}
        outcomes = " && ".join(f"steps.{step}.outcome == 'success'" for step in made)
        self.assertEqual(output, f"${{{{ {outcomes} }}}}")
        self.assertIn("\n    outputs: *mac-outputs\n", second)
        for step, script in made.items():
            text = first.split(f"        id: {step}\n")[1].split("\n      - ")[0]
            self.assertIn(f"run: scripts/{script} ", text)
            self.assertIn(
                "        if: github.event_name != 'pull_request' || needs.changes.outputs.app != 'false'\n", text
            )
        # Both tries have to know what changed.
        self.assertIn("\n    needs: changes\n", first)
        self.assertIn("\n    needs: [changes, macos-stopped]\n", second)

    def test_the_second_try_runs_the_same_steps(self):
        for check in CHECKS:
            with self.subTest(check.first):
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
