#!/usr/bin/env python3
"""Run a test command, print its output as it is written, and stop it if it hangs.

Usage: run-tests.py --limit SECONDS [--keep DIR] -- COMMAND [ARG...]

The command writes to a pseudo-terminal, so it flushes every line and the log of a hung run
ends where the run did. When the limit passes, the tests that had started and not finished
are listed, each test process is sampled (macOS), the processes are killed and the exit
status is 124. A command that succeeds without the line that ends a passing test run was cut
short: the tests are listed the same way and the exit status is 125. Otherwise the exit
status is the command's own.
"""

import argparse
import codecs
import os
import pathlib
import pty
import queue
import re
import select
import shutil
import signal
import subprocess
import sys
import threading
import time

TIMED_OUT = 124
CUT_SHORT = 125
ANSI = re.compile(r"\x1b\[[0-9;?]*[ -/]*[@-~]")
# Swift Testing: "◇ Test name() started." and "✔ Test name() passed after 0.1 seconds.".
# A test with arguments ends as "Test name(_:) with 3 test cases passed after ...".
# XCTest's "Test Case '-[A.B c]' started." lines end another way and are left out.
EVENT = re.compile(
    r"(?<![\w.])Test (?!(?:[Cc]ase|run) )(.+?)(?: with \d+ test cases?)? "
    r"(started\.|passed after |failed after )"
)
# "✔ Test run with 40 tests in 3 suites passed after 11.6 seconds.", printed once every test
# has finished.
RUN_STARTED = re.compile(r"(?<![\w.])Test run started\.")
RUN_PASSED = re.compile(r"(?<![\w.])Test run with \d+ tests? (?:in \d+ suites? )?passed after ")
# Processes worth sampling, by the start of their name. `ps` cuts long names short.
TEST_PROCESSES = ("swiftpm-testing", "xctest", "ClipCutPackageTe")
MAX_SAMPLE_LINES = 700
# Sampling must leave the step time to kill the processes and exit before its own limit.
SAMPLING_SECONDS = 120
MAX_SAMPLED = 4
MAX_LISTED = 300


class Tracker:
    """Which tests have started and not finished, and whether the run has, read from the output."""

    def __init__(self):
        self.running = {}
        self.has_passed = False

    def feed(self, line, now):
        line = ANSI.sub("", line)
        if RUN_STARTED.search(line):
            self.has_passed = False
        if RUN_PASSED.search(line):
            self.has_passed = True
        for name, what in EVENT.findall(line):
            if what == "started.":
                self.running.setdefault(name, []).append(now)
            elif self.running.get(name):
                self.running[name].pop(0)
                if not self.running[name]:
                    del self.running[name]

    def unfinished(self):
        """(start time, name) of each test still running, oldest first."""
        return sorted((start, name) for name, starts in self.running.items() for start in starts)


def descendants(root):
    """(pid, process group, name) of every process below `root`, parents before children."""
    listing = subprocess.run(
        ["ps", "-axo", "pid=,ppid=,pgid=,comm="], capture_output=True, text=True, check=False
    ).stdout
    children = {}
    for row in listing.splitlines():
        fields = row.split(None, 3)
        if len(fields) == 4 and all(field.isdigit() for field in fields[:3]):
            children.setdefault(int(fields[1]), []).append((int(fields[0]), int(fields[2]), fields[3]))
    found, queue = [], [root]
    while queue:
        for pid, group, name in children.get(queue.pop(0), []):
            found.append((pid, group, name))
            queue.append(pid)
    return found


def sample(pid, name, keep, deadline):
    """Print where each thread of a process is, from the macOS `sample` tool.

    Gives up at `deadline`, a time on the monotonic clock.
    """
    if not shutil.which("sample"):
        return
    report = pathlib.Path(keep) / f"sample-{pid}.txt"
    try:
        report.parent.mkdir(parents=True, exist_ok=True)
        # A test process signed by Apple can only be sampled as root.
        for prefix in ([], ["sudo", "-n"]):
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                print(f"No time left to sample {name} ({pid}).", flush=True)
                return
            subprocess.run(
                [*prefix, "sample", str(pid), "2", "-mayDie", "-file", str(report)],
                stdin=subprocess.DEVNULL,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                timeout=min(60, remaining),
                check=False,
            )
            if report.is_file():
                break
        lines = report.read_text(errors="replace").splitlines()
    except (OSError, subprocess.SubprocessError) as error:
        print(f"Could not sample {name} ({pid}): {error}", flush=True)
        return
    # The call graph of every thread comes first; the lists after it repeat it.
    end = next((i for i, line in enumerate(lines) if line.startswith("Total number in stack")), len(lines))
    shown = lines[: min(end, MAX_SAMPLE_LINES)]
    print(f"::group::Sample of {name} ({pid})", flush=True)
    print("\n".join(shown))
    if len(shown) < end:
        print(f"... {end - len(shown)} more lines in {report.name}")
    print("::endgroup::", flush=True)


def kill_tree(process):
    """Kills the command and everything below it.

    SwiftPM starts the test process in a process group of its own, so the processes are found
    through their parents. Killing each one's group as well reaches a process whose parent
    has already gone, as long as it stayed in a group with one that is still listed.
    """
    below = descendants(process.pid)
    for pid, _, _ in reversed(below):
        try:
            os.kill(pid, signal.SIGKILL)
        except OSError:
            pass
    # The command leads its own session, so no group here holds this script.
    for group in {process.pid} | {group for _, group, _ in below}:
        try:
            os.killpg(group, signal.SIGKILL)
        except OSError:
            pass
    process.wait()


