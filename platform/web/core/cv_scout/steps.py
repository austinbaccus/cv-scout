"""Records for the steps an agent does for a job: rating it, its resume, and its application.

The core doesn't write resumes or fill in forms. It hands out what is ready for each step, keeps what comes back, and
makes sure nothing is sent that the user didn't approve.
"""

import re
import unicodedata
from datetime import UTC, datetime

from psycopg.types.json import Jsonb

from . import config, documents, links, store
from .db import pool
from .postings import clean_url
from .store import Invalid, NotFound

# The employer sees this name. It names the company too, so that nobody uploads another job's resume by mistake.
RESUME_FILE = "{person}-Resume-{company}.pdf"

_BAD_FIT = 2  # The highest fit that still counts as bad: see docs/job-fit.md.
_USER_PICKED = "(j.status = 'accepted' AND j.decided_by IS NOT DISTINCT FROM 'user')"

# What makes a job ready for each step. Agents write resumes by themselves for what was started, what the user picked, and what
# isn't a bad fit. A company's jobs that nobody has rated wait for their turn, or one that posts hundreds would get hundreds of resumes.
_READY_FOR = {
    "rate": f"j.fit = 0 AND a.id IS NULL AND (j.status = 'accepted' OR (j.status = 'new' AND {store._IN_TURN}))",
    "resume": f"({store._PROGRESS} = 'resume_problem' OR ({store._PROGRESS} = 'needs_resume' AND (r.id IS NOT NULL OR {_USER_PICKED}"
    f" OR j.fit > {_BAD_FIT} OR (j.fit = 0 AND (j.status = 'accepted' OR {store._IN_TURN})))))",
    "prepare": f"{store._PROGRESS} = 'resume_ready'",
    "submit": f"{store._PROGRESS} = 'approved'",
}
# What was started, what the user picked, and then the best fit. Jobs without a rating come last.
_WORK_ORDER = f"r.id IS NOT NULL DESC, {_USER_PICKED} DESC, j.fit DESC, j.status = 'accepted' DESC, {store._BEST_FIRST}"


def jobs_needing(step: str, limit: int = 25) -> dict:
    """The jobs that are ready for a step, in the order to do them."""
    if step not in _READY_FOR:
        raise Invalid(f"step must be one of {', '.join(_READY_FOR)}")
    where = f"{_READY_FOR[step]} AND j.closed_at IS NULL"
    with pool.connection() as conn:
        total = conn.execute(f"SELECT count(*) AS n {store._JOB_FROM} WHERE {where}").fetchone()["n"]
        items = conn.execute(
            f"SELECT {store._JOB_COLUMNS}, r.problems AS resume_problems, r.feedback AS resume_feedback,"
            # Employers cap how many applications they take from one person.
            " (SELECT count(*) FROM jobs o LEFT JOIN applications oa ON oa.job_id = o.id LEFT JOIN drafts od ON od.job_id = o.id"
            "   WHERE o.id <> j.id AND lower(o.company) = lower(j.company) AND (oa.applied_at > now() - interval '30 days'"
            "     OR (oa.id IS NULL AND od.job_id IS NOT NULL AND o.status = 'accepted' AND o.closed_at IS NULL)))"
            "   AS others_at_company"
            f" {store._JOB_FROM} WHERE {where} ORDER BY {_WORK_ORDER} LIMIT %s",
            (max(1, min(limit, 100)),),
        ).fetchall()
    return {"total": total, "items": items}


def _open_job(job_id: int) -> dict:
    """A job that can still be worked on."""
    job = store.get_job(job_id)
    if job["application_id"]:
        raise Invalid("The user already applied to this job")
    if job["status"] == "rejected":
        raise Invalid("This job was turned down. The user can press Interested to bring it back")
    if job["closed_at"]:
        raise Invalid("This posting was taken down")
    if job["progress"] in ("sending", "check_sent"):
        raise Invalid("This application is being sent, or may have been. Leave it alone")
    return job


# ── Resumes ──────────────────────────────────────────────────────────────────


