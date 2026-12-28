"""The core's web server: HTTP API at /api, MCP at /mcp, and the website everywhere else.

The core only keeps records. The steps that do the work are separate programs that use this API or MCP. See
docs/architecture.md.
"""

import base64
import binascii
import ipaddress
import json
import logging
import tempfile
from contextlib import asynccontextmanager
from datetime import datetime
from typing import Annotated, Any, Literal
from urllib.parse import urlsplit

from fastapi import BackgroundTasks, Depends, FastAPI, Header, HTTPException, Query, Request
from fastapi.concurrency import run_in_threadpool
from fastapi.encoders import jsonable_encoder
from fastapi.responses import FileResponse, JSONResponse, Response
from mcp.server.transport_security import TransportSecuritySettings
from pydantic import BaseModel, Field

from . import cleanup, config, data_file, documents, links, profile_file, steps, store
from .db import migrate, pool
from .mcp_server import mcp
from .postings import Posting, clean_url

logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(name)s: %(message)s")
logging.getLogger("httpx").setLevel(logging.WARNING)

# OriginGuard below checks Host and Origin for every path, /mcp included.
mcp_app = mcp.streamable_http_app(
    stateless_http=True,
    json_response=True,
    transport_security=TransportSecuritySettings(enable_dns_rebinding_protection=False),
)


@asynccontextmanager
async def lifespan(_: FastAPI):
    pool.open(wait=True, timeout=60)
    migrate()
    try:
        async with mcp.session_manager.run():
            yield
    finally:
        pool.close()


app = FastAPI(title="CV Scout", lifespan=lifespan)


def host_allowed(host: str) -> bool:
    """Whether a Host header is one a home network would use.

    The site has no login, so a web page elsewhere must not be able to reach it by pointing its own domain at this
    machine's address.
    """
    try:
        name = (urlsplit(f"//{host}").hostname or "").rstrip(".")
    except ValueError:
        return False
    if not name:
        return False
    try:
        ipaddress.ip_address(name)
        return True
    except ValueError:
        pass
    return "." not in name or name.endswith((".local", ".lan", ".home", ".home.arpa", ".internal")) or name in config.ALLOWED_HOSTS


class OriginGuard:
    """Refuses requests that another website makes through the user's browser."""

    def __init__(self, app) -> None:
        self.app = app

    async def __call__(self, scope, receive, send):
        if scope["type"] == "http":
            headers = {k.decode("latin-1"): v.decode("latin-1") for k, v in scope["headers"]}
            host, origin = headers.get("host", ""), headers.get("origin")
            if not host_allowed(host):
                problem = "This address isn't allowed. Add it to ALLOWED_HOSTS to use it."
            elif origin and scope["method"] not in ("GET", "HEAD") and urlsplit(origin).netloc.lower() != host.lower():
                problem = "Requests from other websites aren't allowed."
            else:
                problem = None
            if problem:
                await JSONResponse({"detail": problem}, 403)(scope, receive, send)
                return
        await self.app(scope, receive, send)


app.add_middleware(OriginGuard)


@app.exception_handler(store.NotFound)
def _not_found(_: Request, error: store.NotFound):
    return JSONResponse({"detail": str(error)}, 404)


@app.exception_handler(store.Invalid)
def _invalid(_: Request, error: store.Invalid):
    return JSONResponse({"detail": str(error)}, 409)


@app.get("/api/health")
def health():
    with pool.connection() as conn:
        conn.execute("SELECT 1")
    return {"ok": True}


@app.get("/api/stats")
def get_stats(tz: str = "UTC"):
    return store.stats(tz)


# ── Sources ──────────────────────────────────────────────────────────────────


class NewSource(BaseModel):
    url: str = Field(min_length=1)
    name: str | None = None
    kind: Literal["company", "board"] | None = None


class SourceChange(BaseModel):
    url: str | None = Field(None, min_length=1)
    name: str | None = None
    enabled: bool | None = None
    method: Literal["auto", "agent"] | None = None
    industry: str | None = Field(None, max_length=60)
    kind: Literal["company", "board"] | None = None


@app.get("/api/sources")
def get_sources():
    return store.list_sources()


@app.post("/api/sources", status_code=201)
def post_source(body: NewSource):
    return store.add_source(body.url, body.name, body.kind)


@app.patch("/api/sources/{source_id}")
def patch_source(source_id: int, body: SourceChange):
    return store.update_source(source_id, **body.model_dump())


@app.delete("/api/sources/{source_id}", status_code=204)
def remove_source(source_id: int):
    store.delete_source(source_id)


