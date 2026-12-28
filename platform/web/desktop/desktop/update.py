"""Finds a newer release of the app on GitHub, and puts it in the place of this one."""

import hashlib
import json
import os
import platform
import plistlib
import shutil
import subprocess
import sys
import threading
import urllib.request
from pathlib import Path
from typing import NamedTuple

from . import settings
from .services import Problem

RELEASES = os.getenv("CV_SCOUT_RELEASES", "https://api.github.com/repos/austinbaccus/cv-scout/releases/latest")
NAME = "CV Scout Portable.app"
# Up to 0.2.5 and up to 0.2.24. The native Mac app has the second one now.
OLD_NAMES = ("Career Blops.app", "CV Scout.app")
_installing = threading.Lock()

# Runs on its own once the app has quit: $1 is the app's process, $2 the app, $3 the new one, and $4 where the old one goes.
# If the new one can't be put in place, the old one comes back.
SWITCH = """
while kill -0 "$1" 2>/dev/null; do sleep 0.2; done
rm -rf "$4"
if mv "$2" "$4"; then mv "$3" "$2" || mv "$4" "$2"; fi
rm -rf "$3" "$4"
open "$2"
"""


# $1 is the app's process, and $2 where the app is now.
OPEN_AGAIN = """
while kill -0 "$1" 2>/dev/null; do sleep 0.2; done
open "$2"
"""


class Release(NamedTuple):
    version: str
    page: str
    file: str
    sha256: str


def _numbers(version: str) -> tuple[int, ...]:
    return tuple(int(part) for part in version.split("."))


def _info(app: Path) -> dict:
    return plistlib.loads((app / "Contents" / "Info.plist").read_bytes())


def _this_app() -> Path:
    return Path(sys.executable).resolve().parents[2]


def current() -> str | None:
    """This app's version, or None when it runs from the source code."""
    return _info(_this_app())["CFBundleShortVersionString"] if settings.FROZEN else None


def _open(address: str):
    return urllib.request.urlopen(urllib.request.Request(address, headers={"User-Agent": "cv-scout"}), timeout=30)


def find() -> Release | None:
    """The newest release, if it's newer than this app."""
    version = current()
    if version is None:
        return None
    with _open(RELEASES) as answer:
        release = json.load(answer)
    newest = release["tag_name"].removeprefix("v")
    if _numbers(newest) <= _numbers(version):
        return None
    for asset in release["assets"]:
        if asset["name"].endswith(f"-{platform.machine()}.dmg"):
            sha256 = (asset.get("digest") or "").removeprefix("sha256:")
            return Release(newest, release["html_url"], asset["browser_download_url"], sha256)
    return None


def _tried() -> Path:
    return settings.DATA_DIR / "update" / "tried"


def failed(release: Release) -> bool:
    """Whether this release was installed before, and this is still the old app."""
    return _tried().exists() and _tried().read_text() == release.version


def install(release: Release) -> None:
    """Get the release ready next to this app. It takes over when this app has quit, which the caller has to do."""
    if not _installing.acquire(blocking=False):
        raise Problem("The update is already being installed.")
    try:
        app = _this_app()
        # macOS runs an app that wasn't moved out of its download from a hidden, read-only place.
        if "AppTranslocation" in app.parts or not os.access(app.parent, os.W_OK):
            raise Problem("The app can't replace itself where it is now. Move it to the Applications folder, and open it there.")
        new = app.with_name(".CV Scout Portable.new.app")
        shutil.rmtree(new, ignore_errors=True)
        try:
            _unpack(release, new)
        except BaseException:
            shutil.rmtree(new, ignore_errors=True)
            raise
        _tried().write_text(release.version)
        switch(os.getpid(), app, new)
    except (OSError, subprocess.CalledProcessError) as error:
        raise Problem(f"The update couldn't be installed: {error}") from error
    finally:
        _installing.release()


def _unpack(release: Release, new: Path) -> None:
    folder = _tried().parent
    shutil.rmtree(folder, ignore_errors=True)
    folder.mkdir(parents=True)
    dmg, disk = folder / "new.dmg", folder / "disk"
    download(release, dmg)
    disk.mkdir()
    subprocess.run(["hdiutil", "attach", dmg, "-nobrowse", "-readonly", "-mountpoint", disk], check=True, stdout=subprocess.DEVNULL)
    try:
        subprocess.run(["ditto", disk / NAME, new], check=True)
    finally:
        subprocess.run(["hdiutil", "detach", disk, "-force"], check=False, stdout=subprocess.DEVNULL)
    dmg.unlink()
    subprocess.run(["codesign", "--verify", "--strict", new], check=True)
    if _info(new)["CFBundleShortVersionString"] != release.version:
        raise Problem("The download isn't the version it should be. Try again later.")


def download(release: Release, target: Path) -> None:
    """The file has to be the one that GitHub lists for the release."""
    found = hashlib.sha256()
    with _open(release.file) as answer, open(target, "wb") as out:
        while data := answer.read(1 << 20):
            found.update(data)
            out.write(data)
    if found.hexdigest() != release.sha256:
        target.unlink()
        raise Problem("The download was damaged on the way. Try again.")


def take_new_name() -> bool:
    """An update from when the app had another name is put in that app's place, under that name. This gives it the new name and
    opens it again. Returns whether this app has to quit for that. If the name can't change, the app works as it is."""
    if not settings.FROZEN or _this_app().name not in OLD_NAMES:
        return False
    app = _this_app()
    new = app.with_name(NAME)
    if new.exists():
        return False
    try:
        app.rename(new)
    except OSError:
        return False
    _run_alone(OPEN_AGAIN, str(os.getpid()), new)
    return True


def switch(process: int, app: Path, new: Path) -> subprocess.Popen:
    return _run_alone(SWITCH, str(process), app, new, app.with_name(".CV Scout Portable.old.app"))


def _run_alone(script: str, *arguments) -> subprocess.Popen:
    """Run a script that goes on when the app has quit."""
    return subprocess.Popen(
        ["/bin/sh", "-c", script, "sh", *arguments],
        stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True,
    )  # fmt: skip
