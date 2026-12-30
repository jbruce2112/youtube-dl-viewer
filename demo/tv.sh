#!/bin/bash
# Apple TV app in one simulator, with a made-up library. Nothing plays, so nothing makes a sound.
# usage: tv.sh <source copy> <folder for the stop file>
set -euo pipefail
mkdir -p "$2"; SRC="$(cd "$1" && pwd)"; OUT="$(cd "$2" && pwd)"; HERE="$(cd "$(dirname "$0")" && pwd)"
if xcrun simctl list devices booted | grep -q Booted; then echo "A simulator is already running. Stopping here."; exit 1; fi
if curl -fsS http://127.0.0.1:8796/v1/health >/dev/null 2>&1; then echo "Port 8796 is in use. Stopping here."; exit 1; fi
python3 "$HERE/server.py" 8796 & SERVER=$!
UDID=""
trap 'kill $SERVER 2>/dev/null || true; if [[ -n "$UDID" ]]; then xcrun simctl shutdown $UDID || true; xcrun simctl delete $UDID || true; fi' EXIT
UDID="$(xcrun simctl create ytv-demo-tv "Apple TV 4K (4th generation)")"
xcodebuild -quiet -project "$SRC/tvos/YouTubeDLViewerTV.xcodeproj" -scheme YouTubeDLViewerTV -destination "id=$UDID" -derivedDataPath "$SRC/.derivedData/tvos" build
xcrun simctl bootstatus "$UDID" -b >/dev/null
xcrun simctl ui "$UDID" appearance dark || echo "Could not set dark mode from here."
echo "Appearance: $(xcrun simctl ui "$UDID" appearance || true)"
APP="$(find "$SRC/.derivedData/tvos/Build/Products" -maxdepth 2 -name '*.app' -not -name '*Runner*' | head -1)"
ID="$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$APP/Info.plist")"
xcrun simctl install "$UDID" "$APP"
open -a Simulator
rm -f "$OUT/stop"
xcrun simctl launch --terminate-running-process "$UDID" "$ID" -indexServerURL http://127.0.0.1:8796 -indexServerToken smoke-token
echo "The Apple TV app is open on simulator $UDID. Create the file $OUT/stop to close everything."
while [[ ! -e "$OUT/stop" ]]; do sleep 1; done
