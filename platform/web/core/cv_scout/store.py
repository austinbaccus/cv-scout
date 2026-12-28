"""Everything that reads or writes the database. The HTTP API and the MCP server both sit on this."""

import json
import logging
import re
from datetime import UTC, datetime, timedelta
from typing import Annotated, Any, Literal
from zoneinfo import ZoneInfo

from psycopg.errors import UniqueViolation
from pydantic import BaseModel, Field

from . import config
from .db import pool
from .postings import Posting, clean_url, kind_from_url, name_from_url

STAGES = ["applied", "phone_screen", "round_1", "round_2", "round_3", "round_4", "round_5", "final"]
OUTCOMES = ["no_response", "interviewing", "no_interview", "no_offer", "offer", "withdrawn"]
ACTIVE = ["no_response", "interviewing"]


class NotFound(Exception):
    pass


class Invalid(Exception):
    """The request can't be carried out as asked. The message is meant to be read."""


# ── Sources ──────────────────────────────────────────────────────────────────

_SOURCE = """
SELECT s.*,
  (SELECT count(*) FROM jobs j WHERE j.source_id = s.id AND j.closed_at IS NULL
     AND j.status <> 'rejected') AS open_jobs
FROM sources s
"""


# Sites the finder found by itself are read this many times less often than the ones the user chose.
_IMPORTED_INTERVAL = 4
# How old a posting on such a site may be when it's first seen.
_IMPORTED_MAX_AGE = timedelta(days=30)
_CANDIDATE_INTERVAL = timedelta(days=30)


def list_sources() -> list[dict]:
    with pool.connection() as conn:
        return conn.execute(_SOURCE + " ORDER BY lower(s.name), s.id").fetchall()


def search_sources(query: str = "", limit: int = 100) -> dict:
    """For agents, because the whole list can be thousands of sites."""
    found = [s for s in list_sources() if query.strip().lower() in f"{s['name']} {s['url']} {s['industry'] or ''}".lower()]
    return {"total": len(found), "items": found[: max(1, min(limit, 500))]}


def get_source(source_id: int) -> dict:
    with pool.connection() as conn:
        row = conn.execute(_SOURCE + " WHERE s.id = %s", (source_id,)).fetchone()
    if not row:
        raise NotFound("No such source")
    return row


def _set_up(conn) -> bool:
    """Whether the person has said what jobs they want. Until then the finder gets no work, or it would fill the list with
    companies that suit somebody else."""
    return conn.execute("SELECT 1 FROM document_versions WHERE name = 'relevant-jobs' LIMIT 1").fetchone() is not None


def due_sources(reader: str, hours: float = 0) -> list[dict]:
    """Enabled sources that the finder or an agent should read now.

    Those are the ones never read before, the ones someone asked for, and, if `hours` isn't 0, the ones last read
    longer ago than that. Imported sites wait longer. The finder also gets every site whose reader isn't known yet.
    """
    readers = {"finder": ["detect", "finder"], "agent": ["agent"]}.get(reader)
    if readers is None:
        raise Invalid("reader must be finder or agent")
    with pool.connection() as conn:
        if not _set_up(conn):
            return []
        return conn.execute(
            _SOURCE
            + " WHERE s.enabled AND s.reader = ANY(%(readers)s) AND (s.reader = 'detect' OR s.check_requested"
            " OR s.last_checked_at IS NULL"
            " OR (%(hours)s::float > 0 AND s.last_checked_at < now() - make_interval(secs => %(hours)s::float * 3600"
            " * CASE WHEN s.imported THEN %(slower)s ELSE 1 END)))"
            " ORDER BY s.imported, s.last_checked_at NULLS FIRST, s.id",
            {"readers": readers, "hours": hours, "slower": _IMPORTED_INTERVAL},
        ).fetchall()


def _web_address(url: str) -> str:
    try:
        return clean_url(url)
    except ValueError as error:
        raise Invalid(str(error)) from error


def add_source(url: str, name: str | None = None, kind: str | None = None, industry: str | None = None) -> dict:
    """`kind` is "company" or "board" (a job board). Left out, it's worked out from the address."""
    url = _web_address(url)
    with pool.connection() as conn:
        row = conn.execute(
            "INSERT INTO sources (name, url, kind, industry) VALUES (%s, %s, %s, %s) ON CONFLICT (url) DO NOTHING RETURNING id",
            ((name or "").strip() or name_from_url(url), url, kind or kind_from_url(url), (industry or "").strip().lower() or None),
        ).fetchone()
    if not row:
        raise Invalid("That site is already on the list")
    return get_source(row["id"])


def update_source(
    source_id: int,
    name: str | None = None,
    url: str | None = None,
    enabled: bool | None = None,
    method: str | None = None,
    industry: str | None = None,
    kind: str | None = None,
) -> dict:
    """`method` is "auto" to let the finder look for a feed again, or "agent" to always have an agent browse it."""
    current = get_source(source_id)
    changes: dict[str, Any] = {}
    if name is not None:
        if not name.strip():
            raise Invalid("A source needs a name")
        changes["name"] = name.strip()
    if enabled is not None:
        changes["enabled"] = enabled
    if industry is not None:
        changes["industry"] = industry.strip().lower() or None
    if kind is not None:
        changes["kind"] = kind
    new_url = _web_address(url) if url is not None else current["url"]
    if new_url != current["url"]:
        changes |= {"url": new_url, "last_checked_at": None}
    if method == "agent":
        changes |= {"reader": "agent", "feed": None, "board": None, "last_error": None}
    elif method == "auto" or new_url != current["url"]:
        changes |= {"reader": "detect", "feed": None, "board": None, "last_error": None}
    if changes:
        # Column names come from the keys above, never from the caller.
        assignments = ", ".join(f"{column} = %({column})s" for column in changes)
        try:
            with pool.connection() as conn:
                conn.execute(f"UPDATE sources SET {assignments} WHERE id = %(id)s", changes | {"id": source_id})
        except UniqueViolation as error:
            raise Invalid("That site is already on the list") from error
    return get_source(source_id)


