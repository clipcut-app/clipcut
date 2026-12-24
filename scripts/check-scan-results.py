#!/usr/bin/env python3
"""Fails when CodeQL found something. Its own steps pass whatever they find.

Usage: check-scan-results.py <folder with the .sarif files>

The log of a run is public, so this prints how many findings there are and never which.
"""

import json
import pathlib
import sys


def count_findings(folder):
    """The number of findings, or a ValueError when the folder doesn't hold a finished scan."""
    files = sorted(pathlib.Path(folder).glob("*.sarif"))
    if not files:
        raise ValueError("there is no results file")
    findings = 0
    for file in files:
        runs = json.loads(file.read_text(encoding="utf-8"))["runs"]
        if not runs:
            raise ValueError("a results file holds no scan")
        for run in runs:
            # A scan that found nothing has an empty list. One without a list didn't look.
            if not isinstance(run["results"], list):
                raise ValueError("a scan has no list of results")
            findings += len(run["results"])
    return findings


def main(arguments):
    if len(arguments) != 1:
        print(__doc__, file=sys.stderr)
        return 2
    try:
        findings = count_findings(arguments[0])
    except (OSError, ValueError, KeyError, TypeError, AttributeError) as error:
        # Only the kind of error: its text could quote the file.
        reason = error if type(error) is ValueError else type(error).__name__
        print(f"::error::Could not read what CodeQL found: {reason}.")
        return 1
    if findings:
        print(
            f"::error::CodeQL findings: {findings}. Maintainers can read them under Security, "
            "Code scanning, with this run's branch chosen. See CONTRIBUTING.md."
        )
        return 1
    print("CodeQL found nothing.")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
