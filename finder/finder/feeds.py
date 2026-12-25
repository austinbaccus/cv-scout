"""Readers for the public job feeds of Greenhouse, Lever and Ashby. searched.py has the ones for Workday and SmartRecruiters.

A source is only a URL. `detect` works out whether one of these feeds sits
behind it. Sites without one are left to a browsing agent.
"""

import html
import re
from dataclasses import dataclass
from datetime import UTC, datetime
from html.parser import HTMLParser
from urllib.parse import quote

import httpx

HEADERS = {"User-Agent": "Mozilla/5.0 (compatible; job-feed-reader/1.0)"}
MAX_PAGE_BYTES = 3_000_000

FEED_URLS = {
    "greenhouse": "https://boards-api.greenhouse.io/v1/boards/{}/jobs?content=true&pay_transparency=true",
    "lever": "https://api.lever.co/v0/postings/{}?mode=json",
    "ashby": "https://api.ashbyhq.com/posting-api/job-board/{}?includeCompensation=true",
}

_BOARD = r"([A-Za-z0-9][A-Za-z0-9._%-]*)"
_PATTERNS = [
    ("greenhouse", re.compile(rf"(?:job-)?boards\.greenhouse\.io/embed/job_(?:board|app)(?:/js)?\?(?:[^\"'\s]*&)?for={_BOARD}")),
    ("greenhouse", re.compile(rf"boards-api\.greenhouse\.io/v1/boards/{_BOARD}")),
    ("greenhouse", re.compile(rf"\b(?:job-)?boards\.greenhouse\.io/(?!embed\b|v1\b){_BOARD}")),
    ("lever", re.compile(rf"\bjobs\.lever\.co/{_BOARD}")),
    ("lever", re.compile(rf"\bapi\.lever\.co/v0/postings/{_BOARD}")),
    ("ashby", re.compile(rf"\bjobs\.ashbyhq\.com/{_BOARD}")),
    ("ashby", re.compile(rf"\bapi\.ashbyhq\.com/posting-api/job-board/{_BOARD}")),
    ("smartrecruiters", re.compile(rf"\b(?:jobs|careers)\.smartrecruiters\.com/(?!oneclick-ui\b|sr-jobs\b|external-referrals\b){_BOARD}")),
    ("smartrecruiters", re.compile(rf"\bapi\.smartrecruiters\.com/v1/companies/{_BOARD}")),
    # The tenant with its data center, and the site: "selinc.wd1/SEL".
    (
        "workday",
        re.compile(
            r"\b([\w-]+\.wd\d+)\.myworkdayjobs\.com/(?:wday/cxs/[\w-]+/)?(?:[a-z]{2}-[A-Z]{2}/)?"
            r"(?!wday\b|[a-z]{2}-[A-Z]{2}\b)([\w-]+)"
        ),
    ),
]

# What a company's own page is called on each system.
BOARD_URLS = {
    "greenhouse": "https://job-boards.greenhouse.io/{}",
    "lever": "https://jobs.lever.co/{}",
    "ashby": "https://jobs.ashbyhq.com/{}",
    "smartrecruiters": "https://jobs.smartrecruiters.com/{}",
}


def board_url(feed: str, board: str) -> str:
    if feed == "workday":
        host, _, site = board.partition("/")
        return f"https://{host}.myworkdayjobs.com/{site}"
    return BOARD_URLS[feed].format(quote(board))


@dataclass
class Posting:
    url: str
    title: str
    company: str | None = None
    location: str | None = None
    workplace: str | None = None
    pay_min: int | None = None
    pay_max: int | None = None
    description: str | None = None
    apply_url: str | None = None
    posted_at: datetime | None = None


class FeedError(Exception):
    """A feed could not be read. The message is shown on the sources page."""


class Busy(FeedError):
    """The site refuses requests for now, because it got too many."""


class NoSuchBoard(FeedError):
    """The company has no board there, or not any more."""


def find_board(text: str) -> tuple[str, str] | None:
    """The one hiring-system board that a URL or a page points to. None if there are none or several."""
    found = {(feed, "/".join(m.groups()).rstrip(".")) for feed, pattern in _PATTERNS for m in pattern.finditer(text)}
    return found.pop() if len(found) == 1 else None


def detect(url: str, client: httpx.Client) -> tuple[str, str] | None:
    """The feed behind a site: named by its URL, or linked from its page."""
    if board := find_board(url):
        return board
    try:
        with client.stream("GET", url, timeout=10, follow_redirects=True) as response:
            if response.is_error:
                return None
            if board := find_board(str(response.url)):
                return board
            body = b""
            for chunk in response.iter_bytes():
                body += chunk
                if len(body) > MAX_PAGE_BYTES:
                    break
    except (httpx.HTTPError, httpx.InvalidURL):
        return None
    return find_board(html.unescape(body.decode("utf-8", "replace")).replace("\\/", "/"))


