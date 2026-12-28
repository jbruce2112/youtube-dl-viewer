# YouTube DL Viewer

A macOS app for a folder full of videos saved with youtube-dl or yt-dlp. Listing that folder in Finder is slow, so an index server keeps the catalog and the apps open the last saved list when that server is out of reach.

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
- Keep the catalog and watch state on the index server, shared by the Mac, the iPhone, and the Windows app
- Browse collections of subjects chosen for each video
- Read the top comments for a video

Collections group videos that share a subject. The index server asks the xAI API to read the title and the YouTube tags and name one to three subjects. The server fetches YouTube tags with yt-dlp when a video has none. A video is sent once unless its title or tags change. The API key stays on the index server and is not part of the database. A subject has to match at least three videos, and not most of the library, before it is listed.

The index is one SQLite file per archive, opened only by the index server. The file name comes from the archive's path. Launching an app does not walk the archive. The server walks it by itself once the last rescan is 6 hours old, and Rescan asks for one right away. Watch state, favorites, and recently viewed videos stay in that index and are kept when a file is rescanned. Recent keeps the newest 100 plays. The server also fetches up to 30 top-level comments per video and any missing thumbnail, with no app open. It asks YouTube about one video at a time, with 10 seconds between them, and waits an hour when YouTube stops answering. About every 3 months it checks whether each video is still on YouTube. Pause stops the fetching or the grouping for 7 days, also when the server restarts, and Resume ends that early. Comments are stored by YouTube id. When a rescan drops the last copy of a video, its comments and stored thumbnail go too.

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

The first screen asks for the index server address and token. When that server has more than one library, the next screen asks which one to open. Videos and thumbnails come from that server. Playback uses the same VLC engine, with a full-width player, a mini player, full screen, and picture in picture. In full screen the controls lie over the video and hide by themselves while it plays; a tap brings them back. Picture in picture starts from its button, or when you leave the app while a video plays. It needs a real iPhone or iPad, because the simulator can't show it. If the server restarts during a video, Play continues from the same place. Subject grouping runs on the index server.

Each video shows its tags, subjects, resolution, codec, and the comments the server has. Tap a tag to open its collection. Select Videos, in the library's options menu, marks several videos watched or favorite at once. Library Status is in the same menu. Reviewing duplicates stays on the Mac.

To run the app's tests in the simulator, against a server and a sample archive made for the test (needs ffmpeg):

```bash
./scripts/test-ios.sh
```

To make a small archive for the server:

```bash
./scripts/make-sample-archive.sh
```

Put `/tmp/youtube-dl-viewer-sample` in the server's `archives`, start the server, and set its address in the Mac app.

## Windows

The Windows app is a WinUI 3 window in [windows/](windows/). It talks to the same index server as the Mac and iOS apps. Build it on Windows. The Mac cannot cross-compile it.

```powershell
dotnet test windows/YouTubeDLViewer.sln
dotnet run --project windows/YouTubeDLViewer/YouTubeDLViewer.csproj -p:Platform=x64
```

How to build and run it is in [windows/README.md](windows/README.md).

## Index server

The Mac app, the Windows app, and the iPhone app talk to one server. That process is the only one that opens the database. The archive folder is set on the server, and the catalog stores that path. Each app asks for a video by id and the server sends the bytes.

The server has no library until `archives` names a folder. It does not open the index that already lives on the share. Leave that copy where it is until you decide to retire it. An old app that can still open the share file can replace it.

### On this Mac

```bash
swift run YouTubeDLIndexServer
```

The first run writes `~/Library/Application Support/YouTubeDLViewer/index-server.json` with mode 0600 and a random token. It listens on `0.0.0.0:8765`. The databases are in `server-data` next to that file, on this Mac's disk. Quit the server, set `archives` to the folder this Mac can read, and start it again:

```json
"archives": ["/path/to/youtube-dl"]
```

Another folder is another string in that array. To set the list on the first run instead, export `INDEX_ARCHIVES` before starting. Separate folders with a newline or `;`. Once the file exists, that variable applies for the current start and leaves the file as it is.

Put the xAI key in `xAIKey`, or set `XAI_API_KEY` for the server process. The key is not printed and is not stored in the database. The token is the `token` field in the same file. It is not printed.

The server asks YouTube with the yt-dlp from Homebrew. Without one it says so in the Mac app's sidebar. Set `INDEX_YTDLP=off` to keep a server from asking YouTube at all.

In the Mac app's Settings, set the server to `http://127.0.0.1:8765` and paste the token. Rescan walks `archives`. Play streams the video from the server. From another device on the network, use this Mac's address, such as `http://192.168.1.20:8765`.

