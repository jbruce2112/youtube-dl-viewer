#!/bin/bash
# Mac app: throwaway build, throwaway settings, made-up server on this machine only.
# usage: mac.sh <source copy> <folder for pictures>
set -euo pipefail
mkdir -p "$2"; SRC="$(cd "$1" && pwd)"; OUT="$(cd "$2" && pwd)"; HERE="$(cd "$(dirname "$0")" && pwd)"
HOME_DEMO="$(mktemp -d /tmp/ytv-demo-home.XXXXXX)"
python3 "$HERE/server.py" 8797 & SERVER=$!
APP=""
trap 'kill $SERVER $APP 2>/dev/null || true' EXIT
(cd "$SRC" && ./scripts/build-app.sh debug | tail -2)
CFFIXED_USER_HOME="$HOME_DEMO" "$SRC/dist/YouTube DL Viewer.app/Contents/MacOS/YouTubeDLViewer" \
  -indexServerURL http://127.0.0.1:8797 -indexServerToken smoke-token -libraryLayout grid \
  -NSRequiresAquaSystemAppearance YES -inlinePlayerHeight 340 -ApplePersistenceIgnoreState YES & APP=$!
sleep 16
ID="$(swift "$HERE/windowid.swift" "$APP")"
screencapture -x -o -l "$ID" "$OUT/mac.png"
sips -g pixelWidth -g pixelHeight "$OUT/mac.png"
