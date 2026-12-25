"""Clicks and drags in the running app's window with the mouse, as a person would. Used by smoke_test.sh.

Leaves sidebar.png in the current folder, which shows the window with the sidebar hidden.
"""

import json
import subprocess
import sys
import time

import AppKit
import Quartz

APP = "com.austinbaccus.cv-scout"


def window() -> dict:
    app = AppKit.NSRunningApplication.runningApplicationsWithBundleIdentifier_(APP)[0]
    app.activateWithOptions_(AppKit.NSApplicationActivateIgnoringOtherApps)
    windows = Quartz.CGWindowListCopyWindowInfo(Quartz.kCGWindowListOptionOnScreenOnly, Quartz.kCGNullWindowID)
    [found] = [w for w in windows if w["kCGWindowOwnerPID"] == app.processIdentifier() and w["kCGWindowLayer"] == 0]
    return {name: int(value) for name, value in found["kCGWindowBounds"].items()}


def mouse(kind: int, x: float, y: float, clicks: int = 1) -> None:
    event = Quartz.CGEventCreateMouseEvent(None, kind, (x, y), Quartz.kCGMouseButtonLeft)
    Quartz.CGEventSetIntegerValueField(event, Quartz.kCGMouseEventClickState, clicks)
    Quartz.CGEventPost(Quartz.kCGHIDEventTap, event)
    time.sleep(0.05)


def click(x: float, y: float, clicks: int = 1) -> None:
    mouse(Quartz.kCGEventMouseMoved, x, y)
    for n in range(1, clicks + 1):
        mouse(Quartz.kCGEventLeftMouseDown, x, y, n)
        mouse(Quartz.kCGEventLeftMouseUp, x, y, n)


def drag(x: float, y: float, by: int) -> None:
    mouse(Quartz.kCGEventMouseMoved, x, y)
    mouse(Quartz.kCGEventLeftMouseDown, x, y)
    time.sleep(0.3)
    for step in range(1, 11):
        mouse(Quartz.kCGEventLeftMouseDragged, x + by * step / 10, y + by * step / 10)
    mouse(Quartz.kCGEventLeftMouseUp, x + by, y + by)
    time.sleep(1)


def picture(name: str) -> bytes:
    """The part of the window where the page names are."""
    w = window()
    subprocess.run(["screencapture", "-x", "-R", f"{w['X'] + 8},{w['Y'] + 50},180,250", name], check=True)
    with open(name, "rb") as file:
        return file.read()


def check(ok: bool, problem: str) -> None:
    print(json.dumps(window()), "ok" if ok else problem)
    if not ok:
        subprocess.run(["screencapture", "-x", "sidebar.png"], check=False)
        sys.exit(problem)


w = window()
time.sleep(1)
# The button is right of the three window buttons, in the middle of the 38 points of the bar.
button = (w["X"] + 98, w["Y"] + 19)
opened = picture("opened.png")
click(*button)
mouse(Quartz.kCGEventMouseMoved, w["X"] + 600, w["Y"] + 500)
time.sleep(1)
subprocess.run(["screencapture", "-x", "sidebar.png"], check=True)
check(picture("closed.png") != opened, "The sidebar button did nothing")
click(*button)
mouse(Quartz.kCGEventMouseMoved, w["X"] + 600, w["Y"] + 500)
time.sleep(1)
check(picture("closed.png") == opened, "The sidebar didn't come back")

for name, x in {"sidebar": 170, "page": 700}.items():
    before = window()
    drag(before["X"] + x, before["Y"] + 10, 40)
    after = window()
    check(after["X"] - before["X"] > 20 and after["Y"] - before["Y"] > 20, f"The window didn't move by the top of the {name}")
    drag(after["X"] + x, after["Y"] + 10, -40)

before = window()
click(before["X"] + 700, before["Y"] + 10, clicks=2)
time.sleep(1.5)
check(window() != before, "A double click on the top edge didn't zoom the window")
click(window()["X"] + 700, window()["Y"] + 10, clicks=2)
time.sleep(1.5)
