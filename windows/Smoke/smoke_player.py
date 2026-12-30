"""Uses the player as a person would, many times over, and looks at the picture and listens to the sound.

usage: python smoke_player.py <folder with YouTubeDLViewer.exe> <folder for screenshots> [switches] [places] [controls] [trouble]

Each test video has its own colour and its own tone, so a picture or a sound that belongs to another video is noticed.
"""

import itertools
import json
import os
import random
import shutil
import subprocess
import sys
import threading
import time
from pathlib import Path

import imageio_ffmpeg
import numpy
import win32gui
from PIL import ImageGrab
from pywinauto import Desktop, keyboard, mouse

import stub_server
from smoke import APP, DATA, check, failures, main_window, player_windows, point, run, shot, wait, windows_report, write_settings
from stub_server import StubServer

LENGTH = 240
# Title, file, colour, tone, and how to make it.
VIDEOS = {
    1: ("Alpha", "av1.mp4", (255, 0, 0), 440, "-c:v libaom-av1 -cpu-used 8 -usage realtime -row-mt 1 -c:a aac"),
    2: ("Bravo", "vp9.webm", (0, 255, 0), 660, "-c:v libvpx-vp9 -deadline realtime -cpu-used 8 -row-mt 1 -c:a libopus"),
    3: ("Charlie", "h264.mp4", (0, 0, 255), 880, "-c:v libx264 -preset ultrafast -c:a aac"),
    4: ("Delta", "hevc.mkv", (255, 255, 0), 1100, "-c:v libx265 -preset ultrafast -x265-params log-level=error -c:a aac"),
    5: ("Echo", "av1.webm", (255, 0, 255), 1320, "-c:v libaom-av1 -cpu-used 8 -usage realtime -row-mt 1 -c:a libopus"),
}
BROKEN = 6  # In the list, but not a video.


def make_videos(folder):
    folder.mkdir(exist_ok=True)
    for image in (Path(__file__).parent / "media").glob("*.jpg"):
        shutil.copy(image, folder)
    making = []
    for _, name, colour, tone, codecs in VIDEOS.values():
        if not (folder / name).exists():
            box = "0x%02x%02x%02x" % colour
            making.append(subprocess.Popen(
                [imageio_ffmpeg.get_ffmpeg_exe(), "-y", "-loglevel", "error",
                 "-f", "lavfi", "-i", f"testsrc2=s=1280x720:r=30:d={LENGTH},noise=alls=12:allf=t,"
                 f"drawbox=x=0:y=200:w=400:h=300:color={box}:t=fill,format=yuv420p",
                 "-f", "lavfi", "-i", f"sine=f={tone}:r=48000:d={LENGTH}", *codecs.split(), "-b:v", "2M", "-g", "150", "-shortest", str(folder / name)]))
    if any([each.wait() for each in making]):
        raise RuntimeError("A test video could not be made.")
    (folder / "broken.mp4").write_bytes(b"This is not a video. " * 5000)
    print("videos:", {file.name: file.stat().st_size for file in folder.iterdir()}, flush=True)


class Ear:
    """The loudness of each tone. Without a sound device there is nothing to hear, and the checks say so."""

    def __init__(self):
        self.tones = {video: each[3] for video, each in VIDEOS.items()}
        self.heard = []
        self.listener = subprocess.Popen([sys.executable, Path(__file__).with_name("smoke_sound.py"), *map(str, self.tones.values())],
                                         stdout=subprocess.PIPE, text=True)
        threading.Thread(target=self.read, daemon=True).start()
        self.works = wait(lambda: self.heard, 20) is not None

    def read(self):
        for line in self.listener.stdout:
            entry = json.loads(line)
            self.heard.append((entry["at"], dict(zip(self.tones, entry["levels"]))))

    def now(self, seconds=1.0):
        """The videos that are heard from this moment on."""
        started = time.time() + 0.3
        time.sleep(seconds + 0.3)
        entries = [levels for at, levels in self.heard if at >= started + 0.25]
        # A video's own tone is about 0.1. A busy machine leaves gaps in the recording, and they spread some of it, up to 0.0035, to other tones.
        return {video for levels in entries for video, level in levels.items() if level > 0.01}


