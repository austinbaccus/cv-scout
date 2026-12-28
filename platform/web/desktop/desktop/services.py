"""Starts the database, the core and the steps, each as its own program, and keeps them running."""

import fcntl
import os
import socket
import subprocess
import sys
import threading
import time
import urllib.request
from pathlib import Path

from . import database, settings

PROGRAMS = ("core", "finder", "resume-maker")
RESTART_SECONDS = 5


class Problem(Exception):
    """Something the person can act on, in words for them."""


def lock():
    """Make sure that only one app uses the data folder. Keep what this returns until the end."""
    _take_over_old_data()
    settings.DATA_DIR.mkdir(parents=True, exist_ok=True, mode=0o700)
    return _lock(settings.DATA_DIR, "CV Scout Portable is already open.")


def _lock(folder: Path, problem: str):
    file = open(folder / "lock", "w")
    try:
        fcntl.flock(file, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError:
        file.close()
        raise Problem(problem) from None
    return file


def _take_over_old_data() -> None:
    """The first time under the new name, everything saved under the old one comes along."""
    old = settings.DATA_DIR.with_name("Career Blops")
    if settings.DATA_DIR.exists() or not old.exists():
        return
    with _lock(old, "Career Blops, the old version of this app, is still open. Quit it, and then open CV Scout Portable again."):
        old.rename(settings.DATA_DIR)


def open_log(name: str):
    folder = settings.DATA_DIR / "logs"
    folder.mkdir(exist_ok=True)
    file = folder / f"{name}.log"
    if file.exists() and file.stat().st_size > 5_000_000:
        file.replace(folder / f"{name}.old.log")
    return open(file, "ab", buffering=0)


class Services:
    def __init__(self) -> None:
        self.settings = settings.load()
        self.url = f"http://127.0.0.1:{self.settings['PORT']}"
        self._stop = threading.Event()
        self._changing = threading.Lock()
        self._database: subprocess.Popen | None = None
        self._programs: dict[str, subprocess.Popen] = {}

    def start(self) -> None:
        """Returns once the website answers."""
        self._check_port()
        with self._changing:
            if self._stop.is_set():
                return
            with open_log("database") as log:
                self._database = database.start(log)
            for name in PROGRAMS:
                self._programs[name] = self._run(name)
        self._wait_for_core()
        threading.Thread(target=self._keep_running, daemon=True).start()

    def stop(self) -> None:
        self._stop.set()
        with self._changing:
            for program in self._programs.values():
                program.terminate()
            for program in self._programs.values():
                try:
                    program.wait(5)
                except subprocess.TimeoutExpired:
                    # It keeps its work in the core, so nothing is lost.
                    program.kill()
                    program.wait()
            if self._database:
                database.stop(self._database)

    def _check_port(self) -> None:
        port = int(self.settings["PORT"])
        # The programs of an app that was forced to quit need a moment to end.
        for _ in range(10):
            with socket.socket() as s:
                s.settimeout(1)
                if s.connect_ex(("127.0.0.1", port)) != 0:
                    return
            time.sleep(0.5)
        raise Problem(
            f"Another program already uses port {port}. Quit that program,"
            " or set another PORT in settings.env, in the data folder."
        )

    def _run(self, name: str) -> subprocess.Popen:
        command = [sys.executable, name] if settings.FROZEN else [sys.executable, "-m", "desktop", name]
        env = os.environ | {
            "DATABASE_URL": database.url(),
            "WEB_DIR": str(settings.WEB_DIR),
            "DOCS_DIR": str(settings.RESOURCES / "docs"),
            "INSTRUCTIONS_DIR": str(settings.RESOURCES / "instructions"),
            "COMPANIES_FILE": str(settings.COMPANIES_FILE),
            "RESUMES_DIR": str(settings.DATA_DIR / "resumes"),
            "CLAUDE_DIR": str(Path.home() / ".claude"),
            "CORE_URL": self.url,
            "PYTHONUNBUFFERED": "1",
        }
        if name != "core":
            # Only the core connects to the database.
            del env["DATABASE_URL"]
        with open_log(name) as log:
            # The program stops when this pipe closes, so none is left behind if the app is forced to quit.
            return subprocess.Popen(command, env=env | self.settings, stdin=subprocess.PIPE, stdout=log, stderr=log)

    def _wait_for_core(self) -> None:
        direct = urllib.request.build_opener(urllib.request.ProxyHandler({}))
        end = time.monotonic() + 90
        while not self._stop.is_set():
            try:
                direct.open(f"{self.url}/api/health", timeout=5).close()
                return
            except OSError:
                if self._programs["core"].poll() is not None or time.monotonic() > end:
                    raise Problem("CV Scout Portable couldn't start. The file core.log, in the logs folder of the data folder, says why.") from None
            time.sleep(0.2)

    def _keep_running(self) -> None:
        while not self._stop.wait(RESTART_SECONDS):
            with self._changing:
                if self._stop.is_set():
                    return
                if self._database.poll() is not None:
                    try:
                        with open_log("database") as log:
                            self._database = database.start(log)
                    except Exception as error:
                        print(f"The database didn't start again: {error}", file=sys.stderr)
                        continue
                for name, program in self._programs.items():
                    if program.poll() is not None:
                        self._programs[name] = self._run(name)
