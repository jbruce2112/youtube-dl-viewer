#!/bin/bash
# Builds a tiny fake archive so the app can be tried before pointing it at a media server.
set -euo pipefail
ROOT="${1:-/tmp/youtube-dl-viewer-sample}"
rm -rf "$ROOT"
mkdir -p "$ROOT/Music"

cat > "$ROOT/Never Gonna Give You Up [dQw4w9WgXcQ].info.json" <<'JSON'
{
  "id": "dQw4w9WgXcQ",
  "title": "Never Gonna Give You Up",
  "description": "The official video for Rick Astley. A sample sidecar for metadata search.",
  "uploader": "Rick Astley",
  "channel": "Rick Astley",
  "upload_date": "20091025",
  "duration": 212,
  "webpage_url": "https://www.youtube.com/watch?v=dQw4w9WgXcQ",
  "extractor_key": "Youtube",
  "tags": ["rickroll", "music video"],
  "categories": ["Music"],
  "view_count": 1500000000,
  "playlist_title": "80s Hits"
}
JSON

printf 'sample video bytes\n' > "$ROOT/Never Gonna Give You Up [dQw4w9WgXcQ].mp4"
printf 'A plain description sidecar about quantum bananas and archival notes.\n' > "$ROOT/Lecture Notes.description"
printf 'sample video bytes\n' > "$ROOT/Lecture Notes.mp4"
printf 'sample video bytes\n' > "$ROOT/Music/Live in Reykjavik [abcdefghijk].webm"

cat > "$ROOT/Music/Live in Reykjavik [abcdefghijk].info.json" <<'JSON'
{
  "id": "abcdefghijk",
  "title": "Björk — Live in Reykjavik",
  "description": "A concert recording filed under the Music folder.",
  "channel": "Björk",
  "upload_date": "20190601",
  "duration": 5400,
  "extractor_key": "Youtube",
  "tags": ["concert", "live"]
}
JSON

echo "Sample archive: $ROOT"
echo "Open it with: open \"dist/YouTube DL Viewer.app\" --args --library \"$ROOT\""
