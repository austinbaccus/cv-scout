"""Readers for Workday and SmartRecruiters, whose lists leave out the text of each posting.

Big employers have thousands of postings there, so these readers search for software jobs, and open only the ones
whose title fits. `read` therefore returns part of a company's list, and says which saved postings are still up.
"""

import re
import threading
import time
from collections import defaultdict
from collections.abc import Callable, Iterator
from contextlib import contextmanager
from datetime import UTC, date, datetime, timedelta

import httpx

from .feeds import Busy, FeedError, NoSuchBoard, Posting, pay_from_text, to_text

SEARCHES = ["software engineer", "software developer", "AI engineer"]
PEEK_PAGES = 2

Fits = Callable[[Posting], bool]


class Pace:
    """Keeps requests to one server apart, whichever thread makes them.

    Workday doesn't say how fast it may be asked, and refuses for a minute after too much. In tests it allowed 5 to 8
    requests a minute, counted over all companies on a server. So the finder slows down each time it's refused, and only
    slowly speeds up again.
    """

    BREAK = 65.0  # How long to leave a server alone after it said "too many requests".
    SLOWEST = 30.0

    def __init__(self, seconds: float) -> None:
        self.fastest = self.seconds = seconds
        self.next = self.closed_until = 0.0
        self.lock = threading.Lock()

    def wait(self) -> None:
        while True:
            with self.lock:
                turn = max(self.next, self.closed_until, time.monotonic())
                self.next = turn + self.seconds
            time.sleep(max(0.0, turn - time.monotonic()))
            # The server may have refused another request during the sleep. Then this one waits too.
            if turn >= self.closed_until:
                return

    def allowed(self) -> None:
        with self.lock:
            self.seconds = max(self.fastest, self.seconds * 0.998)

    def refused(self) -> None:
        with self.lock:
            # Requests that were already on their way are refused too, and count once.
            if self.closed_until < time.monotonic():
                self.seconds = min(self.SLOWEST, self.seconds * 2)
            self.closed_until = self.next = time.monotonic() + self.BREAK


def _get(client: httpx.Client, pace: Pace, method: str, url: str, **kwargs) -> dict | None:
    """The JSON at an address, or None when there's nothing there."""
    for _ in range(3):
        pace.wait()
        try:
            response = client.request(method, url, timeout=30, headers={"Accept": "application/json"}, **kwargs)
        except httpx.HTTPError as error:
            raise FeedError(f"Couldn't reach the site ({type(error).__name__})") from error
        if response.status_code != 429:
            pace.allowed()
            break
        pace.refused()
    else:
        raise Busy("The site is refusing requests because there were too many")
    if response.status_code in (404, 410):
        return None
    if response.is_error:
        raise FeedError(f"The site answered with error {response.status_code}")
    try:
        return response.json()
    except ValueError as error:
        raise FeedError("The site sent something unexpected") from error