def save_resume(job_id: int, content: dict) -> dict:
    """Keep what the agent wrote for the resume maker to check and lay out."""
    _open_job(job_id)
    with pool.connection() as conn:
        # Feedback stays visible until a version is good enough to replace the one it was about.
        row = conn.execute(
            "INSERT INTO resumes (job_id, content, feedback) VALUES (%(job)s, %(content)s,"
            " (SELECT feedback FROM resumes WHERE job_id = %(job)s AND state <> 'ready' ORDER BY id DESC LIMIT 1))"
            " RETURNING id",
            {"job": job_id, "content": Jsonb(content)},
        ).fetchone()
        # Work has started, so it isn't waiting for a decision any more. Nobody decided on it, so `decided_by` stays empty.
        conn.execute("UPDATE jobs SET status = 'accepted' WHERE id = %s AND status = 'new'", (job_id,))
        _resume_changed(conn, job_id)
    return get_resume(row["id"])


def _resume_changed(conn, job_id: int) -> None:
    """An approval covers one resume, so it ends when the resume changes."""
    conn.execute(
        "UPDATE drafts SET version = version + 1, updated_at = now(), approved_at = NULL,"
        " state = CASE WHEN state = 'approved' THEN 'ready' ELSE state END"
        " WHERE job_id = %s AND state IN ('needs_user', 'ready', 'approved')",
        (job_id,),
    )


def get_resume(resume_id: int) -> dict:
    with pool.connection() as conn:
        row = conn.execute("SELECT * FROM resumes WHERE id = %s", (resume_id,)).fetchone()
    if not row:
        raise NotFound("No such resume")
    return row


def resume_for_job(job_id: int) -> dict | None:
    store.get_job(job_id)
    with pool.connection() as conn:
        return conn.execute("SELECT * FROM resumes WHERE job_id = %s ORDER BY id DESC LIMIT 1", (job_id,)).fetchone()


def resumes_to_make() -> list[dict]:
    """Only the newest version of each job's resume is worth making."""
    with pool.connection() as conn:
        return conn.execute(
            "SELECT id, job_id, content FROM resumes r WHERE state = 'waiting'"
            " AND NOT EXISTS (SELECT 1 FROM resumes n WHERE n.job_id = r.job_id AND n.id > r.id) ORDER BY id"
        ).fetchall()


def finish_resume(resume_id: int, pdf: bytes | None, problems: list[str], page_fill: int | None = None) -> dict:
    """The resume maker's answer: a PDF, or what has to change first."""
    if (pdf is None) != bool(problems):
        raise Invalid("Give either a PDF or the problems")
    if pdf is not None and not pdf.startswith(b"%PDF"):
        raise Invalid("That isn't a PDF")
    resume = get_resume(resume_id)
    if resume["state"] != "waiting":
        raise Invalid("This resume isn't waiting to be made")
    file = None
    if pdf is not None:
        job = store.get_job(resume["job_id"])
        company = re.sub(r"[^A-Za-z0-9]+", "-", job["company"]).strip("-")[:40].strip("-")
        slug = re.sub(r"[^a-z0-9]+", "-", f"{job['company']} {job['title']}".lower()).strip("-")[:60].strip("-")
        file = f"{datetime.now(UTC):%Y-%m-%d}-{slug or 'job'}-{resume_id}/{_file_name(company)}"
        path = config.RESUMES_DIR / file
        try:
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(pdf)
        except OSError as error:
            file = None
            problems = [f"The core can't write to the resumes folder ({error.strerror}). The user has to fix this, not the resume"]
    with pool.connection() as conn:
        updated = conn.execute(
            "UPDATE resumes SET state = %s, problems = %s, file = %s, page_fill = %s WHERE id = %s AND state = 'waiting'",
            ("ready" if file else "failed", problems, file, page_fill, resume_id),
        ).rowcount
        if updated:
            _resume_changed(conn, resume["job_id"])
    return get_resume(resume_id)


def _file_name(company: str) -> str:
    person = unicodedata.normalize("NFKD", documents.person()).encode("ascii", "ignore").decode()
    person = re.sub(r"[^A-Za-z0-9]+", "-", person).strip("-")[:60].strip("-")
    return RESUME_FILE.format(person=person, company=company or "Job").lstrip("-")