def delete_source(source_id: int) -> None:
    """Jobs already found stay, because applications point to them."""
    with pool.connection() as conn:
        if not conn.execute("DELETE FROM sources WHERE id = %s", (source_id,)).rowcount:
            raise NotFound("No such source")


def request_check(source_id: int | None = None, reader: str | None = None) -> None:
    """Ask for one source to be read, or all of them, or all of one reader's."""
    with pool.connection() as conn:
        found = conn.execute(
            "UPDATE sources SET check_requested = true WHERE enabled AND (%(id)s::bigint IS NULL OR id = %(id)s)"
            " AND (%(reader)s::text IS NULL OR reader = %(reader)s)",
            {"id": source_id, "reader": reader},
        ).rowcount
    if source_id is not None and not found:
        get_source(source_id)
        raise Invalid("This source is paused. Turn it on first")


def finder_progress() -> dict:
    waiting = due_sources("finder")
    with pool.connection() as conn:
        last = conn.execute("SELECT max(last_checked_at) AS at FROM sources WHERE reader = 'finder'").fetchone()["at"]
        problems = conn.execute(
            "SELECT name, last_error AS problem FROM sources"
            " WHERE enabled AND reader = 'finder' AND last_error IS NOT NULL ORDER BY name"
        ).fetchall()
    return {"waiting": len(waiting), "last_read_at": last, "problems": problems}


def set_reader(source_id: int, url: str, feed: str | None, board: str | None) -> dict:
    """The finder's answer to how a site is read: through a feed it knows, or by an agent."""
    if (feed is None) != (board is None):
        raise Invalid("Give both feed and board, or neither")
    with pool.connection() as conn:
        # The address may have been edited, or an agent chosen, while the finder was looking.
        updated = conn.execute(
            "UPDATE sources SET reader = %s, feed = %s, board = %s WHERE id = %s AND url = %s AND reader = 'detect'",
            ("finder" if feed else "agent", feed, board, source_id, url),
        ).rowcount
    source = get_source(source_id)
    if not updated:
        raise Invalid("This source has changed since it was handed out")
    return source


def finish_check(source_id: int, error: str | None = None, gone: bool = False) -> None:
    """`gone` means the site no longer exists. One that the finder added by itself is then paused."""
    with pool.connection() as conn:
        updated = conn.execute(
            "UPDATE sources SET last_checked_at = now(), check_requested = false, last_error = %s,"
            " enabled = enabled AND NOT (imported AND %s) WHERE id = %s",
            (error, gone, source_id),
        ).rowcount
    if not updated:
        raise NotFound("No such source")


# ── Candidates: company boards that could become sources ─────────────────────


def add_candidates(companies: list[dict], searched: bool = False) -> int:
    """Remember boards the finder knows of. Ones already known are left as they are, but can gain a name or an industry."""
    # The same board twice in one statement would be an error.
    unique = {(c["feed"], c["board"].lower()): c for c in companies}
    with pool.connection() as conn:
        added = conn.execute(
            "WITH given AS (SELECT * FROM unnest(%(feed)s::text[], %(board)s::text[], %(name)s::text[], %(industry)s::text[])"
            "   AS g (feed, board, name, industry))"
            ", tagged AS (UPDATE sources s SET industry = g.industry FROM given g"
            "   WHERE s.feed = g.feed AND lower(s.board) = lower(g.board) AND s.industry IS NULL AND g.industry IS NOT NULL)"
            ", saved AS (INSERT INTO candidates (feed, board, name, industry) SELECT * FROM given"
            "   ON CONFLICT (feed, lower(board)) DO UPDATE SET name = coalesce(candidates.name, excluded.name),"
            "     industry = coalesce(candidates.industry, excluded.industry)"
            "   WHERE (candidates.name IS NULL AND excluded.name IS NOT NULL)"
            "      OR (candidates.industry IS NULL AND excluded.industry IS NOT NULL)"
            "   RETURNING xmax = 0 AS is_new)"
            " SELECT count(*) FILTER (WHERE is_new) AS n FROM saved",
            {key: [c.get(key) for c in unique.values()] for key in ("feed", "board", "name", "industry")},
        ).fetchone()["n"]
        if searched:
            conn.execute("INSERT INTO candidate_searches DEFAULT VALUES")
    return added


def candidate_totals() -> dict:
    with pool.connection() as conn:
        return conn.execute(
            "SELECT count(*) AS known, count(*) FILTER (WHERE state = 'waiting' AND checked_at IS NULL) AS unchecked,"
            " count(*) FILTER (WHERE state = 'added') AS added, (SELECT max(at) FROM candidate_searches) AS last_search_at"
            " FROM candidates"
        ).fetchone()


def due_candidates(feeds: list[str], limit: int = 40) -> list[dict]:
    """Boards to look at now, those in an industry the person asked for first. None if they don't want companies added."""
    with pool.connection() as conn:
        if not _set_up(conn):
            return []
        return conn.execute(
            "SELECT c.id, c.feed, c.board, c.name, c.industry FROM candidates c, profile p"
            " WHERE p.find_companies AND state = 'waiting' AND feed = ANY(%s)"
            " AND (checked_at IS NULL OR checked_at < now() - %s)"
            " ORDER BY coalesce(industry = ANY(p.industries), false) DESC, checked_at NULLS FIRST, id LIMIT %s",
            (feeds, _CANDIDATE_INTERVAL, limit),
        ).fetchall()


