import base64, io, json, subprocess, sys, time
sys.path.insert(0, "windows/Smoke/demo")
import server
import win32gui
from PIL import ImageGrab
from pywinauto import mouse
import smoke
from smoke import DATA, wait
from smoke_use import Window

server.start()
import winreg
with winreg.CreateKey(winreg.HKEY_CURRENT_USER, r"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize") as k:
    for n in ("AppsUseLightTheme", "SystemUsesLightTheme"): winreg.SetValueEx(k, n, 0, winreg.REG_DWORD, 0)

def settings(layout):
    DATA.mkdir(parents=True, exist_ok=True)
    (DATA / "windows-settings.json").write_text(json.dumps({
        "IndexServerURL": "http://127.0.0.1:8799", "IndexServerToken": server.TOKEN, "DatabaseName": server.DATABASE,
        "StoredRoot": "/videos", "Layout": layout, "PlayerHeight": 360}))

def grab(name, box):
    for i in range(1):
        out = io.BytesIO(); ImageGrab.grab(bbox=box, all_screens=True).save(out, "JPEG", quality=94, subsampling=0)
        text = base64.b64encode(out.getvalue()).decode()
        print(f"@@BEGIN {name}")
        for k in range(0, len(text), 4000): print("@@" + text[k:k + 4000])
        print(f"@@END {name}", flush=True)

for layout in ("grid",):
    settings(layout)
    w = Window(None)
    try:
        handle = w.main.handle
        win32gui.MoveWindow(handle, 120, 40, 1640, 980, True)
        wait(lambda: w.said("Crossing the High Lakes on Foot"), 40); time.sleep(5)
        title = next(e for e in w.main.descendants(control_type="Text") if e.window_text() == "Crossing the High Lakes on Foot")
        w.press(title); time.sleep(4)
        import ctypes
        r = ctypes.wintypes.RECT() if hasattr(ctypes, "wintypes") else None
        from ctypes import wintypes
        r = wintypes.RECT(); ctypes.windll.dwmapi.DwmGetWindowAttribute(handle, 9, ctypes.byref(r), 16)
        box = (r.left, r.top, r.right, r.bottom)
        mouse.move(coords=(5, 5)); time.sleep(1)
        grab(layout + "-details", box)
        w.press(title, double=True); time.sleep(9)
        mouse.move(coords=(5, 5)); time.sleep(4)
        grab(layout + "-playing", box)
    finally:
        w.app.kill(); time.sleep(2)
