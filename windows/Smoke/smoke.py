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

import win32api
import win32con
import win32gui
import win32process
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


def point(x, y):
    """Moves the mouse as a hand does. Placing the pointer is not enough for the app to see a drag."""
    size = win32api.GetSystemMetrics(0), win32api.GetSystemMetrics(1)
    win32api.mouse_event(win32con.MOUSEEVENTF_MOVE | win32con.MOUSEEVENTF_ABSOLUTE,
                         *(int((value + 0.5) * 65536 / length) for value, length in zip((x, y), size)))
    time.sleep(0.05)


def main_window(pid):
    """The app's main window. While the app starts, an inner part of it can be listed as a window of its own,
    and that part can't be closed or minimized."""
    return wait(lambda: next((w for w in Desktop(backend="uia").windows(process=pid)
                              if w.is_visible() and w.element_info.class_name == "WinUIDesktopWin32WindowClass"), None), 60)


def player_windows(pid):
    """The handles of the player's own window, while it shows. It has no other name than this."""
    found = []

    def look(handle, _):
        if (win32gui.IsWindowVisible(handle) and win32process.GetWindowThreadProcessId(handle)[1] == pid
                and win32gui.GetWindowText(handle) == "Picture in Picture"):
            found.append(handle)
    win32gui.EnumWindows(look, None)
    return found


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
    window = main_window(app.pid)
    check("the window opens", window is not None)
    if window is None:
        shot("no-window")
        return
    handle = window.handle
    try:
        use(app, window, handle, stub)
    except Exception:
        if app.poll() is None:
            describe(window, stub)
        else:
            check("the app is still running", False, f"exit code {app.returncode & 0xFFFFFFFF:#x}")
            windows_report()
        raise
    finally:
        if app.poll() is None:
            app.kill()


def windows_report():
    """What Windows wrote down about the crash, which names the part that failed."""
    time.sleep(5)
    print(subprocess.run(["powershell", "-NoProfile", "-Command",
                          "Get-WinEvent -FilterHashtable @{LogName='Application'; Level=2} -MaxEvents 4 | "
                          "ForEach-Object { $_.ProviderName; $_.Message }"], capture_output=True, text=True).stdout, flush=True)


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

    pauses(window, stub, said)
    screens(app, window, stub, text, said, press)
    review_duplicates(app, window, stub)

    started = time.time()
    press(text("Bravo"), double=True)
    check("the video is streamed", bool(wait(lambda: stub.asked("GET", "/v1/media/2", started), 40)))
    saved = wait(lambda: stub.asked("PUT", "/videos/2/watch", started), 40)
    first = json.loads(saved[0]["body"])["position"] if saved else 0
    check("it resumes at the saved place", 29 <= first < 40, f"first position saved: {first}")
    shot("3-playing-webm")

    started = time.time()
    press(text("Bravo"), button="right")
    choice = wait(lambda: next((e for w in Desktop(backend="uia").windows(process=app.pid)
                                for e in w.descendants(control_type="MenuItem") if e.window_text() == "Mark as Unwatched"), None))
    if check("the playing video can be marked", choice is not None):
        time.sleep(0.3)  # The menu is still sliding open.
        press(choice)

        def marks():
            sent = [json.loads(r["body"])["status"] for r in stub.asked("PUT", "/videos/2/watch", started)]
            return sent[sent.index("unwatched"):] if "unwatched" in sent else []

        check("the mark is sent", bool(wait(marks)))
        time.sleep(9)  # Without the mark, a position is saved every 5 seconds.
        check("playing on keeps the mark", marks() == ["unwatched"], f"{marks()}")

    started = time.time()
    press(text("Alpha"), double=True)
    saved = wait(lambda: stub.asked("PUT", "/videos/1/watch", started), 40)
    check("another video plays from the start", bool(saved) and json.loads(saved[0]["body"])["position"] < 15)
    shot("4-playing-mp4")

    def player(name):
        return wait(lambda: next((e for w in Desktop(backend="uia").windows(process=app.pid)
                                  for e in w.descendants(control_type="Button") if e.window_text() == name), None))

    def area(e):
        r = e.rectangle()
        return r.left, r.top, r.right, r.bottom

    def player_area():
        return win32gui.GetWindowRect(player_windows(app.pid)[0])

    place, slot = area(window), player_area()
    width, height = win32api.GetSystemMetrics(0), win32api.GetSystemMetrics(1)
    for _ in range(int(os.environ.get("SMOKE_SWITCHES", 30))):
        press(player("Full screen"))
        wait(lambda: player_area()[3] >= height, 5)
        press(player("Leave full screen"))
        wait(lambda: player_area() == slot, 5)
    check("the app survives full screen many times", app.poll() is None)
    press(player("Full screen"))
    leave = player("Leave full screen")
    time.sleep(2)
    left, top, right, bottom = player_area()
    check("a video fills the whole screen", left <= 0 and top <= 0 and right >= width and bottom >= height
          and height - 60 < area(leave)[3] <= height, str((player_area(), area(leave))))
    shot("4-full-screen")
    press(leave)
    wait(lambda: player_area() == slot)
    check("the player comes back to its place", area(window) == place and player_area() == slot, str((player_area(), slot)))
    # The video is a minute long, and it has to play until the app closes.
    for _ in range(6):
        press(player("Back 10 seconds"))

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
    window.set_focus()
    keyboard.send_keys("^+d")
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

    window.set_focus()
    keyboard.send_keys("^+d")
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


