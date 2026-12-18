#!/usr/bin/env python3
"""Fail if Package.resolved pins a package whose license is unknown or not GPL-3.0 compatible.

Each package's license is recorded by hand in scripts/dependency-licenses.json when the
dependency is added, so a reviewer looks at it once. GPL-2.0-only code cannot be combined
with GPL-3.0 and is never allowed.
"""

import json
import pathlib
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent


def main() -> int:
    config = json.loads((ROOT / "scripts" / "dependency-licenses.json").read_text())
    allowed = set(config["allowed"])
    recorded = config["packages"]

    resolved_path = ROOT / "Package.resolved"
    pins = json.loads(resolved_path.read_text()).get("pins", []) if resolved_path.exists() else []

    problems = []
    if not resolved_path.exists() and ".package(" in (ROOT / "Package.swift").read_text():
        problems.append("Package.swift declares dependencies but Package.resolved is not committed")
    for pin in pins:
        identity = pin["identity"]
        license_id = recorded.get(identity)
        if license_id is None:
            problems.append(f"{identity}: no license recorded in scripts/dependency-licenses.json")
        elif license_id not in allowed:
            problems.append(f"{identity}: {license_id} is not compatible with GPL-3.0")

    for identity in sorted(set(recorded) - {pin["identity"] for pin in pins}):
        problems.append(f"{identity}: recorded but no longer used; remove it")

    for problem in problems:
        print(f"::error::{problem}")
    print(f"Checked {len(pins)} pinned package(s).")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
