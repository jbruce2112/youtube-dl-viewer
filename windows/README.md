# YouTube DL Viewer for Windows

Browse, search and watch your video library on a Windows PC. The app gets everything from the index server, so [set up the server](../docs/index-server.md) first.

## Get the app

**Download it.** Sign in to GitHub, open the latest successful `main` run on the [Windows app builds page](https://github.com/jbruce2112/youtube-dl-viewer/actions/workflows/windows-app.yml), and download `YouTubeDLViewer-windows-x64`. Unzip it and start `YouTubeDLViewer.exe`. GitHub keeps each download for 30 days.

**Or build it** on a Windows PC with the .NET 10 SDK. From the root of this repo:

```powershell
dotnet run --project windows/YouTubeDLViewer/YouTubeDLViewer.csproj -p:Platform=x64
```

## Connect to the server

The first window asks for:

- **Index server**: its address, such as `http://server:8765`.
- **Access token**: the server's token.
- **Video folder**: optional. Videos play from the server, so this is only for File Explorer, external players and Copy File Path, when this PC can open the same files.

You can change these later in Settings.

## Keep the library up to date

- **New videos:** press Rescan. The server reads the video folder, then fetches details, makes thumbnails and groups the new videos.
- **Changes from other devices:** the app checks when you switch to it, and every 5 minutes.
- **Background work:** the bottom of the sidebar shows what the server is doing. Pause stops fetching from YouTube, or grouping, for 7 days. Resume starts it again sooner.
- **Missing videos:** if a rescan finds many videos gone, the app asks before the server removes them from the library. Your files are not touched.
- **Duplicates:** open Library Status, then Review Duplicates, to compare copies of the same video. The app deletes nothing. It gives you a list of files to delete yourself on the server.

If the server is out of reach, the app shows the last list it saved and reconnects by itself.

## Development

The app uses WinUI 3, and LibVLC for playback. It can only be built on Windows.

| Folder | What's in it |
| --- | --- |
| `YouTubeDLViewer` | The app's windows and player |
| `YouTubeDLViewer.Core` | The server client and the rules the windows share |
| `YouTubeDLViewer.Tests` | Tests for Core |
| `Smoke` | Scripts that try the real app against a stand-in server |

Run the tests from the root of the repo:

```powershell
dotnet test windows/YouTubeDLViewer.sln
```

### Try the whole app

The smoke scripts click through the app, play videos in several formats, and check the picture and sound. They need Python.

**They replace the app's settings on that PC**, so enter the server address and token again afterwards.

```powershell
dotnet publish windows/YouTubeDLViewer/YouTubeDLViewer.csproj -c Release -p:Platform=x64 -r win-x64 --self-contained -o app
pip install pywinauto pillow numpy soundcard imageio-ffmpeg
python windows/Smoke/smoke.py app screenshots
python windows/Smoke/smoke_sync.py app screenshots
python windows/Smoke/smoke_use.py app screenshots
python windows/Smoke/smoke_player.py app screenshots
```

### On GitHub

Each push that changes `windows/` runs the tests, builds the app and runs the smoke scripts. The app and the screenshots are attached to the run.