def pauses(window, stub, said):
    """Pause and Resume for what the server does by itself."""
    def button(name):
        return wait(lambda: next((e for e in window.descendants(control_type="Button") if e.window_text() == name and e.is_enabled()), None))

    check("the sidebar shows the YouTube fetch", wait(lambda: said("Server asking YouTube · 3 of 9")) is not None)
    pause = button("Pause YouTube fetch")
    if check("the YouTube fetch can be paused", pause is not None):
        pause.invoke()
        check("the pause shows its end", bool(wait(lambda: stub.asked("POST", "/youtube/stop$"))) and wait(lambda: said("YouTube fetch paused until")) is not None)
        shot("2c-paused")
        resume = button("Resume YouTube fetch")
        if check("it can be resumed", resume is not None):
            resume.invoke()
            check("it goes on", bool(wait(lambda: stub.asked("POST", "/youtube/start$"))) and wait(lambda: said("Server asking YouTube")) is not None)
    finished = button("The rest is up to date")
    if check("finished work is one line", finished is not None):
        finished.invoke()
        check("it opens to say what was done", wait(lambda: said("Subjects saved.")) is not None)
        finished.invoke()
    stub.library.group_paused = time.time() + 86400  # On another device.
    started = time.time()
    button("Rescan").invoke()
    check("a rescan looks at the other work too", bool(wait(lambda: stub.asked("GET", "/group$", started)
                                                            and stub.asked("GET", "/thumbnails/frames", started))))
    check("a pause from another device shows", wait(lambda: said("Grouping paused until")) is not None)
    shot("2d-paused")
    resume = button("Resume grouping")
    if check("grouping can be resumed", resume is not None):
        resume.invoke()
        check("the server resumes grouping", bool(wait(lambda: stub.asked("POST", "/group/resume$")))
              and wait(lambda: said("Grouping paused until") is None) is not None)