def list_unfinished(tracker, now):
    unfinished = tracker.unfinished()
    print(f"Started and not finished ({len(unfinished)}):")
    for start, name in unfinished[:MAX_LISTED]:
        print(f"  {name} (started {now - start:.0f} s ago)")
    if len(unfinished) > MAX_LISTED:
        print(f"  ... and {len(unfinished) - MAX_LISTED} more")
    sys.stdout.flush()


def report_hang(process, tracker, limit, keep, now):
    print(f"::error::The tests did not finish within {limit} seconds.", flush=True)
    list_unfinished(tracker, now)
    below = [(pid, os.path.basename(name)) for pid, _, name in descendants(process.pid)]
    chosen = [(pid, name) for pid, name in below if name.startswith(TEST_PROCESSES)]
    deadline = time.monotonic() + SAMPLING_SECONDS
    for pid, name in (chosen or below)[:MAX_SAMPLED]:
        sample(pid, name, keep, deadline)


def checked(status, tracker):
    """The exit status to end with, once the command has ended with `status`.

    A test process can exit with 0 in the middle of a run, for example when a test stops its
    main run loop. Only a success is looked at, so this never hides a failure.
    """
    if status != 0 or tracker.has_passed:
        return status
    print("::error::The test command succeeded, but its test run did not reach the end.", flush=True)
    list_unfinished(tracker, time.monotonic())
    return CUT_SHORT


class Timed:
    """TEMPORARY: writes to `out`, here or on a thread, and adds up how long writes take."""

    def __init__(self, out):
        self.out, self.spent, self.longest, self.slow = out, 0, 0, 0
        self.queue = queue.SimpleQueue() if os.environ.get("TRIAL_THREADED") else None
        if self.queue:
            self.thread = threading.Thread(target=self.drain, daemon=True)
            self.thread.start()

    def drain(self):
        while (text := self.queue.get()) is not None:
            self.put(text)

    def put(self, text):
        start = time.monotonic()
        self.out.write(text)
        self.out.flush()
        took = time.monotonic() - start
        self.spent += took
        self.longest = max(self.longest, took)
        self.slow += took > 0.05

    def write(self, text):
        self.queue.put(text) if self.queue else self.put(text)

    def flush(self):
        pass

    def report(self):
        if self.queue:
            self.queue.put(None)
            self.thread.join(60)
        print(f"TRIAL writes: {self.spent:.1f} s, longest {self.longest:.2f} s, {self.slow} over 0.05 s", flush=True)


def run(command, limit, keep, out=sys.stdout, tracker=None):
    out = Timed(out)
    try:
        return run_timed(command, limit, keep, out, tracker)
    finally:
        out.report()


def run_timed(command, limit, keep, out=sys.stdout, tracker=None):
    """Runs the command and returns its exit status, or 124 if it was stopped at the limit."""
    tracker = tracker or Tracker()
    primary, secondary = pty.openpty()
    # A terminal makes the command flush each line. These two keep colours and redrawn
    # progress lines out of the log all the same.
    environment = {**os.environ, "TERM": "dumb", "NO_COLOR": "1"}
    process = subprocess.Popen(
        command,
        stdin=subprocess.DEVNULL,
        stdout=secondary,
        stderr=secondary,
        start_new_session=True,
        env=environment,
    )

    def stop(number, _frame):
        kill_tree(process)
        sys.exit(128 + number)

    previous = {number: signal.signal(number, stop) for number in (signal.SIGTERM, signal.SIGINT)}
    decoder = codecs.getincrementaldecoder("utf-8")("replace")
    pending = ""
    deadline = time.monotonic() + limit
    exited_at = None
    readable = True
    # This script keeps its own end of the terminal open until it has read everything:
    # macOS throws away unread output when the last writer closes. So the output never
    # reads as ended, and the loop stops on the command's exit or on the limit.
    try:
        while True:
            now = time.monotonic()
            if exited_at is None and process.poll() is not None:
                exited_at = now
            if exited_at is None and now >= deadline:
                out.write(pending + ("\n" if pending else ""))
                out.flush()
                report_hang(process, tracker, limit, keep, now)
                kill_tree(process)
                return TIMED_OUT
            # A process the command left behind may go on writing after it exits.
            if exited_at is not None and now - exited_at > 5:
                break
            if not readable:
                if exited_at is not None:
                    break
                time.sleep(0.2)
                continue
            if not select.select([primary], [], [], 0.5 if exited_at is None else 0.1)[0]:
                if exited_at is not None:
                    break
                continue
            try:
                data = os.read(primary, 65536)
            except OSError:
                data = b""
            if not data:
                readable = False
                continue
            pending += decoder.decode(data)
            *lines, pending = pending.split("\n")
            for line in lines:
                line = line.rstrip("\r")
                tracker.feed(line, time.monotonic())
                out.write(line + "\n")
            out.flush()
        tracker.feed(pending, time.monotonic())
        out.write(pending + ("\n" if pending else ""))
        out.flush()
        status = process.wait()
        return status if status >= 0 else 128 - status
    finally:
        os.close(secondary)
        os.close(primary)
        for number, handler in previous.items():
            signal.signal(number, handler)


def main(argv):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--limit", type=int, required=True, help="seconds the command may run")
    parser.add_argument("--keep", default="test-samples", help="folder for the full process samples")
    parser.add_argument("command", nargs="+", help="the test command, after --")
    arguments = parser.parse_args(argv)
    if arguments.limit <= 0:
        parser.error("--limit must be more than 0")
    tracker = Tracker()
    return checked(run(arguments.command, arguments.limit, arguments.keep, tracker=tracker), tracker)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
