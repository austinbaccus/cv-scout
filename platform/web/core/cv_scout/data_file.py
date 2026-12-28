"""Everything in this installation as one file: the whole database and the finished resumes.

It moves an installation to another Mac, or brings back an earlier copy. The file is a
zip with a list of what's in it (`about.json`), one file per table, and the resumes. It says which migrations its tables had.
Importing makes the tables as they were then, fills them, and runs the migrations that came later, so older files keep working.

Only the website uses it. Agents have no tool for it.
"""

import os
import shutil
import tempfile
import uuid
import zipfile
from datetime import UTC, datetime
from graphlib import TopologicalSorter
from pathlib import Path, PurePosixPath
from typing import BinaryIO, Literal

import psycopg
from psycopg import sql
from pydantic import AwareDatetime, BaseModel, ValidationError

from . import config, db, store
from .db import pool
from .store import Invalid, NotFound

FORMAT = "cv-scout-data"
# What it was before the app got its new name. Files from then still work.
OLD_FORMAT = "career-blops-data"
VERSION = 1
_ABOUT = "about.json"
_CHUNK = 1 << 20

# Changes with every import. The steps get it with their work and give it back with the result, so that a job site or resume
# they started on before the import isn't mistaken for the one that has the same number now.
data_id = uuid.uuid4().hex


class About(BaseModel):
    format: Literal[FORMAT, OLD_FORMAT]
    version: int
    exported_at: AwareDatetime
    migrations: list[str]
    # The columns of each table, in the order they're written.
    tables: dict[str, list[str]]
    applications: int
    jobs: int
    sources: int
    resumes: int


def _new_data_id() -> None:
    global data_id
    data_id = uuid.uuid4().hex


def _tables(conn) -> dict[str, list[str]]:
    """Every table with its columns. A table comes after those it refers to."""
    columns = {
        r["name"]: r["columns"]
        for r in conn.execute(
            "SELECT table_name::text AS name, array_agg(column_name::text ORDER BY ordinal_position) AS columns"
            " FROM information_schema.columns WHERE table_schema = 'public' AND table_name <> 'schema_migrations' GROUP BY 1"
        )
    }
    needs = {name: set() for name in columns}
    for r in conn.execute(
        "SELECT c.relname::text AS name, f.relname::text AS needed FROM pg_constraint k JOIN pg_class c ON c.oid = k.conrelid"
        " JOIN pg_class f ON f.oid = k.confrelid WHERE k.contype = 'f' AND k.connamespace = 'public'::regnamespace"
    ):
        needs[r["name"]].add(r["needed"])
    return {name: columns[name] for name in TopologicalSorter(needs).static_order()}


def _counts(conn) -> dict:
    return conn.execute(
        "SELECT (SELECT count(*) FROM applications) AS applications, (SELECT count(*) FROM jobs) AS jobs,"
        " (SELECT count(*) FROM sources) AS sources"
    ).fetchone()


def _copy(table: str, columns: list[str], direction: str) -> sql.Composed:
    return sql.SQL("COPY {} ({}) " + direction).format(
        sql.Identifier(table), sql.SQL(", ").join(map(sql.Identifier, columns))
    )


def export() -> Path:
    """Write the file to a temporary place. Whoever asked for it deletes it."""
    handle, name = tempfile.mkstemp(prefix="cv-scout-")
    path = Path(name)
    try:
        with os.fdopen(handle, "wb") as out, zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED, strict_timestamps=False) as file:
            with pool.connection() as conn:
                # One moment in time for all tables, although the finder goes on working.
                conn.execute("SET TRANSACTION ISOLATION LEVEL REPEATABLE READ")
                tables, counts = _tables(conn), _counts(conn)
                migrations = [r["name"] for r in conn.execute("SELECT name FROM schema_migrations ORDER BY name")]
                for table, columns in tables.items():
                    with file.open(f"tables/{table}", "w", force_zip64=True) as entry:
                        with conn.cursor().copy(_copy(table, columns, "TO STDOUT")) as rows:
                            for data in rows:
                                entry.write(data)
            resumes = 0
            for resume in store.list_resumes():
                try:
                    file.write(store.resume_path(resume["name"]), f"resumes/{resume['name']}")
                    resumes += 1
                except (NotFound, FileNotFoundError):
                    continue  # Deleted just now.
            about = About(
                format=FORMAT, version=VERSION, exported_at=datetime.now(UTC), migrations=migrations, tables=tables, resumes=resumes, **counts
            )
            file.writestr(_ABOUT, about.model_dump_json(indent=2))
    except BaseException:
        path.unlink()
        raise
    return path


def look(upload: BinaryIO) -> dict:
    """What's in a file, next to what would be replaced."""
    with _open(upload) as file:
        there = _read_about(file)
    with pool.connection() as conn:
        here = _counts(conn)
    return {"file": there.model_dump(include={"exported_at", "applications", "jobs", "sources", "resumes"}), "here": here}


