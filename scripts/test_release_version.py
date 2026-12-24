"""Tests for release-version.py. Run with: python3 -m unittest discover -s scripts -p 'test_*.py'"""

import importlib.util
import pathlib
import unittest

SCRIPT = pathlib.Path(__file__).resolve().parent / "release-version.py"
spec = importlib.util.spec_from_file_location("release_version", SCRIPT)
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)


class ReleaseVersionTests(unittest.TestCase):
    def version(self, short, build=None):
        info = {"CFBundleShortVersionString": short, "CFBundleVersion": short if build is None else build}
        return module.release_version(info)

    def test_a_version_with_the_same_build_number_passes(self):
        for version in ("0.3.0", "1.0.0", "12.34.567"):
            self.assertEqual(self.version(version), version)

    def test_a_build_that_is_not_a_release_fails(self):
        with self.assertRaisesRegex(ValueError, "0.0.0"):
            self.version("0.0.0")

    def test_other_shapes_fail(self):
        for version in ("", "1", "1.0", "v1.0.0", "1.0.0-beta", "01.0.0", "1.0.0\n", "1.0.0; ls", "١.0.0", 1, None):
            with self.subTest(version), self.assertRaises(ValueError):
                self.version(version)

    def test_another_build_number_fails(self):
        for build in ("1", "0.2.0", ""):
            with self.subTest(build), self.assertRaisesRegex(ValueError, "CFBundleVersion"):
                self.version("0.3.0", build)

    def test_missing_keys_fail(self):
        with self.assertRaises(ValueError):
            module.release_version({})


if __name__ == "__main__":
    unittest.main()
