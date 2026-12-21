# YouTube DL Viewer

A macOS app for a folder full of videos saved with youtube-dl or yt-dlp. Listing that folder in Finder is slow, so the app keeps an index on this Mac and opens the saved list on the next launch.

Playback opens the file in VLC when it is installed, or in another app you choose. The app does not read the video bytes and does not delete files.

## What you can do

- Choose an archive folder and rescan it when you want new files picked up
- Search filenames, or search titles, channels, descriptions, tags, and video ids from sidecar metadata
- Browse a plain text list, sorted by date, title, channel, duration, or size
- Double-click a row to play it, reveal it in Finder, or open the source video in a browser when the metadata has a link

The index is one SQLite file per folder, under `~/Library/Application Support/YouTubeDLViewer/libraries/`. Launching the app does not walk the archive. Rescan does.

## Metadata

Filename search works with nothing but the video files. Titles, channels, descriptions, and YouTube links come from the files yt-dlp writes beside each video:

```bash
yt-dlp --write-info-json --write-thumbnail --write-description -o "%(title)s [%(id)s].%(ext)s" URL
```

A `.description` file is indexed when there is no `.info.json`. The YouTube id in a name like `Title [dQw4w9WgXcQ].mp4` is enough to build a watch link.

## Build

Requires macOS 14 or later.

```bash
swift test
./scripts/build-app.sh release
open "dist/YouTube DL Viewer.app"
```

`make test`, `make build`, and `make run` do the same. A release build is the one to keep in the Dock.

To try the interface before pointing it at a media server:

```bash
./scripts/make-sample-archive.sh
open "dist/YouTube DL Viewer.app" --args --library /tmp/youtube-dl-viewer-sample
```

`--library` is for that launch only. The folder you choose in the app is the one remembered next time.

## Not in this version

- Playback position and watched state
- A thumbnail grid
- Collections built from topic
- Comments from the source video

The index already stores the video id, source URL, and thumbnail path those features need.
