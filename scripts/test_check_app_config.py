"""Tests for check-app-config.py. Run with: python3 -m unittest discover -s scripts -p 'test_*.py'"""

import importlib.util
import json
import pathlib
import plistlib
import tempfile
import unittest

SCRIPT = pathlib.Path(__file__).resolve().parent / "check-app-config.py"
spec = importlib.util.spec_from_file_location("check_app_config", SCRIPT)
check = importlib.util.module_from_spec(spec)
spec.loader.exec_module(check)

SECURITY = """# Security

```entitlements
com.apple.security.app-sandbox
com.apple.security.files.user-selected.read-write
```
"""

ENTITLEMENTS = {
    "com.apple.security.app-sandbox": True,
    "com.apple.security.files.user-selected.read-write": True,
}

INFO = {
    "CFBundleExecutable": "Syml",
    "CFBundleIdentifier": "io.github.syml-app.Syml",
    "CFBundleIconFile": "AppIcon",
    "CFBundleIconName": "AppIcon",
    "CFBundlePackageType": "APPL",
    "LSMinimumSystemVersion": "15.0",
    "NSAutoFillRequiresTextContentTypeForOneTimeCodeOnMac": True,
}

ICON = {
    "groups": [
        {"layers": [{"image-name": "ground.svg", "name": "ground"}]},
        {"layers": [{"image-name": "film.svg", "name": "film"}, {"image-name": "cut.svg", "name": "cut"}]},
    ],
    "supported-platforms": {"squares": "shared"},
}


class CheckAppConfigTests(unittest.TestCase):
    def run_check(self, security=SECURITY, entitlements=None, info=None):
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            (root / "SECURITY.md").write_text(security)
            (root / "e.plist").write_bytes(plistlib.dumps(ENTITLEMENTS if entitlements is None else entitlements))
            (root / "i.plist").write_bytes(plistlib.dumps(INFO if info is None else info))
            return check.problems(root / "SECURITY.md", root / "e.plist", root / "i.plist")

    def test_matching_files_pass(self):
        self.assertEqual(self.run_check(), [])

    def test_recordings_from_before_the_new_name_still_open(self):
        info = plistlib.loads((SCRIPT.parent.parent / "App" / "Info.plist").read_bytes())
        tags = info["UTExportedTypeDeclarations"][0]["UTTypeTagSpecification"]
        # The first is the one new recordings get.
        self.assertEqual(tags["public.filename-extension"], ["syml", "clipcut"])

    def test_entitlement_missing_from_security_fails(self):
        extra = dict(ENTITLEMENTS, **{"com.apple.security.device.audio-input": True})
        self.assertTrue(any("audio-input" in p for p in self.run_check(entitlements=extra)))

    def test_entitlement_listed_but_not_granted_fails(self):
        fewer = {"com.apple.security.app-sandbox": True}
        self.assertTrue(any("user-selected" in p for p in self.run_check(entitlements=fewer)))

    def test_entitlement_with_non_true_value_fails(self):
        changed = dict(ENTITLEMENTS, **{"com.apple.security.app-sandbox": False})
        self.assertTrue(any("app-sandbox" in p for p in self.run_check(entitlements=changed)))

    def test_security_without_block_fails(self):
        self.assertTrue(any("entitlements" in p for p in self.run_check(security="# Security\n")))

    def test_security_with_two_blocks_fails(self):
        self.assertTrue(self.run_check(security=SECURITY + SECURITY))

    def test_usage_description_fails(self):
        info = dict(INFO, NSMicrophoneUsageDescription="Record your voice")
        self.assertTrue(any("NSMicrophoneUsageDescription" in p for p in self.run_check(info=info)))

    def test_wrong_minimum_system_version_fails(self):
        info = dict(INFO, LSMinimumSystemVersion="14.0")
        self.assertTrue(any("LSMinimumSystemVersion" in p for p in self.run_check(info=info)))

    def test_missing_icon_name_fails(self):
        info = {k: v for k, v in INFO.items() if k != "CFBundleIconName"}
        self.assertTrue(any("CFBundleIconName" in p for p in self.run_check(info=info)))

    def test_missing_icon_file_fails(self):
        info = {k: v for k, v in INFO.items() if k != "CFBundleIconFile"}
        self.assertTrue(any("CFBundleIconFile" in p for p in self.run_check(info=info)))

    def test_codes_offered_in_every_field_fail(self):
        key = "NSAutoFillRequiresTextContentTypeForOneTimeCodeOnMac"
        for info in [{k: v for k, v in INFO.items() if k != key}, dict(INFO, **{key: False})]:
            self.assertTrue(any(key in p for p in self.run_check(info=info)))


