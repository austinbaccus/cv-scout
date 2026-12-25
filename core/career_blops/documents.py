"""The documents agents read.

Three are about the person using this installation, and live in the database: every installation has its own, and agents can
change them. The rest are the same for everybody, and are files in docs/.
"""

import re

from . import config
from .db import pool
from .store import Invalid, NotFound

PERSONAL = ("experience", "application-answers", "relevant-jobs")
MAX_LENGTH = 200_000

# The resume maker reads these parts of the experience document. Without them it can't make any resume.
_SECTIONS = ("Contact", "Professional experience", "Education and university work", "Projects", "Skills")
_CONTACT = ("Name", "Email", "Phone", "Location")


def names() -> list[str]:
    """Every document there is. One of the person's own is missing until it's written."""
    with pool.connection() as conn:
        written = {r["name"] for r in conn.execute("SELECT DISTINCT name FROM document_versions")}
    return sorted(written | _shared())


def _shared() -> set[str]:
    return {p.stem for p in config.DOCS_DIR.glob("*.md")} - set(PERSONAL)


def missing() -> list[str]:
    """What still has to be written before the other steps can run."""
    written = names()
    return [name for name in PERSONAL if name not in written]


def read(name: str, version: int | None = None) -> str:
    if name in PERSONAL:
        with pool.connection() as conn:
            if version is not None:
                row = conn.execute("SELECT text FROM document_versions WHERE name = %s AND id = %s", (name, version)).fetchone()
                if not row:
                    raise NotFound(f'"{name}" has no version {version}')
                return row["text"]
            return _newest(conn, name)
    if name not in _shared():
        raise NotFound(f"No such document. There are: {', '.join(names())}")
    if version is not None:
        raise Invalid("Only the person's own documents have versions")
    return (config.DOCS_DIR / f"{name}.md").read_text()


def _newest(conn, name: str) -> str:
    row = conn.execute("SELECT text FROM document_versions WHERE name = %s ORDER BY id DESC LIMIT 1", (name,)).fetchone()
    if not row:
        raise NotFound(
            f'"{name}" hasn\'t been written yet. If the user is here, offer to write it with them: call get_instructions("set-up").'
            " If nobody is here, say in your report that the set-up isn't finished, and stop"
        )
    return row["text"]


def versions(name: str) -> list[dict]:
    """Newest first. The first one is the current text."""
    _personal(name)
    with pool.connection() as conn:
        return conn.execute(
            "SELECT id AS version, note, saved_at, length(text) AS characters FROM document_versions WHERE name = %s"
            " ORDER BY id DESC LIMIT 50",
            (name,),
        ).fetchall()


def save(name: str, text: str, note: str = "") -> dict:
    """Write or replace a whole document."""
    _personal(name)
    with pool.connection() as conn:
        return _add(conn, name, text, note)


def edit(name: str, old_text: str, new_text: str, note: str = "") -> dict:
    """Replace one passage, which has to occur exactly once."""
    _personal(name)
    with pool.connection() as conn:
        # Two edits at the same time would each start from the same text, and the first would be lost.
        conn.execute("SELECT pg_advisory_xact_lock(727275)")
        text = _newest(conn, name)
        count = text.count(old_text) if old_text else 0
        if count != 1:
            raise Invalid(
                "old_text isn't in the document. Copy it exactly as read_document gives it"
                if count == 0
                else f"old_text is in the document {count} times. Include more of the text around it"
            )
        return _add(conn, name, text.replace(old_text, new_text), note)


def replace(conn, name: str, text: str, note: str) -> None:
    """Write a whole document as part of a bigger change. The same text again doesn't make a new version."""
    conn.execute("SELECT pg_advisory_xact_lock(727275)")
    row = conn.execute("SELECT text FROM document_versions WHERE name = %s ORDER BY id DESC LIMIT 1", (name,)).fetchone()
    if not row or row["text"] != text:
        _add(conn, name, text, note)


def _personal(name: str) -> None:
    if name not in PERSONAL:
        raise Invalid(f"Only these documents can be changed: {', '.join(PERSONAL)}")


def _add(conn, name: str, text: str, note: str) -> dict:
    text = text.replace("\r\n", "\n").strip() + "\n"
    if len(text) < 2:
        raise Invalid("The document can't be empty")
    if len(text) > MAX_LENGTH:
        raise Invalid(f"The document can have at most {MAX_LENGTH:,} characters")
    if name == "experience" and (problems := _experience_problems(text)):
        raise Invalid("Nothing was saved. The resume maker couldn't read this: " + "; ".join(problems))
    row = conn.execute(
        "INSERT INTO document_versions (name, text, note) VALUES (%s, %s, %s) RETURNING id, saved_at", (name, text, note.strip())
    ).fetchone()
    return {"name": name, "version": row["id"], "saved_at": row["saved_at"], "characters": len(text)}


def _sections(text: str) -> dict[str, str]:
    parts = re.split(r"^## (.+)$", text, flags=re.M)
    return dict(zip(parts[1::2], parts[2::2], strict=True))


def _contact(text: str) -> dict[str, str]:
    return dict(re.findall(r"^\| ([^|]+?) \| ([^|]+?) \|$", _sections(text).get("Contact", ""), flags=re.M))


def _experience_problems(text: str) -> list[str]:
    sections, contact = _sections(text), _contact(text)
    problems = [f'there is no "## {name}" section' for name in _SECTIONS if name not in sections]
    if "Contact" in sections:
        problems += [f'the Contact table has no "| {field} | ... |" row' for field in _CONTACT if field not in contact]
    return problems


def person() -> str:
    """The person's name, as it is on their resumes."""
    try:
        return _contact(read("experience")).get("Name", "").strip()
    except NotFound:
        return ""