@app.post("/api/sources/check", status_code=202)
def check_all():
    store.request_check()


@app.post("/api/sources/{source_id}/check", status_code=202)
def check_one(source_id: int):
    store.request_check(source_id)


# ── For the finder ───────────────────────────────────────────────────────────


def with_data_id(get) -> list[dict]:
    """Work for a step, with the id it has to give back with the result."""
    # Read first: if an import comes in between, the result is refused and the work is handed out again.
    data_id = data_file.data_id
    return [row | {"data_id": data_id} for row in get()]


def same_data(x_data_id: Annotated[str | None, Header()] = None) -> None:
    if x_data_id is not None and x_data_id != data_file.data_id:
        raise store.Invalid("Other data was imported since this was handed out")


SAME_DATA = [Depends(same_data)]


class ReaderFound(BaseModel):
    url: str
    feed: str | None = None
    board: str | None = None


class FoundPostings(BaseModel):
    postings: list[Posting]
    # True when this is everything the site lists, so a job that's missing has closed.
    complete: bool = False
    # Saved postings that are still listed but weren't opened again.
    still_open: list[str] = []
    # How many postings the site has in all.
    listed: int | None = Field(None, ge=0)


class CheckResult(BaseModel):
    error: str | None = None
    # The site no longer exists.
    gone: bool = False


class Company(BaseModel):
    feed: str = Field(min_length=1)
    board: str = Field(min_length=1)
    name: str | None = None
    industry: str | None = None


class FoundCompanies(BaseModel):
    companies: list[Company] = Field(max_length=5000)
    # True for the last batch of a search of the web, so the next one waits a month.
    searched: bool = False


class CandidateResult(BaseModel):
    url: str = Field(min_length=1)
    matches: int = Field(0, ge=0)
    name: str | None = None
    gone: bool = False


@app.get("/api/sources/due")
def get_due_sources(reader: Literal["finder", "agent"], hours: Annotated[float, Query(ge=0)] = 0):
    return with_data_id(lambda: store.due_sources(reader, hours))


@app.put("/api/sources/{source_id}/reader", dependencies=SAME_DATA)
def put_reader(source_id: int, body: ReaderFound):
    return store.set_reader(source_id, body.url, body.feed, body.board)


@app.post("/api/sources/{source_id}/postings", dependencies=SAME_DATA)
def post_postings(source_id: int, body: FoundPostings):
    return store.save_postings(body.postings, store.get_source(source_id), body.complete, body.still_open, body.listed)


@app.get("/api/sources/{source_id}/jobs", dependencies=SAME_DATA)
def get_source_jobs(source_id: int):
    return store.source_jobs(source_id)


@app.post("/api/sources/{source_id}/checked", status_code=204, dependencies=SAME_DATA)
def post_checked(source_id: int, body: CheckResult):
    store.finish_check(source_id, body.error, body.gone)


@app.get("/api/candidates")
def get_candidates():
    return store.candidate_totals()


@app.post("/api/candidates")
def post_candidates(body: FoundCompanies):
    return {"added": store.add_candidates([c.model_dump() for c in body.companies], body.searched)}


@app.get("/api/candidates/due")
def get_due_candidates(feed: Annotated[list[str], Query()], limit: Annotated[int, Query(ge=1, le=500)] = 40):
    return with_data_id(lambda: store.due_candidates(feed, limit))


@app.post("/api/candidates/{candidate_id}/checked", dependencies=SAME_DATA)
def post_candidate(candidate_id: int, body: CandidateResult):
    return {"source": store.finish_candidate(candidate_id, body.url, body.matches, body.name, body.gone)}


# ── Jobs ─────────────────────────────────────────────────────────────────────


class NewJob(BaseModel):
    url: str = Field(min_length=1)
    title: str = Field(min_length=1)
    company: str = Field(min_length=1)
    location: str | None = None


class JobDecision(BaseModel):
    status: Literal["accepted", "rejected"]
    reason: str | None = None


@app.get("/api/jobs")
def get_jobs(
    status: Literal["new", "held", "accepted", "rejected", "all"] = "accepted",
    q: str = "",
    limit: Annotated[int, Query(ge=1, le=200)] = 50,
    offset: Annotated[int, Query(ge=0)] = 0,
    sort: str = "best",
    remote: bool | None = None,
    min_fit: Annotated[int | None, Query(ge=0, le=5)] = None,
    max_fit: Annotated[int | None, Query(ge=0, le=5)] = None,
    progress: str | None = None,
):
    return store.list_jobs(status, q, limit, offset, sort, remote, min_fit, max_fit, progress)


