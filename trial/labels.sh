#!/usr/bin/env bash
set -uo pipefail
d=$(mktemp -d); cp trial/page.html "$d"
xcrun swiftc -O -parse-as-library -swift-version 5 trial/labels.swift -o "$d/labels" || exit 1
sw_vers; "$d/labels" make "$d" || exit 1
system_profiler SPDisplaysDataType | grep -iE "resolution|color|colour" || true
mkdir -p kept; cp "$d"/*.mp4 "$d/reference.png" kept/
for name in reference.png rec709.mp4 srgb.mp4; do
  echo "== $name in its Apple app"
  app="QuickTime Player"; [ "$name" = reference.png ] && app="Preview"
  open -a "$app" "$d/$name"; sleep 12
  "$d/labels" window "$d" "$app" "$app, $name"
  pkill -x "$app"; sleep 3
done
echo "== Safari"; open -a Safari "$d/page.html"; sleep 15; "$d/labels" page "$d" Safari; pkill -x Safari
for app in "Google Chrome" "Microsoft Edge"; do
  [ -d "/Applications/$app.app" ] || { echo "no $app"; continue; }
  echo "== $app"; defaults read "/Applications/$app.app/Contents/Info" CFBundleShortVersionString
  "/Applications/$app.app/Contents/MacOS/$app" --no-first-run --no-default-browser-check --use-mock-keychain \
    --user-data-dir="$d/$app" --window-size=1200,700 "file://$d/page.html" >/dev/null 2>&1 &
  pid=$!; sleep 15; "$d/labels" page "$d" "$app"; kill $pid; sleep 2
done
if [ -d /Applications/Firefox.app ]; then
  echo "== Firefox"; mkdir -p "$d/ff"; echo 'user_pref("browser.aboutwelcome.enabled", false); user_pref("browser.shell.checkDefaultBrowser", false); user_pref("termsofuse.bypassNotification", true); user_pref("datareporting.policy.dataSubmissionEnabled", false);' > "$d/ff/user.js"
  /Applications/Firefox.app/Contents/MacOS/firefox --profile "$d/ff" --new-window "file://$d/page.html" >/dev/null 2>&1 &
  pid=$!; sleep 20; "$d/labels" page "$d" Firefox; kill $pid
fi
exit 0
