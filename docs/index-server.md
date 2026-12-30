# Server guide

The server reads your video folder, keeps the library and streams the videos. The Mac, iPhone, iPad, Apple TV and Windows apps all connect to it. It never deletes a video file.

- [Set up with Docker](#set-up-with-docker), on an Ubuntu machine
- [Set up on a Mac](#set-up-on-a-mac)
- [Connect the apps](#connect-the-apps)
- [Updating](#updating)
- [Settings](#settings)
- [What the server does by itself](#what-the-server-does-by-itself)
- [Backups](#backups), and how to restore one
- [Moving the server from a Mac to Docker](#moving-the-server-from-a-mac-to-docker)

## Set up with Docker

You need Docker Engine and the Compose plugin. The image works on Intel/AMD and ARM machines. It is public, so Docker needs no login.

**1. Clone this repo** onto the machine that has the videos, and open its folder. Run every `docker compose` command in this guide from there.

```bash
git clone https://github.com/jbruce2112/youtube-dl-viewer
cd youtube-dl-viewer
```

**2. Choose your video folder.** In `compose.yaml`, uncomment the last line under `volumes` and change the left side to your folder:

```yaml
    volumes:
      - index-data:/var/lib/youtube-dl-viewer
      - /mnt/videos/youtube-dl:/videos:ro
```

Leave `/videos` as it is. That is the name the server knows the folder by. The `:ro` makes it read-only.

**3. Add an xAI key, if you want collections.** The server uses it to group videos by subject. Put it in a file named `.env` next to `compose.yaml`, and don't commit that file:

```
XAI_API_KEY=your-key
```

**4. Start the server.** The first start downloads the image. After that, the server comes back by itself when the machine reboots.

```bash
docker compose up -d
```

**5. Check that it answers:**

```bash
curl -fsS http://127.0.0.1:8765/v1/health
```

If the machine has a firewall, allow TCP port `8765` from your local network.

**6. Get the access token.** The first start makes a random one. Copy the value of `token` from this file:

```bash
docker compose exec index cat /var/lib/youtube-dl-viewer/index-server.json
```

Then [connect the apps](#connect-the-apps).

### Everyday commands

| To | Run |
| --- | --- |
| See the log | `docker compose logs index` |
| Stop the server | `docker compose down` |
| Start it again | `docker compose up -d` |

Stopping keeps your library, which is in a Docker volume named `index-data`. **Removing that volume deletes the settings, the databases and their backups.**

## Set up on a Mac

**1. Start the server** from the repo folder, then quit it. The first run writes the settings file.

```bash
swift run YouTubeDLIndexServer
```

**2. Choose your video folder.** Open `~/Library/Application Support/YouTubeDLViewer/index-server.json` and set `archives`. For more folders, add more strings to the list.

```json
"archives": ["/path/to/youtube-dl"]
```

**3. Add an xAI key, if you want collections.** Put it in `xAIKey` in the same file.

**4. Copy the value of `token`** from that file, for the apps.

**5. Start the server again** with the same command, then [connect the apps](#connect-the-apps).

To get missing tags, comments and thumbnails from YouTube, the server needs yt-dlp from Homebrew. Without it, the Mac app's sidebar says so.

## Connect the apps

Each app asks for the server's address and the token:

- **Address:** `http://` followed by the server's address on your network and `:8765`, such as `http://192.168.1.20:8765`. For an app on the same Mac as the server, use `http://127.0.0.1:8765`.
- **Token:** the value you copied during setup. If the app already has a token saved, leave the field blank to keep it.

On the Mac, both are in Settings. The other apps ask on their first screen.

The Mac app starts a scan if the library is empty. The other apps only open a library the server already has.

Some things to know once an app is connected:

- **New videos:** the apps look for changes when you switch to them, and every 5 minutes while they are open.
- **Server out of reach:** an app shows the last list it saved. It doesn't save watch progress for that session.
- **Reveal in Finder:** this works only if the Mac can open the videos itself, such as on a network share. The Mac app may ask once for the library's main folder. It uses that folder only to show files.

## Updating

With Docker, download the new image and restart:

```bash
docker compose pull
docker compose up -d
```

A change to the server on `main` becomes a new image after a few minutes. Your library stays in place.

If `compose.yaml` changed in this repo, run this first. It keeps your own edits, such as the video folder:

```bash
git pull --rebase --autostash
```

To build the server from the source on your machine instead of downloading it, run `docker compose up -d --build`.

## Settings

Settings are in `index-server.json`. The first start creates it, readable only by the user the server runs as. You can also set them as environment variables: under `environment` in `compose.yaml` with Docker, or in the shell on a Mac.

| Variable | In the file | What it sets |
| --- | --- | --- |
| `INDEX_ARCHIVES` | `archives` | The video folders. Separate them with `;` or a new line. |
| `INDEX_TOKEN` | `token` | The access token. |
| `INDEX_LISTEN_HOST` | `listenHost` | The address to listen on. Normally `0.0.0.0`, which is every network. |
| `INDEX_LISTEN_PORT` | `listenPort` | The port. Normally `8765`. |
| `INDEX_DATA_ROOT` | `dataRoot` | Where the databases are kept. |
| `XAI_API_KEY` | `xAIKey` | The xAI key. |
| `INDEX_YTDLP` | | `off` stops the server from asking YouTube at all. |

- A variable wins over the file.
- The first start saves the variables into the new file, except `XAI_API_KEY` and `INDEX_YTDLP`. Later starts use them without changing the file.
- A blank variable counts as not set, so the value in the file is used.
- The token and the xAI key are never printed in the log or stored in a database.

**More than one folder with Docker:** add a line under `volumes` for each folder, and list all the right-hand names in `INDEX_ARCHIVES`.

**Your own token with Docker:** before the first start, add this under `environment` in `compose.yaml`, and set `INDEX_TOKEN` in `.env`:

```yaml
      INDEX_TOKEN: ${INDEX_TOKEN:-}
```

### Where the files are

| | Docker, in the `index-data` volume | Mac |
| --- | --- | --- |
| Folder | `/var/lib/youtube-dl-viewer` | `~/Library/Application Support/YouTubeDLViewer` |
| Settings | `index-server.json` | `index-server.json` |
| Databases | `data` | `server-data` |
| Backups | `data/backups` | `server-data/backups` |
| yt-dlp | `data/tools/yt-dlp` | Homebrew's own |

Each video folder has its own SQLite database, named after the folder's path.

## What the server does by itself

- **Scans the video folder** every 6 hours. Rescan in an app does it right away. Watch progress, favorites and recently viewed videos survive a rescan. When the last copy of a video is gone from the folder, a rescan also removes its comments and stored thumbnail.
- **Asks YouTube** for missing tags and thumbnails, and up to 30 top comments per video. It goes slowly: one video at a time, 10 seconds apart, with an hour's wait when YouTube stops answering. About every 3 months it checks that each video is still on YouTube.
- **Groups videos into collections**, if it has an xAI key. It sends each title and its tags to the xAI API, which names one to three subjects. A subject becomes a collection once at least three videos share it, unless most of the library does. A video is sent again only when its title or tags change.
- **Backs up each database** once a day. See [Backups](#backups).
- **Updates yt-dlp** once a day, with Docker, because an old one stops working when YouTube changes. This is the server's own copy. It doesn't use or change one installed on the machine.

Pause, in the Mac and Windows apps, stops the YouTube requests or the grouping for 7 days, even if the server restarts. Resume ends the pause early.

Every request needs the token, except the health check and the playback addresses the server gives out.

## Backups

The server copies each database once a day and checks that the copy is intact. It keeps the last 7 daily copies. Before an update changes a database's tables, it makes one extra copy, and keeps the latest of those. A library with no videos is not copied.

| In a backup | Not in a backup |
| --- | --- |
| Watch progress, favorites, recently viewed videos, collections, tags, comments | Videos, thumbnails, the token, the xAI key |

**The backups are on the same disk as the databases.** They help after a mistake or a damaged database, but not if the disk or the Docker volume is lost.

Library Status in the apps shows when the last daily copy was made, and warns when one failed or is late. After a failure, the older copies stay and the server tries again an hour later. To see why it failed:

```bash
docker compose logs index | grep backup
```

### Restoring a backup

Anything watched or marked since the backup was made is lost. Videos downloaded since then come back with the next rescan.

**1. List the backups.** The times in the names are UTC.

```bash
docker compose exec index sh -c 'cd /var/lib/youtube-dl-viewer/data/backups && ls -l */*.sqlite'
```

**2. Restore one.** Replace the value of `copy` with a name from that list, then run all of this. It stops the server, puts the backup in place and starts the server again.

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

The replaced database stays next to the restored one, with `.old` in its name, until the next restore.

**On a Mac**, quit the server and do the same by hand in `server-data`. For a backup `backups/FOLDER/daily-….sqlite`, the database is `libraries/FOLDER.sqlite`. Move that file and the ones ending in `-wal` and `-shm` out of the way before you copy the backup in. **A leftover `-wal` file would damage the restored database.**

## Moving the server from a Mac to Docker

1. Quit the server on the Mac.
2. Copy what is inside its `server-data` folder into `/var/lib/youtube-dl-viewer/data` in the `index-data` volume.
3. Give the video folder the same path inside the container as it had on the Mac. Use that path on the right side of the volume line in `compose.yaml`, and in `INDEX_ARCHIVES`. The database is tied to that path, so with a different one the server starts an empty library.
4. Start the server, and enter its new address and token in the apps.
