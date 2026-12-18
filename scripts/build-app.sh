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
mkdir -p "$app/Contents/MacOS"
cp App/Info.plist "$app/Contents/Info.plist"
cp "$bin_dir/ClipCutApp" "$app/Contents/MacOS/ClipCut"

timestamp=--timestamp
if [ "$identity" = "-" ]; then timestamp=--timestamp=none; fi
codesign --force --sign "$identity" "$timestamp" --options runtime \
    --entitlements App/ClipCut.entitlements "$app"
codesign --verify --strict "$app"

echo "Built $app"
