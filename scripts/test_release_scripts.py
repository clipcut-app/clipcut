"""Tests for the release workflow's scripts. Run with: python3 -m unittest discover -s scripts -p 'test_*.py'"""

import importlib.util
import pathlib
import stat
import tempfile
import unittest
import unittest.mock
import zipfile


def load(name):
    script = pathlib.Path(__file__).resolve().parent / name
    spec = importlib.util.spec_from_file_location(script.stem.replace("-", "_"), script)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


version = load("release-version.py")
environment = load("check-release-environment.py")
unpacker = load("unpack-app.py")


class ReleaseVersionTests(unittest.TestCase):
    def version(self, short, build=None):
        info = {"CFBundleShortVersionString": short, "CFBundleVersion": short if build is None else build}
        return version.release_version(info)

    def test_a_version_with_the_same_build_number_passes(self):
        for text in ("0.3.0", "1.0.0", "12.34.567"):
            self.assertEqual(self.version(text), text)

    def test_a_build_that_is_not_a_release_fails(self):
        with self.assertRaisesRegex(ValueError, "0.0.0"):
            self.version("0.0.0")

    def test_other_shapes_fail(self):
        for text in ("", "1", "1.0", "v1.0.0", "1.0.0-beta", "01.0.0", "1.0.0\n", "1.0.0; ls", "١.0.0", 1, None):
            with self.subTest(text), self.assertRaises(ValueError):
                self.version(text)

    def test_another_build_number_fails(self):
        for build in ("1", "0.2.0", ""):
            with self.subTest(build), self.assertRaisesRegex(ValueError, "CFBundleVersion"):
                self.version("0.3.0", build)

    def test_missing_keys_fail(self):
        with self.assertRaises(ValueError):
            version.release_version({})


class ReleaseEnvironmentTests(unittest.TestCase):
    def check(self, branches=(("branch", "main"),), **changes):
        settings = {
            "protection_rules": [
                {"type": "required_reviewers", "reviewers": [{"type": "User"}]},
                {"type": "branch_policy"},
            ],
            "deployment_branch_policy": {"protected_branches": False, "custom_branch_policies": True},
            "can_admins_bypass": False,
        }
        policies = [{"type": kind, "name": name} for kind, name in branches]
        return environment.problems({**settings, **changes}, {"branch_policies": policies})

    def test_a_protected_environment_passes(self):
        self.assertEqual(self.check(), [])

    def test_an_environment_github_just_made_fails(self):
        self.assertEqual(len(environment.problems({"protection_rules": [], "deployment_branch_policy": None}, {})), 3)

    def test_each_missing_rule_fails(self):
        for change in (
            {"protection_rules": [{"type": "branch_policy"}]},
            {"protection_rules": [{"type": "required_reviewers", "reviewers": []}]},
            {"can_admins_bypass": True},
            {"can_admins_bypass": None},
            {"deployment_branch_policy": None},
            {"deployment_branch_policy": {"protected_branches": True, "custom_branch_policies": False}},
            {"branches": ()},
            {"branches": (("branch", "*"),)},
            {"branches": (("tag", "main"),)},
            {"branches": (("branch", "main"), ("tag", "v*"))},
        ):
            with self.subTest(change):
                self.assertEqual(len(self.check(**change)), 1)


class UnpackAppTests(unittest.TestCase):
    GOOD = (("ClipCut.app/Contents/MacOS/ClipCut", stat.S_IFREG | 0o755), ("ClipCut.app/Contents/Info.plist", stat.S_IFREG | 0o644))

    def unpack(self, *entries):
        """The files and their modes, by path."""
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            with zipfile.ZipFile(root / "a.zip", "w") as archive:
                for name, mode in entries:
                    entry = zipfile.ZipInfo(name)
                    entry.create_system = 3
                    entry.external_attr = mode << 16
                    archive.writestr(entry, b"" if name.endswith("/") else b"/etc/hosts")
            unpacker.unpack(root / "a.zip", root / "out")
            files = [path for path in root.rglob("*") if path.is_file() and path.name != "a.zip"]
            return {path.relative_to(root / "out").as_posix(): stat.S_IMODE(path.stat().st_mode) for path in files}

    def test_the_app_is_unpacked_with_its_executable_bit(self):
        folders = (("ClipCut.app/", stat.S_IFDIR | 0o755), ("ClipCut.app/Contents/", stat.S_IFDIR | 0o755))
        want = {"ClipCut.app/Contents/MacOS/ClipCut": 0o755, "ClipCut.app/Contents/Info.plist": 0o644}
        self.assertEqual(self.unpack(*folders, *self.GOOD), want)
        self.assertEqual(self.unpack(*self.GOOD), want)

    def test_anything_that_could_leave_the_app_fails(self):
        file = stat.S_IFREG | 0o644
        for entry in (
            ("/etc/x", file),
            ("scripts/sign-release.sh", file),
            ("ClipCut.app", file | 0o111 | stat.S_IFLNK),
            ("ClipCut.app/../scripts/sign-release.sh", file),
            ("ClipCut.app/./x", file),
            ("ClipCut.app//x", file),
            ("ClipCut.app/..\\x", file),
            ("ClipCut.app/a\nb", file),
            ("ClipCut.app/link", stat.S_IFLNK | 0o755),
            ("ClipCut.app/pipe", stat.S_IFIFO | 0o644),
            ("ClipCut.app/contents/info.plist", file),
            ("__MACOSX/ClipCut.app/x", file),
        ):
            with self.subTest(entry), self.assertRaises(ValueError):
                self.unpack(*self.GOOD, entry)

    def test_an_app_that_is_far_too_large_fails(self):
        with unittest.mock.patch.object(unpacker, "LIMIT", 19), self.assertRaisesRegex(ValueError, "larger"):
            self.unpack(*self.GOOD)
        with unittest.mock.patch.object(unpacker, "LIMIT", 20):
            self.unpack(*self.GOOD)


if __name__ == "__main__":
    unittest.main()
