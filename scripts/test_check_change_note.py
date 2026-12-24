"""Tests for check-change-note.sh. Run with: python3 -m unittest discover -s scripts -p 'test_*.py'"""

import os
import pathlib
import re
import subprocess
import tempfile
import unittest

SCRIPT = pathlib.Path(__file__).resolve().parent / "check-change-note.sh"
WORKFLOW = ".github/workflows/ci.yml"
BASES = re.findall(r"BASE_SHA: (.+)", (SCRIPT.parents[1] / WORKFLOW).read_text())


class ChangeNoteTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = pathlib.Path(folder.name)
        self.git("init", "-q")
        self.commit({WORKFLOW: "uses: actions/checkout@one\n" * 9, "Package.swift": "one\n", ".changes/old.md": "old\n"})
        self.base = self.git("rev-parse", "HEAD").strip()

    def git(self, *arguments):
        identity = ["-c", "user.name=Test", "-c", "user.email=test@example.com", "-c", "commit.gpgsign=false"]
        return subprocess.run(
            ["git", *identity, *arguments], cwd=self.root, check=True, capture_output=True, text=True
        ).stdout

    def commit(self, files):
        for path, text in files.items():
            file = self.root / path
            file.parent.mkdir(parents=True, exist_ok=True)
            file.write_text(text)
        self.git("add", "-A")
        self.git("commit", "-qm", "change")

    def passes(self, author, base=None):
        environment = {**os.environ, "BASE_SHA": base or self.base, "AUTHOR": author}
        return subprocess.run([SCRIPT], cwd=self.root, env=environment, capture_output=True).returncode == 0

    def test_anyone_passes_with_a_new_note(self):
        self.commit({"Sources/App.swift": "new\n", ".changes/new.md": "new\n"})
        self.assertTrue(self.passes("someone"))
        self.assertTrue(self.passes("dependabot[bot]"))

    def test_an_edited_note_or_its_readme_is_not_a_new_note(self):
        self.commit({".changes/old.md": "edited\n", ".changes/README.md": "new\n"})
        self.assertFalse(self.passes("someone"))
        self.assertFalse(self.passes("dependabot[bot]"))

    def test_dependabot_updates_actions_and_the_swift_image_without_a_note(self):
        self.commit({WORKFLOW: "uses: actions/checkout@two\n", ".github/swift/Dockerfile": "FROM swift\n"})
        self.assertTrue(self.passes("dependabot[bot]"))

    def test_only_dependabot_itself_does(self):
        self.git("checkout", "-qb", "dependabot/github_actions/actions-1")
        self.commit({WORKFLOW: "uses: actions/checkout@two\n"})
        for author in ["someone", "dependabot", "dependabot[bot]x", "Dependabot[bot]", "not-dependabot[bot]"]:
            self.assertFalse(self.passes(author), author)

    def test_an_update_of_a_package_in_the_app_needs_a_note(self):
        self.commit({"Package.swift": "two\n"})
        self.assertFalse(self.passes("dependabot[bot]"))

    def test_anything_else_on_dependabots_branch_needs_a_note(self):
        self.commit({WORKFLOW: "uses: actions/checkout@two\n"})
        for path in ["Sources/App.swift", "x.github/a", "Sources/.github/a", ".github", "Sources/caf\u00e9.swift"]:
            with self.subTest(path):
                if path == ".github":
                    self.git("rm", "-qr", ".github")
                    self.git("commit", "-qm", "remove")
                self.commit({path: "new\n"})
                self.assertFalse(self.passes("dependabot[bot]"))
                self.git("reset", "-q", "--hard", "HEAD~2" if path == ".github" else "HEAD~1")

    def test_a_file_moved_into_github_needs_a_note(self):
        self.commit({"Sources/App.swift": "let a = 1\n" * 20})
        base = self.git("rev-parse", "HEAD").strip()
        self.git("mv", "Sources/App.swift", ".github/App.swift")
        self.git("commit", "-qm", "move")
        self.assertFalse(self.passes("dependabot[bot]", base=base))

    def test_what_others_merged_meanwhile_does_not_count(self):
        self.git("checkout", "-qb", "update")
        self.commit({WORKFLOW: "uses: actions/checkout@two\n"})
        self.git("checkout", "-qb", "newer", self.base)
        self.commit({"Sources/App.swift": "new\n", ".changes/new.md": "new\n"})
        self.git("merge", "-q", "--no-ff", "-m", "merge", "update")
        merge = self.git("rev-parse", "HEAD").strip()
        self.assertEqual(len(BASES), 2, "the note check and the size")
        for base in BASES:
            base = base.replace("${{ github.sha }}", merge)
            self.assertTrue(self.passes("dependabot[bot]", base=base))
            self.assertFalse(self.passes("someone", base=base))

    def test_an_empty_change_or_an_unknown_base_fails(self):
        self.assertFalse(self.passes("dependabot[bot]"))
        self.commit({WORKFLOW: "uses: actions/checkout@two\n"})
        self.assertFalse(self.passes("dependabot[bot]", base="0" * 40))


if __name__ == "__main__":
    unittest.main()
