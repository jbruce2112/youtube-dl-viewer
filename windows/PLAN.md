# Windows app

Build this on a Windows PC after cloning the repo. Do not cross-compile it from macOS. SwiftUI and SwiftVLC have no Windows target, and a Mac VM is a poor place to judge video decode or SMB.

The Swift sources are the specification for stored data and for behavior the Mac app already ships. When this plan and the Swift code disagree about a path, a catalog field, a SQLite table, or a watch rule, follow the Swift code and update this plan.

The catalog now lives on the index server. `YouTubeDLIndexServer` is the only process that opens the SQLite file. This app, the Mac app, and the iPhone app talk to it over HTTP. Sections below that say to open the shared file, convert its journal, or call xAI from this PC describe the earlier shared-file design. Watch rules, search, playback, and the on-screen layout still apply. Rescan and subject grouping run on the server. See the root README, under Index server.

The milestone checks below were the shared-file build. They are done as source in this repo, then pointed at the server. Build and run the app on a Windows PC.

## What to end up with

A native Windows app named YouTube DL Viewer. It browses a folder of videos saved with youtube-dl or yt-dlp, plays them in the window, and reads and writes the same shared index as the Mac app and the in-progress iPhone and iPad app.

The current Mac app is the feature target. The iOS app is a work in progress that already settles the shared-index and network-playback rules. Match those rules. Do not invent a third way to store watch state.

## Decisions already made

- Language and UI: C# and WinUI 3, using the Windows App SDK. Unpackaged (`WindowsPackageType` = `None`). A packaged app makes arbitrary archive folders and UNC paths harder than they need to be.
- Runtime: the newest .NET LTS that the current Windows App SDK templates support.
- Player: LibVLCSharp with the Windows libVLC package (`LibVLCSharp.WinUI` and `VideoLAN.LibVLC.Windows`, or the current equivalents). One video surface for the whole window.
- Database: `Microsoft.Data.Sqlite` (or another SQLite binding) built with FTS5 and the `unicode61` tokenizer. The shared index already contains a `videos_fts` virtual table. A SQLite build without FTS5 cannot open it.
- Secrets: Windows Credential Manager. The SMB password stays on this PC. The xAI key stays on the index server.
- Project location: `windows/` in this repo. Solution name `YouTubeDLViewer.sln`.

Do not port the Mac UI to a cross-platform framework, and do not rewrite the Mac or iOS apps as part of this work. Do not add a second Swift target.

## Do not do these

- Do not delete, move, or rewrite video files. A rescan may remove index rows for files that are gone. It must not touch the files themselves.
- Do not download YouTube tags. Tag fetch uses yt-dlp and stays on the Mac. A video with no completed fetch stays out of the grouping queue. When YouTube or another host refuses the video (age gate, members-only, region block, removed, or gone), the Mac records an empty fetch so the title can still be grouped, and retries that fetch about once a week without a sidebar note. The reminder is a local file, not a row in the shared index. Windows leaves `tag_fetch` alone.
- Do not open the SQLite file from this app. The index server is the only writer. This app reads comments from the server and does not call yt-dlp. Tag download and comment download stay on the Mac.
- Do not put a password, a username, or an API key in the SQLite file, in `catalog.json`, or in an `smb://` URL.
- Do not bump `PRAGMA user_version` past 6. The Mac app refuses to open an index whose `user_version` is greater than 6, with the message "This index was written by a newer version of the app."
- Do not hardcode the server name, the share name, or the archive path. Read them from the catalog and from the folder the user picks.
- Do not create the app-data folder when the chosen path is missing. A missing network path must stay missing, or a local directory can hide the share when it mounts.
- Do not choose an app-data folder inside the video archive.
- Do not rewrite `catalog.json` on open when that archive is already listed. Read the file again at play time, and keep the existing `playbackURL`. A rewrite from a stale read drops the server address, and play then misses the share.
- Do not keep a standing local copy of a shared database and write it back later. The phone does that because SQLite cannot open a Files-provider path in place. Windows opens the UNC file in place. The journal conversion below uses a temp file only long enough to rewrite that same network file, then the temp file is discarded. A second copy diverges from plays saved on another device.
- Do not fetch source-video comments. The Mac writes `comment_fetch` and `video_comment`, keyed by YouTube id, and a rescan leaves those tables in place. Windows reads them and does not call yt-dlp for comments.
- Do not ship an earlier grid, player, or detail pane. Thumbnail facts, controls drawn on the picture, and the wrapping detail pane are in the Mac app. Match the Screens section.

