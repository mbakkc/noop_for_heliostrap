#!/bin/bash
# Runs the app on sample data in a simulator and photographs each screen into build/screenshots.
set -euo pipefail
id=$(xcrun simctl list devices available -j | python3 -c '
import json, sys
phones = [d for r, ds in json.load(sys.stdin)["devices"].items() if "iOS" in r for d in ds if d["name"].startswith("iPhone 16")]
print(phones[0]["udid"])')
xcrun simctl boot "$id" &
xcodebuild -project HelioNoop.xcodeproj -scheme HelioNoop -configuration Debug \
  -destination "id=$id" -derivedDataPath build/simulator CODE_SIGNING_ALLOWED=NO build | grep -E "error:|BUILD"
xcrun simctl bootstatus "$id"
xcrun simctl install "$id" build/simulator/Build/Products/Debug-iphonesimulator/HelioNoop.app
xcrun simctl status_bar "$id" override --time 9:41 --batteryLevel 100 --batteryState charged || true
mkdir -p build/screenshots
shoot() {
  local name=$1; shift
  xcrun simctl launch --terminate-running-process "$id" app.helionoop.ios "$@"
  sleep 8
  xcrun simctl io "$id" screenshot "build/screenshots/$name.png"
  # The app must still be running: a crash would otherwise look like a home-screen picture.
  xcrun simctl spawn "$id" launchctl list | grep -q app.helionoop.ios
}
shoot welcome
for tab in today sleep effort trends more; do shoot "$tab" -mode sample -tab "$tab"; done
for screen in live breathe intervals alarms strap settings; do shoot "$screen" -mode sample -tab more -screen "$screen"; done
