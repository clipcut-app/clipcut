#!/usr/bin/env python3
"""Run two builds of the benchmarks in turn and fail if the new one is slower.

Usage: compare-benchmarks.py [--before BINARY] --after BINARY [--rounds N]
                             [--limit PERCENT] [--save FILE]

Hosted machines differ from one another and slow down for minutes at a time, so a number
from last night says little. Both builds run here, one after the other in each round, and the
best round of each counts: other work on the machine can only make a round slower. Without
--before it only measures.

Each build saves a recording it made itself, because an older one may not open a newer format.
"""

import argparse
import json
import pathlib
import subprocess
import sys
import tempfile


def run(binary, *arguments):
    return subprocess.run([binary, *arguments], check=True, stdout=subprocess.PIPE, text=True, timeout=600).stdout


def measure(binary, package):
    """One round: the numbers `binary` prints for each benchmark."""
    numbers = {}
    for arguments in (["export", package], ["preview"]):
        numbers.update(json.loads(run(binary, *arguments).splitlines()[-1]))
    return numbers


def best(rounds):
    return {name: min(numbers[name] for numbers in rounds) for name in rounds[0]} if rounds else {}


def slower(before, after, limit):
    """The measurements that got worse by more than `limit` percent."""
    return [name for name in after if name in before and after[name] > before[name] * (1 + limit / 100)]


def missing(before, after):
    """The measurements the new build no longer makes."""
    return sorted(set(before) - set(after))


def main(argv):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--before")
    parser.add_argument("--after", required=True)
    parser.add_argument("--rounds", type=int, default=5)
    parser.add_argument("--limit", type=float, default=10)
    parser.add_argument("--save", type=pathlib.Path)
    options = parser.parse_args(argv)
    if options.rounds < 1:
        parser.error("--rounds must be at least 1")

    rounds = {"before": [], "after": []}
    with tempfile.TemporaryDirectory() as folder:
        take_turns(options, rounds, pathlib.Path(folder))
    if options.save:
        options.save.write_text(json.dumps(rounds, indent=2) + "\n")
    return judge(best(rounds["before"]), best(rounds["after"]), options.limit)


def take_turns(options, rounds, folder):
    """Fills `rounds` with what each build measures."""
    builds = {side: getattr(options, side) for side in rounds if getattr(options, side)}
    for side, binary in builds.items():
        run(binary, "record", str(folder / f"{side}.clipcut"))
    for number in range(options.rounds):
        # Taking turns at going first, so neither always gets the warmer machine.
        for side in sorted(builds, reverse=number % 2 == 0):
            rounds[side].append(measure(builds[side], str(folder / f"{side}.clipcut")))
            print(f"Round {number + 1}, {side}: {json.dumps(rounds[side][-1])}", flush=True)


def judge(before, after, limit):
    """Prints the comparison. Returns the exit status."""
    for name in sorted(after):
        if before.get(name):
            change = (after[name] / before[name] - 1) * 100
            print(f"{name}: {before[name]:.2f} before, {after[name]:.2f} after, {change:+.1f}%")
        else:
            print(f"{name}: {after[name]:.2f}, nothing to compare with")
    found = slower(before, after, limit)
    for name in found:
        print(f"::error::{name} went from {before[name]:.2f} to {after[name]:.2f}, more than {limit:g}%.")
    gone = missing(before, after)
    for name in gone:
        print(f"::error::{name} is no longer measured.")
    return 1 if found or gone else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