### On Ubuntu

The same program runs in Docker, from an Ubuntu 24.04 image. GitHub Actions builds the image for Intel/AMD and ARM machines and publishes it as `ghcr.io/jbruce2112/youtube-dl-index`. Install Docker Engine and the Compose plugin, and clone this repo onto the Ubuntu machine for its `compose.yaml`. The image is public, so Docker needs no login.

`compose.yaml` already sets `INDEX_ARCHIVES` to `/videos`. Before the first start, uncomment the archive volume and set the left side to the folder on the Ubuntu machine:

```yaml
    volumes:
      - index-data:/var/lib/youtube-dl-viewer
      - /mnt/videos/youtube-dl:/videos:ro
```

That mount is read-only. `/videos` is the path the server scans and stores. More than one folder in `INDEX_ARCHIVES` is separated by a newline or `;`.

The container keeps its files in the `index-data` volume:

- Config: `/var/lib/youtube-dl-viewer/index-server.json`
- Databases: `/var/lib/youtube-dl-viewer/data`
- yt-dlp: `/var/lib/youtube-dl-viewer/data/tools/yt-dlp`

The image comes with yt-dlp. The server keeps its own copy in the volume and updates it once a day, because an old yt-dlp stops working when YouTube changes. It does not use or change a yt-dlp installed on the Ubuntu machine.

For subject grouping, put the xAI key in a `.env` file next to `compose.yaml` and leave that file uncommitted:

```
XAI_API_KEY=your-key
```

Compose passes it in as `XAI_API_KEY`. A blank value leaves a key already saved in `index-server.json`. The key is not printed and is not stored in the database.

To choose the token yourself, add this under `environment` in `compose.yaml` and set `INDEX_TOKEN` in that same `.env` file before the first start:

```yaml
      INDEX_TOKEN: ${INDEX_TOKEN:-}
```

Leave `INDEX_TOKEN` unset and the first start writes a random token into the config file. `INDEX_DATA_ROOT`, `INDEX_LISTEN_HOST`, and `INDEX_LISTEN_PORT` override the file the same way. The image already sets the data directory, `0.0.0.0`, and port `8765`. `INDEX_ARCHIVES` and `INDEX_TOKEN` are saved into the file on the first start. Later starts keep the file and still apply those values for that start. `XAI_API_KEY` is used for that start and stays out of the file.

From the repo directory:

```bash
docker compose up -d
```

The first start downloads the image. The container listens on port `8765` and comes back when the machine reboots.

Check it from the Ubuntu machine. Health needs no token:

```bash
curl -fsS http://127.0.0.1:8765/v1/health
```

Every other route needs the bearer token, except a playback address the server has already handed out. If a firewall is on, allow TCP `8765` from the local network.

The first start writes `index-server.json` with mode `0600`. The log says where that file is and does not print the token. Read the `token` field:

```bash
docker compose exec index cat /var/lib/youtube-dl-viewer/index-server.json
```

Copy `token` into each app. Leave `xAIKey` in the file when it has a value.

`docker compose logs index` shows the listen address and the data directory. `docker compose down` stops the container and leaves the `index-data` volume in place. Removing that volume deletes the config and the databases.

#### Updating

A push to `main` that changes the server publishes a new image after a few minutes. From the repo directory:

```bash
docker compose pull
docker compose up -d
```

`pull` downloads the new image, and `up -d` restarts the server on it. The `index-data` volume stays in place.

When `compose.yaml` itself changes in this repo, run `git pull --rebase --autostash` first. That keeps your uncommitted edits, such as the archive mount.

To run the server from the source in the repo directory instead, use `docker compose up -d --build`. That compiles it on the Ubuntu machine.

### In the apps

Each app saves the server URL and the token in its own settings. On the Mac that is Settings. On the iPhone it is the first screen. On Windows it is the first window. Leave the token blank when a token is already saved. Use the Ubuntu machine's address on the local network, such as `http://192.168.1.20:8765`. The Mac and iPhone apps allow that local HTTP connection.

The Mac opens the library the server already has. When that library is empty, the Mac asks the server to rescan. Rescan walks the archive on the server. The Mac and the iPhone look for changes when you switch to the app and every 5 minutes while it is open, and read the list again when there are any. Play streams the video. The iPhone and the Windows app open a library that already exists.

To move a server that is already running on the Mac, copy its `server-data` directory into `/var/lib/youtube-dl-viewer/data` in the volume, point the apps at the new URL, and set `INDEX_ARCHIVES` to the folder inside the container. `user_version` stays 6. Away from the server, an app shows the startup snapshot it already keeps and does not write watch progress for that session.