def send_back_resume(job_id: int, feedback: str) -> dict:
    """The user wants a different resume. An agent makes it on its next run."""
    _open_job(job_id)
    if not feedback.strip():
        raise Invalid("Say what should change")
    resume = resume_for_job(job_id)
    if not resume or resume["state"] == "waiting":
        raise Invalid("There is no finished resume to send back")
    with pool.connection() as conn:
        conn.execute("UPDATE resumes SET state = 'sent_back', feedback = %s WHERE id = %s", (feedback.strip(), resume["id"]))
        _resume_changed(conn, job_id)
    return resume_for_job(job_id)


# ── Applications before they're sent ─────────────────────────────────────────

_DRAFT = f"""
SELECT d.*, j.company, j.title, j.location, j.workplace, j.pay_min, j.pay_max, j.url, j.closed_at, j.fit,
  r.file AS resume, {store._PROGRESS} AS progress
{store._JOB_FROM.replace("LEFT JOIN drafts", "JOIN drafts")}
"""


def list_drafts() -> list[dict]:
    """Every application that's written but not sent. One that may have been sent stays until the user has checked."""
    with pool.connection() as conn:
        return conn.execute(
            f"{_DRAFT} WHERE a.id IS NULL AND ((j.status = 'accepted' AND j.closed_at IS NULL) OR d.state IN ('sending', 'unknown'))"
            f" ORDER BY {store._BEST_FIRST}"
        ).fetchall()


def get_draft(job_id: int) -> dict:
    with pool.connection() as conn:
        row = conn.execute(f"{_DRAFT} WHERE j.id = %s", (job_id,)).fetchone()
    if not row:
        raise NotFound("No application has been prepared for this job")
    return row


def _same(question: str) -> str:
    return re.sub(r"\W+", " ", question.lower()).strip()


def _combine(old: list[dict], answers: list[dict], missing: list[dict]) -> tuple[list[dict], list[dict]]:
    """Put new answers over the old ones. What the user wrote is never replaced or asked again."""
    kept = {_same(a["question"]): a for a in old if a["source"] == "user"}
    merged = [kept.pop(_same(a["question"]), a) for a in answers]
    merged += kept.values()
    answered = {_same(a["question"]) for a in merged if a["source"] == "user"}
    return merged, [m for m in missing if _same(m["question"]) not in answered]


def save_draft(
    job_id: int,
    form_url: str,
    answers: list[dict],
    missing: list[dict],
    blocker: str | None = None,
    note: str | None = None,
    blocker_kind: str | None = None,
) -> dict:
    """Keep a prepared application. With nothing missing and no blocker, it waits for the user's approval."""
    if _open_job(job_id)["progress"] in ("needs_resume", "making_resume", "resume_problem"):
        raise Invalid("Make this job's resume first")
    try:
        form_url = clean_url(form_url)
    except ValueError as error:
        raise Invalid(str(error)) from error
    if blocker_kind and not blocker:
        raise Invalid("Say in blocker what is in the way")
    if not answers and not missing and not blocker:
        raise Invalid("Give the form's answers, or say what is missing or in the way")
    if hidden := links.hidden_repos("\n".join(a["answer"] for a in answers)):
        raise Invalid(
            f"An employer can't open {', '.join(hidden)}: private, gone, or GitHub couldn't be asked. Mention the project by name"
            " if it helps, without its link"
        )
    with pool.connection() as conn:
        # Locks the job, so an approval or a submission can't slip in between.
        conn.execute("SELECT 1 FROM jobs WHERE id = %s FOR UPDATE", (job_id,))
        old = conn.execute("SELECT state, answers FROM drafts WHERE job_id = %s", (job_id,)).fetchone()
        if old and old["state"] in ("sending", "unknown"):
            raise Invalid("This application is being sent, or may have been. Leave it alone")
        answers, missing = _combine(old["answers"] if old else [], answers, missing)
        conn.execute(
            "INSERT INTO drafts (job_id, form_url, answers, missing, blocker, blocker_kind, note, state)"
            " VALUES (%(job)s, %(url)s, %(answers)s, %(missing)s, %(blocker)s, %(kind)s, %(note)s, %(state)s)"
            " ON CONFLICT (job_id) DO UPDATE SET form_url = excluded.form_url, answers = excluded.answers,"
            " missing = excluded.missing, blocker = excluded.blocker, blocker_kind = excluded.blocker_kind,"
            " note = excluded.note, state = excluded.state,"
            " version = drafts.version + 1, approved_at = NULL, started_at = NULL, updated_at = now()",
            {
                "job": job_id,
                "url": form_url,
                "answers": Jsonb(answers),
                "missing": Jsonb(missing),
                "blocker": blocker or None,
                "kind": blocker_kind,
                "note": note or None,
                "state": "needs_user" if missing or blocker else "ready",
            },
        )
    return get_draft(job_id)


