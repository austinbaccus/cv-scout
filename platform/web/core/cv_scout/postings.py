"""What a posting looks like when a step hands it to the core, and how web addresses are kept."""

import re
from datetime import datetime
from typing import Literal
from urllib.parse import parse_qsl, urlencode, urlsplit, urlunsplit

from pydantic import BaseModel, Field

_TRACKING = re.compile(r"^(utm_\w+|gh_src|ref|refid|src|source|trk|trackingid|lever-source|lever-origin|fbclid|gclid)$", re.I)

# Sites that host job boards for many companies, where the company is the first part of the path.
_HOSTED_BOARDS = ("greenhouse.io", "lever.co", "ashbyhq.com", "workable.com", "smartrecruiters.com")


# Sites that list jobs from many companies.
_JOB_BOARDS = (
    "builtin.com", "dice.com", "glassdoor.com", "hiring.cafe", "himalayas.app", "indeed.com", "joinhandshake.com",
    "linkedin.com", "monster.com", "remoteok.com", "remotive.com", "simplyhired.com", "usajobs.gov", "wellfound.com",
    "welcometothejungle.com", "weworkremotely.com", "workatastartup.com", "ziprecruiter.com",
)


class Posting(BaseModel):
    url: str
    title: str = Field(min_length=1)
    company: str | None = None
    location: str | None = None
    workplace: Literal["remote", "hybrid", "onsite"] | None = None
    pay_min: int | None = None
    pay_max: int | None = None
    description: str | None = None
    apply_url: str | None = None
    posted_at: datetime | None = None
    # Remote, or in a place the user prefers. These jobs come first in the queue.
    preferred: bool = False
    # From 0 (probably not for the user) up, judged from the title. Better ones come first in the queue.
    score: int = Field(1, ge=0, le=10)
    # Why this is a clear mismatch. None sends the job to review.
    rejection: str | None = None


def clean_url(url: str) -> str:
    """A web address in one canonical form, so the same posting always compares equal."""
    url = url.strip()
    if not re.match(r"^[a-z][a-z0-9+.-]*:", url, re.I) or re.match(r"^[^/]+:\d+(/|$)", url):
        url = f"https://{url}"
    parts = urlsplit(url)
    if parts.scheme.lower() not in ("http", "https") or not parts.hostname or "." not in parts.hostname:
        raise ValueError(f"Not a web address: {url}")
    if parts.username or parts.password:
        raise ValueError("A web address can't contain a user name or password")
    query = urlencode([(k, v) for k, v in parse_qsl(parts.query, keep_blank_values=True) if not _TRACKING.match(k)])
    # Some sites route on the fragment ("#/job/123"), so only plain anchors are dropped.
    fragment = parts.fragment if "/" in parts.fragment else ""
    return urlunsplit((parts.scheme.lower(), parts.netloc.lower(), parts.path.rstrip("/"), query, fragment))


def name_from_url(url: str) -> str:
    parts = urlsplit(url)
    host = parts.hostname or ""
    path = [p for p in parts.path.split("/") if p]
    if path and host.endswith(tuple(f".{site}" for site in _HOSTED_BOARDS)):
        word = path[0]
    else:
        labels = [p for p in host.split(".") if p not in ("www", "jobs", "careers", "apply")]
        word = labels[0] if labels else url
    word = re.sub(r"[-_%.]+", " ", word)
    return word if any(c.isupper() for c in word) else word.title()


def kind_from_url(url: str) -> Literal["company", "board"]:
    """A best guess at whether a site is one company's or a job board. The user can change it."""
    host = urlsplit(url).hostname or ""
    # careers.linkedin.com is where LinkedIn itself hires.
    if host.startswith("careers."):
        return "company"
    return "board" if f".{host}".endswith(tuple(f".{site}" for site in _JOB_BOARDS)) else "company"
