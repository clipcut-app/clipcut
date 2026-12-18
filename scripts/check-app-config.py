#!/usr/bin/env python3
"""Fail if the app's entitlements or Info.plist ask for more than SECURITY.md says.

SECURITY.md holds the one list of entitlements in an ```entitlements block. The
entitlements file must grant exactly those keys, each set to true, so an entitlement
cannot be added or removed without changing SECURITY.md in the same pull request.

The Info.plist must not carry any *UsageDescription key: ClipCut never asks for the
microphone, camera or anything else that needs one. Screen Recording and Input
Monitoring have no usage-description key on macOS.
"""

import pathlib
import plistlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent

REQUIRED_INFO = {
    "CFBundleExecutable": "ClipCut",
    "CFBundlePackageType": "APPL",
    "LSMinimumSystemVersion": "15.0",
}

BLOCK = re.compile(r"^```entitlements[ \t]*\n(.*?)^```", re.MULTILINE | re.DOTALL)


def documented_entitlements(security: pathlib.Path) -> tuple[set[str] | None, list[str]]:
    blocks = BLOCK.findall(security.read_text())
    if len(blocks) != 1:
        return None, [f"{security.name} must have exactly one ```entitlements block, found {len(blocks)}"]
    return {line.strip() for line in blocks[0].splitlines() if line.strip()}, []


def problems(security: pathlib.Path, entitlements_path: pathlib.Path, info_path: pathlib.Path) -> list[str]:
    found = []

    documented, errors = documented_entitlements(security)
    found += errors
    entitlements = plistlib.loads(entitlements_path.read_bytes())
    if not isinstance(entitlements, dict):
        return found + [f"{entitlements_path.name} is not a dictionary"]
    for key, value in sorted(entitlements.items()):
        if value is not True:
            found.append(f"{key} must be set to true; anything else needs a different review")
    if documented is not None:
        for key in sorted(set(entitlements) - documented):
            found.append(f"{key} is granted but not listed in {security.name}")
        for key in sorted(documented - set(entitlements)):
            found.append(f"{key} is listed in {security.name} but not granted")

    info = plistlib.loads(info_path.read_bytes())
    for key, expected in REQUIRED_INFO.items():
        if info.get(key) != expected:
            found.append(f"Info.plist {key} must be {expected!r}, found {info.get(key)!r}")
    if not info.get("CFBundleIdentifier"):
        found.append("Info.plist CFBundleIdentifier is missing")
    for key in sorted(k for k in info if k.endswith("UsageDescription")):
        found.append(f"Info.plist {key}: ClipCut does not ask for this permission")

    return found


def main() -> int:
    found = problems(ROOT / "SECURITY.md", ROOT / "App" / "ClipCut.entitlements", ROOT / "App" / "Info.plist")
    for problem in found:
        print(f"::error::{problem}")
    if not found:
        print("Entitlements match SECURITY.md and Info.plist asks for nothing extra.")
    return 1 if found else 0


if __name__ == "__main__":
    sys.exit(main())