class CheckIconTests(unittest.TestCase):
    def run_check(self, icon=ICON, assets=("ground.svg", "film.svg", "cut.svg"), raw=None, change=None):
        with tempfile.TemporaryDirectory() as tmp:
            bundle = pathlib.Path(tmp) / "AppIcon.icon"
            (bundle / "Assets").mkdir(parents=True)
            for name in assets:
                (bundle / "Assets" / name).write_text("<svg xmlns='http://www.w3.org/2000/svg'/>")
            (bundle / "icon.json").write_text(raw if raw is not None else json.dumps(icon))
            if change:
                change(bundle)
            return check.icon_problems(bundle)

    def test_complete_icon_passes(self):
        self.assertEqual(self.run_check(), [])

    def test_missing_layer_image_fails(self):
        self.assertTrue(any("cut.svg" in p for p in self.run_check(assets=("ground.svg", "film.svg"))))

    def test_unused_asset_fails(self):
        self.assertTrue(any("extra.svg" in p for p in self.run_check(assets=("ground.svg", "film.svg", "cut.svg", "extra.svg"))))

    def test_finder_files_pass(self):
        def finder(bundle):
            (bundle / ".DS_Store").write_text("")
            (bundle / "Assets" / ".DS_Store").write_text("")

        self.assertEqual(self.run_check(change=finder), [])

    def test_icon_json_of_another_shape_fails(self):
        layers = [[], "ground.svg", {"image-name": ["ground.svg"]}, {"image-name": {}}, {"image-name": None}, {}]
        shapes = [[], "icon", 1, None, {"groups": {}}, {"groups": None}, {"groups": [1]}, {"groups": [{"layers": 1}]}]
        shapes += [{"groups": [{"layers": [layer]}]} for layer in layers]
        for shape in shapes:
            with self.subTest(shape):
                self.assertTrue(self.run_check(raw=json.dumps(shape)))

    def test_image_names_in_other_places_fail(self):
        layer = {"image-name": "ground.svg", "image-name-specializations": [{"appearance": "dark", "value": "/etc/hosts"}]}
        variant = {"groups": [{"layers": [layer]}]}
        self.assertTrue(any("image-name-specializations" in p for p in self.run_check(icon=variant, assets=("ground.svg",))))
        twice = '{"groups": [{"layers": [{"image-name": "/etc/hosts", "image-name": "ground.svg"}]}]}'
        self.assertTrue(any("twice" in p for p in self.run_check(raw=twice, assets=("ground.svg",))))

    def test_layers_that_are_not_plain_shapes_fail(self):
        for text in (
            '<svg><image HREF="/etc/hosts"/></svg>',
            '<svg><use xlink:href="other.svg#a"/></svg>',
            '<svg><rect fill="url(other.svg#a)"/></svg>',
            '<svg><rect fill="&#117;rl(other.svg#a)"/></svg>',
            '<svg><rect style="fill: u\\72l(other.svg#a)"/></svg>',
            '<svg><style>@import "x.css"</style></svg>',
            '<!DOCTYPE svg SYSTEM "/etc/hosts"><svg/>',
            '<?xml version="1.0"?><svg/>',
            "<svg/>".encode("utf-16"),
            '<svg><image href="/etc/hosts"/></svg>'.encode("utf-16-le"),
        ):
            data = text if isinstance(text, bytes) else text.encode()
            with self.subTest(text):
                found = self.run_check(change=lambda bundle: (bundle / "Assets" / "cut.svg").write_bytes(data))
                self.assertEqual(len(found), 1, found)
        icon = {"groups": [{"layers": [{"image-name": "a.png"}]}]}
        self.assertTrue(self.run_check(icon=icon, assets=("a.png",)))

    def test_only_regular_files_in_known_places_pass(self):
        def link(bundle):
            (bundle / "Assets" / "cut.svg").unlink()
            (bundle / "Assets" / "cut.svg").symlink_to("/etc/hosts")

        def folder(bundle):
            (bundle / "Assets" / "cut.svg").unlink()
            (bundle / "Assets" / "cut.svg").mkdir()

        def linked_assets(bundle):
            (bundle / "Assets").rename(bundle.parent / "Elsewhere")
            (bundle / "Assets").symlink_to(bundle.parent / "Elsewhere")

        def linked_json(bundle):
            (bundle / "icon.json").rename(bundle.parent / "icon.json")
            (bundle / "icon.json").symlink_to(bundle.parent / "icon.json")

        def stray_file(bundle):
            (bundle / "notes.txt").write_text("")

        for change in (link, folder, linked_assets, linked_json, stray_file):
            with self.subTest(change.__name__):
                self.assertTrue(self.run_check(change=change))

    def test_icon_without_layers_fails(self):
        self.assertTrue(self.run_check(icon={"groups": []}, assets=()))

    def test_invalid_json_fails(self):
        self.assertTrue(any("icon.json" in p for p in self.run_check(raw="{")))

    def test_layer_outside_assets_fails(self):
        icon = {"groups": [{"layers": [{"image-name": "../icon.json", "name": "x"}]}]}
        self.assertTrue(self.run_check(icon=icon, assets=()))