## How the shared library works

The app-data root is a folder the user chooses. On the Mac the default is `~/Library/Application Support/YouTubeDLViewer`. On Windows the default is `%LOCALAPPDATA%\YouTubeDLViewer`. Indexes live in `libraries/` inside that root.

`libraries/catalog.json` is version 1:

```json
{
  "libraries": [
    {
      "archivePath": "/Volumes/media/videos/youtube-dl",
      "database": "<sha256 of the normalized archive path>.sqlite",
      "playbackURL": "smb://HOST._smb._tcp.local/media/videos/youtube-dl"
    }
  ],
  "version": 1
}
```

`playbackURL` is optional. It is the `smb://` folder for that archive, with no credentials. The Mac writes it from the mounted share. The phone preserves it. Windows preserves it too. A catalog whose `version` is greater than 1 is left untouched.

Read `catalog.json` from the share when the library opens and again immediately before a share play. Do not reuse a cached copy of that file. Opening a library whose entry is already listed does not write the catalog. The only catalog write on this PC is a new local library, which gets an entry with no `playbackURL`.

The database file name is the SHA256 hex digest of the normalized archive path, plus `.sqlite`. Normalization is `LibraryPath.normalize` in `Sources/YouTubeDLViewerCore/LibraryPath.swift`: standardize the path, fold `/private/var` and `/private/tmp`, and drop a trailing slash. The digest is of the UTF-8 bytes of that string.

Rows in `videos.path` are absolute paths on the machine that scanned them. For the shared archive those paths are Mac paths, using `/`, under `archivePath`. A Windows path such as `D:\videos\youtube-dl` or `\\server\media\videos\youtube-dl` must not be written into a shared index, and must not be hashed to choose the database file. Hashing the Windows path creates a second index the Mac will never open.

Open a shared library the way the phone does. The first screen stays up until the video folder is chosen and the index location is confirmed. Choosing the video folder does not open the library and does not create an index. The index location is the shared app-data folder, or the index on this PC.

1. The user picks the video folder as it appears on this PC (a drive letter or a UNC path). Hold that choice.
2. The user picks the app-data root, or keeps the index on this PC (`%LOCALAPPDATA%\YouTubeDLViewer`). If the chosen root is missing, or `libraries/` is missing on a share, stop with the same idea as the Mac message: the app data folder is unavailable, connect the drive or choose another folder. Do not create a stand-in folder at that path.
3. The user confirms Open. Load the catalog then. Find entries whose archive folder name matches the picked folder's name, case-insensitively. That is `AppDataStore.archives(matchingFolderName:)` in `Sources/YouTubeDLViewerCore/AppDataStore.swift`.
4. One match: open `libraries/<database>`. Several matches: ask which archive. No match: this is a local library. Create `libraries/<sha256 of the normalized Windows path>.sqlite` and a catalog entry with no `playbackURL`. Do not copy that local database onto the share and expect the Mac to treat it as the existing archive.
5. If the picked folder's name matches a catalog entry, use that entry even if a Windows-path hash would differ. Say so in the UI only by showing the archive name. Do not create a second file. Do not rewrite the existing catalog entry.

Map a stored path to a file on this PC, and the reverse, the way `LibraryPath.localPath` and `LibraryPath.indexedPath` do. The relative part is everything after the stored archive root. Join it onto the Windows folder the user picked. Compare paths case-insensitively on Windows, and treat both `/` and `\` as separators. Watch progress, favorites, recent views, and playback identity use the stored index path, never the UNC path and never the `smb://` path.

Choosing a new app-data folder copies `.sqlite` files the destination does not already have, plus a non-empty `-wal` and `-shm` beside them. A file already at the destination is kept. After a copy onto a network folder, convert that copy off WAL before anything opens it. This is `AppDataStore.copyMissingLibraries` in `AppDataStore.swift`.

### Startup snapshot

