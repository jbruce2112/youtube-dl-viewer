# Opening the Apple TV app for a README screenshot (temporary, never goes to main)

1. Check that no other build, test or simulator is running on this Mac. If one is, stop and report it.
2. Leave John's checkouts, their edits and any open apps alone. Use a throwaway copy:
   `git -C /Users/john/src/youtube-dl-viewer fetch origin claude/project-thread-hid9di && git -C /Users/john/src/youtube-dl-viewer worktree add --detach /tmp/ytv-demo-tv FETCH_HEAD`
3. Run `/tmp/ytv-demo-tv/demo/tv.sh /tmp/ytv-demo-tv /tmp/ytv-demo-tv/out` in the background, with its output in a log. The first build downloads the video engine. The app opens on Home with a made-up library from 127.0.0.1.
4. Do not take any picture of the Mac's screen or of the simulator, by any means (`screencapture`, `simctl io`, a test's screenshot). John decides how the picture is taken. Do not touch a real Apple TV or the real library.
5. Report when the app has launched, with the script's last lines, and leave it open until told to stop.
6. To finish: create `/tmp/ytv-demo-tv/out/stop`, wait for the script to end, then remove this worktree only.
