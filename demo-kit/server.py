"""A stand-in index server with an invented library, for screenshots. It only listens on this machine."""
import json, re, sys, threading, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlparse
HERE = Path(__file__).parent
DATA = json.loads((HERE / "library.json").read_text())
CLIP = (HERE / "clip.mp4").read_bytes()
TOKEN = "smoke-token"
DATABASE = DATA["catalog"]["libraries"][0]["database"]
ROWS = {r["id"]: r for r in DATA["videos"]}
# The scan and the YouTube checks count as done just before the server started, so no screen shows an old date.
NOW = time.time() - 120
DATA["info"]["scan"]["finishedAt"] = DATA["stats"]["lastScan"] = NOW
SHIFT = NOW - DATA["info"]["revision"]["newestRecentView"]
for k, v in DATA["info"]["revision"].items():
    if k.startswith("newest") and v: DATA["info"]["revision"][k] = v + SHIFT
for r in DATA["videos"]:
    if r["viewedSort"]: r["viewedSort"] += SHIFT

if "--tv" in sys.argv:  # On the Apple TV's Home screen, Continue Watching shows older videos, so it differs from Newest.
    def progress(title, part, hours):
        r = next(r for r in DATA["videos"] if r["title"].startswith(title)); d = DATA["details"][str(r["id"])]
        r["watchPosition"] = d["watchPosition"] = int(r["durationSort"] * part); r["viewedSort"] = NOW - 3600 * hours if part else 0
        r["watchStatus"] = d["watchStatus"] = "inProgress" if part else "unwatched"
    for title in [r["title"] for r in DATA["videos"][:6] if r["watchStatus"] == "inProgress"]: progress(title, 0, 0)
    for title, part, hours in [("The Search For D. B.", .35, 1), ("When PlayStation Discs", .63, 2), ("DEEP CLEANING A CYBERTRUCK", .18, 3),
                               ("Nightcrawler", .5, 4), ("I Tested All the Best (and Worst) Ways", .22, 5)]: progress(title, part, hours)

class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    def log_message(self, *a): pass
    def send(self, body, kind="application/json", status=200, headers=()):
        self.send_response(status); self.send_header("Content-Type", kind); self.send_header("Content-Length", str(len(body)))
        for k, v in headers: self.send_header(k, v)
        self.end_headers()
        if self.command != "HEAD": self.wfile.write(body)
    def reply(self, value, status=200): self.send(json.dumps(value).encode(), status=status)
    def handle_any(self):
        self.rfile.read(int(self.headers.get("Content-Length") or 0))
        url = urlparse(self.path); q = parse_qs(url.query); p = url.path
        if p == "/v1/health": return self.reply({"ok": True})
        if p.startswith("/v1/media/"):
            m = re.fullmatch(r"bytes=(\d+)-(\d*)", self.headers.get("Range") or "")
            a = int(m[1]) if m else 0; b = min(int(m[2]) if m and m[2] else len(CLIP) - 1, len(CLIP) - 1)
            h = [("Accept-Ranges", "bytes")] + ([("Content-Range", f"bytes {a}-{b}/{len(CLIP)}")] if m else [])
            try: return self.send(CLIP[a:b + 1], "video/mp4", 206 if m else 200, h)
            except ConnectionError: self.close_connection = True; return
        if self.headers.get("Authorization") != f"Bearer {TOKEN}": return self.reply({"error": "The access token is wrong."}, 401)
        if p == "/v1/catalog": return self.reply(DATA["catalog"])
        path = p.split("/", 4)[4]
        if path == "videos":
            text = q.get("q", [""])[0].lower(); w = q.get("watch", [""])[0]; c = q.get("collection", [""])[0]
            rows = [r for r in DATA["videos"] if text in (r["title"] + r["channel"] + r["filename"]).lower()
                    and ("favorites" not in q or r["isFavorite"]) and ("recent" not in q or r["viewedSort"] > 0)
                    and (not c or c in [s["tag"] for s in DATA["details"][str(r["id"])]["subjects"]])
                    and (w in ("", "all") or r["watchStatus"] == w or (w == "unfinished" and r["watchStatus"] != "watched"))]
            return self.reply({"rows": rows})
        if path == "comments":
            i = q.get("youtubeId", [""])[0]; c = DATA["comments"].get(i)
            return self.reply({"fetched": True, "comments": c or []})
        if path.startswith("thumbnails/frames"): return self.reply(DATA["frames"])
        if path.startswith("group"): return self.reply(DATA["group"])
        if path.startswith("youtube"): return self.reply(DATA["youtube"])
        if path.startswith("rescan"): return self.reply(DATA["rescan"])
        if path == "duplicates": return self.reply(DATA["duplicates"])
        if path in ("info", "collections", "stats"): return self.reply(DATA[path])
        m = re.fullmatch(r"videos/(\d+)(?:/(\w+))?", path)
        if m and int(m[1]) in ROWS:
            if m[2] is None: return self.reply(DATA["details"][m[1]])
            if m[2] == "thumbnail": return self.send((HERE / "thumbs" / f"{m[1]}.jpg").read_bytes(), "image/jpeg")
            if m[2] == "ticket": return self.reply({"ticket": m[1]})
            return self.reply({"ok": True})
        print("unknown", self.command, self.path, flush=True)
        self.reply({"error": "That index request is not available."}, 404)
    do_GET = do_HEAD = do_POST = do_PUT = handle_any

def start(port=8799):
    s = ThreadingHTTPServer(("127.0.0.1", port), Handler); s.daemon_threads = True
    threading.Thread(target=s.serve_forever, daemon=True).start(); return s
if __name__ == "__main__":
    start(int(sys.argv[1]) if len(sys.argv) > 1 else 8799); print("ready", flush=True); threading.Event().wait()
