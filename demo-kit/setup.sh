#!/bin/bash
# Fetches the thumbnails from YouTube and makes the silent still that stands in for the playing video.
set -euo pipefail
cd "$(dirname "$0")"; mkdir -p thumbs
python3 -c 'import json
for i, v in enumerate(json.load(open("real.json"))["videos"]): print(101 + i, v["id"])' | while read -r n id; do
  for q in maxresdefault sddefault hqdefault; do curl -fsS -o "thumbs/$n.jpg" "https://i.ytimg.com/vi/$id/$q.jpg" 2>/dev/null && break; done
  ffmpeg -nostdin -v error -y -i "thumbs/$n.jpg" -vf "crop=iw:iw*9/16,scale=1280:720" -q:v 2 "thumbs/$n.tmp.jpg" && mv "thumbs/$n.tmp.jpg" "thumbs/$n.jpg"
done
ffmpeg -nostdin -v error -y -loop 1 -framerate 10 -i thumbs/101.jpg -f lavfi -i anullsrc=r=48000:cl=stereo -t 306 -vf scale=1920:1080 \
  -c:v libx264 -preset veryfast -pix_fmt yuv420p -g 20 -c:a aac -b:a 32k -movflags +faststart clip.mp4
echo "$(ls thumbs | wc -l) thumbnails and the clip are ready"
