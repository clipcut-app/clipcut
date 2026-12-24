"""Tests for run-tests.py. Run with: python3 -m unittest discover -s scripts -p 'test_*.py'"""

import contextlib
import importlib.util
import io
import os
import pathlib
import sys
import tempfile
import time
import unittest

SCRIPT = pathlib.Path(__file__).resolve().parent / "run-tests.py"
spec = importlib.util.spec_from_file_location("run_tests", SCRIPT)
runner = importlib.util.module_from_spec(spec)
spec.loader.exec_module(runner)


# A test run that hangs. It leaves two more processes: one in a session of its own, as SwiftPM
# starts the test process, and one whose parent exits at once.
HANGS = """
import os, subprocess, sys, time
sleep = [sys.executable, "-c", "import time; time.sleep(600)"]
child = subprocess.Popen(sleep, start_new_session=True)
spawn = f"import subprocess; print(subprocess.Popen({sleep!r}, stdout=-3, stderr=-3).pid)"
orphan = subprocess.run([sys.executable, "-c", spawn], capture_output=True, text=True).stdout.strip()
with open(PIDS, "w") as file:
    file.write(f"{os.getpid()} {child.pid} {orphan}")
print("◇ Test hangs() started.")
print("◇ Test fine() started.")
print("✔ Test fine() passed after 0.1 seconds.")
print("no newline", end="", flush=True)
time.sleep(600)
"""


def python(code):
    return [sys.executable, "-c", code]


def is_running(pid):
    try:
        os.kill(pid, 0)
    except OSError:
        return False
    # A killed process stays listed until its parent collects it.
    try:
        state = pathlib.Path(f"/proc/{pid}/stat").read_text().rsplit(")", 1)[1].split()[0]
    except (OSError, IndexError):
        return True
    return state != "Z"


def ends_within(pid, seconds):
    """Whether the process has gone by then. The system takes a moment to end a killed one."""
    deadline = time.monotonic() + seconds
    while is_running(pid):
        if time.monotonic() > deadline:
            return False
        time.sleep(0.02)
    return True


class TrackerTests(unittest.TestCase):
    def feed(self, *lines):
        tracker = runner.Tracker()
        for line in lines:
            tracker.feed(line, 0)
        return [name for _, name in tracker.unfinished()]

    def test_a_test_that_passed_or_failed_is_finished(self):
        unfinished = self.feed(
            "◇ Test run started.",
            "◇ Suite RecorderTests started.",
            "◇ Test discardRemovesThePackage() started.",
            "◇ Test roundTrips() started.",
            "◇ Test stops() started.",
            "✔ Test roundTrips() passed after 0.001 seconds.",
            "✘ Test stops() recorded an issue at RecorderTests.swift:206:6: Caught error: no",
            "✘ Test stops() failed after 20.325 seconds with 1 issue.",
        )
        self.assertEqual(unfinished, ["discardRemovesThePackage()"])

    def test_a_test_with_arguments_ends_with_its_case_count(self):
        unfinished = self.feed(
            "◇ Test packagePaths(path:isSafe:) started.",
            '◇ Test case passing 2 arguments path → "a started.", isSafe → true to packagePaths(path:isSafe:) started.',
            "◇ Test fits(recording:expected:) started.",
            "✔ Test packagePaths(path:isSafe:) with 11 test cases passed after 0.004 seconds.",
            "✘ Test fits(recording:expected:) with 1 test case failed after 0.004 seconds with 1 issue.",
        )
        self.assertEqual(unfinished, [])

    def test_two_tests_with_one_name_are_counted_apart(self):
        unfinished = self.feed(
            "◇ Test errorTextNamesNoPath() started.",
            "◇ Test errorTextNamesNoPath() started.",
            "✔ Test errorTextNamesNoPath() passed after 1.968 seconds.",
        )
        self.assertEqual(unfinished, ["errorTextNamesNoPath()"])

    def test_colours_and_two_events_on_one_line_are_read(self):
        unfinished = self.feed(
            "\x1b[90m◇\x1b[0m Test a() started.◇ Test b() started.",
            "\x1b[32m✔\x1b[0m Test b() passed after 0.1 seconds.",
            "➜ Test c() skipped.",
        )
        self.assertEqual(unfinished, ["a()"])

    def test_xctest_cases_are_not_listed(self):
        unfinished = self.feed(
            "Test Suite 'All tests' started at 2026-12-20 00:05:13.684.",
            "Test Case '-[ClipCutTests.Old testOne]' started.",
            "Test Case '-[ClipCutTests.Old testOne]' passed (0.001 seconds).",
        )
        self.assertEqual(unfinished, [])

    def test_the_oldest_test_is_listed_first(self):
        tracker = runner.Tracker()
        tracker.feed("◇ Test late() started.", 9)
        tracker.feed("◇ Test early() started.", 2)
        self.assertEqual(tracker.unfinished(), [(2, "early()"), (9, "late()")])


