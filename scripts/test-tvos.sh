#!/bin/bash
# Runs the Apple TV UI tests, with the same throwaway server and sample archive as the iPhone's.
set -euo pipefail
export TEST_PROJECT=tvos/YouTubeDLViewerTV.xcodeproj TEST_SCHEME=YouTubeDLViewerTV TEST_BUILD=.derivedData/tvos
export TEST_DESTINATION="${TEST_DESTINATION:-platform=tvOS Simulator,name=Apple TV 4K (4th generation)}"
exec "$(dirname "$0")/test-ios.sh" "$@"