def fetch(feed: str, board: str, client: httpx.Client) -> list[Posting]:
    try:
        response = client.get(FEED_URLS[feed].format(quote(board, safe="%")), timeout=60)
    except httpx.HTTPError as error:
        raise FeedError(f"Couldn't reach the {feed} feed ({type(error).__name__})") from error
    if response.status_code == 404:
        raise NoSuchBoard(f"{feed.capitalize()} has no board called “{board}”")
    if response.is_error:
        raise FeedError(f"The {feed} feed answered with error {response.status_code}")
    try:
        data = response.json()
        return PARSERS[feed](data, board)
    except (ValueError, KeyError, TypeError, AttributeError) as error:
        raise FeedError(f"The {feed} feed sent something unexpected ({type(error).__name__})") from error


def link_to_own_site(postings: list[Posting], feed: str, board: str, site: str, client: httpx.Client) -> None:
    """Some companies turn off their public Ashby pages and only show the jobs inside their own site.

    The feed still links to the pages that are off, so point to the company's site and to the form inside it instead.
    """
    if feed != "ashby" or "ashbyhq.com" in site or not postings:
        return
    page = board_url(feed, board)
    try:
        if client.get(page, timeout=20, follow_redirects=True).status_code != 404:
            return
    except httpx.HTTPError as error:
        raise FeedError(f"Couldn't reach the ashby pages ({type(error).__name__})") from error
    for posting in postings:
        job_id = posting.url.rstrip("/").rsplit("/", 1)[1]
        posting.url = str(httpx.URL(site).copy_merge_params({"ashby_jid": job_id}))
        posting.apply_url = f"{page}/{job_id}/application?embed=js"


# ── One parser per system ────────────────────────────────────────────────────


def _greenhouse(data: dict, board: str) -> list[Posting]:
    postings = []
    for job in data["jobs"]:
        description = to_text(html.unescape(job.get("content") or ""))
        location = _greenhouse_location(job)
        pay = _greenhouse_pay(job.get("pay_input_ranges") or []) or pay_from_text(description)
        workplace = next(
            (_workplace(str(m.get("value"))) for m in job.get("metadata") or [] if "location type" in (m.get("name") or "").lower()),
            None,
        )
        postings.append(
            Posting(
                url=job["absolute_url"],
                apply_url=f"https://job-boards.greenhouse.io/{board}/jobs/{job['id']}",
                title=job["title"].strip(),
                company=job.get("company_name"),
                location=location,
                workplace=workplace or _workplace(location),
                pay_min=pay[0] if pay else None,
                pay_max=pay[1] if pay else None,
                description=description,
                posted_at=_date(job.get("first_published") or job.get("updated_at")),
            )
        )
    return postings


def _greenhouse_location(job: dict) -> str | None:
    """The location, plus the office names when it only says something like "Hybrid"."""
    location = ((job.get("location") or {}).get("name") or "").strip()
    offices = [o["name"].strip() for o in job.get("offices") or [] if o.get("name")]
    if offices and re.fullmatch(r"(hybrid|remote|distributed|on-?site|in-?office|n/a|location|[\s;,/])*", location, re.I):
        return ": ".join(filter(None, [location, "; ".join(dict.fromkeys(offices))]))
    return location or None