@app.post("/api/jobs", status_code=201)
def post_job(body: NewJob):
    """Add a job by hand. It counts as accepted, because the user chose it."""
    try:
        url = clean_url(body.url)
    except ValueError as error:
        raise store.Invalid(str(error)) from error
    if store.known_urls([url]):
        raise store.Invalid("That job is already saved")
    counts = store.save_postings(
        [Posting(url=url, title=body.title.strip(), company=body.company.strip(), location=body.location or None)], None
    )
    if counts["duplicates"]:
        raise store.Invalid("The same job is already saved under another address")
    with pool.connection() as conn:
        job_id = conn.execute("SELECT id FROM jobs WHERE url = %s", (url,)).fetchone()["id"]
    return store.judge_job(job_id, True, "user", "Added by hand")


@app.get("/api/jobs/{job_id}")
def get_job(job_id: int):
    return store.get_job(job_id)


@app.patch("/api/jobs/{job_id}")
def patch_job(job_id: int, body: JobDecision):
    return store.judge_job(job_id, body.status == "accepted", "user", body.reason)


class Rating(BaseModel):
    fit: int = Field(ge=1, le=5)


@app.put("/api/jobs/{job_id}/fit")
def put_fit(job_id: int, body: Rating):
    return store.rate_job(job_id, body.fit, "user")


# ── Making resumes ───────────────────────────────────────────────────────────


class MadeResume(BaseModel):
    pdf: str | None = Field(None, description="The file in base64, if nothing was wrong")
    problems: list[str] = []
    page_fill: int | None = Field(None, description="How much of the page is used, in percent")


class Feedback(BaseModel):
    feedback: str = Field(min_length=1, max_length=2000)


@app.get("/api/resume-requests")
def get_resume_requests():
    """For the resume maker: what agents wrote that has no PDF yet."""
    return with_data_id(steps.resumes_to_make)


@app.post("/api/resume-requests/{resume_id}/result", status_code=204, dependencies=SAME_DATA)
def post_resume_result(resume_id: int, body: MadeResume):
    try:
        pdf = base64.b64decode(body.pdf, validate=True) if body.pdf else None
    except binascii.Error as error:
        raise store.Invalid("The PDF isn't valid base64") from error
    steps.finish_resume(resume_id, pdf, body.problems, body.page_fill)


@app.get("/api/jobs/{job_id}/resume")
def get_job_resume(job_id: int):
    return steps.resume_for_job(job_id)


@app.post("/api/jobs/{job_id}/resume/send-back")
def post_send_back(job_id: int, body: Feedback):
    return steps.send_back_resume(job_id, body.feedback)


# ── Applications before they're sent. Only the website uses these: agents have no way to approve anything ────


class Shown(BaseModel):
    job_id: int
    version: int


class Approval(BaseModel):
    drafts: list[Shown] = Field(min_length=1)


class DraftAnswers(BaseModel):
    version: int
    answers: dict[str, str]


class Settled(BaseModel):
    sent: bool


@app.get("/api/drafts")
def get_drafts():
    return steps.list_drafts()


@app.post("/api/drafts/approve")
def post_approval(body: Approval):
    return {"approved": steps.approve_drafts([(d.job_id, d.version) for d in body.drafts])}


@app.get("/api/drafts/{job_id}")
def get_draft(job_id: int):
    return steps.get_draft(job_id)


@app.patch("/api/drafts/{job_id}")
def patch_draft(job_id: int, body: DraftAnswers):
    return steps.answer_draft(job_id, body.version, body.answers)


@app.delete("/api/drafts/{job_id}", status_code=204)
def remove_draft(job_id: int):
    steps.discard_draft(job_id)


@app.post("/api/drafts/{job_id}/unapprove")
def post_unapprove(job_id: int):
    return steps.unapprove_draft(job_id)


@app.post("/api/drafts/{job_id}/settle", status_code=204)
def post_settle(job_id: int, body: Settled):
    steps.settle_submission(job_id, body.sent)


# ── Applications ─────────────────────────────────────────────────────────────


class NewApplication(BaseModel):
    job_id: int
    resume: str | None = None
    notes: str = ""
    applied_at: datetime | None = None


class ApplicationChange(BaseModel):
    stage: str | None = None
    outcome: str | None = None
    notes: str | None = None
    resume: str | None = None
    applied_at: datetime | None = None


@app.get("/api/applications")
def get_applications(state: Literal["active", "decided", "all"] = "active"):
    return store.list_applications(state)


@app.post("/api/applications", status_code=201)
def post_application(body: NewApplication):
    return store.add_application(**body.model_dump())


