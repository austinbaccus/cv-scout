"""The app's own PostgreSQL. It listens on a socket in the data folder, so nothing else on the network can reach it."""

import os
import shutil
import socket
import subprocess
import time

import psycopg
from psycopg import sql
from psycopg.conninfo import make_conninfo

from . import settings

# From the app's old name, Career Blops. Databases made then have it, so it stays.
NAME = USER = "blops"
# A Mac app starts without a language setting, and PostgreSQL refuses to start on macOS without one.
ENV = os.environ | {"LC_ALL": "C"}


def url(name: str = NAME) -> str:
    return make_conninfo(host=str(settings.DATA_DIR), user=USER, dbname=name)


def _program(name: str) -> str:
    return str(settings.POSTGRES_DIR / "bin" / name)


def start(log) -> subprocess.Popen:
    """Start the database, and create it the first time."""
    folder = settings.DATA_DIR / "database"
    if not (folder / "PG_VERSION").exists():
        # Made next to its final place, so a first start that was cut off doesn't leave half a database.
        new = settings.DATA_DIR / "database.new"
        shutil.rmtree(new, ignore_errors=True)
        subprocess.run(
            [_program("initdb"), "-D", new, "-U", USER, "--auth=trust", "--encoding=UTF8", "--locale-provider=builtin", "--builtin-locale=C.UTF-8", "--locale=C"],
            env=ENV, stdout=log, stderr=log, check=True,
        )  # fmt: skip
        new.rename(folder)
    if _running():
        # Left over from an app that was forced to quit.
        subprocess.run([_program("pg_ctl"), "stop", "-D", folder, "-m", "fast", "-w"], env=ENV, stdout=log, stderr=log, check=True)
    process = subprocess.Popen(
        [_program("postgres"), "-D", folder, "-k", settings.DATA_DIR, "-c", "listen_addresses=", "-c", "unix_socket_permissions=0700", "-c", "timezone=UTC"],
        env=ENV, stdin=subprocess.DEVNULL, stdout=log, stderr=log,
    )  # fmt: skip
    try:
        _wait(process)
        with psycopg.connect(url("postgres"), autocommit=True) as conn:
            if not conn.execute("SELECT 1 FROM pg_database WHERE datname = %s", (NAME,)).fetchone():
                conn.execute(sql.SQL("CREATE DATABASE {}").format(sql.Identifier(NAME)))
    except BaseException:
        stop(process)
        raise
    return process


def _running() -> bool:
    with socket.socket(socket.AF_UNIX) as s:
        return s.connect_ex(str(settings.DATA_DIR / ".s.PGSQL.5432")) == 0


def _wait(process: subprocess.Popen, seconds: float = 60) -> None:
    end = time.monotonic() + seconds
    while True:
        try:
            psycopg.connect(url("postgres")).close()
            return
        except psycopg.OperationalError:
            if process.poll() is not None or time.monotonic() > end:
                raise
        time.sleep(0.1)


def stop(process: subprocess.Popen) -> None:
    if process.poll() is not None:
        return
    # SIGINT is PostgreSQL's fast shutdown: it ends connections and writes everything to disk.
    process.send_signal(2)
    try:
        process.wait(30)
    except subprocess.TimeoutExpired:
        process.kill()
        process.wait()
