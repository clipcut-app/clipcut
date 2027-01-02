#!/usr/bin/env python3
"""Fail if the app's entitlements, Info.plist or code ask for more than SECURITY.md says.

SECURITY.md holds the one list of entitlements in an ```entitlements block. The
entitlements file must grant exactly those keys, each set to true, so an entitlement
cannot be added or removed without changing SECURITY.md in the same pull request.

The Info.plist must not carry any *UsageDescription key: Syml never asks for the
microphone, camera or anything else that needs one. Screen Recording has no
usage-description key on macOS.

No code under Sources may name an API that needs Input Monitoring or Accessibility, or
one that tells which keys are pressed or how often. macOS asks for Input Monitoring with
a prompt about receiving keystrokes, even for an event tap that only hears the mouse.

The app icon is App/AppIcon.icon, an Icon Composer file that build-app.sh compiles
with actool. Every layer it names must be in its Assets folder, and nothing else may be.
None of it may be a link, and a layer may not refer to another file.
"""

import json
import pathlib
import plistlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent

REQUIRED_INFO = {
    "CFBundleExecutable": "Syml",
    # actool writes Assets.car (macOS 26) and AppIcon.icns (macOS 15) under this name.
    "CFBundleIconFile": "AppIcon",
    "CFBundleIconName": "AppIcon",
    "CFBundlePackageType": "APPL",
    "LSMinimumSystemVersion": "15.0",
    # Without it macOS 26 offers codes from messages in every text field. Syml has no use for
    # them, and the window macOS makes for them can end the app as an editor closes.
    "NSAutoFillRequiresTextContentTypeForOneTimeCodeOnMac": True,
}

# Event taps, HID access, posting events to other apps, other apps' accessibility elements,
# and the state and time of key presses, modifier keys included. Matched anywhere in a line,
# comments too.
PERMISSION_APIS = re.compile(
    r"tapCreate|CGEventTap|(?:CG)?(?:Request|Preflight)(?:Listen|Post)EventAccess"
    r"|IOHID\w*|AXIsProcessTrusted|AXUIElement|AXObserver|CGEventPost|\bpostToPid\b|\.post\(\s*tap:"
    r"|\b(?:CGEventSourceK|k)eyState\b|(?:CGEventSourceS|\bs)econdsSinceLastEventType\b"
    r"|\b(?:CGEventSourceF|f)lagsState\b|\bGetKeys\b|\bGetCurrentKeyModifiers\b|\bGetEventMonitorTarget\b"
)
# A global monitor hears other apps, and macOS counts their events, keys included. So each
# stays in the one file whose tests check that it asks for no key events, as this one call.
ONE_CALL_FILE = "SymlCapture/PointerListener.swift"
ONE_CALLS = {
    re.compile("addGlobalMonitorForEvents"): "addGlobalMonitorForEvents(matching: Self.eventsOfInterest)",
    re.compile("counterForEventType", re.IGNORECASE): (
        "for (button, type) in Self.countedPresses {\n"
        "            counts[button] = CGEventSource.counterForEventType(.combinedSessionState, eventType: type)"
    ),
}
CODE_SUFFIXES = {".swift", ".m", ".mm", ".c", ".cc", ".cpp", ".h", ".hpp"}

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
        found.append(f"Info.plist {key}: Syml does not ask for this permission")

    return found


# Ways for an SVG to refer to something else, a file on the build machine included, or
# to spell one so that this can't see it. The layers are plain shapes and need none of them.
SVG_REFERENCES = re.compile(r"href|url\s*\(|@import|<!|<\?|&|\\|\x00", re.IGNORECASE)


def icon_object(pairs: list[tuple[str, object]]) -> dict:
    """An object of icon.json, refused if it could name an image that is not checked."""
    names = [name for name, _ in pairs]
    for name in names:
        if names.count(name) > 1:
            raise ValueError(f"{name} is there twice")
        if name.startswith("image-name") and name != "image-name":
            raise ValueError(f"{name} is not checked, and the icon has no variants")
    return dict(pairs)


