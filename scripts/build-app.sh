#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG="debug"
if [[ "${1:-}" == "release" || "${1:-}" == "--release" ]]; then
  CONFIG="release"
fi

swift build -c "$CONFIG" --product YouTubeDLViewer
BIN_DIR="$(swift build -c "$CONFIG" --product YouTubeDLViewer --show-bin-path)"

APP="dist/YouTube DL Viewer.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/YouTubeDLViewer" "$APP/Contents/MacOS/YouTubeDLViewer"
cp "App/Info.plist" "$APP/Contents/Info.plist"
chmod +x "$APP/Contents/MacOS/YouTubeDLViewer"
codesign --force --sign - "$APP"
echo "Built $APP ($CONFIG)"
