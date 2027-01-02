# YouTube DL Viewer

Browse, search and watch a folder of videos saved with youtube-dl or yt-dlp, on a Mac, an iPhone, an iPad, an Apple TV or a Windows PC.

A small server reads the folder and keeps the library: titles, channels, tags, comments, thumbnails and what you've watched. The apps stream from it, so every device shows the same library and picks up where the last one stopped. Nothing deletes or changes your video files.

### macOS
![The Mac app playing a video beside a grid of thumbnails](docs/images/mac.png)

### iOS
<p align="center">
  <img src="docs/images/iphone.jpg" width="300" alt="The library on an iPhone">
  &nbsp;&nbsp;
  <img src="docs/images/iphone-video.jpg" width="300" alt="A video's page on an iPhone">
</p>

### tvOS
![The Home screen on an Apple TV, with rows of videos to continue and the newest ones](docs/images/apple-tv.jpg)

### Windows
![The Windows app](docs/images/windows.jpg)

*These pictures show a demo library. The videos in it belong to their creators and don't come with the app.*

## What you can do

- **Browse** a list or a thumbnail grid, sorted by date, title, channel, length, size or progress.
- **Search** titles, channels, descriptions, tags and filenames.
- **Watch** beside the list, full screen or in picture in picture. Videos resume where you stopped.
- **Keep track** of what's watched, in progress, favorited or recently played.
- **Explore collections** of videos that share a subject, grouped automatically.
- **Read** each video's description and top comments.
- **Check the library**: its size and formats, what's missing, and, on the Mac and Windows, duplicate copies.

The Apple TV app is for watching. It plays full screen and leaves out picture in picture and the library check.

If the server is out of reach, the apps still show the last list they saved.

## Get started

**1. Start the server** on the machine that can read your videos. With Docker, clone this repo, set your video folder in `compose.yaml`, and run:

```bash
docker compose up -d
```

On a Mac, `swift run YouTubeDLIndexServer` works too. The [server guide](docs/index-server.md) covers both, the access token, updates, and the optional xAI key that groups videos into collections.

**2. Build an app** and enter the server's address and token.

| App | Needs | Build |
| --- | --- | --- |
| Mac | macOS 27 | `./scripts/build-app.sh release`, then open `dist/YouTube DL Viewer.app` |
| iPhone and iPad | iOS 27 | Open `ios/YouTubeDLViewer.xcodeproj` in Xcode |
| Apple TV | tvOS 27 | Open `tvos/YouTubeDLViewerTV.xcodeproj` in Xcode |
| Windows | .NET 10 SDK | See [windows/README.md](windows/README.md) |

## Get the most from your downloads

The app works with nothing but video files. It shows more when yt-dlp saves the details beside each one:

```bash
yt-dlp --write-info-json --write-thumbnail -o "%(title)s [%(id)s].%(ext)s" URL
```

Keep the video id in the filename. The server uses it to fetch tags, comments and thumbnails that are missing.

## Development

```bash
swift test                # the server and the shared code
./scripts/test-ios.sh     # the iPhone app, in the simulator (needs ffmpeg)
./scripts/test-tvos.sh    # the Apple TV app, in the simulator (needs ffmpeg)
```

The iPhone and Apple TV tests make their own sample library. `./scripts/make-sample-archive.sh` makes a small one to try by hand. The Windows app is built and tested on GitHub when files in `windows/` change.
