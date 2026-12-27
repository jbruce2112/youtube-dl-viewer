#!/bin/bash
# Runs the iPhone UI tests against a throwaway index server and sample archive. It does not touch a real library.
# Needs ffmpeg, for clips and a thumbnail the app can really show.
set -euo pipefail
cd "$(dirname "$0")/.."

PORT="${TEST_INDEX_PORT:-8799}"
TOKEN="ui-test-token"
WORK="$(mktemp -d /tmp/ytv-ui-test.XXXXXX)"
ARCHIVE="$WORK/youtube-dl-viewer-sample"
SERVER_LOOP=""
cleanup() {
  [[ -n "$SERVER_LOOP" ]] && kill "$SERVER_LOOP" 2>/dev/null && wait "$SERVER_LOOP" 2>/dev/null || true
  rm -rf "$WORK"
}
trap cleanup EXIT

command -v ffmpeg >/dev/null || { echo "Install ffmpeg first."; exit 1; }
if curl -fsS "http://127.0.0.1:$PORT/v1/health" >/dev/null 2>&1; then
  echo "Port $PORT is in use. Set TEST_INDEX_PORT to another one."
  exit 1
fi

./scripts/make-sample-archive.sh "$ARCHIVE" >/dev/null
RICK="$ARCHIVE/Never Gonna Give You Up [dQw4w9WgXcQ]"
# The sound track is silent, because the simulator plays through the Mac's speakers.
clip() { ffmpeg -nostdin -loglevel error -y -f lavfi -i testsrc2=size=640x360:rate=24 -f lavfi -i anullsrc=r=48000:cl=stereo "$@"; }
H264=(-c:v libx264 -preset ultrafast -pix_fmt yuv420p -c:a aac -movflags +faststart)
clip -t 212 "${H264[@]}" "$RICK.mp4"
clip -t 120 "${H264[@]}" "$ARCHIVE/Lecture Notes.mp4"
clip -t 120 -c:v libvpx-vp9 -deadline realtime -cpu-used 8 -b:v 600k -pix_fmt yuv420p -c:a libopus "$ARCHIVE/Music/Live in Reykjavik [abcdefghijk].webm"
clip -t 120 -c:v libsvtav1 -preset 12 -pix_fmt yuv420p -c:a libopus "$ARCHIVE/AV1 Clip.mkv"
for kind in webm mp4; do
  ffmpeg -nostdin -loglevel error -y -i "$ARCHIVE/AV1 Clip.mkv" -c copy "$ARCHIVE/AV1 in $kind.$kind"
done
ffmpeg -nostdin -loglevel error -y -f lavfi -i testsrc2=size=1280x720 -frames:v 1 "$RICK.jpg"

swift build --product YouTubeDLIndexServer
SERVER="$(swift build --show-bin-path)/YouTubeDLIndexServer"
# macOS refuses the media drive and other machines to this server. Tests/TestGuard has the same rules.
RULES='(version 1)
(allow default)
(deny file* (subpath "/Volumes") (subpath "/System/Volumes/Data/Volumes"))
(deny network-outbound (remote ip "*:*"))
(allow network-outbound (remote ip "localhost:*"))'
# Runs the server, except while a test keeps the file "server-away" in the work folder.
(
  pid=""
  trap '[[ -n "$pid" ]] && kill "$pid" 2>/dev/null; exit 0' TERM
  while true; do
    if [[ -e "$WORK/server-away" ]]; then
      [[ -n "$pid" ]] && { kill "$pid"; wait "$pid" || true; } 2>/dev/null
      pid=""
    elif [[ -z "$pid" ]]; then
      env -u XAI_API_KEY \
        INDEX_CONFIG="$WORK/index-server.json" INDEX_DATA_ROOT="$WORK/data" INDEX_ARCHIVES="$ARCHIVE" \
        INDEX_LISTEN_HOST=127.0.0.1 INDEX_LISTEN_PORT="$PORT" INDEX_TOKEN="$TOKEN" \
        sandbox-exec -p "$RULES" "$SERVER" &
      pid=$!
    fi
    sleep 0.2
  done
) &
SERVER_LOOP=$!
for _ in {1..50}; do
  curl -fsS "http://127.0.0.1:$PORT/v1/health" >/dev/null 2>&1 && break
  sleep 0.2
done

TEST_RUNNER_INDEX_WORK="$WORK" TEST_RUNNER_INDEX_ARCHIVE="$ARCHIVE" \
TEST_RUNNER_INDEX_URL="http://127.0.0.1:$PORT" TEST_RUNNER_INDEX_TOKEN="$TOKEN" xcodebuild \
  -project ios/YouTubeDLViewer.xcodeproj \
  -scheme YouTubeDLViewer \
  -destination "${TEST_DESTINATION:-platform=iOS Simulator,name=iPhone 17,OS=27.3}" \
  -derivedDataPath .derivedData/ios \
  test "$@"