def finish_candidate(candidate_id: int, url: str, matches: int, name: str | None = None, gone: bool = False) -> dict | None:
    """What the finder saw on a board. With a matching job, or in an industry the person asked for, it becomes a source."""
    url = _web_address(url)
    with pool.connection() as conn:
        found = conn.execute("SELECT c.*, coalesce(industry = ANY(p.industries), false) AS favored FROM candidates c, profile p WHERE id = %s FOR UPDATE OF c", (candidate_id,)).fetchone()
        if not found:
            raise NotFound("No such candidate")
        wanted = not gone and (matches > 0 or found["favored"])
        conn.execute(
            "UPDATE candidates SET checked_at = now(), state = %s WHERE id = %s",
            ("gone" if gone else "added" if wanted else "waiting", candidate_id),
        )
        if not wanted or found["state"] == "added":
            return None
        return conn.execute(
            "INSERT INTO sources (name, url, reader, feed, board, imported, industry)"
            " SELECT %(name)s, %(url)s, 'finder', %(feed)s, %(board)s, true, %(industry)s"
            " WHERE NOT EXISTS (SELECT 1 FROM sources WHERE feed = %(feed)s AND lower(board) = lower(%(board)s))"
            " ON CONFLICT (url) DO NOTHING RETURNING id, name",
            {"name": found["name"] or (name or "").strip() or name_from_url(url), "url": url}
            | {key: found[key] for key in ("feed", "board", "industry")},
        ).fetchone()


# ── Jobs ─────────────────────────────────────────────────────────────────────

# Where a job that wasn't turned down stands on its way to being sent, in the order it happens.
PROGRESS = [
    "needs_resume", "making_resume", "resume_problem", "resume_ready", "needs_you", "to_approve", "approved", "sending",
    "check_sent", "applied",
]
# A run that stopped halfway can't say whether it sent the application, so after this long the user has to check.
_LOST = "(d.state = 'unknown' OR (d.state = 'sending' AND d.started_at < now() - interval '30 minutes'))"
_PROGRESS = f"""CASE
  WHEN a.id IS NOT NULL THEN 'applied'
  WHEN {_LOST} THEN 'check_sent'
  WHEN d.state = 'sending' THEN 'sending'
  WHEN j.status = 'rejected' THEN NULL
  WHEN r.state = 'waiting' THEN 'making_resume'
  WHEN r.state = 'failed' THEN 'resume_problem'
  WHEN r.state IS DISTINCT FROM 'ready' THEN 'needs_resume'
  WHEN d.state = 'approved' THEN 'approved'
  WHEN d.state = 'ready' THEN 'to_approve'
  WHEN d.state = 'needs_user' THEN 'needs_you'
  ELSE 'resume_ready' END"""

_JOB_COLUMNS = f"""
  j.id, j.source_id, s.name AS source_name, j.url, j.apply_url, j.company, j.title, j.location, j.workplace,
  j.pay_min, j.pay_max, j.preferred, j.status, j.decided_by, j.rank, j.reason, j.posted_at, j.found_at, j.closed_at,
  j.fit, j.fit_reason, j.fit_by, a.id AS application_id, {_PROGRESS} AS progress
"""
_JOB_FROM = """
 FROM jobs j LEFT JOIN sources s ON s.id = j.source_id LEFT JOIN applications a ON a.job_id = j.id
 LEFT JOIN drafts d ON d.job_id = j.id
 LEFT JOIN LATERAL (SELECT * FROM resumes WHERE job_id = j.id ORDER BY id DESC LIMIT 1) r ON true
"""

# The finder's score, and a bonus for a place the user prefers and for being new.
_SCORE = """(j.score + CASE WHEN j.preferred THEN 2 ELSE 0 END + CASE WHEN j.posted_at > now() - interval '7 days' THEN 2
  WHEN j.posted_at > now() - interval '30 days' THEN 1 ELSE 0 END)"""
_BEST_FIRST = f"j.rank NULLS LAST, {_SCORE} DESC, j.posted_at DESC NULLS LAST, j.id DESC"

# Employers cap how many applications they take from one person, and a few post hundreds of jobs. So only this many jobs of
# a company are in play at a time. The rest are held, and move up by themselves when one is rejected or a month has passed.
PER_COMPANY = 5
_TO_REVIEW = "j.status = 'new' AND j.closed_at IS NULL AND a.id IS NULL"
_IN_TURN = f"""j.id IN (
  SELECT t.id FROM (
    SELECT j.id, lower(j.company) AS company, row_number() OVER (PARTITION BY lower(j.company) ORDER BY {_BEST_FIRST}) AS place
      FROM jobs j LEFT JOIN applications a ON a.job_id = j.id WHERE {_TO_REVIEW}
  ) t LEFT JOIN (
    SELECT lower(o.company) AS company, count(*) AS n FROM jobs o LEFT JOIN applications oa ON oa.job_id = o.id
     WHERE oa.applied_at > now() - interval '30 days' OR (oa.id IS NULL AND o.status = 'accepted' AND o.closed_at IS NULL)
     GROUP BY 1
  ) busy USING (company) WHERE t.place + coalesce(busy.n, 0) <= {PER_COMPANY})"""

