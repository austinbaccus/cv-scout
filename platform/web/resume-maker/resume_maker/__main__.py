"""The resume maker: the code half of step 2, a program of its own.

An agent picks and words the lines of a resume and hands them to the core. This asks the core for them, checks every line
against the experience document, makes a one-page PDF, and hands back the PDF or a list of what to fix. The core's HTTP API is
its only connection to the rest of the system. It keeps no data, so it can stop or restart at any time.
"""

import base64
import logging
import os
import signal
import threading
from collections.abc import Callable

import httpx

from . import checks, document, layout

log = logging.getLogger("resume_maker")

POLL_SECONDS = 2


def make(content: dict, experience: str, is_public: Callable[[str], bool] = lambda link: True) -> dict:
    """The answer for the core: a PDF, or the problems to fix first. A project keeps its link only if `is_public` says so."""
    try:
        source = document.read(experience)
        resume, problems = checks.check(content, source)
    except document.DocumentError as error:
        return {"problems": [f"{error}. The user has to fix this, not the resume"]}
    for project in resume["projects"]:
        if project["link"] and not is_public(project["link"]):
            project["link"] = ""
    pdf, fill, layout_problems = layout.make(resume, checks.more_to_tell(content, source))
    problems += layout_problems
    return {"problems": problems, "page_fill": fill} | ({} if problems else {"pdf": base64.b64encode(pdf).decode()})


def run_once(core: httpx.Client) -> int:
    """Make every resume that's waiting. Returns how many there were."""
    waiting = core.get("/api/resume-requests").raise_for_status().json()
    if waiting:
        experience = core.get("/api/documents/experience").raise_for_status().json()["text"]

    def is_public(link: str) -> bool:
        return core.get("/api/links/public", params={"url": link}).raise_for_status().json()["public"]

    for request in waiting:
        try:
            result = make(request["content"], experience, is_public)
        except Exception:
            log.exception("Resume %s failed", request["id"])
            result = {"problems": ["The resume maker failed on this one. Its log has the details"]}
        # The core refuses it if other data was imported since, because the same number is another resume then.
        headers = {"X-Data-Id": request["data_id"]} if "data_id" in request else {}
        answer = core.post(f"/api/resume-requests/{request['id']}/result", json=result, headers=headers)
        if answer.status_code in (404, 409):
            log.info("Resume %s was replaced while it was being made", request["id"])
            continue
        answer.raise_for_status()
        log.info("Resume %s: %s", request["id"], "; ".join(result["problems"]) or "made")
    return len(waiting)


def main() -> None:
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(name)s: %(message)s")
    logging.getLogger("httpx").setLevel(logging.WARNING)
    core_url = os.getenv("CORE_URL", "http://localhost:8080")

    stop = threading.Event()
    for name in (signal.SIGTERM, signal.SIGINT):
        signal.signal(name, lambda *_: stop.set())

    connected = None
    with httpx.Client(base_url=core_url, timeout=60, trust_env=False) as core:
        while not stop.is_set():
            try:
                run_once(core)
                if connected is not True:
                    log.info("Connected to the core at %s", core_url)
                connected = True
            except httpx.HTTPError as problem:
                if connected is not False:
                    log.warning("The core at %s isn't answering (%s). Trying again", core_url, type(problem).__name__)
                connected = False
            stop.wait(POLL_SECONDS)


if __name__ == "__main__":
    main()
