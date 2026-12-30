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
OTHER = "other.sqlite"


class Library:
    def __init__(self, database=DATABASE, archive="/archive"):
        self.database, self.archive = database, archive
        now = time.time()
        self.videos = {
            1: self.video(1, "Alpha", "alpha.mp4", now - 100),
            2: self.video(2, "Bravo", "bravo.webm", now - 200),
        }
        # Enough rows to scroll. They have no files behind them.
        for index in range(3, 303):
            self.videos[index] = self.video(index, f"Filler {index:03}", "alpha.mp4", now - 1000 * index)
        self.videos[2].update(watchStatus="inProgress", watchPosition=30)
        self.stamps = {"watch": 0, "favorite": 0, "view": 0, "thumbnail": 0}
        self.scan_ends = 0  # When the rescan that is running is done.
        self.missing = 0  # Videos that a rescan finds missing and keeps.
        # Files that hold the same video. The first is the one to keep.
        self.copies = [
            self.copy(2, "Bravo", "bravo.webm", 3840, 2160, "vp9", "opus"),
            self.copy(3, "Bravo", "bravo.mp4", 1280, 720, "h264", "aac"),
        ]
        # Two uploads with the same sound, and whether the user said that they are different videos.
        self.uploads = [
            self.copy(4, "Filler 004", "alpha.mp4", 1280, 720, "h264", "aac"),
            self.copy(5, "Filler 005", "alpha.mp4", 1280, 720, "h264", "aac"),
        ]
        self.dismissed = False
        self.comparing = 2
        self.archive_folder = None
        self.finished = []  # Videos that YouTube was just asked about, with their new thumbnails.
        self.group_paused = None  # When a pause ends, as the real server says it.
        self.youtube_paused = None
        self.delay = 0
        self.log = []
        self.playing = []  # The video of each media answer that is still being sent.

    @staticmethod
    def video(video_id, title, file, date):
        return {
            "id": video_id, "path": f"/archive/{title}/{file}", "filename": file, "title": title,
            "channel": "Smoke test", "dateSort": date, "durationSort": 60, "sizeSort": 1000000,
            "watchStatus": "unwatched", "watchPosition": 0, "isFavorite": False, "viewedSort": 0,
            # The third one is sound only, so it has no thumbnail.
            "thumbnailPath": None if video_id == 3 else f"/archive/{title}/{Path(file).stem}.jpg",
        }

    @staticmethod
    def copy(video_id, title, file, width, height, video, audio):
        return {
            "id": video_id, "path": f"/archive/{title}/{file}", "title": title, "channel": "Smoke test", "youtubeID": "smoke",
            "duration": 60, "fileSize": width * 1000, "fileMTime": 1, "readable": True, "videoCodec": video, "audioCodec": audio,
            "width": width, "height": height, "hasInfoJSON": True, "hasThumbnail": True, "watchStatus": "unwatched",
            "watchPosition": 0, "isFavorite": False, "isMarked": False,
        }

    def duplicates(self):
        same = {"kind": "sameVideo", "copies": self.copies, "suggestionReason": "Higher resolution",
                "noneStays": all(copy["isMarked"] for copy in self.copies)}
        likely = {"kind": "likely", "copies": self.uploads, "suggestionReason": "Uploaded earlier", "noneStays": False}
        report = {"groups": [same], "dismissed": []}
        if self.dismissed:
            report["dismissed"].append(likely | {"dismissed": True})
        else:
            report["groups"].append(likely | {"match": "soundOnly", "caution": "The sound is the same and the picture is different."})
        # One video is compared each time this is asked for.
        if self.comparing:
            report["comparing"] = self.comparing
            self.comparing -= 1
        return report

    def duplicate_files(self):
        paths = [(self.archive_folder or "") + copy["path"].removeprefix("/archive") for copy in self.copies if copy["isMarked"]]
        listed = {
            "serverFolder": "/archive", "videos": len(paths), "files": len(paths), "bytes": 1280000,
            "paths": "".join(f"{path}\n" for path in paths), "commands": "".join(f"rm -v -- '{path}'\n" for path in paths),
            "losing": [], "skipped": [],
        }
        return listed | ({"archiveFolder": self.archive_folder} if self.archive_folder else {})

    def info(self):
        videos = self.videos.values()
        return {
            "archivePath": self.archive, "database": self.database, "keyConfigured": False,
            "revision": {
                "videoCount": len(videos), "favoriteCount": sum(v["isFavorite"] for v in videos),
                "recentCount": sum(v["viewedSort"] > 0 for v in videos), "newestIndexedAt": 1,
                "newestWatchUpdate": self.stamps["watch"], "newestFavoriteUpdate": self.stamps["favorite"],
                "newestRecentView": self.stamps["view"],
                "newestAssignment": 0, "newestTagFetch": 0, "newestCommentFetch": 0, "commentCount": 0,
                "newestThumbnailFetch": self.stamps["thumbnail"],
            },
            "scan": {"rootPath": "/archive", "finishedAt": 1},
        }

    def thumbnail_arrives(self, video_id, file):
        """The server got a thumbnail from YouTube. Like on the real server, only the newest thumbnail date tells."""
        path = self.videos[video_id]["thumbnailPath"] = f"/archive/late/{file}"
        self.stamps["thumbnail"] = time.time()
        self.finished = [{"youtubeID": "late", "at": time.time(), "thumbnails": [{"id": video_id, "thumbnailPath": path}]}]

    def watched_elsewhere(self, video_id, position):
        """Another device played this video."""
        self.videos[video_id].update(watchStatus="inProgress", watchPosition=position)
        self.stamps["watch"] = time.time()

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
        text, scope, watch = (query.get(name, [""])[0] for name in ("q", "scope", "watch"))
        fields = {"filename": ("filename",), "metadata": ("title", "channel")}.get(scope, ("filename", "title", "channel"))
        states = {"unfinished": ("unwatched", "inProgress"), "inProgress": ("inProgress",), "watched": ("watched",)}.get(watch)
        return [v for v in self.videos.values()
                if any(text.lower() in v[field].lower() for field in fields)
                and (states is None or v["watchStatus"] in states)
                and ("favorites" not in query or v["isFavorite"])
                and ("recent" not in query or v["viewedSort"] > 0)
                and ("collection" not in query or v["id"] <= 2)]

    def stats(self):
        count = len(self.videos)
        return {
            "videos": count, "bytes": count * 1000000, "totalSeconds": count * 60, "unknownLengths": 0,
            "watchedSeconds": 30, "watchedVideos": 0, "inProgressVideos": 1,
            "videoCodecs": [{"name": "H.264", "videos": count - 1, "bytes": 301000000}, {"name": "VP9", "videos": 1, "bytes": 1000000}],
            "audioCodecs": [{"name": "AAC", "videos": count, "bytes": 302000000}],
            "resolutions": [{"name": "1080p", "videos": count, "bytes": 302000000}],
            "mediaPending": 0, "mediaReading": False, "mediaReaderInstalled": True,
            "channels": [{"name": "Smoke test", "videos": count, "bytes": count * 1000000}], "channelCount": 1,
            "freeBytes": 400000000000, "volumeBytes": 1000000000000,
            "withComments": 20, "commentsChecked": 50, "withTags": count, "withSubjects": 100,
            "downloadedThumbnails": 200, "serverThumbnails": 90, "sidecarThumbnails": 10, "missingThumbnails": 1,
            "soundOnlyWithoutThumbnail": 1,
            "duplicates": [{"youtubeID": "abc", "copies": [{"id": 5, "title": "Filler 005"}, {"id": 6, "title": "Filler 006"}],
                            "extraBytes": 1000000}],
            "duplicateFiles": 1, "duplicateBytes": 1000000, "gone": [{"id": 7, "title": "Filler 007"}],
            "withYouTubeID": count, "availabilityChecked": 10, "unreadable": [], "lastScan": 1,
            "backup": {"lastCopy": 1800000000, "failedAt": 1800086400, "failure": "The disk is full.", "overdue": False},
            "addedByMonth": [{"month": f"{2025 + m // 12}-{m % 12 + 1:02}", "videos": m * 2} for m in range(24)],
        }

    def detail(self, video_id):
        video = self.videos[video_id]
        kept = {k: video[k] for k in ("id", "path", "filename", "title", "channel", "watchStatus", "watchPosition",
                                      "isFavorite", "thumbnailPath")}
        # Like the real server, this leaves out what it does not know, such as the publish date.
        return kept | {
            "relativeDirectory": "", "ext": Path(video["filename"]).suffix[1:], "fileSize": 1000000, "fileModified": 1,
            "uploader": "", "videoDescription": "A short test video.", "subjects": [],
            "tags": ["smoke", "Woodworking"] + [f"another tag {n}" for n in range(12)],
            "readable": True, "videoCodec": "h264", "audioCodec": "aac", "width": 1920, "height": 1080,
            "downloadedBy": 1551528000,
            "playlist": "", "hasInfoJSON": False, "duration": 60,
        }


