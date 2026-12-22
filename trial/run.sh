set -x
cd "$(dirname "$0")"
swiftc post.swift -o post; swiftc windows.swift -o windows
for mode in count tap; do
  app="$PWD/Probe-$mode.app"; id="test.clipcut.probe.$mode"
  mkdir -p "$app/Contents/MacOS"
  swiftc probe.swift -o "$app/Contents/MacOS/Probe"
  cat > "$app/Contents/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict><key>CFBundleIdentifier</key><string>$id</string><key>CFBundleExecutable</key><string>Probe</string><key>CFBundleName</key><string>Probe-$mode</string><key>CFBundlePackageType</key><string>APPL</string><key>LSUIElement</key><true/></dict></plist>
P
  codesign --force --sign - --identifier "$id" "$app"
  echo "=== $mode: windows before"; ./windows | sort > before.txt; cat before.txt
  open -n "$app" --args "$mode" "$PWD/$mode.txt"
  sleep 2; ./post; sleep 3
  echo "=== $mode: windows new while it runs"; ./windows | sort | comm -13 before.txt -
  sleep 5
  echo "=== $mode: result"; cat "$mode.txt"
  echo "=== $mode: TCC log"; log show --last 2m --info --debug --style compact --predicate "subsystem == 'com.apple.TCC' AND eventMessage CONTAINS '$id'" | cut -c1-400 | tail -25
done