PASSED = "✔ Test run with 2 tests in 1 suite passed after 0.2 seconds."


class CutShortTests(unittest.TestCase):
    def run_main(self, *lines, status=0):
        out = io.StringIO()
        code = f"import sys\nfor line in {lines!r}: print(line)\nsys.exit({status})"
        with tempfile.TemporaryDirectory() as keep, contextlib.redirect_stdout(out):
            # `run` keeps the real stdout as its default, so its lines are not in `out`.
            result = runner.main(["--limit", "30", "--keep", keep, "--", *python(code)])
        return result, out.getvalue()

    def test_a_run_that_reached_its_end_passes(self):
        lines = ("◇ Test run started.", "◇ Test a() started.", "✔ Test a() passed after 0.1 seconds.")
        for last in (
            PASSED,
            "\x1b[32m✔\x1b[0m Test run with 1 test passed after 0.1 seconds.",
            "✔ Test run with 431 tests in 52 suites passed after 20.1 seconds with 1 known issue.",
        ):
            with self.subTest(last):
                self.assertEqual(self.run_main(*lines, last), (0, ""))

    def test_a_success_in_the_middle_of_a_run_fails_and_names_its_tests(self):
        status, text = self.run_main(
            "◇ Test run started.",
            "◇ Test stopsTheLoop() started.",
            "◇ Test fine() started.",
            "✔ Test fine() passed after 0.1 seconds.",
            "✔ Suite FineTests passed after 0.1 seconds.",
        )
        self.assertEqual(status, runner.CUT_SHORT)
        self.assertIn("::error::The test command succeeded, but its test run did not reach the end.\n", text)
        self.assertIn("Started and not finished (1):\n  stopsTheLoop() (started ", text)

    def test_a_success_with_no_tests_at_all_fails(self):
        self.assertEqual(self.run_main("Build complete!")[0], runner.CUT_SHORT)

    def test_a_run_of_no_tests_fails(self):
        for last in (
            "✔ Test run with 0 tests in 0 suites passed after 0.001 seconds.",
            "\x1b[32m✔\x1b[0m Test run with 0 tests passed after 0.001 seconds.",
        ):
            with self.subTest(last):
                status, text = self.run_main("◇ Test run started.", last)
                self.assertEqual(status, runner.NO_TESTS)
                self.assertEqual(text, "::error::The test command succeeded, but it ran no tests.\n")

    def test_a_run_of_no_tests_beside_one_with_tests_passes(self):
        none = "✔ Test run with 0 tests in 0 suites passed after 0.001 seconds."
        for lines in ((none, PASSED), (PASSED, none)):
            with self.subTest(lines):
                self.assertEqual(self.run_main(*lines), (0, ""))

    def test_a_failure_with_no_tests_keeps_its_status(self):
        self.assertEqual(self.run_main("✔ Test run with 0 tests passed after 0.001 seconds.", status=1), (1, ""))

    def test_an_earlier_run_does_not_stand_for_one_cut_short(self):
        status, _ = self.run_main("◇ Test run started.", PASSED, "◇ Test run started.", "◇ Test a() started.")
        self.assertEqual(status, runner.CUT_SHORT)

    def test_a_failure_keeps_its_status(self):
        self.assertEqual(self.run_main("◇ Test a() started.", status=3), (3, ""))
        self.assertEqual(self.run_main(PASSED, status=1), (1, ""))


class SampleTests(unittest.TestCase):
    def sample_with_a_slow_tool(self, seconds_left):
        """Calls `sample` with a stand-in tool that takes 30 seconds, and times it."""
        out = io.StringIO()
        with tempfile.TemporaryDirectory() as folder:
            tool = pathlib.Path(folder) / "sample"
            tool.write_text("#!/bin/sh\nexec sleep 30\n")
            tool.chmod(0o755)
            path = os.environ["PATH"]
            os.environ["PATH"] = f"{folder}{os.pathsep}{path}"
            started = time.monotonic()
            try:
                with contextlib.redirect_stdout(out):
                    runner.sample(os.getpid(), "tests", folder, started + seconds_left)
            finally:
                os.environ["PATH"] = path
            return time.monotonic() - started, out.getvalue()

    def test_sampling_stops_at_its_deadline(self):
        took, text = self.sample_with_a_slow_tool(1)
        self.assertLess(took, 10)
        self.assertIn("Could not sample tests", text)

    def test_nothing_is_sampled_after_the_deadline(self):
        took, text = self.sample_with_a_slow_tool(-1)
        self.assertLess(took, 1)
        self.assertIn("No time left to sample tests", text)


