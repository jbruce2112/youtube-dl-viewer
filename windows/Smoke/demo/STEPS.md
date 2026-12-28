# Taking the Mac and iPhone screenshots (temporary, never goes to main)

Already done on this branch: the README, `docs/index-server.md`, the Windows screenshot and the invented library. Only the Mac and iPhone pictures are missing. The pause ended at 5:40 PM on 2026-12-28.

1. Check that no other build, test or simulator is running. The thread "Make iPhone full screen video-only" has the Mac first.
2. Leave John's checkout and open Mac app alone. Use a throwaway copy: `git fetch origin claude/project-thread-8itrzo && git worktree add --detach /tmp/ytv-demo FETCH_HEAD`
3. `cd /tmp/ytv-demo && python3 windows/Smoke/demo/patch.py .`
4. `windows/Smoke/demo/mac.sh . shots`, then `windows/Smoke/demo/iphone.sh . shots`. Both use a made-up server on 127.0.0.1 and settings of their own. Nothing plays on the iPhone, and the Mac clip is silent.
5. Look at each picture. Nothing private, no error, video playing on the Mac.
6. Save as JPEG, quality 90, in `docs/images`: `mac.jpg` (at most 2400 px wide), `iphone.jpg` (the library), `iphone-detail.jpg`.
7. Commit only those three files, not the edits from `patch.py`, and push them to `claude/project-thread-8itrzo`. Do not push to main.
8. Remove the worktree and report.
