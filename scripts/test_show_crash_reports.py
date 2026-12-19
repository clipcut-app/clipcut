"""Tests for show-crash-reports.py. Run with: python3 -m unittest discover -s scripts -p 'test_*.py'"""

import importlib.util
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


if __name__ == "__main__":
    unittest.main()
