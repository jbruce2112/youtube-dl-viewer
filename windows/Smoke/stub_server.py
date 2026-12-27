"""A stand-in for the index server, for trying the Windows app on a machine without one.

It answers the requests that the app makes for a library of a few short videos, and keeps a log of them.
It can also be told to answer slowly, or be stopped, the way a real server is during an update.
"""

import json
import re
import socket
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, unquote, urlparse

MEDIA = Path(__file__).parent / "media"
TOKEN = "smoke-token"
DATABASE = "smoke.sqlite"


class Library:
    def __init__(self):
        now = time.time()
        self.videos = {
            1: self.video(1, "Alpha", "alpha.mp4", now - 100),
            2: self.video(2, "Bravo", "bravo.webm", now - 200),
        }
        # Enough rows to scroll. They have no files behind them.
        for index in range(3, 303):
            self.videos[index] = self.video(index, f"Filler {index:03}", "alpha.mp4", now - 1000 * index)
        self.videos[2].update(watchStatus="inProgress", watchPosition=30)
        self.stamps = {"watch": 0, "favorite": 0, "view": 0}
        self.subfolders = None  # An older server does not know this setting.
        self.missing = 0  # Videos that a rescan finds missing and keeps.
        self.delay = 0
        self.log = []

    @staticmethod
    def video(video_id, title, file, date):
        return {
            "id": video_id, "path": f"/archive/{title}/{file}", "filename": file, "title": title,
            "channel": "Smoke test", "dateSort": date, "durationSort": 60, "sizeSort": 1000000,
            "watchStatus": "unwatched", "watchPosition": 0, "isFavorite": False, "viewedSort": 0,
            "thumbnailPath": f"/archive/{title}/{Path(file).stem}.jpg",
        }

    def info(self):
        videos = self.videos.values()
        setting = {} if self.subfolders is None else {"includeSubfolders": self.subfolders}
        return setting | {
            "archivePath": "/archive", "database": DATABASE, "keyConfigured": False,
            "revision": {
                "videoCount": len(videos), "favoriteCount": sum(v["isFavorite"] for v in videos),
                "recentCount": sum(v["viewedSort"] > 0 for v in videos), "newestIndexedAt": 1,
                "newestWatchUpdate": self.stamps["watch"], "newestFavoriteUpdate": self.stamps["favorite"],
                "newestRecentView": self.stamps["view"],
                "newestAssignment": 0, "newestTagFetch": 0, "newestCommentFetch": 0, "commentCount": 0,
                "newestThumbnailFetch": 0,
            },
            "scan": {"rootPath": "/archive", "finishedAt": 1},
        }

    def rescan(self, body):
        """Finished at once. Like the real server, it removes many missing videos only when their number is confirmed."""
        kept = 0 if body.get("confirmedRemovals") == self.missing else self.missing
        removed, self.missing = self.missing - kept, kept
        summary = {"videosFound": len(self.videos), "updated": 0, "unchanged": len(self.videos), "removed": removed,
                   "ioErrors": 0, "pruned": not kept, "cancelled": False}
        if not kept:
            return {"running": False, "summary": summary}
        return {"running": False, "summary": summary | {"withheld": kept}, "error": f"{kept} videos are missing."}

    def listed(self, query):
        text = query.get("q", [""])[0].lower()
        return [v for v in self.videos.values() if text in v["title"].lower()]

    def detail(self, video_id):
        video = self.videos[video_id]
        kept = {k: video[k] for k in ("id", "path", "filename", "title", "channel", "watchStatus", "watchPosition",
                                      "isFavorite", "thumbnailPath")}
        # Like the real server, this leaves out what it does not know, such as the publish date.
        return kept | {
            "relativeDirectory": "", "ext": Path(video["filename"]).suffix[1:], "fileSize": 1000000, "fileModified": 1,
            "uploader": "", "videoDescription": "A short test video.", "tags": ["smoke"], "subjects": [],
            "playlist": "", "hasInfoJSON": False, "duration": 60, "readable": True,
        }


