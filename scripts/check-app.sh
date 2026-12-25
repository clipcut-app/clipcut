#!/usr/bin/env bash
# Checks a built ClipCut.app: valid signature, Hardened Runtime, the signed
# entitlements are exactly App/ClipCut.entitlements, the icon is compiled, the design
# fonts are bundled, the app launches to its recording toolbar and nothing else, and a
# second copy of it quits.
#
# Usage: scripts/check-app.sh [path/to/ClipCut.app]
set -euo pipefail
repo="$(cd "$(dirname "$0")/.." && pwd)"
# Resolve the argument before changing directory, so a relative path means the caller's.
app="$(cd "${1:-$repo/.build/app/ClipCut.app}" && pwd)"
cd "$repo"
scratch="$(mktemp -d)"
pid=""
cleanup() {
    if [ -n "$pid" ]; then kill "$pid" 2>/dev/null || true; fi
    rm -rf "$scratch"
}
trap cleanup EXIT

plutil -lint "$app/Contents/Info.plist"
codesign --verify --strict --verbose=2 "$app"

# Read codesign's output in full first: grep -q under pipefail could cut it off and fail.
signature="$(codesign --display --verbose=2 "$app" 2>&1)"
if ! grep -Eq '^CodeDirectory .*flags=0x[0-9a-f]+\([^)]*runtime' <<< "$signature"; then
    echo "::error::ClipCut.app is not signed with the Hardened Runtime."
    exit 1
fi
echo "Hardened Runtime is on."

codesign --display --entitlements - --xml "$app" > "$scratch/signed.plist" 2>/dev/null
python3 - "$scratch/signed.plist" App/ClipCut.entitlements <<'PY'
import plistlib, sys
signed, expected = (plistlib.load(open(path, "rb")) for path in sys.argv[1:])
if signed != expected:
    print(f"::error::Signed entitlements {signed} differ from App/ClipCut.entitlements {expected}")
    sys.exit(1)
print("Signed entitlements match App/ClipCut.entitlements.")
PY

for icon in Assets.car AppIcon.icns; do
    if [ ! -s "$app/Contents/Resources/$icon" ]; then
        echo "::error::ClipCut.app has no Contents/Resources/$icon."
        exit 1
    fi
done
xcrun assetutil --info "$app/Contents/Resources/Assets.car" > "$scratch/assets.json"
python3 - "$scratch/assets.json" <<'PY'
import json, sys
entries = json.load(open(sys.argv[1]))
if not any(isinstance(e, dict) and e.get("Name") == "AppIcon" for e in entries):
    print("::error::Assets.car has no AppIcon.")
    sys.exit(1)
PY
echo "App icon is compiled for macOS 26 and macOS 15."

# The files in App/Fonts must match the hashes recorded in its README.
hashes="$(grep -E '^[0-9a-f]{64}  [A-Za-z-]+\.(ttf|txt)$' App/Fonts/README.md)"
if [ "$(wc -l <<< "$hashes")" -ne 4 ] || ! (cd App/Fonts && shasum -a 256 -c - <<< "$hashes"); then
    echo "::error::App/Fonts does not match the SHA-256 hashes in App/Fonts/README.md."
    exit 1
fi
for file in SchibstedGrotesk-Variable.ttf MartianMono-Variable.ttf OFL-SchibstedGrotesk.txt OFL-MartianMono.txt; do
    bundled="$app/Contents/Resources/Fonts/$file"
    if [ -L "$bundled" ] || [ ! -f "$bundled" ] || ! cmp -s "$bundled" "App/Fonts/$file"; then
        echo "::error::ClipCut.app has no Contents/Resources/Fonts/$file matching App/Fonts/$file."
        exit 1
    fi
done
echo "Design fonts and their licenses are bundled."

"$app/Contents/MacOS/ClipCut" &
pid=$!

cat > "$scratch/windows.swift" <<'SWIFT'
import CoreGraphics
import Foundation

// Window owner and layer are readable without the Screen Recording permission. The
// toolbar floats on the floating layer; ordinary windows are on layer 0, and ClipCut opens
// none at launch.
let pid = Int(CommandLine.arguments[1])!
let toolbarLayer = Int(CGWindowLevelForKey(.floatingWindow))
func layers() -> [Int] {
    let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    return windows.compactMap { $0[kCGWindowOwnerPID as String] as? Int == pid ? $0[kCGWindowLayer as String] as? Int : nil }
}
for _ in 0..<20 where !layers().contains(toolbarLayer) {
    Thread.sleep(forTimeInterval: 0.5)
}
// A moment more for any window that opens after the toolbar.
Thread.sleep(forTimeInterval: 1)
let seen = layers()
if !seen.contains(toolbarLayer) { exit(1) }
if seen.contains(0) { exit(2) }
exit(0)
SWIFT

status=0
xcrun swift "$scratch/windows.swift" "$pid" || status=$?
if [ "$status" -eq 1 ]; then
    echo "::error::ClipCut launched but its toolbar did not appear within 10 seconds."
    exit 1
elif [ "$status" -eq 2 ]; then
    echo "::error::ClipCut opened a window at launch; it should show only its toolbar."
    exit 1
elif [ "$status" -ne 0 ]; then
    echo "::error::The window check itself failed (exit status $status)."
    exit 1
fi
if ! kill -0 "$pid" 2>/dev/null; then
    echo "::error::ClipCut quit after showing its toolbar."
    exit 1
fi
echo "ClipCut launched to its toolbar and no other window."

# macOS mixes up the recordings of two copies of an app, so a second one hands over to the
# first and quits. A copy in another folder counts too.
cp -R "$app" "$scratch/Other.app"
for other in "$app" "$scratch/Other.app"; do
    "$other/Contents/MacOS/ClipCut" &
    second=$!
    for _ in $(seq 1 40); do
        if ! kill -0 "$second" 2>/dev/null; then break; fi
        sleep 0.5
    done
    if kill -0 "$second" 2>/dev/null; then
        kill "$second" 2>/dev/null || true
        echo "::error::A second copy of ClipCut kept running beside the first."
        exit 1
    fi
    status=0
    wait "$second" || status=$?
    if [ "$status" -ne 0 ]; then
        echo "::error::A second copy of ClipCut ended with status $status instead of quitting."
        exit 1
    fi
    if ! kill -0 "$pid" 2>/dev/null; then
        echo "::error::The first copy of ClipCut quit when a second one was opened."
        exit 1
    fi
done
echo "A second copy of ClipCut quits and leaves the first running."

# A first copy that crashed leaves its process number behind. The next one opens all the same.
kill -9 "$pid"
wait "$pid" 2>/dev/null || true
"$app/Contents/MacOS/ClipCut" &
pid=$!
status=0
xcrun swift "$scratch/windows.swift" "$pid" || status=$?
if [ "$status" -ne 0 ]; then
    echo "::error::ClipCut did not open to its toolbar after a copy of it was killed (exit status $status)."
    exit 1
fi
echo "ClipCut opens after a copy of it was killed."