# What each list on the jobs page holds. "accepted" is the "Interested" tab: jobs still to apply to that someone picked
# or that have a resume.
_JOB_LISTS = {
    "new": f"{_TO_REVIEW} AND {_IN_TURN}",
    "held": f"{_TO_REVIEW} AND NOT {_IN_TURN}",
    "accepted": "j.status = 'accepted' AND j.closed_at IS NULL AND a.id IS NULL",
    "rejected": "j.status = 'rejected'",
    "all": "true",
}


# Some postings only say it in the location.
_IS_REMOTE = r"(j.workplace = 'remote' OR (j.workplace IS NULL AND j.location ~* '\mremote\M'))"

# What each column sorts by, going up and going down. Pay goes up from the bottom of the range and down from the top.
_JOB_COLUMN_ORDERS = {
    "title": ("lower(j.title)", "lower(j.title)"),
    "company": ("lower(j.company)", "lower(j.company)"),
    "location": ("lower(j.location)", "lower(j.location)"),
    "workplace": (f"CASE WHEN {_IS_REMOTE} THEN 'remote' ELSE j.workplace END",) * 2,
    "pay": ("coalesce(j.pay_min, j.pay_max)", "coalesce(j.pay_max, j.pay_min)"),
    "posted": ("j.posted_at", "j.posted_at"),
    "fit": ("j.fit", "j.fit"),
    "progress": (f"array_position(ARRAY['{"','".join(PROGRESS)}'], {_PROGRESS})",) * 2,
}
_JOB_ORDERS = {"best": _BEST_FIRST}
for _column, (_up, _down) in _JOB_COLUMN_ORDERS.items():
    _JOB_ORDERS[_column] = f"{_up} NULLS LAST, {_BEST_FIRST}"
    _JOB_ORDERS[f"-{_column}"] = f"{_down} DESC NULLS LAST, {_BEST_FIRST}"


def _contains(word: str) -> str:
    """A pattern for ILIKE that finds this word anywhere."""
    escaped = re.sub(r"([\\%_])", r"\\\1", word)
    return f"%{escaped}%"


def list_jobs(
    status: str = "accepted",
    query: str = "",
    limit: int = 50,
    offset: int = 0,
    sort: str = "best",
    remote: bool | None = None,
    min_fit: int | None = None,
    max_fit: int | None = None,
    progress: str | None = None,
) -> dict:
    if status not in _JOB_LISTS:
        raise Invalid(f"status must be one of {', '.join(_JOB_LISTS)}")
    if sort not in _JOB_ORDERS:
        raise Invalid(f"sort must be one of {', '.join(_JOB_ORDERS)}")
    where = _JOB_LISTS[status]
    if remote is not None:
        where += f" AND {_IS_REMOTE} IS {'TRUE' if remote else 'NOT TRUE'}"
    params: dict[str, Any] = {"limit": max(1, min(limit, 200)), "offset": max(0, offset)}
    if min_fit is not None:
        where += " AND j.fit >= %(min_fit)s"
        params["min_fit"] = min_fit
    if max_fit is not None:
        where += " AND j.fit <= %(max_fit)s"
        params["max_fit"] = max_fit
    if progress is not None:
        if progress not in PROGRESS:
            raise Invalid(f"progress must be one of {', '.join(PROGRESS)}")
        where += f" AND {_PROGRESS} = %(progress)s"
        params["progress"] = progress
    for i, word in enumerate(query.split()):
        params[f"w{i}"] = _contains(word)
        where += f" AND concat_ws(' ', j.company, j.title, j.location) ILIKE %(w{i})s"
    with pool.connection() as conn:
        total = conn.execute(f"SELECT count(*) AS n {_JOB_FROM} WHERE {where}", params).fetchone()["n"]
        items = conn.execute(
            f"SELECT {_JOB_COLUMNS} {_JOB_FROM} WHERE {where}"
            f" ORDER BY {_JOB_ORDERS[sort]}"
            " LIMIT %(limit)s OFFSET %(offset)s",
            params,
        ).fetchall()
    return {"total": total, "offset": params["offset"], "items": items}


def get_job(job_id: int) -> dict:
    with pool.connection() as conn:
        row = conn.execute(f"SELECT {_JOB_COLUMNS}, j.description {_JOB_FROM} WHERE j.id = %s", (job_id,)).fetchone()
    if not row:
        raise NotFound("No such job")
    return row


def known_urls(urls: list[str]) -> list[str]:
    """Which of these postings are already saved."""
    cleaned: dict[str, list[str]] = {}
    for url in urls:
        try:
            cleaned.setdefault(clean_url(url), []).append(url)
        except ValueError:
            continue
    with pool.connection() as conn:
        rows = conn.execute("SELECT url FROM jobs WHERE url = ANY(%s)", (list(cleaned),)).fetchall()
    return [original for row in rows for original in cleaned[row["url"]]]


def source_jobs(source_id: int) -> list[dict]:
    """The postings already saved from a source, so the finder doesn't have to open them again."""
    with pool.connection() as conn:
        return conn.execute("SELECT url, status, closed_at IS NULL AS open FROM jobs WHERE source_id = %s", (source_id,)).fetchall()


def fingerprint(company: str, title: str, location: str | None) -> str:
    company = re.sub(r"[,.]?\s+(inc|llc|ltd|corp|corporation|co|company|gmbh|plc)\.?$", "", company.strip(), flags=re.I)
    return "|".join(re.sub(r"[^\w+#]+", " ", part.lower()).strip() for part in (company, title, location or ""))


def _not_worth_keeping(posting: Posting, source: dict | None) -> bool:
    """Clear mismatches and old postings of imported sites, which would add hundreds of thousands of rows.

    A mismatch that comes with its text was only found by opening the posting. It's kept, so that it isn't opened again.
    """
    if not source or not source["imported"]:
        return False
    if posting.rejection:
        return posting.description is None
    return posting.posted_at is not None and posting.posted_at < datetime.now(UTC) - _IMPORTED_MAX_AGE


