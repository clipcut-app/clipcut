"""Tests for show-crash-reports.py. Run with: python3 -m unittest discover -s scripts -p 'test_*.py'"""

import contextlib
import importlib.util
import io
import json
import os
import pathlib
import tempfile
import unittest

SCRIPT = pathlib.Path(__file__).resolve().parent / "show-crash-reports.py"
spec = importlib.util.spec_from_file_location("show_crash_reports", SCRIPT)
crash = importlib.util.module_from_spec(spec)
spec.loader.exec_module(crash)

HEADER = json.dumps({"app_name": "swiftpm-testing-helper", "bug_type": "309"})
BODY = {
    "exception": {"type": "EXC_BAD_ACCESS", "signal": "SIGSEGV", "subtype": "KERN_INVALID_ADDRESS at 0x0"},
    "faultingThread": 1,
    "usedImages": [{"name": "libsystem_kernel.dylib"}, {"name": "ClipCutPackageTests"}],
    "threads": [
        {"frames": [{"imageIndex": 0, "imageOffset": 4096}]},
        {
            "queue": "com.apple.root.default-qos",
            "frames": [
                {"imageIndex": 1, "symbol": "MovieWriter.append(_:)", "symbolLocation": 52},
                {"imageIndex": 7, "imageOffset": 255},
            ],
        },
    ],
}


class SummarizeTests(unittest.TestCase):
    def test_prints_the_crashing_thread(self):
        text = crash.summarize(HEADER + "\n" + json.dumps(BODY))
        self.assertIn("EXC_BAD_ACCESS SIGSEGV KERN_INVALID_ADDRESS at 0x0", text)
        self.assertIn("Crashed thread 1 com.apple.root.default-qos", text)
        self.assertIn("ClipCutPackageTests", text)
        self.assertIn("MovieWriter.append(_:) + 52", text)
        self.assertIn("?", text.splitlines()[-1])
        self.assertNotIn("libsystem_kernel", text)

    def test_a_report_that_is_not_json_is_printed_as_is(self):
        self.assertEqual(crash.summarize("Process: x\nCrashed Thread: 0"), "Process: x\nCrashed Thread: 0")

    def test_an_out_of_range_thread_falls_back_to_the_first(self):
        body = dict(BODY, faultingThread=9)
        self.assertIn("Crashed thread 0", crash.summarize(HEADER + "\n" + json.dumps(body)))


class FindReportsTests(unittest.TestCase):
    def test_only_new_reports_from_the_test_process(self):
        with tempfile.TemporaryDirectory() as tmp:
            directory = pathlib.Path(tmp)
            names = [
                "swiftpm-testing-helper-2026-12-19-152016.ips",
                "ClipCutPackageTests-2026-12-19-152016.ips",
                "Safari-2026-12-19-152016.ips",
                "swiftpm-testing-helper-2026-12-19-100000.ips",
                "swiftpm-testing-helper-notes.txt",
            ]
            for name in names:
                (directory / name).write_text("x")
            os.utime(directory / names[3], (100, 100))
            os.symlink(directory / names[0], directory / "swiftpm-testing-helper-link.ips")
            found = [p.name for p in crash.find_reports([directory, directory / "missing"], 1000)]
            self.assertEqual(found, sorted(names[:2]))


class MainTests(unittest.TestCase):
    def test_an_unreadable_report_is_skipped_and_the_script_exits_0(self):
        with tempfile.TemporaryDirectory() as tmp:
            directory = pathlib.Path(tmp)
            readable = directory / "swiftpm-testing-helper-a.ips"
            unreadable = directory / "swiftpm-testing-helper-b.ips"
            readable.write_text(HEADER + "\n" + json.dumps(BODY))
            unreadable.write_text("x")
            out = directory / "out"
            original_dirs, original_copy = crash.REPORT_DIRS, crash.shutil.copy2

            def copy_or_refuse(source, target):
                if pathlib.Path(source).name.endswith("-b.ips"):
                    raise PermissionError(source)
                return original_copy(source, target)

            crash.REPORT_DIRS = (directory, directory / "missing")
            crash.shutil.copy2 = copy_or_refuse
            try:
                with contextlib.redirect_stdout(io.StringIO()) as printed:
                    status = crash.main(["show-crash-reports.py", str(directory / "no-marker"), str(out)])
            finally:
                crash.REPORT_DIRS, crash.shutil.copy2 = original_dirs, original_copy
            self.assertEqual(status, 0)
            self.assertIn("MovieWriter.append(_:)", printed.getvalue())
            self.assertIn(f"Could not read {unreadable}", printed.getvalue())
            self.assertTrue((out / readable.name).exists())

    def test_a_report_removed_while_listing_is_skipped(self):
        with tempfile.TemporaryDirectory() as tmp:
            directory = pathlib.Path(tmp)
            (directory / "swiftpm-testing-helper-a.ips").write_text("x")
            original_stat = pathlib.Path.stat

            def vanishing_stat(path, *args, **kwargs):
                if path.name.endswith("-a.ips"):
                    raise FileNotFoundError(path)
                return original_stat(path, *args, **kwargs)

            pathlib.Path.stat = vanishing_stat
            try:
                with contextlib.redirect_stdout(io.StringIO()):
                    self.assertEqual(crash.find_reports([directory], 0), [])
            finally:
                pathlib.Path.stat = original_stat


if __name__ == "__main__":
    unittest.main()
