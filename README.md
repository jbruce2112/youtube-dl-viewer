# YouTube DL Viewer

A macOS app for a folder full of videos saved with youtube-dl or yt-dlp. Listing that folder in Finder is slow, so the app keeps an index on this Mac and opens the saved list on the next launch.

Play shows the video in this window, using the VLC engine, so you can keep browsing the list. You can still open a file in the VLC app or another player. The app does not read the video payload while indexing, and it does not delete files. It does read the file header: the channel youtube-dl stores there, and the duration stored by the container.

## What you can do

- Choose an archive folder and rescan it when you want new files picked up
- Search filenames, or search titles, channels, descriptions, tags, and video ids from sidecar metadata
- Browse a text list or a thumbnail grid, sorted by date, title, channel, duration, size, or progress
- Double-click a video to play it, reveal it in Finder, or open the source video in a browser when the metadata has a link
- Resume in VLC from the saved position, and mark videos watched or still to watch
- Favorite a video, and show only the ones you've favorited
- See the videos you played recently, newest first
- Watch a video in this window while you keep browsing the list, fill the screen with it, or pop it into a picture-in-picture window
- Drag the edge under the video to make the picture taller or shorter
- Keep the index and watch state in a folder you choose, including a shared drive
- Browse collections of subjects chosen for each video
- Read the top comments for a video, including after the video file itself is removed

Collections group videos that share a subject. The xAI API reads the title and the YouTube tags and names one to three subjects. YouTube tags are fetched with yt-dlp when a video has none, saved in the app data index, and sent with the title. A video is sent once unless its title or tags change. The API key stays on this Mac and is not part of the shared index. A subject has to match at least three videos, and not most of the library, before it is listed.

The index is one SQLite file per archive. By default it lives in `~/Library/Application Support/YouTubeDLViewer/libraries/`. Settings can put that folder somewhere else, including a shared drive, so another device on the network can open the same progress. An index already in the folder you choose is kept. This Mac's index is copied only when that folder does not have one yet. The file name comes from the archive's path. The Mac app uses that path directly. The iPhone and iPad app reads the shared catalog, opens the same index, and plays the video folder from wherever it is on that device. A rescan on the phone stores the catalog's archive path, so the shared rows stay put. Launching the app does not walk the archive. Rescan does. Watch state, favorites, and recently viewed videos are stored in that index and are kept when a file is rescanned. Recent keeps the newest 100 plays. This Mac also fetches up to 30 top-level comments per video with yt-dlp and stores them in that index by YouTube id. A rescan can drop the video row and leave the comments. The phone does not fetch comments.

Play records the position from the player in this window. Open in External Player still asks the VLC app for the playhead. The first time, macOS may ask for permission to control VLC. Other players open the file without reporting a position; use Mark as Watched for those. A video counts as watched at 95% or in the last 15 seconds, whichever is later. Quitting in the first few seconds leaves the saved state alone.

## Metadata

Filename search works with nothing but the video files. If youtube-dl embedded metadata, the channel, upload date, description, and source link are read from the file header on rescan. Duration is read from that same header. A sidecar is still richer. Titles, channels, descriptions, and YouTube links also come from the files yt-dlp writes beside each video:

```bash
yt-dlp --write-info-json --write-thumbnail --write-description -o "%(title)s [%(id)s].%(ext)s" URL
```

A `.description` file is indexed when there is no `.info.json`. The YouTube id in a name like `Title [dQw4w9WgXcQ].mp4` is enough to build a watch link.

## Build

Requires macOS 27 or later. The in-app player bundles libVLC, so the built app is large.

```bash
swift test
./scripts/build-app.sh release
open "dist/YouTube DL Viewer.app"
```

`make test`, `make build`, and `make run` do the same. A release build is the one to keep in the Dock.

## iPhone and iPad

The iOS app is in `ios/`. It needs iOS 27. Open `ios/YouTubeDLViewer.xcodeproj`, or build it for the simulator:

```bash
./scripts/build-ios.sh
```

The first screen asks for the video folder, then for the app-data folder. The library opens after both are set. Choose the same app-data folder as the Mac to share watch progress, favorites, and recent videos. Leave the index on the iPhone to keep a separate one. A folder chosen from the Files app is copied onto the iPhone to open, and written back to that folder. Playback uses the same VLC engine, with a full-width player, a mini player, and full screen. The phone plays each video from the server recorded in the shared catalog. Add the share username and password in Settings when that server asks for them. The chosen video folder is used for playback only when the catalog has no server address. YouTube tag downloads and comment downloads stay on the Mac. Subject grouping can run on the phone. The xAI API key stays on that device.

To try the interface before pointing it at a media server:

```bash
./scripts/make-sample-archive.sh
open "dist/YouTube DL Viewer.app" --args --library /tmp/youtube-dl-viewer-sample
```

`--library` is for that launch only. The folder you choose in the app is the one remembered next time.

## Windows

The Windows app is a WinUI 3 window in [windows/](windows/). It uses the same `libraries/*.sqlite` index and `catalog.json` as the Mac and iOS apps. Build it on Windows. The Mac cannot cross-compile it.

```powershell
dotnet test windows/YouTubeDLViewer.sln
dotnet run --project windows/YouTubeDLViewer/YouTubeDLViewer.csproj -p:Platform=x64
```

Quit the Mac app before a Windows rescan or subject grouping, including while it is fetching tags or comments, and quit Windows before opening the Mac app on that same index. How to build and run it is in [windows/README.md](windows/README.md).

## Not in this version

### An index server

The shared index is one SQLite file. Two machines writing it at the same time can corrupt it. Locks on the share are not reliable between devices, and `busy_timeout` only helps when the lock holds. The phone cannot open that file in place, so it copies the database and, on close, replaces the file on the share. That replace drops watch progress another device saved while the copy was open.

A server is the fix. The Mac app, the Windows app, and the phone all talk to it, and none of them open or copy the database. A server that only one app uses leaves the others on the file.

- One server process, on a machine that stays on, is the only process that opens `libraries/<database>.sqlite`.
- The database lives on a local disk of that machine. WAL is allowed there. It does not stay on the share while any app can still open it.
- Videos stay on the share. Playback does not go through the server. Apps still play from a local path, a UNC path, or `catalog.json` `playbackURL`. They may still read `catalog.json` for that address.
- `user_version` stays 6. Watch progress, favorites, and recent views stay in the tables they use now.
- Apps ask the server for the list and search, a video's detail, watch progress, favorites, recent views, saved comments, a rescan, and grouping. Tag download and comment download stay on the Mac.
- The phone drops its local mirror and does not publish a full-file replace onto the share.
- A lock file or a lock service in front of the shared SQLite file is not this. Apps would still depend on share locks, and the phone would still replace the file.
- Away from the server, an app shows the startup snapshot it already keeps and does not write watch progress for that session.
- The xAI key and the SMB password stay out of the database.

Until the three apps switch together, they keep opening the shared file the way they do now, one writer at a time.
