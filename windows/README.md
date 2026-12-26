# YouTube DL Viewer for Windows

Unpackaged WinUI 3 app. It talks to the index server. It does not open the SQLite file. Build it on Windows. The Mac cannot cross-compile it.

From the repo root, with the .NET 10 SDK:

```powershell
dotnet test windows/YouTubeDLViewer.sln
dotnet run --project windows/YouTubeDLViewer/YouTubeDLViewer.csproj -p:Platform=x64
```

The first window asks for the index server address and token. A video folder is only for files that are already on this PC. Rescan and Group subjects ask the server to do that work. Tag download and comment download stay on the Mac.

`YouTubeDLViewer.Core` is the shared-index library. `YouTubeDLViewer.Tests` covers it. The window is `YouTubeDLViewer`. Playback uses LibVLC: a local or UNC file when the video is on this PC, and the catalog `playbackURL` only when it is not.