def _greenhouse_pay(ranges: list[dict]) -> tuple[int, int] | None:
    usd = [
        (r["min_cents"] // 100, r["max_cents"] // 100)
        for r in ranges
        if r.get("currency_type") == "USD" and r.get("min_cents") and r.get("max_cents")
    ]
    return _span(usd)


def _lever(data: list, board: str) -> list[Posting]:
    postings = []
    for job in data:
        categories = job.get("categories") or {}
        places = categories.get("allLocations") or [categories.get("location")]
        location = "; ".join(p for p in places if p) or None
        if job.get("country") == "US" and location and "US" not in location:
            location += ", US"
        lists = [f"{part.get('text', '')}\n{to_text(part.get('content', ''))}" for part in job.get("lists") or []]
        description = "\n\n".join(filter(None, [job.get("descriptionPlain"), *lists, job.get("additionalPlain")]))
        salary = job.get("salaryRange") or {}
        pay = None
        if salary.get("currency") == "USD" and "year" in (salary.get("interval") or ""):
            pay = _span([(int(salary.get("min") or 0), int(salary.get("max") or 0))])
        pay = pay or pay_from_text(description)
        created = job.get("createdAt")
        postings.append(
            Posting(
                url=job["hostedUrl"],
                apply_url=job.get("applyUrl"),
                title=job["text"].strip(),
                location=location,
                workplace=_workplace(job.get("workplaceType")) or _workplace(location),
                pay_min=pay[0] if pay else None,
                pay_max=pay[1] if pay else None,
                description=description,
                posted_at=datetime.fromtimestamp(created / 1000, UTC) if created else None,
            )
        )
    return postings


def _ashby(data: dict, board: str) -> list[Posting]:
    postings = []
    for job in data["jobs"]:
        if job.get("isListed") is False:
            continue
        places = [_ashby_place(job), *(_ashby_place(p) for p in job.get("secondaryLocations") or [])]
        location = "; ".join(dict.fromkeys(p for p in places if p)) or None
        description = job.get("descriptionPlain") or to_text(job.get("descriptionHtml") or "")
        parts = [
            part
            for tier in (job.get("compensation") or {}).get("compensationTiers") or []
            for part in tier.get("components") or []
        ]
        pay = _span(
            [
                (int(p["minValue"]), int(p["maxValue"]))
                for p in parts
                if p.get("compensationType") == "Salary"
                and p.get("currencyCode") == "USD"
                and "YEAR" in (p.get("interval") or "")
                and p.get("minValue")
                and p.get("maxValue")
            ]
        ) or pay_from_text(description)
        postings.append(
            Posting(
                url=job["jobUrl"],
                apply_url=job.get("applyUrl"),
                title=job["title"].strip(),
                location=location,
                workplace=_workplace(job.get("workplaceType")) or ("remote" if job.get("isRemote") else _workplace(location)),
                pay_min=pay[0] if pay else None,
                pay_max=pay[1] if pay else None,
                description=description,
                posted_at=_date(job.get("publishedAt")),
            )
        )
    return postings


def _ashby_place(item: dict) -> str | None:
    """The location with its country, because "Remote" or "HQ" alone doesn't say which."""
    name = item.get("location")
    address = item.get("address") or {}
    country = (address.get("postalAddress") or address).get("addressCountry")
    if name and country and country.lower() not in name.lower():
        return f"{name}, {country}"
    return name


PARSERS = {"greenhouse": _greenhouse, "lever": _lever, "ashby": _ashby}


# ── Small helpers ────────────────────────────────────────────────────────────


def _date(value: str | None) -> datetime | None:
    if not value:
        return None
    parsed = datetime.fromisoformat(value)
    return parsed if parsed.tzinfo else parsed.replace(tzinfo=UTC)


def _workplace(text: str | None) -> str | None:
    text = (text or "").lower()
    if "hybrid" in text:
        return "hybrid"
    if "remote" in text or "distributed" in text:
        return "remote"
    if re.search(r"on-?\s?site|in-?\s?office", text):
        return "onsite"
    return None


def _span(ranges: list[tuple[int, int]]) -> tuple[int, int] | None:
    ranges = [r for r in ranges if 0 < r[0] <= r[1]]
    return (min(r[0] for r in ranges), max(r[1] for r in ranges)) if ranges else None


_PAY = re.compile(
    r"\$\s?(\d{2,3}(?:,\d{3})|\d{2,3}(?:\.\d+)?\s?[kK])(?:\.00)?(?:\s*USD)?\s*(?:-|–|—|to|and)\s*(?:USD\s*)?"
    r"\$?\s?(\d{2,3}(?:,\d{3})|\d{2,3}(?:\.\d+)?\s?[kK])\b"
)


def pay_from_text(text: str | None) -> tuple[int, int] | None:
    """A yearly USD range written in the description, such as "$150,000 - $190,000"."""

    def number(raw: str) -> int:
        raw = raw.replace(",", "").strip()
        return int(float(raw[:-1]) * 1000) if raw[-1] in "kK" else int(raw)

    found = []
    for match in _PAY.finditer(text or ""):
        before = text[max(0, match.start() - 4) : match.start()]
        if re.search(r"(CA|C|A|AU|NZ|S|HK)$", before):  # CA$, A$ and other dollars
            continue
        low, high = number(match.group(1)), number(match.group(2))
        if 40_000 <= low <= high <= 1_000_000:
            found.append((low, high))
    return _span(found)


class _Text(HTMLParser):
    BLOCKS = {"p", "div", "br", "li", "ul", "ol", "h1", "h2", "h3", "h4", "h5", "h6", "tr", "section"}

    def __init__(self) -> None:
        super().__init__()
        self.out: list[str] = []
        self.skip = 0

    def handle_starttag(self, tag, attrs):
        if tag in ("script", "style"):
            self.skip += 1
        elif tag in self.BLOCKS:
            self.out.append("\n• " if tag == "li" else "\n")

    def handle_endtag(self, tag):
        if tag in ("script", "style"):
            self.skip = max(0, self.skip - 1)
        elif tag in self.BLOCKS:
            self.out.append("\n")

    def handle_data(self, data):
        if not self.skip:
            self.out.append(re.sub(r"\s+", " ", data))


def to_text(markup: str) -> str:
    parser = _Text()
    parser.feed(markup)
    parser.close()
    lines = [line.strip() for line in "".join(parser.out).replace("\xa0", " ").split("\n")]
    text = re.sub(r"•\s*\n+\s*", "• ", "\n".join(lines))
    text = re.sub(r"\n{2,}(?=• )", "\n", text)
    return re.sub(r"\n{3,}", "\n\n", text).strip()
