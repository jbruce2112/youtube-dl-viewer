#!/bin/bash
# Builds the iPhone and iPad app for the iOS 27.3 simulator.
set -euo pipefail
cd "$(dirname "$0")/.."
exec xcodebuild \
    -project ios/YouTubeDLViewer.xcodeproj \
    -scheme YouTubeDLViewer \
    -destination 'platform=iOS Simulator,name=iPhone 17,OS=27.3' \
    -derivedDataPath .derivedData/ios \
    build