def _change(conn, job_id: int, version: int, states: tuple[str, ...]) -> dict:
    """Lock a draft that the user is changing, and make sure it's still what they were shown."""
    conn.execute("SELECT 1 FROM jobs WHERE id = %s FOR UPDATE", (job_id,))
    draft = conn.execute(f"{_DRAFT} WHERE j.id = %s", (job_id,)).fetchone()
    if not draft:
        raise NotFound("No application has been prepared for this job")
    if draft["version"] != version or draft["state"] not in states:
        raise Invalid(f"The application to {draft['company']} has changed. Look at it again first")
    return draft


def answer_draft(job_id: int, version: int, given: dict[str, str]) -> dict:
    """The user answers questions, or corrects answers. Optional questions they leave empty are skipped."""
    given = {_same(q): a.strip() for q, a in given.items()}
    _open_job(job_id)
    with pool.connection() as conn:
        draft = _change(conn, job_id, version, ("needs_user", "ready", "approved"))
        answers, new = [], []
        for item in draft["answers"]:
            text = given.get(_same(item["question"]))
            if text and text != item["answer"]:
                item = {"question": item["question"], "answer": text, "source": "user"}
                new.append(item)
            answers.append(item)
        missing = []
        for item in draft["missing"]:
            text = given.get(_same(item["question"]))
            if text:
                new.append({"question": item["question"], "answer": text, "source": "user"})
                answers.append(new[-1])
            elif item["required"] or text is None:
                missing.append(item)
        for item in new:
            conn.execute(
                "INSERT INTO saved_answers (job_id, question, answer) VALUES (%s, %s, %s)",
                (job_id, item["question"], item["answer"]),
            )
        conn.execute(
            "UPDATE drafts SET answers = %s, missing = %s, state = %s, version = version + 1, approved_at = NULL,"
            " updated_at = now() WHERE job_id = %s",
            (Jsonb(answers), Jsonb(missing), "needs_user" if missing or draft["blocker"] else "ready", job_id),
        )
    return get_draft(job_id)


def saved_answers(limit: int | None = 500) -> list[dict]:
    """What the user answered on earlier forms, newest first."""
    with pool.connection() as conn:
        return conn.execute(
            "SELECT s.question, s.answer, coalesce(j.company, s.company) AS company, s.at FROM saved_answers s LEFT JOIN jobs j ON j.id = s.job_id"
            " ORDER BY s.at DESC, s.id DESC LIMIT %s",
            (limit,),
        ).fetchall()


def add_saved_answers(conn, answers: list[dict]) -> None:
    """Add answers from an exported profile, given newest first. Those that are here already are skipped."""
    for answer in reversed(answers):
        conn.execute(
            "INSERT INTO saved_answers (question, answer, company, at)"
            " SELECT %(question)s, %(answer)s, %(company)s, %(at)s WHERE NOT EXISTS ("
            "  SELECT 1 FROM saved_answers s LEFT JOIN jobs j ON j.id = s.job_id"
            "   WHERE s.question = %(question)s AND s.answer = %(answer)s"
            "     AND coalesce(j.company, s.company) IS NOT DISTINCT FROM %(company)s)",
            answer,
        )