Keep one startup snapshot per index in the local cache, not in the shared folder. On Windows that is `%LOCALAPPDATA%\YouTubeDLViewer\startup\`. On the Mac it is `~/Library/Caches/YouTubeDLViewer/startup/`. The snapshot holds the full video list, the sidebar counts, the collections, and the last scan time. It is not a database. Never copy it back to the share.

On launch, show that snapshot immediately when one exists. Then open the index and read one revision: video count, favorite count, recent count, and the newest `indexed_at`, `watch.updated_at`, `favorite.updated_at`, `recent_view.viewed_at`, `model_assignment.assigned_at`, and `tag_fetch.fetched_at`. When that revision and the database file size match the snapshot, skip the full list and the collection query. `LibraryStore.indexRevision` is that read. `StartupCache` stores the snapshot.

When they differ, read the full list and replace the snapshot. After this PC writes watch progress, a favorite, a recent view, or subjects, update the snapshot and the revision so the next launch stays on that fast path.

If the share cannot be reached and a snapshot exists, show the snapshot and say the index is unavailable. Do not save watch progress from that session.

An identical `catalog.json` entry is left untouched on open. A newly learned playback URL is still written.

### Opening the database

SQLite WAL mode cannot be opened on this SMB share. `sqlite3_open` fails with "unable to open database file" because the `-shm` file cannot be created. The header check is in `SQLite.swift`: the file starts with `SQLite format 3\0` and byte 18 is `2`.

Before open, if the database is on a network path and the header says WAL:

1. Copy the database to a local temp directory.
2. If `<file>-wal` exists and its length is greater than 0, copy it too. Skip a 0-byte `-wal`.
3. Open the temp copy, run `PRAGMA wal_checkpoint(TRUNCATE)` and `PRAGMA journal_mode=DELETE`, then close it.
4. Replace the network file with the temp file. Remove `<file>-wal` and `<file>-shm` on the share.

A network path is a UNC path (`\\server\share\...`) or a drive whose `GetDriveType` is `DRIVE_REMOTE`. After a successful open:

- Network: `journal_mode=DELETE`, `synchronous=FULL`, `busy_timeout=15000`.
- Local disk: `journal_mode=WAL`, `synchronous=NORMAL`, `busy_timeout=4000`.
- Both: `temp_store=MEMORY` and a modest `cache_size`.

On close of a local WAL database, run `PRAGMA wal_checkpoint(TRUNCATE)`. Do not switch a local database to DELETE. Do not switch a network database back to WAL.

`user_version` 6 is the schema the Mac app writes. Tables and the FTS5 triggers are `librarySchema`, `watchSchema`, `tagSchema`, `modelSchema`, and `favoriteSchema` in `Sources/YouTubeDLViewerCore/LibraryStore.swift`. Open an existing version 6 file and use it. A version below 6 may be migrated with those same statements, in that order, and only when this PC is the only writer. A version above 6 is an error, the same message as the Mac. Do not add columns to these tables, and do not bump `user_version`. `recent_view`, `comment_fetch`, and `video_comment` are extra tables. Create them with `CREATE TABLE IF NOT EXISTS` on every open, including a database that is already version 6. Leave `user_version` at 6 so an older phone build can still open the library. Windows reads the comment tables and does not write them.

| Table | Role |
| --- | --- |
| `videos` | One row per file. `path` is unique. Search fields are mirrored by triggers into `videos_fts`. |
| `watch` | `status` is `unwatched`, `inProgress`, or `watched`. `position` is seconds. Kept off `videos` so playback does not rewrite the search index. |
| `favorite` | A row means the video is a favorite. `updated_at` is a Unix timestamp. |
| `recent_view` | Last time the video was played in the app or opened in another player. `viewed_at` is a Unix timestamp. One row per video. Keep the newest 100. |
| `video_tag` | `source` is `derived`, `indexed`, or `model`. Model rows are the subject names. |
| `tag_fetch` | The Mac records that yt-dlp already ran. Windows does not write this table except to leave it alone. |
| `model_assignment` | SHA256 fingerprint of the collapsed title plus the sorted normalized tag keys. Present means that video was already sent. |
| `comment_fetch` | One row per YouTube id the Mac has already asked about. Columns: `youtube_id` (primary key), `title`, `channel`, `webpage_url`, `fetched_at`, `comment_count`. `comment_count` is 0 when the fetch saved no text. Windows does not write this table. |
| `video_comment` | One row per saved top-level comment. Columns: `youtube_id`, `comment_id`, `author`, `text`, `like_count`, `published_at`, `position`. The primary key is `(youtube_id, comment_id)`. `published_at` is null when the comment has no time. `position` is the display order, and `idx_video_comment_order` is on `(youtube_id, position)`. At most 30 rows per YouTube id. Windows does not write this table. |

`watch.updated_at`, `favorite.updated_at`, `recent_view.viewed_at`, `tag_fetch.fetched_at`, `model_assignment.assigned_at`, `comment_fetch.fetched_at`, `video_comment.published_at`, and `videos.indexed_at` are Unix seconds as REAL.

## Playback

The Mac plays through the kernel SMB mount, as a normal file. Windows should do the same: pass LibVLC the local path or the UNC path of the file (`libvlc_media_new_path` / a file or UNC MRL). That is the primary play button. Do not download the file to disk first.

`catalog.json` `playbackURL` is the fallback, for a PC that can see the server but has not mapped the share. Build the file URL the way `NetworkPlayback.playbackURL` does in `Sources/YouTubeDLViewerCore/NetworkPlayback.swift`: `smb://` plus the archive root plus the relative path, userinfo stripped, each segment percent-encoded. A host recorded as `HOST._smb._tcp.local` is opened as `HOST.local`, because the Bonjour form does not resolve. The catalog string stays as the Mac wrote it. Pass credentials as LibVLC options `:smb-user=`, `:smb-pwd=`, and `:network-caching=300`. A share on the local network does not need a multi-second buffer; that wait happens again on every seek. `:prefetch-buffer-size=32768` keeps a 32 MB read-ahead. The size is in kibibytes. A colon inside the password stays inside that one option. Strip newlines and other control characters. Never put the password in the MRL. On a phone, this address is the primary play path. Opening the file through the system file provider copies the video as it plays, which is why the phone does not fall back to that folder when a server address exists.

