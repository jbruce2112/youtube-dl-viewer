# YouTube DL Viewer for Windows

Unpackaged WinUI 3 app. It talks to the index server. It does not open the SQLite file. Build it on Windows. The Mac cannot cross-compile it.

From the repo root, with the .NET 10 SDK:

```powershell
dotnet test windows/YouTubeDLViewer.sln
dotnet run --project windows/YouTubeDLViewer/YouTubeDLViewer.csproj -p:Platform=x64
```

The first window asks for the index server address and token. Videos and thumbnails come from the server. A video folder is optional, and Settings changes it later. It is only for File Explorer, external players and Copy File Path, when the same files can be opened from this PC. Rescan asks the server to read the archive folder, and then to fetch, make thumbnails and group what is new. Review Duplicates in Library Status compares copies of the same video and gives a list of files to delete, to run on the server. The app deletes nothing. The server also fetches tags, comments and thumbnails from YouTube by itself. The bottom of the sidebar shows how far it is, or one line when everything is up to date. Pause stops that, or the grouping, for 7 days, and Resume ends the pause early.

The app looks for changes on the server when you switch to it and every 5 minutes, and reads the list again when there are any. When the server is away at launch, it shows the last list and connects by itself once the server is back. If a rescan finds many videos missing, it asks whether to remove them from the library. The server does the removing, and the files are not touched.

`YouTubeDLViewer.Core` holds the index client and the rules shared by the window. `YouTubeDLViewer.Tests` covers it. The window is `YouTubeDLViewer`. Playback uses LibVLC, which streams each video from an address that the server gives out.

## The build on GitHub

Each push that changes `windows/` builds the app on a Windows machine and runs the tests. The run has the app as a zip, `YouTubeDLViewer-windows-x64`. Unpack it and start `YouTubeDLViewer.exe`.

The run also starts the app against a stand-in server and checks that it plays, resumes, searches without freezing, survives a server that goes away, and stays in step with it. It switches between AV1, VP9, H.264 and HEVC videos many times, and checks each time that the new picture shows, the time moves and the sound is the new video's. Its screenshots are on the same run. To do the same on a Windows PC, publish the app to `app` and run:

```powershell
pip install pywinauto pillow numpy soundcard imageio-ffmpeg
python windows/Smoke/smoke.py app screenshots
python windows/Smoke/smoke_sync.py app screenshots
python windows/Smoke/smoke_use.py app screenshots
python windows/Smoke/smoke_player.py app screenshots
```

It replaces the app's settings on that PC, so enter the server address and token again afterwards.
