"""Runs the built app against the stub server and checks what it does. Needs Windows, pywinauto and Pillow.

usage: python smoke.py <folder with YouTubeDLViewer.exe> <folder for screenshots>
"""

import ctypes
import json
import os
import subprocess
import sys
import time
from pathlib import Path

from PIL import ImageGrab
from pywinauto import Desktop, keyboard, mouse

from stub_server import DATABASE, TOKEN, StubServer

APP, SHOTS = Path(sys.argv[1]).resolve(), Path(sys.argv[2]).resolve()
DATA = Path(os.environ["LOCALAPPDATA"]) / "YouTubeDLViewer"
failures = []


def check(name, passed, note=""):
    print(("ok      " if passed else "FAILED  ") + name + (f"  ({note})" if note else ""), flush=True)
    if not passed:
        failures.append(name)
    return passed


def shot(name):
    SHOTS.mkdir(parents=True, exist_ok=True)
    ImageGrab.grab(all_screens=True).save(SHOTS / f"{name}.png")


def wait(condition, seconds=20):
    end = time.time() + seconds
    while time.time() < end:
        try:
            if value := condition():
                return value
        except Exception:  # The window can change while it is read.
            pass
        time.sleep(0.2)
    return None


def longest_freeze(handle, seconds):
    """The longest time the window took to answer an empty message."""
    longest, end = 0, time.time() + seconds
    while time.time() < end:
        started = time.time()
        answer = ctypes.c_size_t()
        ctypes.windll.user32.SendMessageTimeoutW(ctypes.c_void_p(handle), 0, 0, 0, 0, 10000, ctypes.byref(answer))
        longest = max(longest, time.time() - started)
        time.sleep(0.03)
    return longest


def describe(window, stub):
    """What the window says and what it asked for, so a failure can be read from the log."""
    print(f"  window: {window.rectangle()}")
    shown = 0
    for element in window.descendants():
        try:
            if element.window_text() and element.is_visible() and shown < 80:
                shown += 1
                print(f"  {element.element_info.control_type}: {ascii(element.window_text()[:120])} {element.rectangle()}")
        except Exception:  # The element is gone.
            pass
    print("  last requests:", *(f"{r['method']} {r['path']}" for r in stub.library.log[-15:]), sep="\n    ", flush=True)


def write_settings(url):
    DATA.mkdir(parents=True, exist_ok=True)
    (DATA / "windows-settings.json").write_text(json.dumps(
        {"IndexServerURL": url, "IndexServerToken": TOKEN, "DatabaseName": DATABASE, "StoredRoot": "/archive"}))


def main():
    stub = StubServer()
    stub.start()
    write_settings(f"http://127.0.0.1:{stub.port}")
    app = subprocess.Popen([APP / "YouTubeDLViewer.exe"])
    window = wait(lambda: next((w for w in Desktop(backend="uia").windows(process=app.pid) if w.is_visible()), None), 60)
    check("the window opens", window is not None)
    if window is None:
        shot("no-window")
        return
    handle = window.handle
    try:
        use(app, window, handle, stub)
    except Exception:
        describe(window, stub)
        raise
    finally:
        if app.poll() is None:
            app.kill()


def use(app, window, handle, stub):
    def text(name):
        return next((e for e in window.descendants(control_type="Text") if e.window_text() == name and e.is_visible()), None)

    def said(part):
        return next((e.window_text() for e in window.descendants(control_type="Text") if part in e.window_text()), None)

    def press(element, double=False, button="left"):
        point = element.rectangle().mid_point()
        (mouse.double_click if double else mouse.click)(button=button, coords=(point.x, point.y))

    check("the list loads", wait(lambda: text("Bravo"), 40) is not None)
    shot("1-list")

    press(text("Alpha"))
    check("details load without a publish date", wait(lambda: said("A short test video.")) is not None)
    check("the thumbnail comes from the server", bool(wait(lambda: stub.asked("GET", "/videos/1/thumbnail"))))
    time.sleep(1)
    shot("2-details")

    review_duplicates(app, window, stub)

    started = time.time()
    press(text("Bravo"), double=True)
    check("the video is streamed", bool(wait(lambda: stub.asked("GET", "/v1/media/2", started), 40)))
    saved = wait(lambda: stub.asked("PUT", "/videos/2/watch", started), 40)
    first = json.loads(saved[0]["body"])["position"] if saved else 0
    check("it resumes at the saved place", 29 <= first < 40, f"first position saved: {first}")
    shot("3-playing-webm")

    started = time.time()
    press(text("Alpha"), double=True)
    saved = wait(lambda: stub.asked("PUT", "/videos/1/watch", started), 40)
    check("another video plays from the start", bool(saved) and json.loads(saved[0]["body"])["position"] < 15)
    shot("4-playing-mp4")

    stub.library.delay = 4
    box = next(e for e in window.descendants(control_type="Edit") if e.is_visible())
    press(box)
    keyboard.send_keys("filler", pause=0.05)
    freeze = longest_freeze(handle, 9)
    check("typing in search does not freeze the window", freeze < 1, f"longest: {freeze:.2f} s")
    searches = [r["path"] for r in stub.asked("GET", r"/videos\?q=f")]
    check("a search is not sent for every letter", 0 < len(searches) <= 3, f"{len(searches)} requests")
    stub.library.delay = 0
    check("the search is shown", wait(lambda: text("Filler 003")) is not None and text("Bravo") is None)
    shot("5-search")

    stub.stop()
    press(text("Filler 003"), button="right")
    choice = wait(lambda: next((e for w in Desktop(backend="uia").windows(process=app.pid)
                                for e in w.descendants(control_type="MenuItem") if e.window_text() == "Mark as Watched"), None))
    check("the menu opens", choice is not None)
    if choice:
        press(choice)
    check("marking without a server shows a message", wait(lambda: said("The index server isn't available."), 30) is not None)
    check("the app is still running", app.poll() is None)
    shot("6-server-away")

    stub.start()
    before = len(stub.asked("PUT", "/videos/1/watch"))
    check("positions are saved again when the server is back",
          bool(wait(lambda: len(stub.asked("PUT", "/videos/1/watch")) > before, 30)))
    # The app has to close with its other window open.
    next(e for e in window.descendants(control_type="Button") if e.window_text() == "Review duplicates").invoke()
    check("the duplicates window opens again", wait(lambda: any(
        w.window_text() == "Duplicates" for w in Desktop(backend="uia").windows(process=app.pid))) is not None)
    # The app does not save again within a second of the last save, and it saves every 5 seconds.
    saved = len(stub.asked("PUT", "/videos/1/watch"))
    wait(lambda: len(stub.asked("PUT", "/videos/1/watch")) > saved, 10)
    time.sleep(2)
    started = time.time()
    window.close()
    check("the app closes", wait(lambda: app.poll() is not None, 15) is not None, f"after {time.time() - started:.1f} s")
    check("closing saves the last position", bool(stub.asked("PUT", "/videos/1/watch", started)))


