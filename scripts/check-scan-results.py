#!/usr/bin/env python3
"""Fails when CodeQL found something. Its own steps pass whatever they find.

Usage: check-scan-results.py <folder with the .sarif files>

The log of a run is public, so this prints how many findings there are and where a
maintainer can read them, and never what they are.
"""

import json
import os
import pathlib
import sys
import urllib.parse

# Findings that are wrong: (rule, file) and why. Everything else the rule finds still fails.
FALSE_ALARMS = {}


def is_false_alarm(finding):
    """Whether every place of a finding is a known false alarm of its rule."""
    files = [place["physicalLocation"]["artifactLocation"]["uri"] for place in finding["locations"]]
    return bool(files) and all((finding["ruleId"], file) in FALSE_ALARMS for file in files)


def count_findings(folder):
    """The number of findings, or a ValueError when the folder doesn't hold a finished scan."""
    if not folder:
        raise ValueError("no folder was given")  # An empty path would mean the current folder.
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
            findings += sum(1 for finding in run["results"] if not is_false_alarm(finding))
    return findings


def where():
    """Where a maintainer finds the results. The queue deletes its branch when a check fails, so
    the scan's id is there too."""
    query = urllib.parse.urlencode({"query": f"is:open ref:{os.environ.get('GITHUB_REF', '')}"})
    page = f"https://github.com/{os.environ.get('GITHUB_REPOSITORY', '')}/security/code-scanning?{query}"
    return f"{page} (scan {os.environ.get('SARIF_ID') or 'unknown'})"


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
            f"::error::CodeQL findings: {findings}. Maintainers can read them at {where()}. "
            "CONTRIBUTING.md says what to do."
        )
        return 1
    print("CodeQL found nothing.")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
