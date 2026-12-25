"""Runs the real database and programs, without the window. Needs `python fetch_postgres.py` and a built website first."""

import fcntl
import json
import socket
import time
import urllib.request

import pytest

from desktop import database, services, settings

@pytest.fixture
def folder(tmp_path, monkeypatch):
    # With a space, like the real one.
    data = tmp_path / "CV Scout"
    data.mkdir()
    monkeypatch.setattr(settings, "DATA_DIR", data)
    return data


def free_port() -> int:
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def get(url: str):
    with urllib.request.urlopen(url, timeout=10) as answer:
        return json.load(answer) if "json" in answer.headers["Content-Type"] else answer.read()


def test_settings(folder):
    assert settings.load() == settings.DEFAULTS
    (folder / "settings.env").write_text("# a comment\nPORT = 9000\nHOST=\nOTHER=1\n")
    assert settings.load() == settings.DEFAULTS | {"PORT": "9000"}


def test_second_app_is_refused(folder):
    held = services.lock()
    with pytest.raises(services.Problem):
        services.lock()
    held.close()
    services.lock().close()


def test_data_from_under_the_old_name_comes_along(tmp_path, monkeypatch):
    old, new = tmp_path / "Career Blops", tmp_path / "CV Scout"
    monkeypatch.setattr(settings, "DATA_DIR", new)
    old.mkdir()
    (old / "settings.env").write_text("PORT=9000\n")
    with open(old / "lock", "w") as still_open:
        fcntl.flock(still_open, fcntl.LOCK_EX)
        with pytest.raises(services.Problem, match="still open"):
            services.lock()
    assert not new.exists()
    services.lock().close()
    assert not old.exists()
    assert settings.load()["PORT"] == "9000"


def test_used_port_is_explained(folder):
    with socket.socket() as other:
        other.bind(("127.0.0.1", 0))
        other.listen()
        (folder / "settings.env").write_text(f"PORT={other.getsockname()[1]}\n")
        with pytest.raises(services.Problem, match="already uses port"):
            services.Services().start()


def test_everything_runs_and_keeps_its_data(folder, monkeypatch):
    monkeypatch.setattr(services, "RESTART_SECONDS", 0.2)
    (folder / "settings.env").write_text(f"PORT={free_port()}\n")
    app = services.Services()
    app.start()
    try:
        assert b"<div id=" in get(app.url)
        assert {c["name"] for c in get(f"{app.url}/api/commands")} >= {"set-up", "find-jobs"}
        body = json.dumps({"url": "https://example.com/jobs/1", "title": "Engineer", "company": "Acme"}).encode()
        urllib.request.urlopen(urllib.request.Request(f"{app.url}/api/jobs", body, {"Content-Type": "application/json"})).close()

        first = app._programs["finder"]
        first.kill()
        end = time.monotonic() + 10
        while app._programs["finder"] is first and time.monotonic() < end:
            time.sleep(0.1)
        assert app._programs["finder"].poll() is None
        programs = list(app._programs.values())
    finally:
        app.stop()
    assert all(p.poll() is not None for p in programs)

    # As if the last app was forced to quit: its database still runs.
    with services.open_log("database") as log:
        left_over = database.start(log)
    app = services.Services()
    app.start()
    try:
        assert left_over.poll() is not None
        assert get(f"{app.url}/api/jobs")["items"][0]["company"] == "Acme"
    finally:
        app.stop()


def test_programs_end_when_the_app_is_gone(folder):
    (folder / "settings.env").write_text(f"PORT={free_port()}\n")
    app = services.Services()
    app.start()
    try:
        app._stop.set()
        for program in app._programs.values():
            program.stdin.close()
            program.wait(10)
    finally:
        app.stop()
