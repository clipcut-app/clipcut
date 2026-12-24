#!/usr/bin/env python3
"""Print the version in App/Info.plist, or fail if it can't be released.

A release takes its version from the file that was reviewed, never from someone starting
the release workflow. 0.0.0 marks a build that is not a release.
"""

import pathlib
import plistlib
import re
import sys

INFO = pathlib.Path(__file__).resolve().parent.parent / "App" / "Info.plist"
NUMBER = r"(?:0|[1-9][0-9]{0,3})"
VERSION = re.compile(rf"{NUMBER}\.{NUMBER}\.{NUMBER}")


def release_version(info: dict) -> str:
    version = info.get("CFBundleShortVersionString")
    if not isinstance(version, str) or not VERSION.fullmatch(version):
        raise ValueError(f"CFBundleShortVersionString must look like 1.2.3, found {version!r}")
    if version == "0.0.0":
        raise ValueError("App/Info.plist still says 0.0.0; set the version in a pull request first")
    # Updates are compared by CFBundleVersion, so it must grow with every release too.
    if info.get("CFBundleVersion") != version:
        raise ValueError(f"CFBundleVersion must be {version!r} too, found {info.get('CFBundleVersion')!r}")
    return version


def main() -> int:
    try:
        print(release_version(plistlib.loads(INFO.read_bytes())))
    except ValueError as error:
        print(f"::error::{error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