class Player:
    def __init__(self, stub):
        self.stub = stub
        self.app = subprocess.Popen([APP / "YouTubeDLViewer.exe"])
        self.window = main_window(self.app.pid)
        wait(lambda: self.text("Bravo"), 40)

    def text(self, name):
        return next((e for e in self.window.descendants(control_type="Text") if e.window_text() == name and e.is_visible()), None)

    def press(self, element, double=False):
        point = element.rectangle().mid_point()
        (mouse.double_click if double else mouse.click)(coords=(point.x, point.y))

    def button(self, *names):
        return wait(lambda: next((e for w in Desktop(backend="uia").windows(process=self.app.pid) for e in w.descendants(control_type="Button")
                                  if e.window_text() in names and e.is_visible()), None), 10)

    def pause(self, name):
        """The button in the player that pauses and plays, when it has this name. The details can have a Play button too."""
        return wait(lambda: next((e for w in Desktop(backend="uia").windows(process=self.app.pid) for e in w.descendants(control_type="Button")
                                  if e.element_info.automation_id == "PauseButton" and e.window_text() == name), None), 10)

    def grab(self):
        handles = player_windows(self.app.pid)
        if len(handles) != 1:
            return None
        return numpy.asarray(ImageGrab.grab(bbox=win32gui.GetWindowRect(handles[0]), all_screens=True).convert("RGB")).astype(int)

    def picture(self):
        """The video whose colour is shown, or None, and how much of the picture moved."""
        first = self.grab()
        time.sleep(0.7)
        second = self.grab()
        if first is None or second is None or first.shape != second.shape:
            return None, 0
        height, width, _ = second.shape
        spot = second[int(height * 0.45), int(width * 0.1)]
        video = min(VIDEOS, key=lambda each: abs(spot - VIDEOS[each][2]).sum())
        return (video if abs(spot - VIDEOS[video][2]).sum() < 150 else None), abs(first - second)[:int(height * 0.75)].mean()

    def clock(self):
        """The time beside the slider, in seconds."""
        for window in Desktop(backend="uia").windows(process=self.app.pid):
            for element in window.descendants(control_type="Text"):
                if element.element_info.automation_id == "PlayerTime":
                    parts = element.window_text().split(":")
                    return int(parts[0]) * 60 + int(parts[1])
        return None

    def play(self, video, how="double"):
        title = VIDEOS[video][0] if video in VIDEOS else "Foxtrot"
        row = wait(lambda: self.text(title))
        if how == "double":
            self.press(row, double=True)
        else:
            self.press(row)
            wait(lambda: self.button("Mark as Watched", "Mark as Unwatched"))
            time.sleep(1)
            # The player belongs to this window too, and its button is called Play while it is paused.
            self.press(next(e for e in self.window.descendants(control_type="Button") if e.window_text() in ("Play", "Resume")
                            and e.is_visible() and e.element_info.automation_id != "PauseButton"))