def handler(library):
    class Handler(BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"

        def log_message(self, *args):
            pass

        def reply(self, value, status=200):
            self.send(json.dumps(value).encode(), "application/json", status)

        def send(self, body, kind, status=200, headers=()):
            self.send_response(status)
            self.send_header("Content-Type", kind)
            self.send_header("Content-Length", str(len(body)))
            for name, value in headers:
                self.send_header(name, value)
            self.end_headers()
            if self.command != "HEAD":
                self.wfile.write(body)

        def handle_any(self):
            url = urlparse(self.path)
            body = self.rfile.read(int(self.headers.get("Content-Length") or 0))
            library.log.append({"at": time.time(), "method": self.command, "path": unquote(self.path),
                                "range": self.headers.get("Range"), "body": body.decode()})
            media = re.fullmatch(r"/v1/media/(\d+)", url.path)
            if media:
                return self.media(MEDIA / library.videos[int(media[1])]["filename"])
            time.sleep(library.delay)
            if self.headers.get("Authorization") != f"Bearer {TOKEN}":
                return self.reply({"error": "The access token is wrong."}, 401)
            if url.path == "/v1/catalog":
                return self.reply({"version": 1, "libraries": [{"archivePath": "/archive", "database": DATABASE}]})
            self.library(url.path.removeprefix(f"/v1/libraries/{DATABASE}/"), parse_qs(url.query), body)

        do_GET = do_HEAD = do_POST = do_PUT = handle_any

        def library(self, path, query, body):
            fixed = {
                "collections": [], "comments": {"fetched": False, "comments": []}, "comments/archived": [],
                "tags/refresh": {"ok": True},
                "group": {"running": False, "assigned": 0, "total": 0, "keyConfigured": False},
            }
            if path == "info":
                return self.reply(library.info())
            if path == "videos":
                return self.reply({"rows": library.listed(query)})
            if path == "rescan" and self.command == "POST":
                return self.reply(library.rescan(json.loads(body)))
            if path in fixed:
                return self.reply(fixed[path])
            match = re.fullmatch(r"videos/(\d+)(?:/(\w+))?", path)
            if not match:
                return self.reply({"error": "No such request."}, 404)
            video_id, action = int(match[1]), match[2]
            video = library.videos[video_id]
            if action is None:
                return self.reply(library.detail(video_id))
            if action == "thumbnail":
                return self.send((MEDIA / video["thumbnailPath"].rsplit("/", 1)[1]).read_bytes(), "image/jpeg")
            if action == "ticket":
                return self.reply({"ticket": str(video_id)})
            value = json.loads(body)
            if action == "watch":
                video.update(watchStatus=value["status"], watchPosition=value["position"])
                library.stamps["watch"] = max(library.stamps["watch"], value["updatedAt"])
            elif action == "favorite":
                video["isFavorite"] = value["isFavorite"]
                library.stamps["favorite"] = time.time()
            elif action == "view":
                video["viewedSort"] = value["viewedAt"]
                library.stamps["view"] = max(library.stamps["view"], value["viewedAt"])
            self.reply({"ok": True})

        def media(self, file):
            data = file.read_bytes()
            asked = re.fullmatch(r"bytes=(\d+)-(\d*)", self.headers.get("Range") or "")
            start = int(asked[1]) if asked else 0
            end = min(int(asked[2]) if asked and asked[2] else len(data) - 1, len(data) - 1)
            headers = [("Accept-Ranges", "bytes")]
            if asked:
                headers.append(("Content-Range", f"bytes {start}-{end}/{len(data)}"))
            kind = "video/mp4" if file.suffix == ".mp4" else "video/webm"
            try:
                self.send(data[start:end + 1], kind, 206 if asked else 200, headers)
            except ConnectionError:
                self.close_connection = True

    return Handler


class Listener(ThreadingHTTPServer):
    """Stopping it also ends the connections that are open, as when the real server's process ends."""

    daemon_threads = True

    def __init__(self, *args):
        self.open = set()
        super().__init__(*args)

    def process_request(self, request, client_address):
        self.open.add(request)
        super().process_request(request, client_address)

    def shutdown_request(self, request):
        self.open.discard(request)
        super().shutdown_request(request)

    def handle_error(self, request, client_address):
        if not isinstance(sys.exception(), OSError):
            super().handle_error(request, client_address)

    def stop(self):
        self.shutdown()
        self.server_close()
        for request in list(self.open):
            try:
                request.shutdown(socket.SHUT_RDWR)
            except OSError:  # The app closed it first.
                pass


class StubServer:
    def __init__(self, port=8799):
        self.port = port
        self.library = Library()
        self.server = None

    def start(self):
        self.server = Listener(("127.0.0.1", self.port), handler(self.library))
        threading.Thread(target=self.server.serve_forever, daemon=True).start()

    def stop(self):
        self.server.stop()

    def asked(self, method, pattern, since=0):
        return [r for r in self.library.log if r["at"] >= since and r["method"] == method and re.search(pattern, r["path"])]


if __name__ == "__main__":
    stub = StubServer()
    stub.start()
    print(f"http://127.0.0.1:{stub.port} with the access token {TOKEN}")
    threading.Event().wait()