def handler(main, other):
    library = main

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
                return self.media(int(media[1]))
            time.sleep(library.delay)
            if self.headers.get("Authorization") != f"Bearer {TOKEN}":
                return self.reply({"error": "The access token is wrong."}, 401)
            if url.path == "/v1/catalog":
                return self.reply({"version": 1, "libraries": [
                    {"archivePath": each.archive, "database": each.database} for each in (main, other)]})
            _, _, _, database, path = url.path.split("/", 4)
            self.library(other if database == OTHER else main, path, parse_qs(url.query), body)

        do_GET = do_HEAD = do_POST = do_PUT = handle_any

        def library(self, library, path, query, body):
            fixed = {
                "collections": [{"tag": "woodworking", "name": "Woodworking", "count": 2}],
                "thumbnails/frames": {"running": False, "completed": 0, "total": 0, "made": 0, "failed": 0, "ready": [],
                                      "newest": 0, "soundOnly": [3]},
                "stats": library.stats(), "comments": {"fetched": False, "comments": []},
            }
            if path == "info":
                return self.reply(library.info())
            if path == "videos":
                return self.reply({"rows": library.listed(query)})
            if path in ("group/pause", "group/resume"):
                library.group_paused = time.time() + 7 * 86400 if path.endswith("pause") else None
            if path in ("group", "group/pause", "group/resume"):
                return self.reply({"running": False, "assigned": 0, "total": 0, "keyConfigured": True, "note": "Subjects saved."}
                                  | ({"pausedUntil": library.group_paused} if library.group_paused else {}))
            if path in ("youtube/stop", "youtube/start"):
                library.youtube_paused = time.time() + 7 * 86400 if path.endswith("stop") else None
            if path in ("youtube", "youtube/stop", "youtube/start", "youtube/first"):
                paused = library.youtube_paused
                return self.reply({"running": not paused, "completed": 3, "total": 9, "needsAttention": False,
                                   "finished": library.finished}
                                  | ({"pausedUntil": paused} if paused else {}))
            if path in ("rescan", "rescan/stop") and (path == "rescan/stop" or time.time() < library.scan_ends):
                if path == "rescan/stop":
                    library.scan_ends = 0
                left = max(0, library.scan_ends - time.time())
                return self.reply({"running": left > 0, "progress": {
                    "seenEntries": 900, "videosFound": int(300 - left), "updated": 0, "unchanged": 0,
                    "currentFile": "alpha.mp4", "wroteRows": False}})
            if path == "rescan" and self.command == "GET":
                return self.reply(library.rescan({}))
            if path == "rescan" and self.command == "POST":
                return self.reply(library.rescan(json.loads(body)))
            if path == "duplicates/marks":
                asked = json.loads(body)
                for copy in library.copies:
                    if copy["id"] in asked["ids"]:
                        copy["isMarked"] = asked["marked"]
            if path == "duplicates/folder":
                library.archive_folder = json.loads(body)["folder"] or None
            if path == "duplicates/different":
                library.dismissed = json.loads(body)["dismissed"]
            if path in ("duplicates", "duplicates/marks", "duplicates/different"):
                return self.reply(library.duplicates())
            if path in ("duplicates/files", "duplicates/folder"):
                return self.reply(library.duplicate_files())
            if path in fixed:
                return self.reply(fixed[path])
            match = re.fullmatch(r"videos/(\d+)(?:/(\w+))?", path)
            if not match:
                return self.reply({"error": "No such request."}, 404)
            video_id, action = int(match[1]), match[2]
            video = library.videos.get(video_id)
            if video is None:
                return self.reply({"error": "That video is not in the index."}, 404)
            if action is None:
                return self.reply(library.detail(video_id))
            if action == "thumbnail" and video["thumbnailPath"] is None:
                return self.reply({"error": "This video has no thumbnail."}, 404)
            if action == "thumbnail":
                return self.send((MEDIA / video["thumbnailPath"].rsplit("/", 1)[1]).read_bytes(), "image/jpeg")
            if action == "ticket":
                return self.reply({"ticket": str(video_id)})
            value = json.loads(body)
            before = library.stamps["watch"]
            if action == "watch":
                video.update(watchStatus=value["status"], watchPosition=value["position"])
                library.stamps["watch"] = max(library.stamps["watch"], value["updatedAt"])
            elif action == "favorite":
                video["isFavorite"] = value["isFavorite"]
                library.stamps["favorite"] = time.time()
            elif action == "view":
                video["viewedSort"] = value["viewedAt"]
                library.stamps["view"] = max(library.stamps["view"], value["viewedAt"])
            self.reply({"ok": True} | ({"watch": {"before": before, "after": library.stamps["watch"]}} if action == "watch" else {}))

        def media(self, video_id):
            file = MEDIA / library.videos[video_id]["filename"]
            data = file.read_bytes()
            asked = re.fullmatch(r"bytes=(\d+)-(\d*)", self.headers.get("Range") or "")
            start = int(asked[1]) if asked else 0
            end = min(int(asked[2]) if asked and asked[2] else len(data) - 1, len(data) - 1)
            headers = [("Accept-Ranges", "bytes")]
            if asked:
                headers.append(("Content-Range", f"bytes {start}-{end}/{len(data)}"))
            kind = "video/mp4" if file.suffix == ".mp4" else "video/webm"
            library.playing.append(video_id)
            try:
                self.send(memoryview(data)[start:end + 1], kind, 206 if asked else 200, headers)
            except ConnectionError:
                self.close_connection = True
            finally:
                library.playing.remove(video_id)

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
        self.other = Library(OTHER, "/archive two")
        self.other.videos = {1: Library.video(1, "Other library video", "alpha.mp4", time.time())}
        self.server = None

    def start(self):
        self.server = Listener(("127.0.0.1", self.port), handler(self.library, self.other))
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