def icon_problems(bundle: pathlib.Path) -> list[str]:
    # actool follows a link on the machine that builds a release, and would put whatever it
    # points at into the app.
    found = []
    assets = bundle / "Assets"
    for path in sorted([bundle, *bundle.rglob("*")]):
        name = path.relative_to(bundle.parent).as_posix()
        if path.is_symlink():
            found.append(f"{name} is a link")
        elif path in (bundle, assets):
            if not path.is_dir():
                found.append(f"{name} is not a folder")
        elif not path.is_file():
            found.append(f"{name} is not a regular file")
        # Finder leaves dot files, which git ignores.
        elif path.parent == bundle and path.name != "icon.json" and not path.name.startswith("."):
            found.append(f"{name} does not belong in an icon")
    if found:
        return found

    try:
        icon = json.loads((bundle / "icon.json").read_text(), object_pairs_hook=icon_object)
    except (OSError, ValueError) as error:
        return [f"{bundle.name}/icon.json cannot be read: {error}"]
    try:
        names = [layer.get("image-name") for group in icon.get("groups", []) for layer in group.get("layers", [])]
    except (AttributeError, TypeError):
        return [f"{bundle.name}/icon.json does not have the shape of an icon"]
    if not names:
        return [f"{bundle.name}/icon.json has no layers"]
    present = {path.name for path in assets.iterdir()} if assets.is_dir() else set()
    for name in names:
        if not isinstance(name, str) or "/" in name or name not in present:
            found.append(f"{bundle.name}/icon.json names {name!r}, which is not in {bundle.name}/Assets")
        elif not name.endswith(".svg"):
            found.append(f"{bundle.name}/Assets/{name} must be an SVG")
        else:
            try:
                reference = SVG_REFERENCES.search((assets / name).read_text(encoding="utf-8"))
            except ValueError:
                found.append(f"{bundle.name}/Assets/{name} is not UTF-8")
            else:
                if reference:
                    found.append(f"{bundle.name}/Assets/{name} has {reference.group()!r}; layers are plain shapes")
    for name in sorted(present - {name for name in names if isinstance(name, str)}):
        if not name.startswith("."):
            found.append(f"{bundle.name}/Assets/{name} is not used by icon.json")
    return found


def permission_problems(sources: pathlib.Path) -> list[str]:
    files = sorted(path for path in sources.rglob("*") if path.suffix in CODE_SUFFIXES)
    if not files:
        return [f"no source files found in {sources}"]
    found = []
    for path in files:
        name = path.relative_to(sources).as_posix()
        text = path.read_text()
        # A call split over lines, as in .post(\n tap:, is found too.
        lines = {text.count("\n", 0, match.start()) + 1: match.group() for match in PERMISSION_APIS.finditer(text)}
        for line, api in lines.items():
            found.append(f"{name}:{line}: {' '.join(api.split())} needs Input Monitoring or Accessibility, or reads keys")
        for api, call in ONE_CALLS.items():
            uses = len(api.findall(text))
            if uses and name != ONE_CALL_FILE:
                found.append(f"{name}: {api.pattern} belongs in {ONE_CALL_FILE}")
            elif uses != text.count(call):
                found.append(f"{name}: every {api.pattern} must be {' '.join(call.split())}")
    return found


def main() -> int:
    found = problems(ROOT / "SECURITY.md", ROOT / "App" / "Syml.entitlements", ROOT / "App" / "Info.plist")
    found += icon_problems(ROOT / "App" / "AppIcon.icon")
    found += permission_problems(ROOT / "Sources")
    for problem in found:
        print(f"::error::{problem}")
    if not found:
        print(
            "Entitlements match SECURITY.md, Info.plist and the code ask for nothing extra "
            "and the icon is complete."
        )
    return 1 if found else 0


if __name__ == "__main__":
    sys.exit(main())