def screens(app, window, stub, text, said, press):
    """The library status window, the details from the file, tags, the library menu and the shortcuts."""
    check("resolution and codec are shown", said("1080p (1920") is not None and said("H.264") is not None)
    check("the download day is shown", said("2019-03-02 or earlier") is not None)
    tag = wait(lambda: next((e for e in window.descendants(control_type="Button") if e.window_text() == "Woodworking"), None))
    check("a tag with a collection is a button", tag is not None)
    if tag:
        press(tag)
        check("it opens the collection", bool(wait(lambda: stub.asked("GET", "collection=woodworking"))))

    # The tag that was clicked is gone from the page by now, and the shortcuts have to work anyway.
    time.sleep(1)
    keyboard.send_keys("^+i")
    status = wait(lambda: next((w for w in Desktop(backend="uia").windows(process=app.pid) if w.window_text() == "Library Status"), None))
    check("Ctrl+Shift+I opens Library Status", status is not None)
    if status:
        check("it shows the figures", wait(lambda: next((e for e in status.descendants(control_type="Text")
                                                         if e.window_text() == "Running time"), None)) is not None)
        shows = lambda words: next((e for e in status.descendants(control_type="Text") if words in e.window_text()), None)
        check("a failed backup is a warning", wait(lambda: shows("failed. The disk is full.")) is not None)
        check("the last backup is shown", shows("Last backup: ") is not None)
        time.sleep(1)
        shot("7-status")
        status.set_focus()
        rect = status.rectangle().mid_point()
        mouse.scroll(coords=(rect.x, rect.y), wheel_dist=-60)
        time.sleep(1)
        gone = next((e for e in status.descendants() if "No longer on YouTube" in e.window_text() and e.is_visible()), None)
        check("the cleanup lists are there", gone is not None)
        if gone:
            press(gone)
            line = wait(lambda: next((e for e in status.descendants() if e.window_text() == "Filler 007" and e.is_visible()), None))
            shot("8-status-cleanup")
            started = time.time()
            if check("a list opens", line is not None):
                press(line)
                check("a line shows its video", bool(wait(lambda: stub.asked("GET", "/videos/7$", started))))
        review = next((e for e in status.descendants() if e.window_text() == "Review Duplicates"), None)
        if check("Library Status offers the duplicates", review is not None):
            review.invoke()
            windows = lambda: [w for w in Desktop(backend="uia").windows(process=app.pid) if w.window_text() == "Duplicates"]
            if check("they open from there", bool(wait(windows))):
                time.sleep(1)
                windows()[0].close()
        status.close()

    window.set_focus()
    keyboard.send_keys("^f")
    keyboard.send_keys("bravo", pause=0.05)
    check("Ctrl+F goes to search", bool(wait(lambda: stub.asked("GET", r"\?q=bravo"))))
    keyboard.send_keys("^a{BACKSPACE}")
    wait(lambda: text("Alpha"))

    layout = next(e for e in window.descendants(control_type="Button") if e.window_text() == "Grid")
    press(layout)
    time.sleep(2)
    shot("9-grid")
    press(next(e for e in window.descendants(control_type="Button") if e.window_text() == "List"))

    def library(name, quiet=False):
        # The toolbar is on its way back for a moment after a switch.
        press(wait(lambda: next((e for e in window.descendants(control_type="Button")
                                 if e.window_text() == "Library" and e.is_visible()), None)))
        item = wait(lambda: next((e for w in Desktop(backend="uia").windows(process=app.pid)
                                  for e in w.descendants(control_type="MenuItem") if e.window_text() == name), None))
        time.sleep(0.3)  # The menu is still sliding open.
        if (item is not None) if quiet else check(f"the library menu lists {name}", item is not None):
            press(item)

    library("archive two")
    check("the other library opens", wait(lambda: text("Other library video")) is not None)
    check("the video chosen before is not looked up there", not stub.asked("GET", r"other\.sqlite/videos/\d+$"))
    shot("10-other-library")
    library("archive")
    check("the first library opens again", wait(lambda: text("Bravo")) is not None)
    # Switching once ended the app now and then, so this does it many times.
    switches = int(os.environ.get("SMOKE_SWITCHES", 30))
    for turn in range(switches):
        name, video = (("archive two", "Other library video"), ("archive", "Bravo"))[turn % 2]
        if turn % 2 == 0:
            # A chosen video and a list that was just a grid, as a person would leave it.
            for label in ("Grid", "List"):
                press(next(e for e in window.descendants(control_type="Button") if e.window_text() == label))
                time.sleep(0.5)
            row = wait(lambda: text("Alpha"))
            if row:
                press(row)
                wait(lambda: said("A short test video."), 5)
        library(name, quiet=True)
        if wait(lambda: text(video) or app.poll() is not None) is None or app.poll() is not None:
            break
    check("the app survives many library switches", app.poll() is None and turn == switches - 1, f"{turn + 1} switches")
    window.set_focus()
    keyboard.send_keys("^,")
    check("Ctrl+comma opens Settings", wait(lambda: said("Open in External Player uses the app chosen here")) is not None)
    shot("11-settings")
    keyboard.send_keys("{ESC}")
    time.sleep(1)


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