class CheckPermissionApisTests(unittest.TestCase):
    def run_check(self, files):
        with tempfile.TemporaryDirectory() as tmp:
            sources = pathlib.Path(tmp)
            for name, text in files.items():
                (sources / name).parent.mkdir(parents=True, exist_ok=True)
                (sources / name).write_text(text)
            return check.permission_problems(sources)

    def test_code_without_them_passes(self):
        self.assertEqual(
            self.run_check(
                {
                    "SymlCapture/PointerListener.swift": "NSEvent.addGlobalMonitorForEvents(matching: Self.eventsOfInterest) {}",
                    "SymlApp/Keys.swift": "NSEvent.addLocalMonitorForEvents(matching: .keyDown) { $0 }",
                    "SymlApp/Post.swift": "NotificationCenter.default.post(name: .done, object: nil)",
                }
            ),
            [],
        )

    def test_each_api_fails_with_its_line(self):
        for call in (
            "CGEvent.tapCreate(tap: .cgSessionEventTap)",
            "CGEvent.tapCreateForPid(pid: 1)",
            "CGEventTapCreate(kCGSessionEventTap)",
            "CGRequestListenEventAccess()",
            "CGPreflightListenEventAccess()",
            "CGRequestPostEventAccess()",
            "IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)",
            "IOHIDManagerCreate(nil, 0)",
            "AXIsProcessTrustedWithOptions(nil)",
            "AXUIElementCreateSystemWide()",
            "event.post(tap: .cghidEventTap)",
            "event.postToPid(1)",
            "CGEventSource.keyState(.combinedSessionState, key: 0)",
            "CGEventSourceKeyState(kCGEventSourceStateHIDSystemState, 0)",
            "CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .keyDown)",
            "CGEventSourceSecondsSinceLastEventType(kCGEventSourceStateHIDSystemState, kCGEventKeyDown)",
            "GetKeys(&map)",
            "GetEventMonitorTarget()",
            "CGEventSource.flagsState(.hidSystemState)",
            "CGEventSourceFlagsState(kCGEventSourceStateHIDSystemState)",
            "GetCurrentKeyModifiers()",
        ):
            with self.subTest(call):
                found = self.run_check({"SymlApp/A.swift": f"import AppKit\nlet a = {call}\n"})
                self.assertEqual(len(found), 1, found)
                self.assertIn("SymlApp/A.swift:2:", found[0])

    def test_other_languages_are_read(self):
        self.assertTrue(self.run_check({"Shim/tap.m": "CGEventTapCreate();"}))

    def test_a_global_monitor_elsewhere_fails(self):
        self.assertTrue(self.run_check({"SymlApp/A.swift": "NSEvent.addGlobalMonitorForEvents(matching: .any) {}"}))

    def test_a_global_monitor_with_another_mask_fails(self):
        good = "NSEvent.addGlobalMonitorForEvents(matching: Self.eventsOfInterest) {}\n"
        keys = "NSEvent.addGlobalMonitorForEvents(matching: .keyDown) {}\n"
        self.assertTrue(self.run_check({"SymlCapture/PointerListener.swift": good + keys}))

    def test_a_count_of_other_events_fails(self):
        good = (
            "        for (button, type) in Self.countedPresses {\n"
            "            counts[button] = CGEventSource.counterForEventType(.combinedSessionState, eventType: type)\n"
        )
        keys = "CGEventSource.counterForEventType(.combinedSessionState, eventType: .keyDown)\n"
        listener = "SymlCapture/PointerListener.swift"
        self.assertEqual(self.run_check({listener: good}), [])
        self.assertTrue(self.run_check({listener: good + keys}))
        self.assertTrue(self.run_check({listener: good.replace("Self.countedPresses", "countedPresses")}))
        self.assertTrue(self.run_check({"SymlApp/A.swift": good}))
        self.assertTrue(self.run_check({"Shim/a.c": "CGEventSourceCounterForEventType(0, kCGEventKeyDown);"}))

    def test_no_sources_fails(self):
        self.assertTrue(self.run_check({}))


if __name__ == "__main__":
    unittest.main()
