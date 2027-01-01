"""setup.sh for Windows: fetch the thumbnails and make the clip."""
import io, json, subprocess, urllib.request
from pathlib import Path
from PIL import Image
here = Path(__file__).parent; (here / "thumbs").mkdir(exist_ok=True); videos = json.loads((here / "real.json").read_text())["videos"]
for i, v in enumerate(videos):
    for q in ("maxresdefault", "sddefault", "hqdefault"):
        try: data = urllib.request.urlopen(f"https://i.ytimg.com/vi/{v['id']}/{q}.jpg", timeout=30).read(); break
        except OSError: data = None
    im = Image.open(io.BytesIO(data)).convert("RGB"); w, h = im.size; n = w * 9 // 16
    im.crop((0, (h - n) // 2, w, (h + n) // 2)).resize((1280, 720)).save(here / "thumbs" / f"{101 + i}.jpg", quality=92)
subprocess.run(["ffmpeg", "-nostdin", "-v", "error", "-y", "-loop", "1", "-framerate", "10", "-i", str(here / "thumbs/101.jpg"), "-f", "lavfi", "-i", "anullsrc=r=48000:cl=stereo",
    "-t", str(videos[0]["seconds"]), "-vf", "scale=1920:1080", "-c:v", "libx264", "-preset", "veryfast", "-pix_fmt", "yuv420p", "-g", "20", "-c:a", "aac", "-b:a", "32k",
    "-movflags", "+faststart", str(here / "clip.mp4")], check=True)
print(len(videos), "thumbnails and the clip are ready")