class RunTests(unittest.TestCase):
    def run_command(self, command, limit=30):
        out = io.StringIO()
        with tempfile.TemporaryDirectory() as keep, contextlib.redirect_stdout(out):
            status = runner.run(command, limit, keep, out=out)
        return status, out.getvalue()

    def test_passes_on_the_output_and_the_exit_status(self):
        status, text = self.run_command(
            python("import sys; print('to stdout'); print('to stderr ✔', file=sys.stderr); sys.exit(3)")
        )
        self.assertEqual(status, 3)
        self.assertIn("to stdout\n", text)
        self.assertIn("to stderr ✔\n", text)
        self.assertNotIn("\r", text)

    def test_a_command_that_succeeds_exits_zero(self):
        self.assertEqual(self.run_command(python("print('fine')")), (0, "fine\n"))

    def test_a_command_killed_by_a_signal_fails(self):
        status, _ = self.run_command(python("import os, signal; os.kill(os.getpid(), signal.SIGSEGV)"))
        self.assertEqual(status, 128 + 11)

    def test_the_command_writes_to_a_terminal(self):
        _, text = self.run_command(python("import sys; print(sys.stdout.isatty(), sys.stderr.isatty())"))
        self.assertEqual(text, "True True\n")

    def test_the_command_is_asked_for_plain_output(self):
        _, text = self.run_command(python("import os; print(os.environ['TERM'], os.environ['NO_COLOR'])"))
        self.assertEqual(text, "dumb 1\n")

    def test_output_is_passed_on_before_the_command_ends(self):
        # The command waits for a file that is only made once its first line has been seen.
        with tempfile.TemporaryDirectory() as folder:
            seen = pathlib.Path(folder) / "seen"

            class Out(io.StringIO):
                def write(self, text):
                    if "first" in text:
                        seen.touch()
                    return super().write(text)

            code = (
                "import os, sys, time\nprint('first')\n"
                f"while not os.path.exists({str(seen)!r}): time.sleep(0.05)\nprint('second')"
            )
            out = Out()
            status = runner.run(python(code), 20, folder, out=out)
        self.assertEqual((status, out.getvalue()), (0, "first\nsecond\n"))

    def test_a_hung_command_is_stopped_and_its_unfinished_tests_named(self):
        with tempfile.TemporaryDirectory() as folder:
            pids = pathlib.Path(folder) / "pids"
            started = time.monotonic()
            status, text = self.run_command(python(HANGS.replace("PIDS", repr(str(pids)))), limit=3)
            self.assertLess(time.monotonic() - started, 20)
            command, child, orphan = (int(pid) for pid in pids.read_text().split())
        self.assertEqual(status, runner.TIMED_OUT)
        self.assertIn("no newline\n::error::The tests did not finish within 3 seconds.\n", text)
        self.assertIn("Started and not finished (1):\n  hangs() (started ", text)
        self.assertNotIn("  fine()", text)
        # The runner has collected the command itself. The other two sleep for ten minutes, so
        # one that was not killed is still there after the wait.
        self.assertFalse(is_running(command), "the command is still running")
        self.assertTrue(ends_within(child, 10), "a process the command started is still running")
        self.assertTrue(ends_within(orphan, 10), "a process whose parent had gone is still running")

    def test_a_command_that_closes_its_output_and_hangs_is_still_stopped(self):
        started = time.monotonic()
        status, text = self.run_command(python("import os, time; os.close(1); os.close(2); time.sleep(600)"), limit=2)
        self.assertEqual(status, runner.TIMED_OUT)
        self.assertIn("did not finish within 2 seconds", text)
        self.assertLess(time.monotonic() - started, 20)

    def test_a_burst_of_output_just_before_the_exit_is_all_passed_on(self):
        code = "import sys; sys.stdout.write(''.join(f'line {n}\\n' for n in range(20000))); sys.exit(1)"
        status, text = self.run_command(python(code))
        self.assertEqual(status, 1)
        self.assertEqual(text.splitlines(), [f"line {n}" for n in range(20000)])

    def test_a_process_left_behind_does_not_hold_up_the_result(self):
        code = (
            "import subprocess, sys\n"
            "subprocess.Popen([sys.executable, '-c', 'import time; time.sleep(30)'])\nprint('done')"
        )
        started = time.monotonic()
        status, text = self.run_command(python(code))
        self.assertEqual((status, text), (0, "done\n"))
        self.assertLess(time.monotonic() - started, 15)

    def test_the_limit_must_be_positive(self):
        with contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
            runner.main(["--limit", "0", "--", "true"])


if __name__ == "__main__":
    unittest.main()
