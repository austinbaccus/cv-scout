"""Finding, checking and switching to a release. The parts that need a Mac are tested by smoke_test.sh."""

import hashlib
import json
import os
import platform
import subprocess
import threading
from http.server import BaseHTTPRequestHandler, HTTPServer

import pytest

from desktop import settings, update
from desktop.services import Problem

FILE = b"a disk image"


@pytest.fixture
def github(monkeypatch):
    """A stand-in for GitHub, with one release: 0.2.10."""
    release = {"tag_name": "v0.2.10", "html_url": "https://example.com/release"}

    class Handler(BaseHTTPRequestHandler):
        def do_GET(self):
            self.send_response(200)
            self.end_headers()
            self.wfile.write(json.dumps(release).encode() if self.path == "/latest" else FILE)

        def log_message(self, *_):
            pass

    server = HTTPServer(("127.0.0.1", 0), Handler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    site = f"http://127.0.0.1:{server.server_port}"
    release["assets"] = [
        {"name": "CV-Scout-0.2.10-other.dmg", "browser_download_url": "wrong"},
        {
            "name": f"CV-Scout-0.2.10-{platform.machine()}.dmg",
            "browser_download_url": f"{site}/file",
            "digest": f"sha256:{hashlib.sha256(FILE).hexdigest()}",
        },
    ]
    monkeypatch.setattr(update, "RELEASES", f"{site}/latest")
    yield release
    server.shutdown()


@pytest.mark.parametrize("version, newer", [("0.2.9", True), ("0.2.10", False), ("0.3.1", False), (None, False)])
def test_only_a_newer_release_counts(github, monkeypatch, version, newer):
    monkeypatch.setattr(update, "current", lambda: version)
    found = update.find()
    assert (found is not None) is newer
    if found:
        assert (found.version, found.page) == ("0.2.10", "https://example.com/release")
        assert found.file.endswith("/file")


def test_a_release_without_a_file_for_this_computer_is_left_alone(github, monkeypatch):
    monkeypatch.setattr(update, "current", lambda: "0.2.9")
    del github["assets"][1]
    assert update.find() is None


def test_a_damaged_download_is_refused(github, monkeypatch, tmp_path):
    monkeypatch.setattr(update, "current", lambda: "0.2.9")
    release = update.find()
    update.download(release, tmp_path / "good.dmg")
    assert (tmp_path / "good.dmg").read_bytes() == FILE
    for sha256 in ("0" * 64, ""):
        with pytest.raises(Problem, match="damaged"):
            update.download(release._replace(sha256=sha256), tmp_path / "bad.dmg")
        assert not (tmp_path / "bad.dmg").exists()


def test_a_release_that_did_not_take_is_remembered(monkeypatch, tmp_path):
    monkeypatch.setattr(settings, "DATA_DIR", tmp_path)
    release = update.Release("0.2.10", "", "", "")
    assert not update.failed(release)
    (tmp_path / "update").mkdir()
    (tmp_path / "update" / "tried").write_text("0.2.10")
    assert update.failed(release)
    assert not update.failed(release._replace(version="0.2.11"))


@pytest.mark.parametrize("complete", [True, False])
def test_the_new_app_takes_over_when_the_old_one_has_quit(monkeypatch, tmp_path, complete):
    programs = tmp_path / "bin"
    programs.mkdir()
    (programs / "open").write_text(f'#!/bin/sh\ncat "$1/version" > "{tmp_path}/opened"\n')
    (programs / "open").chmod(0o755)
    monkeypatch.setenv("PATH", f"{programs}:{os.environ['PATH']}")
    app, new = tmp_path / "CV Scout Portable.app", tmp_path / ".CV Scout Portable.new.app"
    for folder, version in [(app, "old"), (new, "new")][: 2 if complete else 1]:
        folder.mkdir()
        (folder / "version").write_text(version)

    running = subprocess.Popen(["sleep", "60"])
    switching = update.switch(running.pid, app, new)
    with pytest.raises(subprocess.TimeoutExpired):
        switching.wait(0.5)
    assert (app / "version").read_text() == "old"
    running.kill()
    running.wait()
    switching.wait(10)
    # Without a new app, the old one opens again.
    assert (tmp_path / "opened").read_text() == ("new" if complete else "old")
    assert sorted(p.name for p in tmp_path.iterdir()) == ["CV Scout Portable.app", "bin", "opened"]


@pytest.mark.parametrize("name", update.OLD_NAMES)
def test_the_app_takes_its_new_name(monkeypatch, tmp_path, name):
    old, new = tmp_path / name, tmp_path / "CV Scout Portable.app"
    started = []
    monkeypatch.setattr(settings, "FROZEN", True)
    monkeypatch.setattr(update, "_run_alone", lambda script, *arguments: started.append(arguments))
    for here in (old, new):
        monkeypatch.setattr(update, "_this_app", lambda here=here: here)
        here.mkdir(exist_ok=True)
        assert update.take_new_name() is (here == old)
    assert [p.name for p in tmp_path.iterdir()] == ["CV Scout Portable.app"]
    assert started == [(str(os.getpid()), new)]

    # With both there, neither is touched.
    old.mkdir()
    monkeypatch.setattr(update, "_this_app", lambda: old)
    assert not update.take_new_name()
    assert old.exists()