def approve_drafts(shown: list[tuple[int, int]]) -> int:
    """The user approves a batch, given as job ids with the version they were shown. All of it, or none."""
    with pool.connection() as conn:
        for job_id, version in sorted(shown):
            draft = _change(conn, job_id, version, ("ready",))
            if draft["progress"] != "to_approve" or draft["closed_at"]:
                raise Invalid(f"The application to {draft['company']} can't be sent any more. Look at it again first")
            conn.execute("UPDATE drafts SET state = 'approved', approved_at = now() WHERE job_id = %s", (job_id,))
    return len(shown)


def unapprove_draft(job_id: int) -> dict:
    with pool.connection() as conn:
        if not conn.execute(
            "UPDATE drafts SET state = 'ready', approved_at = NULL, version = version + 1 WHERE job_id = %s AND state = 'approved'",
            (job_id,),
        ).rowcount:
            raise Invalid("Too late: this application isn't waiting to be sent any more")
    return get_draft(job_id)


def discard_draft(job_id: int) -> None:
    """Forget a prepared application, so an agent prepares it again."""
    with pool.connection() as conn:
        if not conn.execute(
            "DELETE FROM drafts WHERE job_id = %s AND state IN ('needs_user', 'ready', 'approved')", (job_id,)
        ).rowcount:
            raise Invalid("There is no unsent application to prepare again")


def start_submission(job_id: int) -> dict:
    """Hand out an approved application to be sent, once. This is the only way to get one."""
    _open_job(job_id)
    with pool.connection() as conn:
        conn.execute("SELECT 1 FROM jobs WHERE id = %s FOR UPDATE", (job_id,))
        draft = conn.execute(f"{_DRAFT} WHERE j.id = %s", (job_id,)).fetchone()
        if not draft or draft["progress"] != "approved":
            raise Invalid("The user hasn't approved this application. Don't send it")
        conn.execute("UPDATE drafts SET state = 'sending', started_at = now(), note = NULL WHERE job_id = %s", (job_id,))
    return get_draft(job_id)


def finish_submission(
    job_id: int, result: str, note: str, missing: list[dict] | None = None, blocked: bool = False, blocker_kind: str | None = None
) -> dict:
    """What came of sending it. Only `sent` makes it an application, and `unknown` is never tried again by itself."""
    if result not in ("sent", "unknown", "not_sent"):
        raise Invalid("result must be sent, unknown or not_sent")
    if not note.strip():
        raise Invalid("Say what the site showed")
    missing = missing or []
    blocked = blocked or blocker_kind is not None
    if (missing or blocked) and result != "not_sent":
        raise Invalid("Only an application that wasn't sent can have missing answers or a blocker")
    if get_draft(job_id)["state"] != "sending":
        raise Invalid("This application isn't being sent. Call start_submission first")
    if result == "sent":
        try:
            store.add_application(job_id, notes=f"Sent by an agent. {note.strip()}")
        except Invalid:
            # The user pressed "I applied" in the meantime, so it's already recorded.
            pass
    with pool.connection() as conn:
        draft = conn.execute("SELECT * FROM drafts WHERE job_id = %s FOR UPDATE", (job_id,)).fetchone()
        answers, missing = _combine(draft["answers"], draft["answers"], missing)
        if result == "sent":
            state = "sent"
        elif result == "unknown":
            state = "unknown"
        else:
            state = "needs_user" if missing or blocked else "ready"
        conn.execute(
            "UPDATE drafts SET state = %s, note = %s, missing = %s, blocker = %s, blocker_kind = %s,"
            " version = version + 1, updated_at = now() WHERE job_id = %s",
            (state, note.strip(), Jsonb(missing), note.strip() if blocked else None, blocker_kind, job_id),
        )
    return get_draft(job_id)


def settle_submission(job_id: int, sent: bool) -> None:
    """The user checked whether an application of unknown fate was sent."""
    draft = get_draft(job_id)
    if draft["progress"] != "check_sent":
        raise Invalid("There is nothing to check for this application")
    if sent:
        store.add_application(job_id, notes=draft["note"] or "")
    with pool.connection() as conn:
        conn.execute(
            "UPDATE drafts SET state = %s, version = version + 1, updated_at = now() WHERE job_id = %s",
            ("sent" if sent else "ready", job_id),
        )
