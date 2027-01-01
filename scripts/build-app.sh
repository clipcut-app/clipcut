#!/usr/bin/env bash
# Builds .build/app/ClipCut.app from the Swift package and signs it with the
# Hardened Runtime and the entitlements in App/ClipCut.entitlements.
#
# Usage: scripts/build-app.sh [release|debug]
# CODESIGN_IDENTITY picks the signing identity. The default, "-", signs ad hoc,
# which is enough to run the app on the machine that built it.
set -euo pipefail
cd "$(dirname "$0")/.."

configuration="${1:-release}"
case "$configuration" in
    release | debug) ;;
    *) echo "usage: $0 [release|debug]" >&2; exit 64 ;;
esac
identity="${CODESIGN_IDENTITY:--}"

swift build --configuration "$configuration" --product ClipCutApp
bin_dir="$(swift build --configuration "$configuration" --show-bin-path)"

app=".build/app/ClipCut.app"
code_hash() { codesign --display --verbose=2 "$1" 2>&1 | sed -n 's/^CDHash=//p'; }
last_hash="$(code_hash "$app" || true)"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp App/Info.plist "$app/Contents/Info.plist"
cp "$bin_dir/ClipCutApp" "$app/Contents/MacOS/ClipCut"

# Compiles the Icon Composer file into Assets.car for macOS 26 and AppIcon.icns for
# macOS 15. Needs Xcode 26 or later.
icon_plist="$(mktemp)"
trap 'rm -f "$icon_plist"' EXIT
xcrun actool App/AppIcon.icon --compile "$app/Contents/Resources" \
    --platform macosx --minimum-deployment-target 15.0 --app-icon AppIcon \
    --output-partial-info-plist "$icon_plist" --output-format human-readable-text \
    --errors --warnings

# The design fonts and their licenses, unchanged. The app reads the fonts from here
# and nowhere else; see App/Fonts/README.md.
mkdir -p "$app/Contents/Resources/Fonts"
for file in SchibstedGrotesk-Variable.ttf MartianMono-Variable.ttf OFL-SchibstedGrotesk.txt OFL-MartianMono.txt; do
    cp "App/Fonts/$file" "$app/Contents/Resources/Fonts/$file"
done

timestamp=--timestamp
if [ "$identity" = "-" ]; then timestamp=--timestamp=none; fi
codesign --force --sign "$identity" "$timestamp" --options runtime \
    --entitlements App/ClipCut.entitlements "$app"
codesign --verify --strict "$app"

# macOS gives Screen Recording access to one ad hoc build only. Left alone, the switch in
# System Settings stays on for the last build, this one gets no access, and macOS asks again
# each time it looks. Forgetting that access lets macOS ask about this build once.
if [ "$identity" = "-" ] && [ "$(code_hash "$app")" != "$last_hash" ]; then
    # Fails when macOS has never seen ClipCut, and then there is nothing to forget.
    tccutil reset ScreenCapture "$(plutil -extract CFBundleIdentifier raw App/Info.plist)" > /dev/null 2>&1 || true
fi

echo "Built $app"