class Workday:
    """`board` is the tenant, its data center and the name of the site, such as "selinc.wd1/SEL"."""

    PAGE = 20  # Asking for more returns an empty list.
    MAX_PAGES = 5
    MAX_OPENED = 12  # Per read. Workday is slow, and only twelve jobs of a company are up for review at a time.
    paces: dict[str, Pace] = defaultdict(lambda: Pace(12.0))

    def __init__(self, board: str, client: httpx.Client) -> None:
        try:
            host, self.site = board.split("/")
            self.tenant = host.split(".")[0]
        except ValueError as error:
            raise FeedError(f"“{board}” isn't a Workday site") from error
        self.client = client
        self.pace = self.paces[host.split(".", 1)[-1]]  # Such as "wd1".
        self.home = f"https://{host}.myworkdayjobs.com/{self.site}"
        self.api = f"https://{host}.myworkdayjobs.com/wday/cxs/{self.tenant}/{self.site}"
        self.filters: dict[str, list[str]] | None = None

    def key(self, url: str) -> str | None:
        """What a posting is called here, however its address is written: with a language, or in another case."""
        found = re.search(rf"/{re.escape(self.site)}(/job/.+?)(?:/apply.*)?$", url.split("?")[0], re.I)
        return found[1] if found else None

    def page(self, search: str, number: int) -> tuple[list[Posting], int]:
        data = self._search(search, number)
        if self.filters is None:
            self.filters = _us_filter(data.get("facets") or [])
            if self.filters:
                data = self._search(search, number)
        postings = [
            Posting(
                url=self.home + job["externalPath"],
                title=job["title"].strip(),
                # "3 Locations" doesn't say where.
                location=None if re.fullmatch(r"\d+ Locations?", job.get("locationsText") or "") else job.get("locationsText"),
                posted_at=_posted(job.get("postedOn")),
            )
            for job in data["jobPostings"]
            if job.get("externalPath") and job.get("title")
        ]
        return postings, data.get("total") or 0

    def _search(self, text: str, number: int) -> dict:
        body = {"appliedFacets": self.filters or {}, "limit": self.PAGE, "offset": number * self.PAGE, "searchText": text}
        data = _get(self.client, self.pace, "POST", f"{self.api}/jobs", json=body)
        if data is None:
            raise NoSuchBoard(f"Workday has no site at {self.home}")
        return data

    def open(self, key: str) -> Posting | None:
        data = _get(self.client, self.pace, "GET", self.api + key)
        if data is None:
            return None
        job = data["jobPostingInfo"]
        text = to_text(job.get("jobDescription") or "")
        country = ((job.get("jobRequisitionLocation") or {}).get("country") or job.get("country") or {}).get("descriptor")
        places = [job.get("location"), *(job.get("additionalLocations") or [])]
        location = "; ".join(dict.fromkeys(p for p in places if p)) or None
        if country and country.lower() not in (location or "").lower():
            location = f"{location}, {country}" if location else country
        pay = pay_from_text(text)
        remote = (job.get("remoteType") or "").lower()
        url = self.home + key
        return Posting(
            url=url,
            apply_url=f"{url}/apply",
            title=job["title"].strip(),
            company=re.sub(r"^[\d\s-]+", "", (data.get("hiringOrganization") or {}).get("name") or "") or None,
            location=location,
            workplace="hybrid" if "hybrid" in remote or "flex" in remote else "remote" if "remote" in remote else "onsite" if remote else None,
            pay_min=pay[0] if pay else None,
            pay_max=pay[1] if pay else None,
            description=text or None,
            posted_at=datetime.fromisoformat(job["startDate"]).replace(tzinfo=UTC) if job.get("startDate") else None,
        )


# Workday uses the same id for a country at every company.
_US_ID = "bc33aa3152ec42d4995f4791a106ed09"


def _us_filter(facets: list[dict]) -> dict[str, list[str]]:
    """The site's own country filter set to the US. Without one, the finder's filter goes by the place's name."""
    for facet in facets:
        values = facet.get("values") or []
        if facet.get("facetParameter") and any(v.get("id") == _US_ID for v in values):
            return {facet["facetParameter"]: [_US_ID]}
        if nested := _us_filter([v for v in values if v.get("values")]):
            return nested
    return {}


def _posted(text: str | None) -> datetime | None:
    """Workday says "Posted Today", "Posted Yesterday", "Posted 5 Days Ago" or "Posted 30+ Days Ago"."""
    text = (text or "").lower()
    if "today" in text:
        days = 0
    elif "yesterday" in text:
        days = 1
    elif found := re.search(r"(\d+)(\+?) days? ago", text):
        days = int(found[1]) + bool(found[2])
    else:
        return None
    return datetime.now(UTC) - timedelta(days=days)


