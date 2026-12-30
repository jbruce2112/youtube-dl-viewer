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
for kind in mkv mp4; do
  ffmpeg -nostdin -loglevel error -y -i "$ARCHIVE/Music/Live in Reykjavik [abcdefghijk].webm" -c copy "$ARCHIVE/VP9 in $kind.$kind"
done
clip -t 60 -c:v libvpx-vp9 -deadline realtime -cpu-used 8 -b:v 600k -pix_fmt yuv420p10le -c:a libopus "$ARCHIVE/VP9 10 bit.mkv"
ffmpeg -nostdin -loglevel error -y -f lavfi -i testsrc2=size=1280x720 -frames:v 1 "$RICK.jpg"
# An audio track and no picture.
ffmpeg -nostdin -loglevel error -y -f lavfi -i anullsrc=r=48000:cl=stereo -t 30 -c:a aac "$ARCHIVE/Radio Hour.mp4"
printf 'not a video\n' > "$ARCHIVE/Broken File.mp4"
# Old dates put these two last, so the other cards stay clear of the mini player.
touch -t 200001010000 "$ARCHIVE/Radio Hour.mp4" "$ARCHIVE/Broken File.mp4"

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
        INDEX_LISTEN_HOST=127.0.0.1 INDEX_LISTEN_PORT="$PORT" INDEX_TOKEN="$TOKEN" INDEX_YTDLP=off \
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

api() {
  local method="$1" path="$2"
  shift 2
  curl -fsS -X "$method" -H "Authorization: Bearer $TOKEN" -H "Content-Type: application/json" \
    "http://127.0.0.1:$PORT/v1/libraries$path" "$@"
}
DATABASE="$(curl -fsS -H "Authorization: Bearer $TOKEN" "http://127.0.0.1:$PORT/v1/catalog" | python3 -c 'import json, sys; print(json.load(sys.stdin)["libraries"][0]["database"])')"
api POST "/$DATABASE/rescan" -d '{"includeSubfolders": true}' >/dev/null
for _ in {1..100}; do
  sleep 0.2
  api GET "/$DATABASE/rescan" | grep -Eq '"running" ?: ?true' || break
done

# Made-up comments for one video.
api PUT "/$DATABASE/comments" -d '{
  "youtubeID": "dQw4w9WgXcQ", "title": "Never Gonna Give You Up", "channel": "Rick Astley",
  "webpageURL": "https://www.youtube.com/watch?v=dQw4w9WgXcQ",
  "comments": [
    {"id": "a", "author": "Test Viewer", "text": "A made-up comment for the test.", "likeCount": 1200, "publishedAt": 1600000000},
    {"id": "b", "author": "", "text": "Another one, with no name and no date.", "likeCount": 1}
  ]}' >/dev/null

# Only the xAI job writes subjects, and this server has no key. This is the throwaway database.
# The one from macOS, because the one in the Android SDK has no fts5, which the search index needs.
/usr/bin/sqlite3 -cmd ".timeout 5000" "$WORK/data/libraries/$DATABASE" "
  INSERT INTO video_tag (video_id, tag, display, source)
  SELECT id, 'test footage', 'Test Footage', 'model' FROM videos
  WHERE filename LIKE 'Never Gonna%' OR filename LIKE 'Lecture%' OR filename LIKE 'Live in%';"

TEST_RUNNER_INDEX_WORK="$WORK" TEST_RUNNER_INDEX_ARCHIVE="$ARCHIVE" \
TEST_RUNNER_INDEX_URL="http://127.0.0.1:$PORT" TEST_RUNNER_INDEX_TOKEN="$TOKEN" xcodebuild \
  -project "${TEST_PROJECT:-ios/YouTubeDLViewer.xcodeproj}" \
  -scheme "${TEST_SCHEME:-YouTubeDLViewer}" \
  -destination "${TEST_DESTINATION:-platform=iOS Simulator,name=iPhone 17,OS=27.3}" \
  -derivedDataPath "${TEST_BUILD:-.derivedData/ios}" \
  test "$@"
