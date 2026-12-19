"""Tests for the label rule in both review gate workflows.

Run with: python3 -m unittest discover -s scripts -p 'test_*.py'
"""

import pathlib
import subprocess
import textwrap
import unittest

WORKFLOWS = pathlib.Path(__file__).resolve().parent.parent / ".github" / "workflows"


def rule(name):
    """The label rule from a workflow: from `status=0` to `exit $status`, dedented."""
    lines = (WORKFLOWS / name).read_text().splitlines()
    start = next(i for i, line in enumerate(lines) if line.strip() == "status=0")
    end = next(i for i in range(start, len(lines)) if lines[i].strip() == "exit $status")
    return textwrap.dedent("\n".join(lines[start : end + 1]))


def gate(labels):
    script = 'labels="$1"\n' + rule("review-gates.yml")
    result = subprocess.run(
        ["bash", "--noprofile", "--norc", "-eo", "pipefail", "-c", script, "gate", "\n".join(labels)],
        capture_output=True,
        text=True,
    )
    return result.returncode


class ReviewGateRuleTests(unittest.TestCase):
    def test_both_gates_apply_the_same_rule(self):
        self.assertEqual(rule("review-gates.yml"), rule("merge-queue-gates.yml"))

    def test_passes_when_every_requires_label_has_its_passed_label(self):
        self.assertEqual(gate(["requires:review", "passed:review", "lane:infra"]), 0)
        self.assertEqual(
            gate(["requires:review", "passed:review", "requires:security", "passed:security"]), 0
        )

    def test_fails_without_requires_review(self):
        self.assertEqual(gate([]), 1)
        self.assertEqual(gate(["lane:infra"]), 1)
        self.assertEqual(gate(["requires:security", "passed:security"]), 1)

    def test_fails_while_a_review_is_missing(self):
        self.assertEqual(gate(["requires:review"]), 1)
        self.assertEqual(gate(["requires:review", "passed:review", "requires:security"]), 1)

    def test_fails_on_any_changes_label(self):
        self.assertEqual(gate(["requires:review", "passed:review", "changes:review"]), 1)
        self.assertEqual(gate(["requires:review", "passed:review", "changes:design"]), 1)
        self.assertEqual(gate(["requires:review", "passed:review", "changes:"]), 1)

    def test_a_label_name_is_not_a_pattern(self):
        self.assertEqual(gate(["requires:review", "passed:review", "requires:.*"]), 1)
        self.assertEqual(gate(["requires:review", "passed:review", "requires:sec", "passed:security"]), 1)


if __name__ == "__main__":
    unittest.main()