def save_postings(
    postings: list[Posting], source: dict | None, complete: bool = False, still_open: list[str] | None = None, listed: int | None = None
) -> dict:
    """Add or refresh postings. `complete` means this is the source's whole list, so anything missing has closed.

    `still_open` are saved postings that are still there but weren't opened again. They stay as they are.
    """
    counts = {"added": 0, "to_review": 0, "updated": 0, "duplicates": 0, "closed": 0, "invalid": 0, "skipped": 0}
    by_url: dict[str, Posting] = {}
    for p in postings:
        try:
            changes = {"url": clean_url(p.url), "apply_url": clean_url(p.apply_url) if p.apply_url else None}
        except ValueError:
            counts["invalid"] += 1
            continue
        by_url[changes["url"]] = p.model_copy(update=changes)
    postings = list(by_url.values())
    source_id = source["id"] if source else None
    with pool.connection() as conn:
        # One writer at a time, so two sources can't both add the same job.
        conn.execute("SELECT pg_advisory_xact_lock(727275)")
        existing = {
            r["url"]: r
            for r in conn.execute(
                "SELECT id, url, status, decided_by FROM jobs WHERE url = ANY(%s)", ([p.url for p in postings],)
            )
        }
        unwanted = {p.url for p in postings if p.url not in existing and _not_worth_keeping(p, source)}
        counts["skipped"] = len(unwanted)
        postings = [p for p in postings if p.url not in unwanted]
        prints = {p.url: fingerprint(_company(p, source), p.title, p.location) for p in postings}
        # The same job under another address, still open or already applied to.
        taken = {
            r["fingerprint"]
            for r in conn.execute(
                "SELECT j.fingerprint FROM jobs j LEFT JOIN applications a ON a.job_id = j.id"
                " WHERE j.fingerprint = ANY(%s) AND (j.closed_at IS NULL OR a.id IS NOT NULL)",
                (list(prints.values()),),
            )
        }
        for p in postings:
            reason = p.rejection
            old = existing.get(p.url)
            if not old and prints[p.url] in taken:
                counts["duplicates"] += 1
                continue
            row = {
                "source_id": source_id,
                "url": p.url,
                "apply_url": p.apply_url,
                "company": _company(p, source),
                "title": p.title,
                "location": p.location,
                "workplace": p.workplace,
                "pay_min": p.pay_min,
                "pay_max": p.pay_max,
                # Clear mismatches are kept to explain the filter, but their text isn't worth the space.
                "description": None if reason and (not old or old["decided_by"] == "filter") else p.description,
                "fingerprint": prints[p.url],
                "preferred": p.preferred,
                "score": p.score,
                "status": "rejected" if reason else "new",
                "decided_by": "filter" if reason else None,
                "reason": reason,
                "posted_at": p.posted_at,
            }
            if old:
                counts["updated"] += 1
                # A new reading only changes the filter's own decisions, never an agent's or the user's.
                verdict = (
                    ", status = %(status)s, decided_by = %(decided_by)s, reason = %(reason)s"
                    if old["status"] == "new" or old["decided_by"] == "filter"
                    else ""
                )
                conn.execute(
                    "UPDATE jobs SET source_id = coalesce(%(source_id)s, source_id), apply_url = coalesce(%(apply_url)s, apply_url),"
                    " company = %(company)s, title = %(title)s, location = coalesce(%(location)s, location),"
                    " workplace = coalesce(%(workplace)s, workplace), pay_min = coalesce(%(pay_min)s, pay_min),"
                    " pay_max = coalesce(%(pay_max)s, pay_max), description = coalesce(%(description)s, description),"
                    " fingerprint = %(fingerprint)s, preferred = %(preferred)s, score = %(score)s, posted_at = coalesce(%(posted_at)s, posted_at),"
                    f" last_seen_at = now(), closed_at = NULL {verdict} WHERE id = %(id)s",
                    row | {"id": old["id"]},
                )
            else:
                taken.add(prints[p.url])
                counts["added"] += 1
                counts["to_review"] += reason is None
                conn.execute(
                    f"INSERT INTO jobs ({', '.join(row)}) VALUES ({', '.join(f'%({c})s' for c in row)})", row
                )
        if still_open:
            conn.execute(
                "UPDATE jobs SET last_seen_at = now(), closed_at = NULL WHERE url = ANY(%s) AND source_id IS NOT DISTINCT FROM %s",
                (still_open, source_id),
            )
        if source_id is not None and listed is not None:
            conn.execute("UPDATE sources SET listed = %s WHERE id = %s", (listed, source_id))
        if complete and source_id is not None:
            counts["closed"] = conn.execute(
                "UPDATE jobs SET closed_at = now() WHERE source_id = %s AND closed_at IS NULL AND NOT (url = ANY(%s))",
                (source_id, [p.url for p in postings] + (still_open or [])),
            ).rowcount
    return counts


def _company(posting: Posting, source: dict | None) -> str:
    return (posting.company or (source["name"] if source else "") or name_from_url(posting.url)).strip()


def rate_job(job_id: int, fit: int, by: str, reason: str | None = None) -> dict:
    """How likely the user is to get the job, from 1 (a long shot) to 5 (easy to get). 0 means not rated yet."""
    if fit not in (1, 2, 3, 4, 5):
        raise Invalid("fit must be a whole number from 1 to 5")
    if by == "agent" and get_job(job_id)["fit_by"] == "user":
        raise Invalid("The user already rated this job")
    with pool.connection() as conn:
        conn.execute(
            "UPDATE jobs SET fit = %s, fit_by = %s, fit_reason = %s WHERE id = %s",
            (fit, by, reason, job_id),
        )
    return get_job(job_id)