def load(upload: BinaryIO) -> None:
    """Replace the whole database with what's in the file. If anything goes wrong, nothing changes."""
    with _open(upload) as file:
        about = _read_about(file)
        folder = None
        # Before anything else, so what the steps hand in from now on is refused, and doesn't wait to land in the new tables.
        _new_data_id()
        try:
            folder = _unpack_resumes(file)
            with pool.connection() as conn:
                _replace_tables(conn, file, about)
                # Last, when the database has taken everything.
                if folder:
                    _move_resumes(folder)
        except psycopg.OperationalError as error:
            raise Invalid("Nothing was imported, because the database was busy. Try again in a minute") from error
        except (psycopg.Error, KeyError, zipfile.BadZipFile, EOFError) as error:
            raise Invalid(f"Nothing was imported. The file is damaged ({str(error).splitlines()[0]})") from error
        except OSError as error:
            raise Invalid(f"Nothing was imported. The core can't write the resumes ({error.strerror})") from error
        finally:
            # Again, for work that was handed out while the old tables were still there.
            _new_data_id()
            if folder:
                shutil.rmtree(folder, ignore_errors=True)


def _open(upload: BinaryIO) -> zipfile.ZipFile:
    try:
        return zipfile.ZipFile(upload)
    except zipfile.BadZipFile:
        raise Invalid("This isn't a file with exported data") from None


def _read_about(file: zipfile.ZipFile) -> About:
    try:
        about = About.model_validate_json(file.read(_ABOUT))
    except (KeyError, ValidationError, zipfile.BadZipFile):
        raise Invalid("This isn't a file with exported data") from None
    known = [f.name for f in db.migrations()]
    if about.version > VERSION or set(about.migrations) - set(known):
        raise Invalid("This file is from a newer version of CV Scout. Update this one first")
    if not about.migrations or about.migrations != known[: len(about.migrations)]:
        raise Invalid("The file's list of migrations is damaged")
    return about


def _replace_tables(conn, file: zipfile.ZipFile, about: About) -> None:
    conn.execute("SET LOCAL lock_timeout = '30s'")
    conn.execute("SELECT pg_advisory_xact_lock(727274)")
    conn.execute("DROP SCHEMA public CASCADE")
    conn.execute("CREATE SCHEMA public")
    files = db.migrations()
    db.apply(conn, files[: len(about.migrations)])
    tables = _tables(conn)
    # The migrations put a few rows in.
    conn.execute(sql.SQL("TRUNCATE {}").format(sql.SQL(", ").join(map(sql.Identifier, tables))))
    for table in tables:
        with file.open(f"tables/{table}") as entry, conn.cursor().copy(_copy(table, about.tables[table], "FROM STDIN")) as rows:
            while data := entry.read(_CHUNK):
                rows.write(data)
    for r in conn.execute(
        "SELECT table_name::text AS name, column_name::text AS column FROM information_schema.columns"
        " WHERE table_schema = 'public' AND is_identity = 'YES'"
    ).fetchall():
        table, column = r["name"], r["column"]
        conn.execute(
            sql.SQL("SELECT setval(pg_get_serial_sequence({}, {}), (SELECT coalesce(max({}), 0) + 1 FROM {}), false)").format(
                table, column, sql.Identifier(column), sql.Identifier(table)
            )
        )
    db.apply(conn, files[len(about.migrations) :])
    # An approval doesn't travel. In an old copy, the application may have been sent since, and the installation it came from
    # may still send it.
    conn.execute("UPDATE drafts SET state = 'ready', approved_at = NULL, version = version + 1 WHERE state = 'approved'")


def _unpack_resumes(file: zipfile.ZipFile) -> Path | None:
    names = [n for n in file.namelist() if n.startswith("resumes/") and not n.endswith("/")]
    if not names:
        return None
    config.RESUMES_DIR.mkdir(parents=True, exist_ok=True)
    # In the same place, so that moving them afterwards can't fail halfway for lack of space.
    folder = Path(tempfile.mkdtemp(prefix=".import-", dir=config.RESUMES_DIR))
    try:
        for name in names:
            parts = PurePosixPath(name).parts[1:]
            if not parts or ".." in parts or "\\" in name:
                raise Invalid("The file has a resume with a name that isn't allowed")
            target = folder.joinpath(*parts)
            target.parent.mkdir(parents=True, exist_ok=True)
            with file.open(name) as source, open(target, "wb") as out:
                shutil.copyfileobj(source, out, _CHUNK)
    except BaseException:
        shutil.rmtree(folder, ignore_errors=True)
        raise
    return folder


def _move_resumes(folder: Path) -> None:
    root = config.RESUMES_DIR.resolve()
    for source in [p for p in folder.rglob("*") if p.is_file()]:
        target = root / source.relative_to(folder)
        target.parent.mkdir(parents=True, exist_ok=True)
        if not target.parent.resolve().is_relative_to(root):
            raise Invalid("The file has a resume with a name that isn't allowed")
        source.replace(target)