Before libVLC opens a share host that is not already an IPv4 address, resolve it by connecting to TCP port 445 and taking the remote IPv4 address. Stop waiting after 2 seconds and play the hostname. libVLC's own lookup of a `.local` name can sit for a long time before the first frame. This is `ShareResolver` in `ios/YouTubeDLViewer/ShareResolver.swift`.

For that share play, create the libVLC instance with `--codec=avcodec`, `--avcodec-hw=d3d11va`, and `--clock-synchro=0`. avcodec's Direct3D 11 path is what opens Matroska and AV1 in hardware. A separate hardware-decoder module often fails those files, and the picture then feels slow. `--clock-synchro=0` keeps a late read from slowing the picture down to match the clock. The phone uses the same codec choice with `--avcodec-hw=videotoolbox`.

If the share rejects the connection and both the username and the password are empty, tell the user to add them in Settings. If credentials are saved and the share still fails, say the video could not be played from the share. Do not copy the file to disk and play the copy. When the opened address is `smb://`, the player status says the video is playing from the share.

Save the SMB username in settings. Save the password in Credential Manager. A blank password on save keeps the saved one. Clear removes both. Use the saved share only when it was saved for the catalog archive that is open now, so a sample folder cannot play through the real share. With no saved password, still try the catalog server.

While a video is open, pause new thumbnail reads. On a network folder, also decode at most two thumbnails at a time. A grid of thumbnails otherwise uses the same link as playback.

One `VideoView` owns the drawable. Full screen moves that view to cover the window. Picture in picture moves that same view into a floating panel that stays above other windows and on every Space. The picture stays 16:9. It can grow to about half the screen width, and it does not go below about 320 by 180. While it is popped out, the detail column shows “Playing in a picture-in-picture window” and a Back in Window button. A second view stays black. Escape and the window's full-screen exit both leave video full screen. Double-click the floating picture, its picture-in-picture button, the X in its upper right corner, or Back in Window puts the view back in the detail column. The X does not stop playback. Do not keep a second player surface mounted underneath.

Draw the controls on the picture, in a translucent bar along the bottom. They stay visible while the video is paused, while the pointer is over the picture, while the user is dragging the slider, and while playback has failed. They hide while the video is playing and the pointer is elsewhere. The controls are back 10 seconds, play or pause, forward 10 seconds, the current time, a slider, the duration, picture in picture, and full screen. The control bar has no button that stops playback. Space pauses and plays the video in this window, including the picture-in-picture window. The search field still takes spaces. A space with Shift, Ctrl, or Alt is left alone, and holding Space does not toggle again. Double-click the picture to enter or leave full screen. A drag handle under the picture changes its height. Double-click that handle to return to 360. The minimum height is 180, and the detail text below keeps at least about 120 points.

Hide the thin progress bar under the title while that video's player is the one on screen. Show the bar again when a different video is selected or playback has stopped. The status words ("In progress", "Watched") stay.