def judge_job(job_id: int, accept: bool, by: str, reason: str | None = None, rank: int | None = None) -> dict:
    if rank is not None and rank not in (1, 2, 3, 4):
        raise Invalid("rank must be 1, 2, 3 or 4")
    job = get_job(job_id)
    if by == "agent" and job["decided_by"] == "user":
        raise Invalid("The user already decided on this job")
    with pool.connection() as conn:
        conn.execute(
            "UPDATE jobs SET status = %s, decided_by = %s, reason = %s, rank = %s WHERE id = %s",
            ("accepted" if accept else "rejected", by, reason, (rank or job["rank"]) if accept else None, job_id),
        )
    return get_job(job_id)


# ── Applications ─────────────────────────────────────────────────────────────

_APPLICATION = """
SELECT a.*, j.company, j.title, j.location, j.workplace, j.pay_min, j.pay_max, j.url, j.apply_url, j.closed_at,
  j.fit, s.name AS source_name,
  (SELECT json_agg(json_build_object('stage', e.stage, 'outcome', e.outcome, 'at', e.at) ORDER BY e.at, e.id)
     FROM application_events e WHERE e.application_id = a.id) AS events
FROM applications a JOIN jobs j ON j.id = a.job_id LEFT JOIN sources s ON s.id = j.source_id
"""


def list_applications(state: str = "active", query: str = "") -> list[dict]:
    where = {"active": "a.outcome = ANY(%(a)s)", "decided": "NOT a.outcome = ANY(%(a)s)", "all": "true"}.get(state)
    if where is None:
        raise Invalid("state must be active, decided or all")
    params: dict = {"a": ACTIVE}
    for i, word in enumerate(query.split()):
        params[f"w{i}"] = _contains(word)
        where += f" AND concat_ws(' ', j.company, j.title, a.notes) ILIKE %(w{i})s"
    with pool.connection() as conn:
        return conn.execute(
            f"{_APPLICATION} WHERE {where} ORDER BY a.applied_at DESC, a.id DESC", params
        ).fetchall()


def get_application(application_id: int) -> dict:
    with pool.connection() as conn:
        row = conn.execute(_APPLICATION + " WHERE a.id = %s", (application_id,)).fetchone()
    if not row:
        raise NotFound("No such application")
    return row


def _check_resume(name: str | None) -> str | None:
    if not name:
        return None
    resume_path(name)
    return name


def _current_resume(job_id: int) -> str | None:
    """The resume made for this job, if there is one."""
    with pool.connection() as conn:
        row = conn.execute("SELECT state, file FROM resumes WHERE job_id = %s ORDER BY id DESC LIMIT 1", (job_id,)).fetchone()
    try:
        return _check_resume(row["file"]) if row and row["state"] == "ready" else None
    except NotFound:
        return None


def add_application(job_id: int, resume: str | None = None, notes: str = "", applied_at: datetime | None = None) -> dict:
    """Record that the user applied to a job. This never sends anything."""
    get_job(job_id)
    resume = _check_resume(resume) or _current_resume(job_id)
    applied_at = _aware(applied_at) or datetime.now(UTC)
    with pool.connection() as conn:
        row = conn.execute(
            "INSERT INTO applications (job_id, resume, notes, applied_at) VALUES (%s, %s, %s, %s)"
            " ON CONFLICT (job_id) DO NOTHING RETURNING id",
            (job_id, resume, notes, applied_at),
        ).fetchone()
        if not row:
            raise Invalid("There is already an application for this job")
        conn.execute(
            "INSERT INTO application_events (application_id, stage, outcome, at) VALUES (%s, 'applied', 'no_response', %s)",
            (row["id"], applied_at),
        )
        conn.execute(
            "UPDATE jobs SET status = 'accepted', decided_by = 'user' WHERE id = %s AND status <> 'accepted'", (job_id,)
        )
    return get_application(row["id"])


def _aware(value: datetime | None) -> datetime | None:
    return value.replace(tzinfo=UTC) if value and not value.tzinfo else value


def next_state(stage: str, outcome: str, new_stage: str | None, new_outcome: str | None) -> tuple[str, str]:
    """Combine a change with the current state, keeping stage and outcome consistent with each other."""
    if new_stage is not None and new_stage not in STAGES:
        raise Invalid(f"stage must be one of {', '.join(STAGES)}")
    if new_outcome is not None and new_outcome not in OUTCOMES:
        raise Invalid(f"outcome must be one of {', '.join(OUTCOMES)}")
    stage = new_stage or stage
    interviewed = stage != "applied"
    if new_outcome is None:
        # Reaching an interview means they answered. Undoing that brings back the waiting state.
        if new_stage and interviewed and outcome in ("no_response", "no_interview"):
            outcome = "interviewing"
        elif new_stage and not interviewed and outcome in ("interviewing", "no_offer"):
            outcome = "no_response"
        return stage, outcome
    if interviewed and new_outcome == "no_interview":
        raise Invalid("This one got an interview, so record it as no offer instead")
    if not interviewed and new_outcome in ("interviewing", "no_offer"):
        raise Invalid("Set how far the interviews got first")
    return stage, new_outcome