def review_duplicates(app, window, stub):
    def find(kind, part, parent=None):
        return next((e for e in (parent or review).descendants(control_type=kind) if part in e.window_text() and e.is_visible()), None)

    find("Button", "Review duplicates", window).invoke()
    review = wait(lambda: next((w for w in Desktop(backend="uia").windows(process=app.pid) if w.window_text() == "Duplicates"), None))
    if not check("the duplicates window opens", review is not None):
        return
    check("the copies are compared", wait(lambda: find("Text", "2160p (3840")) is not None and find("Text", "H.264") is not None)
    check("the server's comparison is followed", wait(lambda: find("Text", " left")) is not None
          and wait(lambda: find("Text", "Filler 004") is not None and find("Text", " left") is None) is not None)

    wait(lambda: find("Text", "Filler 004")).click_input()
    wait(lambda: find("Button", "Not Duplicates").is_enabled())
    shot("2a-same-sound")
    find("Button", "Not Duplicates").invoke()
    check("a wrong match moves to its own section", wait(lambda: find("Text", "Not duplicates (1)")) is not None
          and find("Text", "Same sound, different picture") is None)
    asked = stub.asked("PUT", "/duplicates/different")
    check("the server remembers it", bool(asked)
          and json.loads(asked[0]["body"]) == {"ids": [4, 5], "others": [4, 5], "dismissed": True})
    find("Text", "Filler 004").click_input()
    check("it can't be marked there", wait(lambda: find("Button", "Compare Them Again")) is not None
          and find("CheckBox", "Delete this copy") is None)
    shot("2b-not-duplicates")
    find("Button", "Compare Them Again").invoke()
    check("it can be compared again", wait(lambda: find("Text", "Same sound, different picture (1)")) is not None)

    wait(lambda: find("Button", "Mark Suggested (1)").is_enabled())
    find("Button", "Mark Suggested (1)").invoke()
    check("the extra copy is marked", wait(lambda: find("Text", "1 marked · ")) is not None)
    marks = stub.asked("PUT", "/duplicates/marks")
    check("only the extra copy is marked", bool(marks) and json.loads(marks[0]["body"]) == {"ids": [3], "marked": True})
    time.sleep(1)
    shot("2c-duplicates")

    wait(lambda: find("Button", "List Files to Delete").is_enabled())
    find("Button", "List Files to Delete").invoke()
    check("the files are listed", wait(lambda: find("Text", "bravo.mp4")) is not None)
    check("nothing can be copied before the folder is set", not find("Button", "Copy rm Commands").is_enabled())
    find("Edit", "").set_edit_text("/srv/videos")
    wait(lambda: find("Button", "Save Folder").is_enabled())
    find("Button", "Save Folder").invoke()
    check("the paths are ready to copy", wait(lambda: find("Button", "Copy rm Commands").is_enabled()) is not None)
    find("Button", "Copy rm Commands").invoke()
    check("the commands are copied", wait(lambda: find("Text", "Commands copied")) is not None)
    copied = subprocess.run(["powershell", "-NoProfile", "-Command", "Get-Clipboard -Raw"], capture_output=True, text=True).stdout
    check("the clipboard has the commands", copied.strip() == "rm -v -- '/srv/videos/Bravo/bravo.mp4'", ascii(copied))
    shot("2d-files-to-delete")
    find("Button", "Done").invoke()
    wait(lambda: find("Button", "Copy rm Commands") is None)

    find("Hyperlink", "Show in Library").invoke()
    check("a copy is shown in the library", wait(lambda: stub.asked("GET", r"/videos/2$")) is not None)
    review.close()
    check("only the duplicates window closes", wait(lambda: not any(
        w.window_text() == "Duplicates" for w in Desktop(backend="uia").windows(process=app.pid))) and app.poll() is None)


try:
    main()
finally:
    crash = Path(os.environ["TEMP"]) / "ytv-crash.txt"
    if crash.exists():
        print(crash.read_text(errors="replace"))
        failures.append("the app did not crash")
sys.exit(1 if failures else 0)