Watch rules, from `WatchProgress.swift`:

- A position under 8 seconds does not change the saved row.
- Watched means the playhead has reached the later of 95% of the duration and duration minus 15 seconds. Unknown duration never becomes watched from the playhead alone.
- Resume starts at the saved position only when status is `inProgress` and the position is at least 8 seconds. Watched and barely started videos start at 0.
- Mark as Watched and Mark as Unwatched store position 0.

Record progress from the in-app player about every 2 seconds, and when playback pauses, stops, or the archive changes. Opening the file in another app does not read that app's playhead. The Mac can ask the VLC app via Apple events. Windows cannot. Open externally launches the file and records a recent view. It does not change watch progress.

Playing in the app, or opening the file in another player, writes `recent_view` for that video. A later play of the same video replaces `viewed_at`. After the write, keep the newest 100:

```sql
DELETE FROM recent_view
WHERE video_id NOT IN (
    SELECT video_id FROM recent_view ORDER BY viewed_at DESC LIMIT 100
)
```

Do not use `DELETE ... ORDER BY ... LIMIT`. A default SQLite build rejects that. The Recent list is that table, newest first, including while another column sort is selected. Recent is exclusive with Favorites and with a collection. Turning Favorites on, or opening a collection, clears Recent. The empty Recent list says to play a video.

## Screens

Match the current Mac window, not a new design.

- Sidebar: All Videos, Favorites, Recent, then subject collections. Favorites shows the favorite count. Recent shows the recent count, at most 100. Recent is exclusive with Favorites and with a collection, and it composes with the watch filter and with search. When a video file is gone and comments were saved, its title is listed under Saved comments. A collection is a `video_tag` value with at least 3 videos and at most 20% of the library, capped at 300 names, with a single word dropped when a phrase collection already covers those videos. The query is `LibraryStore.collections` in `LibraryStore.swift`.
- List: Title (a heart when the video is a favorite), Progress, Channel, Date, Duration, and Size. Sort by date, title, channel, duration, size, or progress. Date prefers the upload date, then the file modification time. Channel prefers the channel field, then the uploader. Progress sorts unwatched, then in-progress by fraction, then watched. An unwatched progress cell is a dash. In progress shows the stopped-at time. Watched shows a check.
- Grid: the same rows as cards. The thumbnail's layout size is a 16:9 box. Draw the image, badges, check, and heart as overlays inside that box, then clip to the rounded rectangle. A tall image must not grow the cell. On the picture: duration at the bottom right, the stopped-at time at the bottom left when the video is in progress, and a white progress bar under those while it is in progress. A watched check sits at the top right. A favorite heart sits at the top left. The title, up to two lines, and the channel sit under the picture. Cards are about 220 to 300 points wide.
- The list and the grid share one context menu: Play or Resume, Play from Start when there is a saved position, Open in an external player, Open with the default app, Open with, Mark as Watched, Mark as Unwatched, Favorite or Unfavorite, show in File Explorer, open the source page when `webpage_url` is set, Copy Link, and Copy File Path. Right-click keeps a multi-selection when the clicked row is already in it. Shift-click selects the range from the anchor. Ctrl-click toggles one row. Double-click plays in the window and leaves the list visible.
- Toolbar: choose folder, rescan or stop, favorites, the watch filter, list or grid, and search. The favorites button clears Recent and the open collection when it turns Favorites on. The watch filter is All, Still to watch, In progress, and Watched. Its button stays as wide as "Still to watch", and the current name is centered. Search scopes are All, Filename, and Metadata. The query language is `SearchQuery` in `SearchQuery.swift`: a YouTube id or URL searches that id, otherwise an AND of prefix terms against FTS5. Play is not a toolbar button.
- Detail: the player when a video is playing, then the title, the saved progress bar (hidden while that player is showing this video), and the status line. Actions are one wrapping row: Resume or Play, Play from Start when there is a saved position, File Explorer, the source page when `webpage_url` is set, Mark as Watched or Mark as Unwatched, Favorite, and Copy Link. Under that, capsules for the model subjects and then the YouTube tags. A capsule opens that collection, and clears Favorites and Recent, only when the sidebar already lists it. Then channel, uploader when it differs, published date, duration, views, playlist, source, and video id. The description follows. Under it, Comments lists the saved top-level comments for that YouTube id, at most 30. The Mac fetches those with yt-dlp. Windows reads `comment_fetch` and `video_comment` and does not fetch them. The file path is a smaller line under the comments. File name, size, modified time, and folder are the last block.
- Settings: archive folder, app-data folder, include subfolders, xAI API key, and the optional SMB username and password. Include subfolders defaults to on.
- Window: about 1440 by 760 to start, and no smaller than about 1240 by 640. The sidebar is about 180 to 280 points. The detail column stays at least about 420.