class SmartRecruiters:
    """`board` is the company's identifier, such as "LLNL"."""

    PAGE = 100
    MAX_PAGES = 10
    MAX_OPENED = 100
    pace = Pace(0.25)

    def __init__(self, board: str, client: httpx.Client) -> None:
        self.client = client
        self.home = f"https://jobs.smartrecruiters.com/{board}"
        self.api = f"https://api.smartrecruiters.com/v1/companies/{board}/postings"

    def key(self, url: str) -> str | None:
        found = re.search(r"smartrecruiters\.com/[^/]+/(\d+)", url)
        return found[1] if found else None

    def page(self, search: str, number: int) -> tuple[list[Posting], int]:
        params = {"q": search, "country": "us", "limit": self.PAGE, "offset": number * self.PAGE}
        data = _get(self.client, self.pace, "GET", self.api, params=params)
        # A company that doesn't exist looks like one without jobs.
        data = data or {}
        return [self._posting(job) for job in data.get("content") or []], data.get("totalFound") or 0

    def _posting(self, job: dict) -> Posting:
        place = job.get("location") or {}
        location = place.get("fullLocation") or ", ".join(filter(None, [place.get("city"), place.get("region")])) or None
        return Posting(
            url=f"{self.home}/{job['id']}",
            title=job["name"].strip(),
            company=(job.get("company") or {}).get("name"),
            location=location,
            workplace="remote" if place.get("remote") else "hybrid" if place.get("hybrid") else None,
            posted_at=datetime.fromisoformat(job["releasedDate"]) if job.get("releasedDate") else None,
        )

    def open(self, key: str) -> Posting | None:
        job = _get(self.client, self.pace, "GET", f"{self.api}/{key}")
        if job is None or job.get("active") is False:
            return None
        posting = self._posting(job)
        sections = (job.get("jobAd") or {}).get("sections") or {}
        text = "\n\n".join(
            f"{part.get('title') or ''}\n{to_text(part['text'])}".strip() for part in sections.values() if (part or {}).get("text")
        )
        pay = pay_from_text(text)
        posting.apply_url = job.get("applyUrl")
        posting.pay_min, posting.pay_max = pay or (None, None)
        posting.description = text or None
        return posting


SYSTEMS = {"workday": Workday, "smartrecruiters": SmartRecruiters}


def _search(system: Workday | SmartRecruiters, fits: Fits) -> tuple[dict[str, Posting], int]:
    """What the searches return, by key, with how many postings the first one counts.

    Results come best first, so a page without a fitting title is the last one worth reading.
    """
    found: dict[str, Posting] = {}
    listed = 0
    for text in SEARCHES:
        for number in range(system.MAX_PAGES):
            postings, total = system.page(text, number)
            if text == SEARCHES[0] and number == 0:
                listed = total
            found |= {key: p for p in postings if (key := system.key(p.url))}
            if not any(fits(Posting(url=p.url, title=p.title)) for p in postings) or (number + 1) * system.PAGE >= total:
                break
    return found, listed


@contextmanager
def _surprises() -> Iterator[None]:
    try:
        yield
    except (KeyError, TypeError, AttributeError, ValueError) as error:
        raise FeedError(f"The site sent something unexpected ({type(error).__name__})") from error


def read(
    feed: str, board: str, client: httpx.Client, saved: dict[str, bool], fits: Fits, max_age: timedelta | None = None
) -> tuple[list[Posting], list[str], int]:
    """New postings, the addresses of saved ones that are still up, and how many the site lists.

    `saved` maps the address of each saved posting to whether it still matters. `max_age` leaves older ones unopened.
    """
    with _surprises():
        system = SYSTEMS[feed](board, client)
        found, listed = _search(system, fits)
        known = {system.key(url) for url in saved}
        postings, to_open = [], []
        for key, posting in found.items():
            if key in known:
                continue
            old = max_age and posting.posted_at and posting.posted_at < datetime.now(UTC) - max_age
            if fits(posting) and not old:
                to_open.append((key, posting))
            else:
                postings.append(posting)
        # The rest stay unknown here, so the next reads take them.
        to_open.sort(key=lambda entry: entry[1].posted_at.date() if entry[1].posted_at else date.min, reverse=True)
        postings = [system.open(key) or posting for key, posting in to_open[: system.MAX_OPENED]] + postings
        # A search can leave out a posting that's still up, so only its own page tells whether it closed. An address this
        # reader doesn't recognise was saved by an agent, and can't be checked here.
        still_open = [
            url
            for url, matters in saved.items()
            if (key := system.key(url)) in found or (matters and (key is None or system.open(key)))
        ]
    return postings, still_open, listed


def peek(feed: str, board: str, client: httpx.Client, fits: Fits) -> tuple[int, str | None]:
    """How many jobs fit on the first pages of results, and the company's name. 0 unless one of them still fits when opened."""
    with _surprises():
        system = SYSTEMS[feed](board, client)
        for number in range(PEEK_PAGES):
            postings, total = system.page(SEARCHES[0], number)
            fitting = [p for p in postings if fits(p)]
            for posting in fitting[:3]:
                opened = system.open(system.key(posting.url) or "")
                if opened and fits(opened):
                    return len(fitting), opened.company
            if (number + 1) * system.PAGE >= total:
                break
    return 0, None