def update_application(
    application_id: int,
    stage: str | None = None,
    outcome: str | None = None,
    notes: str | None = None,
    resume: str | None = None,
    applied_at: datetime | None = None,
) -> dict:
    resume = _check_resume(resume)
    with pool.connection() as conn:
        now = conn.execute("SELECT * FROM applications WHERE id = %s FOR UPDATE", (application_id,)).fetchone()
        if not now:
            raise NotFound("No such application")
        new_stage, new_outcome = next_state(now["stage"], now["outcome"], stage, outcome)
        conn.execute(
            "UPDATE applications SET stage = %s, outcome = %s, notes = coalesce(%s, notes),"
            " resume = coalesce(%s, resume), applied_at = coalesce(%s, applied_at), updated_at = now() WHERE id = %s",
            (new_stage, new_outcome, notes, resume, _aware(applied_at), application_id),
        )
        if (new_stage, new_outcome) != (now["stage"], now["outcome"]):
            conn.execute(
                "INSERT INTO application_events (application_id, stage, outcome) VALUES (%s, %s, %s)",
                (application_id, new_stage, new_outcome),
            )
    return get_application(application_id)


def delete_application(application_id: int) -> None:
    """Undo a mistaken "I applied". The job goes back to the queue."""
    with pool.connection() as conn:
        row = conn.execute("DELETE FROM applications WHERE id = %s RETURNING job_id", (application_id,)).fetchone()
        if not row:
            raise NotFound("No such application")
        # Whatever was approved before, sending it now needs a new approval.
        conn.execute(
            "UPDATE drafts SET state = 'ready', version = version + 1"
            " WHERE job_id = %s AND state IN ('approved', 'sending', 'unknown', 'sent') AND blocker IS NULL AND missing = '[]'",
            (row["job_id"],),
        )


# ── Profile ──────────────────────────────────────────────────────────────────

# The settings the finder filters with. Changing one means its sites have to be read again.
_FINDER_SETTINGS = ("job_titles", "industries", "pay_min", "workplaces", "prefer_remote", "preferred_places", "anywhere_in_us")


class Profile(BaseModel):
    pay_min: int = Field(ge=0, le=10_000_000)
    pay_max: int = Field(ge=0, le=10_000_000)
    desired_salary: int = Field(ge=0, le=10_000_000)
    years_min: int = Field(ge=0, le=60)
    years_max: int = Field(ge=0, le=60)
    workplaces: list[Literal["remote", "hybrid", "onsite"]]
    prefer_remote: bool
    preferred_places: list[Annotated[str, Field(max_length=100)]] = Field(max_length=100)
    anywhere_in_us: bool
    notes: str = Field(max_length=5000)
    job_titles: list[Annotated[str, Field(max_length=100)]] = Field([], max_length=100)
    industries: list[Annotated[str, Field(max_length=60)]] = Field([], max_length=50)
    find_companies: bool = True


def get_profile() -> dict:
    with pool.connection() as conn:
        row = conn.execute("SELECT * FROM profile").fetchone()
    del row["only_row"]
    return row


def save_profile(profile: dict) -> dict:
    with pool.connection() as conn:
        changed = write_profile(conn, profile)
    if changed:
        request_check(reader="finder")
    return get_profile()


def write_profile(conn, profile: dict) -> bool:
    """Save the whole profile. True when the finder has to read its sites again."""
    before = conn.execute("SELECT * FROM profile FOR UPDATE").fetchone()
    if profile["pay_max"] < profile["pay_min"]:
        raise Invalid("The highest pay can't be below the lowest")
    if profile["years_max"] < profile["years_min"]:
        raise Invalid("The most years can't be below the fewest")
    if not profile["workplaces"]:
        raise Invalid("Choose at least one of remote, hybrid and on-site")
    places = [re.sub(r"\s+", " ", place).strip() for place in profile["preferred_places"]]
    titles = [re.sub(r"\s+", " ", title).strip() for title in profile["job_titles"]]
    profile = profile | {
        "industries": sorted({name.strip().lower() for name in profile["industries"] if name.strip()}),
        "job_titles": list({title.lower(): title for title in reversed(titles) if title}.values())[::-1],
        "preferred_places": list({place.lower(): place for place in reversed(places) if place}.values())[::-1],
        "workplaces": [w for w in ("remote", "hybrid", "onsite") if w in profile["workplaces"]],
    }
    if not profile["preferred_places"] and not profile["anywhere_in_us"]:
        raise Invalid("Add a preferred place, or accept jobs anywhere in the US")
    assignments = ", ".join(f"{column} = %({column})s" for column in before if column not in ("only_row", "updated_at"))
    conn.execute(f"UPDATE profile SET {assignments}, updated_at = now()", profile)
    if before["job_titles"] != profile["job_titles"]:
        # Companies without a matching job wait a month for their next look. They may well have one now.
        conn.execute("UPDATE candidates SET checked_at = NULL WHERE state = 'waiting'")
    return any(before[key] != profile[key] for key in _FINDER_SETTINGS)


# ── Stats ────────────────────────────────────────────────────────────────────


