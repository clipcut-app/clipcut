"""Tests for the step in ci.yml that decides which macOS jobs a pull request runs.
Run with: python3 -m unittest discover -s scripts -p 'test_*.py'"""

import os
import pathlib
import re
import subprocess
import tempfile
import textwrap
import unittest

WORKFLOW = pathlib.Path(__file__).resolve().parents[1] / ".github/workflows/ci.yml"


def filter_step():
    """The script of the `diff` step, and the base it compares a pull request with."""
    lines = WORKFLOW.read_text().split("        id: diff\n")[1].splitlines(keepends=True)
    start = lines.index("        run: |\n") + 1
    base = re.search(r"PR_BASE: (.+)", "".join(lines[:start]))[1]
    script = []
    for line in lines[start:]:
        if line.strip() and not line.startswith(" " * 10):
            break
        script.append(line)
    return textwrap.dedent("".join(script)), base


class PathFilterTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = pathlib.Path(folder.name)
        self.git("init", "-q")
        self.commit({"docs/a.md": "one\n", "Sources/ClipCutCapture/A.swift": "one\n"})
        self.opened_from = self.git("rev-parse", "HEAD")

    def git(self, *arguments):
        identity = ["-c", "user.name=Test", "-c", "user.email=test@example.com", "-c", "commit.gpgsign=false"]
        return subprocess.run(
            ["git", *identity, *arguments], cwd=self.root, check=True, capture_output=True, text=True
        ).stdout.strip()

    def commit(self, files):
        for path, text in files.items():
            file = self.root / path
            file.parent.mkdir(parents=True, exist_ok=True)
            file.write_text(text)
        self.git("add", "-A")
        self.git("commit", "-qm", "change")

    def merge(self, change, meanwhile):
        """Main with `meanwhile`, and a pull request opened before it merged in."""
        self.git("checkout", "-qB", "change", self.opened_from)
        self.commit(change)
        self.git("checkout", "-qB", "newer", self.opened_from)
        self.commit(meanwhile)
        self.git("merge", "-q", "--no-ff", "-m", "merge", "change")

    def run_filter(self, sha=None):
        script, base = filter_step()
        base = base.replace("${{ github.sha }}", self.git("rev-parse", "HEAD") if sha is None else sha)
        self.assertNotIn("${{", base, "a base this test can't fill in")
        output = self.root / ".git/output"
        output.write_text("")
        environment = {
            **os.environ,
            "EVENT": "pull_request",
            "PR_BASE": base,
            "QUEUE_BASE": "",
            "GITHUB_OUTPUT": str(output),
        }
        # As GitHub runs a step with `shell: bash`.
        command = ["bash", "--noprofile", "--norc", "-eo", "pipefail", "-c", script]
        subprocess.run(command, cwd=self.root, env=environment, check=True, capture_output=True)
        return dict(line.split("=") for line in output.read_text().splitlines())

    def test_code_others_merged_meanwhile_starts_no_job(self):
        self.merge({"docs/a.md": "two\n"}, meanwhile={"Sources/ClipCutCapture/A.swift": "two\n"})
        self.assertEqual(self.run_filter(), {"code": "false", "app": "false", "capture": "false"})

    def test_its_own_code_does(self):
        self.merge({"Sources/ClipCutCapture/A.swift": "two\n"}, meanwhile={"docs/a.md": "two\n"})
        self.assertEqual(self.run_filter(), {"code": "true", "app": "false", "capture": "true"})

    def test_what_the_thread_sanitizer_job_runs_starts_it(self):
        for path in ("scripts/run-tests.py", ".github/workflows/ci.yml"):
            with self.subTest(path):
                self.merge({path: "two\n"}, meanwhile={"docs/a.md": "two\n"})
                self.assertEqual(self.run_filter(), {"code": "true", "app": "true", "capture": "true"})
        self.merge({"scripts/other.py": "two\n"}, meanwhile={"docs/a.md": "two\n"})
        self.assertEqual(self.run_filter(), {"code": "true", "app": "true", "capture": "false"})

    def test_what_the_app_is_made_of_and_signed_with_makes_it(self):
        paths = (
            "App/Info.plist", "App/Fonts/README.md", "App/Ic\u00f4ne.png", "scripts/build-app.sh",
            "scripts/sign-release.sh", "Package.swift", "Package.resolved", ".github/workflows/release.yml",
        )
        for path in paths:
            with self.subTest(path):
                self.merge({path: "two\n"}, meanwhile={"docs/a.md": "two\n"})
                self.assertEqual(self.run_filter()["app"], "true")
        for path in ("Sources/App/A.swift", "Tests/A.swift", "docs/App/a.md", ".github/workflows/security.yml"):
            with self.subTest(path):
                self.merge({path: "two\n"}, meanwhile={"App/Info.plist": "two\n"})
                self.assertEqual(self.run_filter()["app"], "false")

    def test_code_that_undoes_what_others_merged_does(self):
        # Seen from the commit it was opened from, nothing but docs changed.
        self.commit({"Sources/ClipCutCapture/A.swift": "two\n"})
        self.git("checkout", "-qb", "undo")
        self.commit({"Sources/ClipCutCapture/A.swift": "one\n", "docs/a.md": "two\n"})
        self.git("checkout", "-q", "-")
        self.git("merge", "-q", "--no-ff", "-m", "merge", "undo")
        self.assertEqual(self.run_filter(), {"code": "true", "app": "false", "capture": "true"})

    def test_a_base_that_cannot_be_compared_starts_every_job(self):
        self.merge({"docs/a.md": "two\n"}, meanwhile={"docs/b.md": "two\n"})
        for sha in ["", "0" * 40]:
            with self.subTest(sha):
                self.assertEqual(self.run_filter(sha), {"code": "true", "app": "true", "capture": "true"})


if __name__ == "__main__":
    unittest.main()
