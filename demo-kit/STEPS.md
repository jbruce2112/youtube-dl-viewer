# Opening the demo apps for screenshots (temporary, never goes to main)

John takes every picture. Do not ask for screen recording or screen control, do not look for another way to get pictures, and never use John's own library or server.

1. Check that no other build, test or simulator is running. Leave John's checkout and the open Mac app alone: work in the throwaway copy only.
2. `cd /Users/john/src/youtube-dl-viewer && git fetch origin claude/project-thread-5t9ac1 && git worktree add --detach /tmp/ytv-demo FETCH_HEAD`
3. `cd /tmp/ytv-demo && demo-kit/setup.sh && python3 demo-kit/patch.py .` (setup needs ffmpeg and fetches public thumbnails from i.ytimg.com)
4. Mac: run `demo-kit/mac.sh . /tmp/ytv-demo/shots` in the background. It opens a dark demo app playing the Drumeo video "Megadeth Drummer Hears Mr. Brightside" (a silent still). Report when the window is up.
5. iPhone: run `demo-kit/iphone.sh . /tmp/ytv-demo/shots` in the background. It shows the library. Report when it is up. When John has that picture, `touch /tmp/ytv-demo/shots/next` shows the video's page. `touch /tmp/ytv-demo/shots/stop` closes it.
6. Apple TV: only after the iPhone simulator has closed (one simulator at a time), run `demo-kit/tv.sh . /tmp/ytv-demo/shots`. Report when it is up.
7. Leave each app open until John is done with it. Commit and push nothing.
8. At the end, stop the scripts and run `git worktree remove --force /tmp/ytv-demo`.

## When the video list changes

1. Stop the demo scripts that are running (only the ones you started).
2. `cd /tmp/ytv-demo && git fetch origin claude/project-thread-5t9ac1 && git checkout FETCH_HEAD -- demo-kit && demo-kit/setup.sh`
3. Start them again as in steps 4 and 5. Check that `demo-kit/library.json` has the new titles.

`server.py` counts the library as indexed just before it starts, so start the scripts again right before a picture if the "Indexed" line has grown old.
