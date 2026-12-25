#!/usr/bin/env python3
"""Print and collect macOS crash reports written by the test process during a CI run.

Usage: show-crash-reports.py MARKER OUT_DIR

Looks for reports from ClipCutPackageTests or swiftpm-testing-helper that are newer than the
MARKER file, waiting up to a minute for them, copies them to OUT_DIR and prints the crashing
thread of each. Always exits 0: it runs after a failed test step and must not change the
job's result.
"""

import json
import pathlib
import shutil
import sys
import time

PROCESSES = ("ClipCutPackageTests", "swiftpm-testing-helper")
REPORT_DIRS = (
    pathlib.Path.home() / "Library/Logs/DiagnosticReports",
    pathlib.Path("/Library/Logs/DiagnosticReports"),
)
MAX_FRAMES = 60
# ReportCrash writes the report a few seconds after the process dies.
WAIT_SECONDS = 60


def find_reports(dirs, since):
    """Reports from the test processes, modified after `since` (seconds since the epoch)."""
    found = []
    for directory in dirs:
        try:
            paths = sorted(directory.iterdir()) if directory.is_dir() else []
        except OSError as error:
            print(f"Could not list {directory}: {error}")
            continue
        for path in paths:
            if not path.name.startswith(PROCESSES) or path.suffix not in (".ips", ".crash"):
                continue
            try:
                if path.is_file() and not path.is_symlink() and path.stat().st_mtime > since:
                    found.append(path)
            except OSError as error:
                print(f"Could not read {path}: {error}")
    return found


def summarize(text):
    """The exception and crashing thread of an .ips report, or the raw text of any other."""
    _, _, body = text.partition("\n")
    try:
        report = json.loads(body)
        threads = report["threads"]
    except (ValueError, KeyError, TypeError):
        return text[:20000]
    images = report.get("usedImages", [])
    lines = []
    exception = report.get("exception", {})
    lines.append(
        "Exception: "
        + " ".join(str(exception.get(k, "")) for k in ("type", "signal", "subtype")).strip()
    )
    for key in ("asi", "crashInfo"):
        if key in report:
            lines.append(f"{key}: {json.dumps(report[key])[:2000]}")
    index = report.get("faultingThread", 0)
    if not isinstance(index, int) or not 0 <= index < len(threads):
        index = 0
    thread = threads[index] if threads else {}
    name = " ".join(str(thread.get(k, "")) for k in ("name", "queue")).strip()
    lines.append(f"Crashed thread {index} {name}".rstrip())
    for number, frame in enumerate(thread.get("frames", [])[:MAX_FRAMES]):
        image_index = frame.get("imageIndex", -1)
        image = "?"
        if isinstance(image_index, int) and 0 <= image_index < len(images):
            image = images[image_index].get("name", "?")
        symbol = frame.get("symbol") or hex(frame.get("imageOffset", 0))
        offset = frame.get("symbolLocation", 0)
        lines.append(f"{number:3} {image:32} {symbol} + {offset}")
    return "\n".join(lines)


def main(argv):
    if len(argv) != 3:
        print(__doc__)
        return 0
    marker, out_dir = pathlib.Path(argv[1]), pathlib.Path(argv[2])
    since = marker.stat().st_mtime if marker.exists() else 0
    deadline = time.monotonic() + WAIT_SECONDS
    reports = find_reports(REPORT_DIRS, since)
    while not reports and time.monotonic() < deadline:
        time.sleep(2)
        reports = find_reports(REPORT_DIRS, since)
    if not reports:
        print("No crash reports from the test process. Newest reports:")
        for directory in REPORT_DIRS:
            try:
                if directory.is_dir():
                    newest = sorted(directory.iterdir(), key=lambda p: p.stat().st_mtime)[-5:]
                    for path in newest:
                        print(f"  {path}")
            except OSError as error:
                print(f"  Could not list {directory}: {error}")
        return 0
    out_dir.mkdir(parents=True, exist_ok=True)
    for path in reports:
        try:
            shutil.copy2(path, out_dir / path.name)
            text = path.read_text(errors="replace")
        except OSError as error:
            print(f"Could not read {path}: {error}")
            continue
        print(f"::group::{path.name}")
        print(summarize(text))
        print("::endgroup::")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
