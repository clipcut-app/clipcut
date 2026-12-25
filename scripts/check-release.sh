#!/usr/bin/env bash
# Checks a ClipCut.dmg the way someone who downloads it meets it: the image and the app in
# it are signed with a Developer ID and notarized, both carry their ticket, and the app opens.
#
# Usage: scripts/check-release.sh path/to/ClipCut.dmg
set -euo pipefail
dmg="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"
cd "$(dirname "$0")/.."
scratch="$(mktemp -d)"
cleanup() {
    hdiutil detach -quiet "$scratch/image" 2>/dev/null || true
    rm -rf "$scratch"
}
trap cleanup EXIT

# The two fields are Apple's marks for a Developer ID and for its issuer.
developer_id='notarized and anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists'

codesign --verify --strict --verbose=2 --check-notarization -R="$developer_id" "$dmg"
xcrun stapler validate "$dmg"
# What macOS asks when a downloaded file is opened.
spctl --assess --type open --context context:primary-signature "$dmg"

mkdir "$scratch/image"
hdiutil attach -quiet -nobrowse -readonly -mountpoint "$scratch/image" "$dmg"
if [ "$(ls -A "$scratch/image")" != $'Applications\nClipCut.app' ] || [ "$(readlink "$scratch/image/Applications")" != /Applications ]; then
    echo "::error::The image must hold ClipCut.app and a link to Applications, nothing else."
    exit 1
fi
ditto "$scratch/image/ClipCut.app" "$scratch/ClipCut.app"
identifier="$(plutil -extract CFBundleIdentifier raw -o - App/Info.plist)"
codesign --verify --strict --verbose=2 --check-notarization \
    -R="identifier \"$identifier\" and $developer_id" "$scratch/ClipCut.app"
xcrun stapler validate "$scratch/ClipCut.app"
spctl --assess --type execute "$scratch/ClipCut.app"
scripts/check-app.sh "$scratch/ClipCut.app"