def use(player, ear, stub):
    def state(video, playing=True):
        shown, moved = player.picture()
        heard = ear.now() if ear.works else None
        first = player.clock()
        time.sleep(1.6)
        second = player.clock()
        return {"picture": shown, "moved": round(float(moved), 2), "heard": heard, "clock": (first, second),
                "open": sorted(stub.library.playing)}

    def right(found, video, playing):
        first, second = found["clock"]
        if first is None or second is None:
            return False
        moves = (second > first and found["moved"] > 0.3) if playing else (second == first and found["moved"] < 0.3)
        return (found["picture"] == video and moves and found["heard"] in (None, {video} if playing else set())
                and all(each == video for each in found["open"]))

    def good(name, video, playing=True, seconds=25):
        """Waits until everything about the player is right for this video, and then looks once more."""
        end = time.time() + seconds
        while True:
            found = state(video)
            if right(found, video, playing):
                found = state(video)
                if right(found, video, playing):
                    return check(name, True)
            if player.app.poll() is not None:
                raise RuntimeError(f"The app ended with {player.app.poll():#x} at: {name}")
            if time.time() > end:
                shot("failed-" + name.replace(" ", "-").replace(":", "")[:60])
                return check(name, False, f"wanted {video}, found {found}")

    def title(video):
        return VIDEOS[video][1]

    rounds = int(os.environ.get("SMOKE_ROUNDS", 1))
    print("sound:", "heard" if ear.works else "this machine has none, so it is not checked", flush=True)
    choice = random.Random(4)
    def switches(number):
        # Each kind of video to each other kind.
        order = [1]
        pairs = set(itertools.permutations(VIDEOS, 2))
        while pairs:
            options = [pair for pair in sorted(pairs) if pair[0] == order[-1]]
            if options:
                pair = choice.choice(options)
                pairs.discard(pair)
                order.append(pair[1])
            else:
                order.append(min(pairs)[0])
        player.play(order[0])
        good(f"{number}: {title(order[0])} plays", order[0])
        for turn, (before, video) in enumerate(zip(order, order[1:])):
            how = ("double", "details")[turn % 2]
            paused = turn % 3 == 2
            if paused:
                player.press(player.pause("Pause"))
                good(f"{number}: {title(before)} pauses", before, playing=False)
            player.play(video, how)
            good(f"{number}: {title(before)} to {title(video)}, {how}{', paused' if paused else ''}", video)

        for turn in range(4):
            last = choice.sample(sorted(VIDEOS), 5)
            for video in last:
                player.play(video)
                time.sleep(choice.uniform(0, 1.2))
            good(f"{number}: five quick switches end at {title(last[-1])}", last[-1])

    def places(number):
        player.play(5)
        good(f"{number}: a video before full screen", 5)
        player.press(player.button("Full screen"))
        good(f"{number}: full screen", 5)
        player.press(player.button("Leave full screen"))
        good(f"{number}: out of full screen", 5)
        for video in (1, 3, 4, 2, 5):
            player.play(video)
            wait(lambda: player.picture()[0] == video, 10)
            player.press(player.button("Full screen"))
            good(f"{number}: {title(video)} in full screen", video)
            player.press(player.button("Leave full screen"))
            time.sleep(1)
        player.press(player.button("Picture in picture"))
        good(f"{number}: picture in picture", 5)
        for video in (2, 1, 4, 3, 5, 1):
            player.play(video, ("double", "details")[video % 2])
            good(f"{number}: {title(video)} in picture in picture", video)
        player.press(player.button("Close picture in picture"))
        good(f"{number}: back in the window", 1)

    def controls(number):
        # The controls, for each kind of video.
        for video in VIDEOS:
            player.play(video)
            good(f"{number}: {title(video)} before the controls", video)
            before = player.clock()
            for _ in range(3):
                player.press(player.button("Forward 10 seconds"))
            good(f"{number}: {title(video)} skips forward", video)
            after = player.clock()
            check(f"{number}: {title(video)} is 30 seconds further", 28 <= after - before <= 60, f"{before} to {after}")
            player.press(player.button("Back 10 seconds"))
            good(f"{number}: {title(video)} skips back", video)
            slide(player, 0.5)
            good(f"{number}: {title(video)} plays from the middle", video)
            middle = player.clock()
            check(f"{number}: {title(video)} is at the middle", LENGTH * 0.45 <= middle <= LENGTH * 0.65, f"{middle}")
            player.press(player.pause("Pause"))
            good(f"{number}: {title(video)} pauses at the middle", video, playing=False)
            slide(player, 0.25)
            time.sleep(1)
            player.press(player.pause("Play"))
            good(f"{number}: {title(video)} moved while paused", video)
            quarter = player.clock()
            check(f"{number}: {title(video)} is at a quarter", LENGTH * 0.2 <= quarter <= LENGTH * 0.42, f"{quarter}")
            # Another video, and back to the saved place.
            other = video % 5 + 1
            player.play(other)
            good(f"{number}: {title(other)} after the controls", other)
            player.play(video)
            good(f"{number}: {title(video)} resumes", video)
            resumed = player.clock()
            check(f"{number}: {title(video)} goes on where it was", quarter - 2 <= resumed <= quarter + 45, f"{quarter} to {resumed}")
            slide(player, 1)  # To the very end.
            ended = wait(lambda: stub.library.videos[video]["watchStatus"] == "watched" and player.pause("Play"), 40)
            check(f"{number}: {title(video)} plays to the end", ended is not None, f"{player.clock()}")
            time.sleep(2)
            check(f"{number}: {title(video)} is silent after the end", not ear.works or not ear.now(), "")
            if video % 2:
                player.press(player.pause("Play"))
                good(f"{number}: {title(video)} plays again", video)

    def trouble(number):
        player.play(BROKEN)
        time.sleep(4)
        shown, heard = player.picture()[0], ear.now() if ear.works else set()
        check(f"{number}: a file that can't play leaves nothing of the last video", shown is None and not heard, f"{shown}, {heard}")
        shot(f"player-broken-{number}")
        player.play(4)
        good(f"{number}: a video plays after it", 4)
        check(f"{number}: the screen stays on while it plays", keeps_screen_on())
        player.press(player.pause("Pause"))
        good(f"{number}: it pauses", 4, playing=False)
        check(f"{number}: the screen may turn off while it is paused", not keeps_screen_on())
        player.press(player.pause("Play"))
        good(f"{number}: it plays again", 4)
        check(f"{number}: the screen stays on again", keeps_screen_on())
        player.window.minimize()
        time.sleep(2)
        player.window.restore()
        good(f"{number}: plays on after the window was minimized", 4)
        player.play(1)
        good(f"{number}: another video after that", 1)
        # Another device plays Charlie further than the list here says.
        stub.library.watched_elsewhere(3, 150)
        player.play(3)
        good(f"{number}: a video that another device played", 3)
        clock = player.clock()
        check(f"{number}: it goes on where the other device was", 148 <= clock <= 195, f"{clock}")
        # The progress that this app stores now must not hide what the other device changed.
        stub.library.watched_elsewhere(2, 77)
        wait(lambda: stub.library.videos[3]["watchPosition"] > clock + 6, 20)
        started = time.time()
        player.window.minimize()
        time.sleep(1)
        player.window.restore()
        check(f"{number}: other progress is noticed while a video plays",
              bool(wait(lambda: stub.asked("GET", r"/videos\?", started), 10)))
        time.sleep(12)
        started = time.time()
        player.window.minimize()
        time.sleep(1)
        player.window.restore()
        check(f"{number}: the app asks again", bool(wait(lambda: stub.asked("GET", "/info", started), 10)))
        time.sleep(3)
        check(f"{number}: its own progress downloads no list", not stub.asked("GET", r"/videos\?", started))
        shot(f"player-{number}")

    # The parts do not need each other, so they can run on different machines.
    parts = {"switches": switches, "places": places, "controls": controls, "trouble": trouble}
    for number in range(rounds):
        for name in sys.argv[3:] or parts:
            parts[name](number)
    player.window.close()
    check("the app closes", wait(lambda: player.app.poll() is not None, 10) is not None)
    check("the screen may turn off after it", not keeps_screen_on())
    check("nothing is heard after it", not ear.works or not ear.now())