Favorites and Recent compose with the watch filter and with search. The empty states match the Mac: no folder yet, folder missing, scan not run, no videos, no favorites, no recent videos, and a filter that hides every video. The saved index stays on screen when the archive folder is unavailable, with a banner that says so.

## Rescan

Port `LibraryScanner` in `Scanner.swift`. Walk the Windows folder the user opened. Skip hidden files. Extensions are the set in `VideoFiles`: `mp4`, `m4v`, `mkv`, `webm`, `mov`, `avi`, `flv`, `wmv`, `mpeg`, `mpg`, `ts`, `m2ts`, `mts`, `ogv`, `3gp`, `3g2`. Audio-only files stay out.

Write each row with `indexedPath`, using the catalog `archivePath` as `storedRoot` whenever this library came from the catalog. Sidecars are `.info.json`, `.description`, and the thumbnail next to the video. A sidecar wins over the container header when both exist. Read duration and channel from the container header without reading the video payload. The header reader is `ContainerTags.swift` and `Metadata.swift`. Stop at the header.

Fingerprint each file by size, modification time, info-sidecar size and time, and the metadata version, and skip unchanged files. Cancel must stop the walk. Prune index rows whose files were not seen, and drop `watch`, `favorite`, `recent_view`, `video_tag`, `tag_fetch`, and `model_assignment` rows whose video is gone. Leave `comment_fetch` and `video_comment` in place. Do not prune a shared library just because the Windows path and the stored Mac path differ. Compare the relative path.

Launching the app does not scan. Rescan does.

## Grouping

Optional, and only when an API key is saved on this PC. Same call as `SubjectGrouping` in `SubjectGrouping.swift` and `SubjectGrouper.swift`:

- Endpoint `https://api.grok.com/v1/responses`, model `grok-4.3`, batch size 32, `store` false.
- A video is sent once. The fingerprint is the SHA256 of the collapsed title, a newline, and the sorted normalized tag keys. A new subject name does not pull an already assigned video back. A title or tag change does.
- Each video gets 1 to 3 subjects. Generic names such as "music" or "official video" are dropped. The filter is `SubjectGrouping.subject`.
- Subjects are stored as `video_tag` rows with `source` = `model`, and the fingerprint is stored in `model_assignment`.
- An empty or unreadable reply defers that batch and tries it again on a later pass. It does not pause the job permanently and it does not discard subjects already saved. A video id of 0 or 1 is a real id. One video that stays unreadable is retried about a week later and is not announced on every launch.
- The key is sent as `Authorization: Bearer`. It is never written to the index.

Do not group on this PC while the Mac or the phone is grouping.

## Project layout

Create these projects. Names can vary by one folder if the template requires it. Keep them under `windows/`.

```
windows/
  PLAN.md
  README.md
  YouTubeDLViewer.sln
  YouTubeDLViewer.Core/          catalog, paths, watch rules, SQLite access
  YouTubeDLViewer.Tests/         xUnit or the SDK test runner
  YouTubeDLViewer/               WinUI 3 unpackaged app
```

The app icon is the red play-mark already in the repo. Use `App/Assets.xcassets/AppIcon.appiconset/icon_512x512.png` as the window and taskbar icon.

Ignore build output. The root `.gitignore` already ignores `windows/**/bin/` and `windows/**/obj/`.

## Tests to port first

Port the behavior, using a temp directory. Never open the real archive or the real shared index from a test.

From `Tests/YouTubeDLViewerCoreTests/CoreTests.swift`, cover at least:

- Relative path, indexed path, and local path, including a Windows root and a stored Mac root.
- Catalog round-trip. A second record that does not ask to update `playbackURL` keeps it. A catalog version greater than 1 is left alone.
- `smb://` URL building drops `user:password` and appends the relative path. `playbackURL` rewrites `HOST._smb._tcp.local` to `HOST.local` and leaves any other host alone. The catalog string is not rewritten. The share options are `:network-caching=300` and `:prefetch-buffer-size=32768`. A saved share wins over the catalog address.
- Watch rules: under 8 seconds, the 95% / last-15-seconds line, resume, mark watched, mark unwatched.
- Search: a YouTube URL becomes that video id, and ordinary words become an FTS AND of prefixes.
- Journal conversion: a small WAL file copied to a temp directory becomes a DELETE-journal file and keeps its rows. Do not run this against a network share.
- Schema: opening a version 5 file adds `favorite` and lands on version 6. Opening version 6 creates `recent_view`, `comment_fetch`, and `video_comment` when they are missing and leaves `user_version` at 6. Opening version 7 throws. Recent keeps the newest 100 plays and lists them newest first. A removed file drops its recent row on prune and leaves its comments.

## Milestones

### 1. Solution and core rules

Create the solution. It builds with `dotnet build windows/YouTubeDLViewer.sln` and tests with `dotnet test windows/YouTubeDLViewer.sln`. The test project contains the cases in the previous section, with no UI yet.

Check: `dotnet test` passes on this PC.

### 2. Open the shared index and list it

The first screen holds the video folder until the index location is confirmed and the user opens the library. The list shows title, channel, date, duration, size, and progress for the matched catalog database. Paths resolve to files that exist on this PC. A missing app-data folder is reported and not created. Opening an archive that is already in the catalog does not rewrite `catalog.json`. Network WAL conversion runs before open, in place on the UNC file.

Check: with the Mac app quit, point this app at a copy of `libraries/` and at the video folder. The list counts match the Mac list for All Videos. Quit this app before opening the Mac app again.

### 3. Filter, search, sort, favorites, watch marks

The toolbar filters and search scopes work. The grid matches the Screens section, including the 16:9 box and the shared context menu. Favorites and Mark as Watched / Unwatched write only `favorite` and `watch`. Playing or opening a video writes `recent_view`. Recent stays newest first. They survive a relaunch and a later open in the Mac app.

Check: mark one video watched and one favorite on Windows, play a third, quit, open the Mac app, and see the same watched state, the same favorite, and the played video at the top of Recent. Then quit the Mac app.

### 4. Play

Play, resume, play from start, 10-second skip, full screen, picture in picture, Space to pause, and the saved height work from a UNC or drive-letter path. The controls sit on the picture and follow the Playback section, including the hidden-while-playing behavior and the control bar with no stop button. Progress follows the watch rules. The extra bar under the title hides while that player is showing this video. Full screen and picture in picture are the same `VideoView`, moved, not a second one. Double-click the picture and the full-screen button both enter and leave full screen. Picture in picture stays above other windows, grows to about half the screen at 16:9, and the X or Back in Window puts it back in the detail column without stopping playback. A catalog `playbackURL` is used only when the file has no local or UNC path. That play resolves the host, uses the avcodec options above, and the status says it is from the share. Thumbnails pause while the video is open.

Check: start a long file, seek past 8 seconds, quit, relaunch, and Resume continues there. Seek into the last 15 seconds, quit, and the video is Watched and starts at 0.

### 5. Rescan

Rescan walks the Windows folder, writes Mac-form paths when the catalog supplied the archive root, reads sidecars and container headers, and prunes missing rows. It does not delete files. It does not start on launch.

Check: add a small extra video to a copy of a sample folder, rescan, and see one new row whose `path` begins with the catalog `archivePath`. Remove that file from disk yourself and rescan. The row is gone and no other file was deleted.

### 6. Collections and grouping

The sidebar lists the same collections as the Mac for the same index. A subject or YouTube-tag capsule in the detail pane opens that collection when the sidebar lists it, and clears Favorites and Recent. Grouping runs only when a key is saved, uses the endpoint and model above, and retries an empty reply.

Check: open a library the Mac has already grouped and see those collections without calling the API. Call the API only against a copy of the index, or while the Mac app is quit and not grouping.

### 7. Polish

App icon, File Explorer, source link, empty states, and a short `windows/README.md` build note that matches the commands that actually work. Update the root `README.md` "Windows" section so it tells a person how to build, and remove Windows from "Not in this version" only when milestones 1 through 6 are done.

Check: a clean clone on this PC, following `windows/README.md`, produces a window that opens the shared library.

## Sample data

`scripts/make-sample-archive.sh` is a Mac script. On Windows, use a small folder of your own videos, or copy a sample the Mac already produced. Tests must generate their own temp files. Do not point a test or a first run at the live archive while the Mac app is open.
