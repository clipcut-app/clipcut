#!/usr/bin/env python3
"""Tells whether a cancelled macOS job may start again, from GitHub's list of the run's jobs.

Usage: mac-stopped.py <jobs.json> <job name>

Succeeds only when the Mac gave no answer about the code: no Mac took the job, or the Mac
stopped answering before the tests began. GitHub then never hears how the step it was in
ended. A Mac that still worked when the job passed its limit reports every step, so a slow
build, a failure or a hanging test never gets a second try. Neither does a Mac that stops
while the tests run: a test could have failed by then, and the log is lost.
"""

import json
import pathlib
import sys

# The step in ci.yml right before the tests.
TESTS_BEGIN = "Mark the start of the tests"


def verdict(answer: object, name: str) -> tuple[bool, str]:
    """Whether the job may start again, and why."""
    jobs = [job for job in answer["jobs"] if job["name"] == name]
    if len(jobs) != 1:
        return False, f"{len(jobs)} jobs are named {name!r}"
    job = jobs[0]
    if (job["status"], job["conclusion"]) != ("completed", "cancelled"):
        return False, f"the job is {job['status']} and ended as {job['conclusion']}"
    steps = job["steps"]
    if not steps:
        return True, "no Mac took the job"
    for step in steps:
        if step["conclusion"] not in ("success", "skipped", None):
            return False, f"{step['name']!r} ended as {step['conclusion']}"
        if step["name"] == TESTS_BEGIN and step["status"] != "pending":
            return False, "the tests may have begun"
    stopped = [step["name"] for step in steps if step["status"] == "in_progress"]
    if len(stopped) != 1:
        return False, "every step that began has ended"
    return True, f"the Mac stopped answering in {stopped[0]!r}"


def main() -> int:
    path, name = sys.argv[1:]
    again, reason = verdict(json.loads(pathlib.Path(path).read_text()), name)
    print(f"{'A second try starts' if again else 'No second try'}: {reason}.")
    return 0 if again else 1


if __name__ == "__main__":
    sys.exit(main())
