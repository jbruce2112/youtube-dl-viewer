"""Checks that the built app stays in step with the server. Run it after smoke.py, which leaves a list to start from.

usage: python smoke_sync.py <folder with YouTubeDLViewer.exe> <folder for screenshots>
"""

import json
import subprocess
import time

from pywinauto import Desktop, mouse

from smoke import APP, check, describe, main_window, run, shot, wait, write_settings
from stub_server import StubServer


def main():
    stub = StubServer()
    write_settings(f"http://127.0.0.1:{stub.port}")
    app = subprocess.Popen([APP / "YouTubeDLViewer.exe"])
    window = main_window(app.pid)
    try:
        if check("the window opens without a server", window is not None):
            use(app, window, stub)
    except Exception:
        describe(window, stub)
        raise
    finally:
        if app.poll() is None:
            app.kill()


def use(app, window, stub):
    def element(name, kind):
        return next((e for e in window.descendants(control_type=kind) if e.window_text() == name and e.is_visible()), None)

    def said(part):
        return next((e.window_text() for e in window.descendants(control_type="Text") if part in e.window_text()), None)

    def press(found, button="left"):
        point = found.rectangle().mid_point()
        mouse.click(button=button, coords=(point.x, point.y))

    def double(found):
        point = found.rectangle().mid_point()
        mouse.double_click(coords=(point.x, point.y))

    def lists(since):
        return [r["path"] for r in stub.asked("GET", r"/videos\?", since)]

    def come_back():
        window.minimize()
        time.sleep(1)
        window.restore()
        window.set_focus()

    def layout(name):
        press(wait(lambda: element(name, "Button")))
        time.sleep(1)

    def rescan():
        started = time.time()
        press(wait(lambda: element("Rescan", "Button")))
        sent = wait(lambda: stub.asked("POST", "/rescan", started))
        return json.loads(sent[0]["body"]) if sent else None

    check("the last list shows without a server",
          wait(lambda: said("connects again when the server is back"), 40) is not None and element("Bravo", "Text") is not None)
    shot("7-offline")
    stub.start()
    check("it connects when the server is back", bool(wait(lambda: stub.asked("GET", "/group$"), 40)))
    check("the message goes away", bool(wait(lambda: said("connects again when the server is back") is None)))
    time.sleep(2)

    started = time.time()
    press(element("Bravo", "Text"), button="right")
    choice = wait(lambda: next((e for w in Desktop(backend="uia").windows(process=app.pid)
                                for e in w.descendants(control_type="MenuItem") if e.window_text() == "Mark as Watched"), None))
    if check("the menu opens", choice is not None):
        press(choice)
    check("the mark is stored", bool(wait(lambda: stub.asked("PUT", "/videos/2/watch", started))))
    time.sleep(2)
    check("a mark does not download the list", not lists(started), f"{len(lists(started))} times")
    shot("8-marked")

    started = time.time()
    come_back()
    check("coming back asks the server", bool(wait(lambda: stub.asked("GET", "/info", started))))
    time.sleep(2)
    check("no change downloads no list", not lists(started), f"{len(lists(started))} times")
    stub.library.videos[1000] = stub.library.video(1000, "Newcomer", "alpha.mp4", time.time())
    come_back()
    started = time.time() - 1
    check("a new video shows up", wait(lambda: element("Newcomer", "Text")) is not None)
    time.sleep(2)
    check("a change downloads the list once", len(lists(started)) == 1, f"{lists(started)}")
    # Nothing on screen has changed now, so the count starts again after this.
    stub.library.watched_elsewhere(1000, 30)
    started = time.time()
    come_back()
    time.sleep(3)
    check("progress from another device downloads the list once", len(lists(started)) == 1, f"{lists(started)}")
    shot("9-new-video")

    # Only the grid has pictures. The newcomer is at the top of it.
    layout("Grid")
    check("the grid shows its picture", bool(wait(lambda: stub.asked("GET", "/videos/1000/thumbnail"))))
    started = time.time()
    stub.library.thumbnail_arrives(1000, "bravo.jpg")
    check("a late thumbnail shows by itself", bool(wait(lambda: stub.asked("GET", "/videos/1000/thumbnail", started))))
    check("a late thumbnail does not download the list", not lists(started), f"{lists(started)}")
    time.sleep(1)
    shot("9-late-thumbnail")
    layout("List")

    stub.library.missing = 12
    check("a rescan includes subfolders", rescan() == {"includeSubfolders": True})
    check("it asks about missing videos", wait(lambda: element("12 Videos Are Missing", "Text")) is not None)
    time.sleep(1)
    shot("10-missing")
    started = time.time()
    press(element("Keep Them", "Button"))
    time.sleep(2)
    check("keeping them sends nothing", not stub.asked("POST", "/rescan", started) and stub.library.missing == 12)

    rescan()
    remove = wait(lambda: element("Remove from Library", "Button"))
    started = time.time()
    if check("it asks again", remove is not None):
        time.sleep(1)
        press(remove)
    sent = wait(lambda: stub.asked("POST", "/rescan", started))
    check("removing sends their number", bool(sent) and json.loads(sent[0]["body"]) == {"includeSubfolders": True, "confirmedRemovals": 12})
    check("the app is still running", app.poll() is None)

    # Another device can go on with a paused video. Closing the app must not pass the old place off as a new one.
    started = time.time()
    double(wait(lambda: element("Bravo", "Text")))
    check("a place is saved", bool(wait(lambda: stub.asked("PUT", "/videos/2/watch", started), 40)))
    time.sleep(2)
    press(wait(lambda: next((e for w in Desktop(backend="uia").windows(process=app.pid)
                             for e in w.descendants(control_type="Button") if e.window_text() == "Pause"), None)))
    time.sleep(6)
    started = time.time()
    window.close()
    check("the app closes", wait(lambda: app.poll() is not None) is not None)
    sent = stub.asked("PUT", "/videos/2/watch", started)
    check("a paused place says how old it is", bool(sent) and json.loads(sent[-1]["body"]).get("age", 0) >= 5,
          str([r["body"] for r in sent]))


if __name__ == "__main__":
    run(main)