@app.patch("/api/applications/{application_id}")
def patch_application(application_id: int, body: ApplicationChange):
    return store.update_application(application_id, **body.model_dump())


@app.delete("/api/applications/{application_id}", status_code=204)
def remove_application(application_id: int):
    store.delete_application(application_id)


# ── Profile and documents ────────────────────────────────────────────────────


@app.get("/api/profile")
def get_profile():
    return store.get_profile()


@app.put("/api/profile")
def put_profile(body: store.Profile):
    return store.save_profile(body.model_dump())


class ProfileImport(BaseModel):
    file: dict[str, Any]
    parts: list[profile_file.Part] = Field(min_length=1)


@app.get("/api/profile-file")
def get_profile_file():
    """The person's documents, form answers and preferences, to keep or to import somewhere else."""
    # Indented, because people open the file to see what's in it.
    text = json.dumps(jsonable_encoder(profile_file.export()), ensure_ascii=False, indent=2)
    return Response(text, media_type="application/json", headers={"Cache-Control": "no-store"})


@app.post("/api/profile-file", status_code=204)
def post_profile_file(body: ProfileImport):
    profile_file.load(body.file, body.parts)


@app.get("/api/links/public")
def get_link_is_public(url: str):
    """Whether an employer can open a link. Only GitHub repositories are checked, because those can be private."""
    return {"public": not links.hidden_repos(url)}


@app.get("/api/set-up")
def get_set_up():
    """Which of the person's own documents still have to be written."""
    return {"missing": documents.missing()}


@app.get("/api/documents/{name}")
def get_document(name: str):
    return {"name": name, "text": documents.read(name)}


# ── Resumes ──────────────────────────────────────────────────────────────────


@app.get("/api/resumes")
def get_resumes():
    return store.list_resumes()


@app.get("/api/resumes/{name:path}")
def get_resume(name: str, download: bool = False):
    path = store.resume_path(name)
    # Only PDFs open in the browser. Anything else downloads, so a stray HTML file can't run here.
    inline = path.suffix.lower() == ".pdf" and not download
    return FileResponse(path, filename=path.name, content_disposition_type="inline" if inline else "attachment")


# ── Clearing old files. Only the website uses this: agents have no tool for it ───────────────────────────────


@app.get("/api/clean-up")
def get_clean_up():
    return cleanup.preview()


@app.post("/api/clean-up")
def post_clean_up():
    return cleanup.clear()


# ── Moving everything somewhere else. Only the website uses this too ─────────────────────────────────────────


@app.get("/api/data-file")
def get_data_file(background: BackgroundTasks):
    path = data_file.export()
    background.add_task(path.unlink)
    # Not called .zip: Safari unpacks those by itself, and then there's no file left to import.
    return FileResponse(
        path, filename="cv-scout.cvscout", media_type="application/octet-stream", headers={"Cache-Control": "no-store"}
    )


async def _uploaded(request: Request, use):
    with tempfile.TemporaryFile() as file:
        async for chunk in request.stream():
            await run_in_threadpool(file.write, chunk)
        return await run_in_threadpool(use, file)


@app.post("/api/data-file/look")
async def post_data_file_look(request: Request):
    """What's in a file, without importing it."""
    return await _uploaded(request, data_file.look)


@app.post("/api/data-file", status_code=204)
async def post_data_file(request: Request):
    await _uploaded(request, data_file.load)


@app.get("/api/commands")
def get_commands():
    """What a scheduled agent can be told to do, for the website's MCP page."""
    return store.list_instructions()


@app.get("/api/commands/{name}.md")
def get_command_skill(name: str):
    """A command as a skill file, which the command on the website's MCP page saves for Claude Code."""
    return Response(store.command_skill(name), media_type="text/markdown")


# ── MCP and the website ──────────────────────────────────────────────────────


@app.get("/api/mcp/tools")
async def get_mcp_tools():
    """What an agent can do here, for the website's MCP page."""
    return [{"name": t.name, "description": (t.description or "").strip().split("\n")[0]} for t in await mcp.list_tools()]


app.router.routes.extend(mcp_app.routes)


@app.get("/{path:path}", include_in_schema=False)
def website(path: str):
    if path == "api" or path.startswith("api/"):
        raise HTTPException(404, "No such endpoint")
    root = config.WEB_DIR.resolve()
    file = (root / path).resolve()
    if file.is_relative_to(root) and file.is_file():
        return FileResponse(file)
    index = root / "index.html"
    if not index.is_file():
        raise HTTPException(404, "The website hasn't been built. Run `npm run build` in website/")
    return FileResponse(index, headers={"Cache-Control": "no-cache"})
