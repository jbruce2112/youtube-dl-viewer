# Index server

One process opens the library's database, reads the archive folder and streams the videos. The Mac, iPhone and Windows apps all talk to it. It has no library until `archives` names a folder.

## On a Mac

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

## With Docker, on Ubuntu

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
- Copies of the databases: `/var/lib/youtube-dl-viewer/data/backups`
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

`docker compose logs index` shows the listen address and the data directory. `docker compose down` stops the container and leaves the `index-data` volume in place. Removing that volume deletes the config, the databases and their copies.

### Updating

A push to `main` that changes the server publishes a new image after a few minutes. From the repo directory:

```bash
docker compose pull
docker compose up -d
```

`pull` downloads the new image, and `up -d` restarts the server on it. The `index-data` volume stays in place.

When `compose.yaml` itself changes in this repo, run `git pull --rebase --autostash` first. That keeps your uncommitted edits, such as the archive mount.

To run the server from the source in the repo directory instead, use `docker compose up -d --build`. That compiles it on the Ubuntu machine.

## What it does by itself

- Walks the archive once the last rescan is 6 hours old. Rescan in an app asks for one right away.
- Asks YouTube, with yt-dlp, for missing tags and thumbnails and up to 30 top comments per video. It asks about one video at a time, 10 seconds apart, and waits an hour when YouTube stops answering. About every 3 months it checks that each video is still on YouTube.
- Sends each title and its tags to the xAI API, which names one to three subjects. A video is sent again only when its title or tags change. A subject becomes a collection once at least three videos share it, unless most of the library does.
- Copies each database once a day and keeps the last 7 copies. See [Backups](#backups).
- Pause, in the Mac and Windows apps, stops the fetching or the grouping for 7 days, also across restarts. Resume ends the pause early.

There is one SQLite file per archive, named after the archive's path. Watch progress, favorites and recently viewed videos live in it and survive a rescan. When a rescan drops the last copy of a video, its comments and stored thumbnail go too. The server never deletes a video file.

## Backups

The server copies each database once a day, without stopping, and checks that the copy is intact. The last 7 daily copies stay. Before a newer server changes a database's tables, it makes one more copy, and keeps the latest of those. A library with no videos is not copied.

The copies hold watch progress, favorites, recently viewed videos, collections, tags and comments. They do not hold the videos, the thumbnails, the token or the xAI key. They are in the same volume as the databases, so they help after a mistake or a damaged database, and not when the volume or its disk is lost.

Library Status in the apps shows when the last daily copy was made, and a warning when one failed or is late.

A copy that fails leaves the older ones in place and is tried again after an hour. The log says so on a line that starts with `[backup]`:

```bash
docker compose logs index | grep backup
```

### Restoring one

List the copies. The times in the names are UTC:

```bash
docker compose exec index sh -c 'cd /var/lib/youtube-dl-viewer/data/backups && ls -l */*.sqlite'
```

Stop the server, put the chosen copy in place, and start it again. Set `copy` to a name from that list:

```bash
docker compose stop index
docker compose run --rm -e copy='FOLDER/daily-2026-12-29-030000.sqlite' --entrypoint sh index -c '
  set -e
  cd /var/lib/youtube-dl-viewer/data
  test -f "backups/$copy"
  live="libraries/$(dirname "$copy").sqlite"
  rm -f "$live.old" "$live.old-wal" "$live.old-shm"
  for end in "" -wal -shm; do
    if [ -e "$live$end" ]; then mv "$live$end" "$live.old$end"; fi
  done
  cp "backups/$copy" "$live"
  echo "Restored $copy"'
docker compose up -d
```

The database it replaces stays beside the restored one with `.old` in its name, until the next restore. Move all three files as above. A `-wal` file left from the old database would damage the restored one. Anything watched or marked since the copy was made is gone, and the next rescan adds videos downloaded since then.

On a Mac, quit the server and do the same in `server-data`.

## In the apps

Reveal in Finder needs the videos to be reachable from the Mac, such as on a network share. The first time, the app may ask for the library's main folder on this Mac. It keeps the answer and only uses it to show files.

Each app saves the server URL and the token in its own settings. On the Mac that is Settings. On the iPhone it is the first screen. On Windows it is the first window. Leave the token blank when a token is already saved. Use the Ubuntu machine's address on the local network, such as `http://192.168.1.20:8765`. The Mac and iPhone apps allow that local HTTP connection.

The Mac opens the library the server already has. When that library is empty, the Mac asks the server to rescan. Rescan walks the archive on the server. The Mac and the iPhone look for changes when you switch to the app and every 5 minutes while it is open, and read the list again when there are any. Play streams the video. The iPhone and the Windows app open a library that already exists.

To move a server that is already running on the Mac, copy its `server-data` directory into `/var/lib/youtube-dl-viewer/data` in the volume, point the apps at the new URL, and set `INDEX_ARCHIVES` to the folder inside the container. `user_version` stays 6. Away from the server, an app shows the startup snapshot it already keeps and does not write watch progress for that session.