def keeps_screen_on():
    """Whether Windows lists this app among the programs that keep the display on."""
    time.sleep(1)
    said = subprocess.run(["powercfg", "/requests"], capture_output=True, text=True, check=True).stdout
    if "DISPLAY:" not in said:
        raise RuntimeError(f"powercfg said: {said}")
    print("powercfg:", " | ".join(said.split()), flush=True)
    return "YouTubeDLViewer.exe" in said.split("DISPLAY:")[1].split("SYSTEM:")[0]


def slide(player, share):
    """Drags the slider to a part of its length."""
    slider = wait(lambda: next(e for w in Desktop(backend="uia").windows(process=player.app.pid) for e in w.descendants(control_type="Slider")))
    area = slider.rectangle()
    y = area.mid_point().y
    mouse.press(coords=(area.left + area.width() // 3, y))
    x = area.left + 9 + int((area.width() - 18) * share)
    for step in range(-5, 1):
        point(x + step, y)
    mouse.release(coords=(x, y))


def steps():
    folder = Path("player-media").resolve()
    make_videos(folder)
    stub_server.MEDIA = folder
    stub = StubServer()
    for number, (name, file, *_) in VIDEOS.items():
        stub.library.videos[number].update(title=name, filename=file, durationSort=LENGTH, watchStatus="unwatched", watchPosition=0)
    stub.library.videos[BROKEN].update(title="Foxtrot", filename="broken.mp4")
    stub.start()
    write_settings(f"http://127.0.0.1:{stub.port}")
    ear = Ear()
    player = Player(stub)
    try:
        use(player, ear, stub)
    finally:
        if player.app.poll() is None:
            player.app.kill()
        elif player.app.returncode:
            windows_report()
        ear.listener.kill()


if __name__ == "__main__":
    run(steps)
