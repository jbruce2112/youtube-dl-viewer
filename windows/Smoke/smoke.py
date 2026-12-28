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
    time.sleep(2)  # A position less than a second after the one just saved is not sent again.
    started = time.time()
    window.close()
    check("the app closes", wait(lambda: app.poll() is not None, 15) is not None, f"after {time.time() - started:.1f} s")
    check("closing saves the last position", bool(stub.asked("PUT", "/videos/1/watch", started)))


def run(steps):
    try:
        steps()
    finally:
        crash = Path(os.environ["TEMP"]) / "ytv-crash.txt"
        if crash.exists():
            print(crash.read_text(errors="replace"))
            failures.append("the app did not crash")
    sys.exit(1 if failures else 0)


if __name__ == "__main__":
    run(main)
