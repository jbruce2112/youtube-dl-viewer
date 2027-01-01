#!/bin/bash
# iPhone app in one simulator. The clip never plays here, so nothing makes a sound.
# usage: iphone.sh <source copy> <folder for pictures>
set -euo pipefail
mkdir -p "$2"; SRC="$(cd "$1" && pwd)"; OUT="$(cd "$2" && pwd)"; HERE="$(cd "$(dirname "$0")" && pwd)"
if xcrun simctl list devices booted | grep -q Booted; then echo "A simulator is already running. Stopping here."; exit 1; fi
python3 "$HERE/server.py" 8796 & SERVER=$!
UDID="$(xcrun simctl create ytv-demo "iPhone 17 Pro")"
trap 'kill $SERVER 2>/dev/null || true; xcrun simctl shutdown $UDID || true; xcrun simctl delete $UDID || true' EXIT
xcodebuild -quiet -project "$SRC/ios/YouTubeDLViewer.xcodeproj" -scheme YouTubeDLViewer -destination "id=$UDID" -derivedDataPath "$SRC/.derivedData/ios" build
xcrun simctl bootstatus "$UDID" -b >/dev/null
xcrun simctl ui "$UDID" appearance dark
xcrun simctl status_bar "$UDID" override --time 9:41 --batteryState charged --batteryLevel 100 --wifiBars 3 --cellularBars 4
APP="$(find "$SRC/.derivedData/ios/Build/Products" -maxdepth 2 -name '*.app' -not -name '*Runner*' | head -1)"
ID="$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$APP/Info.plist")"
xcrun simctl install "$UDID" "$APP"
show() {
  xcrun simctl launch --terminate-running-process "$UDID" "$ID" -indexServerURL http://127.0.0.1:8796 -indexServerToken smoke-token -demoDetail "$1" >/dev/null
}
open -b com.apple.dt.Devices  # Xcode 27.3 has Device Hub instead of Simulator
show NO
echo "The library is open in dark mode. Create the file $OUT/next to show a video's page, and $OUT/stop to close everything."
rm -f "$OUT/next" "$OUT/stop"
while [[ ! -e "$OUT/stop" ]]; do
  if [[ -e "$OUT/next" ]]; then rm "$OUT/next"; show YES; echo "The video's page is open."; fi
  sleep 1
done
