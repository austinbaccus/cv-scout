"""Clearing what nothing needs any more, so the database and the resumes folder stay small.

Only the user starts this, on the website's Settings page. Agents have no tool for it. It never touches an application, the
resume that was sent with one, the user's documents and answers, or a file in the resumes folder that the core didn't make.
"""

from . import config, store
from .db import pool
from .store import Invalid, NotFound

# A posting sometimes comes back after a few days, so a job isn't over right away.
KEEP_DAYS = 30

# Jobs that were never applied to, and that closed or were rejected and not seen since. A job whose application may have been
# sent is kept until the user has checked.
_OVER = f"""(NOT EXISTS (SELECT 1 FROM applications a WHERE a.job_id = j.id)
  AND NOT EXISTS (SELECT 1 FROM drafts d WHERE d.job_id = j.id AND d.state IN ('sending', 'unknown'))
  AND (j.closed_at < now() - interval '{KEEP_DAYS} days'
       OR (j.status = 'rejected' AND j.last_seen_at < now() - interval '{KEEP_DAYS} days')))"""

# Resumes that a newer finished one replaced, and those of jobs that are over. One that went out with an application stays.
_OLD_RESUMES = f"""
  FROM resumes r JOIN jobs j ON j.id = r.job_id
 WHERE r.state <> 'waiting'
   AND NOT EXISTS (SELECT 1 FROM applications a WHERE a.resume = r.file)
   AND NOT EXISTS (SELECT 1 FROM drafts d WHERE d.job_id = j.id AND d.state IN ('sending', 'unknown'))
   AND ({_OVER} OR EXISTS (SELECT 1 FROM resumes n WHERE n.job_id = r.job_id AND n.id > r.id AND n.state = 'ready'))
"""


def _paths(rows: list[dict]) -> list:
    paths = []
    for row in rows:
        try:
            paths.append(store.resume_path(row["file"]))
        except NotFound:
            continue  # Already deleted by hand.
    return paths


def preview() -> dict:
    """How much space is in use, and what clearing would free."""
    with pool.connection() as conn:
        resumes = conn.execute(f"SELECT r.file {_OLD_RESUMES} AND r.file IS NOT NULL").fetchall()
        texts = conn.execute(
            "SELECT count(*) AS count, coalesce(sum(pg_column_size(j.description)), 0)::bigint AS bytes"
            f" FROM jobs j WHERE j.description IS NOT NULL AND {_OVER}"
        ).fetchone()
        database = conn.execute("SELECT pg_database_size(current_database()) AS bytes").fetchone()["bytes"]
    paths = _paths(resumes)
    return {
        "keep_days": KEEP_DAYS,
        "database_bytes": database,
        "resumes_bytes": sum(r["size"] for r in store.list_resumes()),
        "old_resumes": {"count": len(paths), "bytes": sum(p.stat().st_size for p in paths)},
        "old_descriptions": texts,
    }


def clear() -> dict:
    """Delete what `preview` counts. The jobs themselves stay, or the finder would bring them back as new."""
    with pool.connection() as conn:
        # Nothing may start to use a resume while it's being deleted.
        conn.execute("LOCK TABLE applications, drafts, resumes IN SHARE ROW EXCLUSIVE MODE")
        rows = conn.execute(f"DELETE FROM resumes WHERE id IN (SELECT r.id {_OLD_RESUMES}) RETURNING file").fetchall()
        descriptions = conn.execute(
            f"UPDATE jobs j SET description = NULL WHERE j.description IS NOT NULL AND {_OVER}"
        ).rowcount
        paths = _paths([r for r in rows if r["file"]])
        # Last, so a database error deletes no files. If a file can't be deleted, the records stay and it can be tried again.
        freed = 0
        for path in paths:
            size = path.stat().st_size
            try:
                path.unlink()
            except OSError as error:
                raise Invalid(f"The core can't delete from the resumes folder ({error.strerror})") from error
            freed += size
            _remove_if_empty(path.parent)
    return {"resumes": len(paths), "resumes_bytes": freed, "descriptions": descriptions}


def _remove_if_empty(folder) -> None:
    if folder == config.RESUMES_DIR.resolve():
        return
    try:
        folder.rmdir()
    except OSError:
        pass  # The user keeps something else in it.
