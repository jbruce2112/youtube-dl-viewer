# YouTube DL Viewer for Windows

Unpackaged WinUI 3 app. It reads and writes the same `libraries/*.sqlite` index and `catalog.json` as the Mac and iOS apps. Build it on Windows. The Mac cannot cross-compile it.

From the repo root, with the .NET 10 SDK:

```powershell
dotnet test windows/YouTubeDLViewer.sln
dotnet run --project windows/YouTubeDLViewer/YouTubeDLViewer.csproj -p:Platform=x64
```

The first window asks for the video folder and where the shared index lives. Opening that screen does not scan and does not group subjects. Rescan and Group subjects run only when you click them. Quit the Mac app, including while it is fetching tags or comments, and quit grouping on the phone, before either of those writes the index.

`YouTubeDLViewer.Core` is the shared-index library. `YouTubeDLViewer.Tests` covers it. The window is `YouTubeDLViewer`. Playback uses LibVLC: a local or UNC file when the video is on this PC, and the catalog `playbackURL` only when it is not.