def stats(tz: str = "UTC") -> dict:
    try:
        zone = ZoneInfo(tz)
    except (KeyError, ValueError, OSError):
        zone = ZoneInfo("UTC")
    with pool.connection() as conn:
        applications = conn.execute("SELECT stage, outcome, applied_at FROM applications").fetchall()
        jobs = conn.execute(
            "SELECT count(*) FILTER (WHERE j.status = 'accepted' AND j.closed_at IS NULL AND a.id IS NULL) AS to_apply,"
            f" count(*) FILTER (WHERE {_JOB_LISTS['new']}) AS to_review,"
            f" count(*) FILTER (WHERE {_JOB_LISTS['held']}) AS held,"
            " count(*) FILTER (WHERE (j.decided_by IS DISTINCT FROM 'filter') AND j.found_at > now() - interval '7 days') AS found_this_week,"
            " count(*) AS read"
            " FROM jobs j LEFT JOIN applications a ON a.job_id = j.id"
        ).fetchone()
        sources = conn.execute(
            "SELECT count(*) AS total, count(*) FILTER (WHERE enabled) AS enabled,"
            " count(*) FILTER (WHERE enabled AND last_error IS NOT NULL) AS failing FROM sources"
        ).fetchone()
    today = datetime.now(zone).date()
    days: dict[str, int] = {}
    this_week = 0
    for a in applications:
        day = a["applied_at"].astimezone(zone).date()
        days[day.isoformat()] = days.get(day.isoformat(), 0) + 1
        this_week += today - timedelta(days=7) < day <= today
    reached = [STAGES.index(a["stage"]) for a in applications]
    outcomes = {o: sum(a["outcome"] == o for a in applications) for o in OUTCOMES}
    return {
        "applications": len(applications),
        "applications_this_week": this_week,
        "interviews": sum(r > 0 for r in reached),
        "outcomes": outcomes,
        # How many got at least this far.
        "reached": [{"stage": s, "count": sum(r >= i for r in reached)} for i, s in enumerate(STAGES)],
        "per_day": [{"date": d, "count": n} for d, n in sorted(days.items())],
        "today": today.isoformat(),
        "jobs": jobs,
        "sources": sources,
    }


# ── Commands and resumes ─────────────────────────────────────────────────────


log = logging.getLogger(__name__)

# In front of a command's name where it's listed next to those of other programs.
COMMAND_PREFIX = "cv-"


def list_instructions() -> list[dict]:
    """The commands an agent can run, in the order they're meant to run."""
    commands = [c for p in config.INSTRUCTIONS_DIR.glob("*.md") if not (c := _read_instructions(p))["is_native"]]
    return [{"name": c["name"], "description": c["description"]} for c in sorted(commands, key=lambda c: (c["order"], c["name"]))]


def read_instructions(name: str) -> str:
    """What an agent has to do for one command. "/cv-rate-jobs" works like "rate-jobs"."""
    return _find_instructions(name)["text"]


def command_skill(name: str) -> str:
    """A command as a skill file for Claude Code, which makes it a slash command there, such as /cv-rate-jobs.

    It only points to the instructions, so it stays right when they change.
    """
    command = _find_instructions(name)
    # Claude Code takes these away while the command runs, so an agent can read email but not send any.
    blocked = ", ".join((config.INSTRUCTIONS_DIR / "blocked-email-tools.txt").read_text().split())
    return f"""\
---
name: {COMMAND_PREFIX}{command["name"]}
description: {json.dumps("CV Scout: " + command["description"], ensure_ascii=False)}
disallowed-tools: "{blocked}"
---

Call `get_instructions("{command["name"]}")` on the `cv-scout` MCP server and follow what it returns. The server may be connected under its old name, `career-blops`.

If you can't reach it, tell the user to open the CV Scout app and check the connection with `/mcp`, and stop.
"""


def add_slash_commands() -> bool:
    """Save every command for Claude Code on this computer, and whether they are there now. Files that the user changed stay as they are."""
    if not config.CLAUDE_DIR or not config.CLAUDE_DIR.is_dir():
        return False
    try:
        for command in list_instructions():
            file = config.CLAUDE_DIR / "skills" / f"{COMMAND_PREFIX}{command['name']}" / "SKILL.md"
            text = command_skill(command["name"])
            old = file.read_text() if file.exists() else None
            if old is None or (old != text and _unchanging(old) == _unchanging(text)):
                file.parent.mkdir(parents=True, exist_ok=True)
                file.write_text(text)
    except OSError:
        log.exception("The slash commands couldn't be added to Claude Code")
        return False
    return True


def _unchanging(skill: str) -> list[str]:
    """The lines that are the same in every version of CV Scout. A file where they differ is the user's own."""
    return [line for line in skill.split("\n") if not line.startswith(('description: "CV Scout: ', 'disallowed-tools: "mcp__'))]


def _find_instructions(name: str) -> dict:
    name = name.strip().lstrip("/").removeprefix(COMMAND_PREFIX)
    names = [c["name"] for c in list_instructions()]
    if name not in names:
        raise NotFound(f"No such command. There are: {', '.join(names)}")
    return _read_instructions(config.INSTRUCTIONS_DIR / f"{name}.md")


def _read_instructions(path) -> dict:
    _, head, text = path.read_text().split("---\n", 2)
    fields = dict(line.split(": ", 1) for line in head.strip().splitlines())
    return {
        "name": path.stem,
        "description": fields["description"],
        "order": int(fields["order"]),
        # A step that only the native apps have.
        "is_native": fields.get("apps") == "native",
        "text": text.strip(),
    }


def list_resumes() -> list[dict]:
    if not config.RESUMES_DIR.is_dir():
        return []
    files = [p for p in config.RESUMES_DIR.rglob("*") if p.is_file() and p.name != "README.md" and not p.name.startswith(".")]
    return [
        {
            "name": p.relative_to(config.RESUMES_DIR).as_posix(),
            "size": p.stat().st_size,
            "modified_at": datetime.fromtimestamp(p.stat().st_mtime, UTC),
        }
        for p in sorted(files)
    ]


def resume_path(name: str):
    root = config.RESUMES_DIR.resolve()
    path = (root / name).resolve()
    if not path.is_relative_to(root) or not path.is_file():
        raise NotFound(f"No resume called {name}")
    return path
