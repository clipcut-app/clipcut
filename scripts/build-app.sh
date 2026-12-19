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

# The design fonts and their licenses, unchanged. The app registers them for its own
# process from here; see App/Fonts/README.md.
mkdir -p "$app/Contents/Resources/Fonts"
for file in SchibstedGrotesk-Variable.ttf MartianMono-Variable.ttf OFL-SchibstedGrotesk.txt OFL-MartianMono.txt; do
    cp "App/Fonts/$file" "$app/Contents/Resources/Fonts/$file"
done

timestamp=--timestamp
if [ "$identity" = "-" ]; then timestamp=--timestamp=none; fi
codesign --force --sign "$identity" "$timestamp" --options runtime \
    --entitlements App/ClipCut.entitlements "$app"
codesign --verify --strict "$app"

echo "Built $app"
