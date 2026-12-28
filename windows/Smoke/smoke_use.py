"""Uses the lists, the filters, the marks and the settings as a person would.

usage: python smoke_use.py <folder with YouTubeDLViewer.exe> <folder for screenshots>
"""

import json
import subprocess
import time

from PIL import ImageGrab
from pywinauto import Desktop, keyboard, mouse

from smoke import APP, check, describe, point, run, shot, wait, windows_report, write_settings
from stub_server import StubServer

NAMES = ["Delta 10", "Alpha", "Echo 9", "Bravo", "Charlie"]


class Window:
    def __init__(self, stub):
        self.stub = stub
        self.app = subprocess.Popen([APP / "YouTubeDLViewer.exe"])
        self.main = wait(lambda: next((w for w in self.windows() if w.is_visible()), None), 60)

    def windows(self):
        return Desktop(backend="uia").windows(process=self.app.pid)

    def find(self, name, kind="Text"):
        return next((e for e in self.main.descendants(control_type=kind) if e.window_text() == name and e.is_visible()), None)

    def said(self, part):
        return next((e.window_text() for e in self.main.descendants(control_type="Text") if part in e.window_text()), None)

    def press(self, element, double=False, button="left"):
        point = element.rectangle().mid_point()
        (mouse.double_click if double else mouse.click)(button=button, coords=(point.x, point.y))

    def button(self, name):
        self.press(wait(lambda: self.find(name, "Button")))

    def choose(self, name, kind="MenuItem"):
        item = wait(lambda: next((e for w in self.windows() for e in w.descendants(control_type=kind)
                                  if e.window_text() == name and e.is_visible()), None))
        time.sleep(0.4)  # The menu is still sliding open.
        self.press(item)

    def order(self):
        """The videos on screen, from the top down, or from the left in the grid."""
        found = {}
        for element in self.main.descendants(control_type="Text"):
            if element.window_text() in NAMES and element.is_visible():
                place = element.rectangle()
                if self.left < place.left < self.right:
                    found[element.window_text()] = (place.top // 20, place.left)
        return sorted(found, key=found.get)

    def shows(self, name, *wanted):
        found = wait(lambda: self.order() == list(wanted), 10)
        check(name, found is not None, f"{self.order()}" if found is None else "")

    def sidebar(self, name):
        self.press(wait(lambda: next(e for e in self.main.descendants(control_type="ListItem")
                                     if e.window_text() == name and e.rectangle().right <= self.left)))


def main():
    stub = StubServer()
    library = stub.library
    now = time.time()
    library.videos = {number: library.video(number, name, "alpha.mp4" if number % 2 else "bravo.webm", now - 86400 * number)
                      for number, name in enumerate(NAMES, 1)}
    for number, video in library.videos.items():
        video.update(channel=("Zeta", "Eta")[number % 2], durationSort=600 - 100 * number, sizeSort=1000000 * (number * 7 % 5 + 1),
                     thumbnailPath=f"/archive/{video['title']}/{'alpha' if number % 2 else 'bravo'}.jpg")
    library.videos[2].update(watchStatus="inProgress", watchPosition=100)
    library.videos[3].update(watchStatus="watched")
    stub.start()
    write_settings(f"http://127.0.0.1:{stub.port}")
    window = Window(stub)
    try:
        use(window, stub)
    except Exception:
        shot("use-stopped")
        if window.app.poll() is None:
            describe(window.main, stub)
        else:
            check("the app is still running", False, f"{window.app.returncode & 0xFFFFFFFF:#x}")
            windows_report()
        raise
    finally:
        if window.app.poll() is None:
            window.app.kill()


def use(window, stub):
    library = stub.library
    wait(lambda: window.find("Title", "Button"), 40)
    header = window.find("Title", "Button").rectangle()
    size = window.find("Size", "Button").rectangle()
    window.left, window.right = header.left - 20, size.right
    window.shows("the newest video is first", *NAMES)
    shot("use-1-list")

    # Sorting.
    window.button("Title")
    window.shows("titles sort as a person counts", "Alpha", "Bravo", "Charlie", "Delta 10", "Echo 9")
    window.button("Title")
    window.shows("a second click turns the order around", "Echo 9", "Delta 10", "Charlie", "Bravo", "Alpha")
    window.button("Duration")
    window.shows("the longest first", *NAMES)
    window.button("Size")
    window.shows("the largest first", *sorted(NAMES, key=lambda n: -library.videos[NAMES.index(n) + 1]["sizeSort"]))
    window.button("Progress")
    check("progress sorts", set(window.order()) == set(NAMES), f"{window.order()}")
    window.button("Channel")
    check("channels sort", [NAMES.index(n) % 2 for n in window.order()] in ([0, 0, 0, 1, 1], [1, 1, 0, 0, 0]), f"{window.order()}")
    window.button("Date")
    window.shows("back to the newest", *NAMES)

    # Filters.
    def watch(name):
        time.sleep(1)  # The menu before it is still closing.
        window.press(next(e for e in window.main.descendants(control_type="Button") if e.window_text().startswith("Watch state")))
        time.sleep(0.5)
        window.choose(name)

    watch("Still to watch")
    window.shows("still to watch", "Delta 10", "Alpha", "Bravo", "Charlie")
    watch("In progress")
    window.shows("in progress", "Alpha")
    watch("Watched")
    window.shows("watched", "Echo 9")
    window.press(window.find("Echo 9"))
    window.button("Mark as Unwatched")
    window.shows("a video that no longer fits leaves the list")
    check("the empty list says so", wait(lambda: window.find("Nothing Matches")) is not None)
    shot("use-2-nothing")
    window.button("Show All Videos")
    window.shows("everything shows again", *NAMES)

    # Favorites.
    window.press(window.find("Bravo"))
    window.button("Favorite")
    check("the favorite is stored", bool(wait(lambda: library.videos[4]["isFavorite"])))
    check("the button says so", wait(lambda: window.find("Favorited", "Button")) is not None)
    window.button("Show favorites")
    window.shows("only the favorite shows", "Bravo")
    window.button("Showing favorites")
    window.shows("all of them show again", *NAMES)
    window.sidebar("Favorites")
    window.shows("Favorites in the sidebar", "Bravo")
    window.sidebar("Woodworking")
    window.shows("a collection in the sidebar", "Delta 10", "Alpha")
    window.sidebar("Recent")
    check("Recent is empty", wait(lambda: window.find("No Recent Videos")) is not None)
    window.sidebar("All Videos")
    window.shows("All Videos in the sidebar", *NAMES)

    # Search.
    window.main.set_focus()
    keyboard.send_keys("^f")
    keyboard.send_keys("webm", pause=0.05)
    window.shows("search looks at filenames", "Alpha", "Bravo")
    window.press(next(e for e in window.main.descendants(control_type="ComboBox") if e.window_text() == "Where to search"))
    window.choose("Metadata", "ListItem")
    check("search in metadata only", wait(lambda: window.find("No Matches")) is not None)
    window.button("Show All Videos")
    window.shows("the search is cleared", *NAMES)
    box = next(e for e in window.main.descendants(control_type="Edit") if e.is_visible())
    check("the search field is empty", box.window_text() in ("", "Search videos") or not box.get_value(), box.window_text())
    window.press(next(e for e in window.main.descendants(control_type="ComboBox") if e.window_text() == "Where to search"))
    window.choose("Everywhere", "ListItem")

    # Several videos.
    def several(label):
        window.press(window.find("Alpha"))
        time.sleep(0.6)
        keyboard.send_keys("{VK_SHIFT down}")
        window.press(window.find("Bravo"))
        keyboard.send_keys("{VK_SHIFT up}")
        check(f"{label}: Shift selects a range", wait(lambda: window.said("3 Videos Selected")) is not None)
        keyboard.send_keys("{VK_CONTROL down}")
        window.press(window.find("Echo 9"))
        keyboard.send_keys("{VK_CONTROL up}")
        check(f"{label}: Ctrl takes one out", wait(lambda: window.said("2 Videos Selected")) is not None)

    several("list")
    window.press(window.find("Bravo"), button="right")
    time.sleep(0.6)
    shot("use-3-menu")
    window.choose("Mark as Watched")
    check("both are marked", wait(lambda: [library.videos[n]["watchStatus"] for n in (2, 4)] == ["watched"] * 2) is not None)
    check("the others are not", all(library.videos[n]["watchStatus"] != "watched" for n in (1, 3, 5)))
    window.button("Grid")
    window.shows("the grid has the same order", *NAMES[:4])  # The fifth is further down.
    several("grid")
    shot("use-4-grid")
    channel = next(e for e in window.main.descendants(control_type="Text") if e.window_text() == "Zeta" and e.is_visible()).rectangle()
    words = ImageGrab.grab(bbox=(channel.left, channel.top, channel.right, channel.bottom)).convert("L").getextrema()
    check("the channel shows below the title", words[1] - words[0] > 60, f"{words}")
    window.press(window.find("Bravo"), button="right")
    window.choose("Mark as Unwatched")
    check("both are unmarked", wait(lambda: [library.videos[n]["watchStatus"] for n in (2, 4)] == ["unwatched"] * 2) is not None)
    started = time.time()
    window.press(window.find("Delta 10"), double=True)
    check("a card plays on a double click", bool(wait(lambda: stub.asked("GET", "/v1/media/1", started))))
    window.sidebar("Recent")
    window.shows("a played video is in Recent", "Delta 10")
    window.sidebar("All Videos")
    window.button("List")

    # What opens over the player.
    time.sleep(2)
    window.press(next(e for e in window.main.descendants(control_type="Button") if e.window_text().startswith("Watch state")))
    time.sleep(1)
    shot("use-5-filter-over-player")
    keyboard.send_keys("{ESC}")
    window.press(next(e for e in window.main.descendants(control_type="ComboBox") if e.window_text() == "Where to search"))
    time.sleep(1)
    shot("use-6-scope-over-player")
    keyboard.send_keys("{ESC}")
    window.main.set_focus()
    keyboard.send_keys("^,")
    check("Settings opens while a video plays", wait(lambda: window.find("Save", "Button")) is not None)
    time.sleep(1)
    shot("use-7-settings-over-player")
    keyboard.send_keys("{ESC}")
    time.sleep(1)

    # Picture in picture stays where it is put.
    def pip():
        return next(w for w in window.windows() if w.window_text() == "Picture in Picture").rectangle()

    window.button("Picture in picture")
    time.sleep(1.5)
    before = pip()
    x, y = before.mid_point().x, before.top + 40
    mouse.press(coords=(x, y))
    for step in range(1, 11):
        point(x - 30 * step, y - 20 * step)
    mouse.release(coords=(x - 300, y - 200))
    time.sleep(0.5)
    after = pip()
    check("picture in picture can be moved", abs(before.left - after.left - 300) < 5 and abs(before.top - after.top - 200) < 5, f"{before} {after}")
    shot("use-7b-pip")
    window.press(window.find("Delta 10"))
    window.button("Favorite")
    wait(lambda: library.videos[1]["isFavorite"])
    time.sleep(1)
    check("it stays there", pip() == after, f"{after} {pip()}")
    window.button("Back in Window")
    time.sleep(1)

    # The keyboard.
    window.press(window.find("Alpha"))
    started = time.time()
    keyboard.send_keys("^{ENTER}")
    check("Ctrl+Enter plays", bool(wait(lambda: stub.asked("GET", "/v1/media/2", started))))
    keyboard.send_keys("{DOWN}")
    check("the arrow keys choose the next one", bool(wait(lambda: stub.asked("GET", "/videos/3$", started))))

    # A search can hide the selected video. Its details stay, and so does its Play button.
    window.main.set_focus()
    keyboard.send_keys("^f")
    keyboard.send_keys("webm", pause=0.05)
    window.shows("the search hides the selected video", "Alpha", "Bravo")
    started = time.time()
    window.button("Play")
    check("a video that a search hides still plays", bool(wait(lambda: stub.asked("GET", "/v1/media/3", started))))
    window.main.set_focus()
    keyboard.send_keys("^f")
    keyboard.send_keys("^a{DELETE}")
    window.shows("the list is back after the search", *NAMES)

    # A click while the server scans.
    library.scan_ends = time.time() + 12
    window.button("Rescan")
    check("the scan shows", wait(lambda: window.said("Scanning…")) is not None)
    spot = wait(lambda: window.find("Favorite", "Button")).rectangle().mid_point()
    point(spot.x - 3, spot.y)
    point(spot.x, spot.y)
    mouse.press(coords=(spot.x, spot.y))
    time.sleep(1.5)
    point(spot.x + 1, spot.y)
    mouse.release(coords=(spot.x, spot.y))
    check("a slow click works while the server scans", wait(lambda: library.videos[3]["isFavorite"], 5) is not None)
    window.button("Stop")
    check("a scan can be stopped", bool(wait(lambda: stub.asked("POST", "/rescan/stop"))) and wait(lambda: window.find("Rescan", "Button")) is not None)

    # Settings.
    def settings(token):
        window.main.set_focus()
        keyboard.send_keys("^,")
        wait(lambda: window.find("Save", "Button"))
        time.sleep(0.8)
        window.press(next(e for e in window.main.descendants(control_type="Edit") if e.element_info.name.startswith("Access token")))
        keyboard.send_keys(token)
        shot("use-8-settings")
        window.button("Save")

    settings("wrong")
    check("a wrong token is explained", wait(lambda: window.said("access token is wrong") or window.said("token")) is not None)
    time.sleep(1)
    shot("use-9-wrong-token")
    describe(window.main, stub)
    box = next((e for e in window.main.descendants(control_type="Edit")
                if e.element_info.automation_id == "ServerTokenBox" and e.is_visible()), None)
    if check("the token can be entered again", box is not None):
        window.press(box)
        keyboard.send_keys("smoke-token")
        window.button("Open library")
        window.shows("the library opens again", *NAMES)
    shot("use-10-end")
    window.main.close()
    check("the app closes", wait(lambda: window.app.poll() is not None, 15) is not None)


if __name__ == "__main__":
    run(main)
