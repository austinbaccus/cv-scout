"""The finder: step 1 of the pipeline, a program of its own.

It asks the core which job sites to read, reads the ones with a public feed, and hands over the postings. The core's
HTTP API is its only connection to the rest of the system. It keeps no data, so it can stop or restart at any time.

It runs by itself: every site is read again after FINDER_INTERVAL_HOURS. New sites, and ones someone asked for, are read
within seconds. In between, it looks at the boards of companies nobody added, and reports the ones with matching jobs.
"""

import logging
import os
import signal
import threading
import zlib
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
from dataclasses import asdict
from datetime import UTC, datetime, timedelta

import httpx

from . import discover, feeds, filters, searched

log = logging.getLogger("finder")

WORKERS = 4
POLL_SECONDS = 10

# Between two looks for new sources, the finder checks this many companies.
CANDIDATES_AT_ONCE = 40
SOURCES_AT_ONCE = 40
# The systems that have to be asked slowly get a loop of their own, with smaller helpings, so the others don't wait for them.
SLOW_AT_ONCE = 4
QUICK, SLOW = list(feeds.FEED_URLS), list(searched.SYSTEMS)
SEARCH_EVERY = timedelta(days=30)
RETRY_SEARCH_AFTER = timedelta(days=1)
MAX_AGE = timedelta(days=30)


class Finder:
    def __init__(self, core: httpx.Client, web: httpx.Client, hours: float, slow: bool = False) -> None:
        self.core = core
        self.web = web
        self.hours = hours
        self.slow = slow
        self.shipped = False
        self.refused: Counter[int] = Counter()
        self.next_search = datetime.min.replace(tzinfo=UTC)

    def run_once(self) -> int:
        """Read some of the sources that are due, those the person chose first. Returns how many it read."""
        due = self._core("GET", "/api/sources/due", params={"reader": "finder", "hours": self.hours}).json()
        due = [source for source in due if (source["feed"] in SLOW) == self.slow][: SLOW_AT_ONCE if self.slow else SOURCES_AT_ONCE]
        if due:
            profile = self._core("GET", "/api/profile").json()
            with ThreadPoolExecutor(WORKERS) as workers:
                list(workers.map(lambda source: self._handle(source, profile), due))
        return len(due)

    def _core(self, method: str, path: str, work: dict | None = None, **kwargs) -> httpx.Response:
        """Ask the core something. `work` is the source or company it's about, as the core handed it out."""
        # The core refuses the result if other data was imported since, because the same number is another site then.
        headers = {"X-Data-Id": work["data_id"]} if work and "data_id" in work else {}
        return self.core.request(method, path, headers=headers, **kwargs).raise_for_status()

    def _handle(self, source: dict, profile: dict) -> None:
        path = f"/api/sources/{source['id']}"
        try:
            if source["reader"] == "detect":
                feed, board = feeds.detect(source["url"], self.web) or (None, None)
                body = {"url": source["url"], "feed": feed, "board": board}
                source |= self._core("PUT", f"{path}/reader", source, json=body).json()
                if feed in SLOW:
                    return  # The other loop reads it.
                log.info("%s: %s", source["name"], f"reads its {feed} feed" if feed else "left to an AI agent")
                if not feed:
                    return
            error, gone = None, False
            try:
                postings, still_open, listed = self._read(source, profile)
            except feeds.FeedError as problem:
                error, gone = str(problem), isinstance(problem, feeds.NoSuchBoard)
                log.warning("%s: %s", source["name"], error)
            else:
                handed = [to_handover(p, profile, source.get("industry")) for p in postings]
                if source.get("imported") and source["feed"] not in searched.SYSTEMS:
                    # The core drops these when they come without their text.
                    handed = [p | {"description": None} if p["rejection"] else p for p in handed]
                body = {"postings": handed, "complete": True, "still_open": still_open, "listed": listed}
                log.info("%s: %s", source["name"], self._core("POST", f"{path}/postings", source, json=body).json())
            self._core("POST", f"{path}/checked", source, json={"error": error, "gone": gone})
        except httpx.HTTPStatusError as problem:
            if problem.response.status_code in (404, 409):
                log.info("%s was changed or removed while it was being read", source["name"])
            else:
                self._give_up(source, f"The core refused these jobs (error {problem.response.status_code})")
        except httpx.HTTPError as problem:
            log.warning("%s: lost the core (%s). It will be read again", source["name"], type(problem).__name__)
        except Exception:
            log.exception("%s failed", source["name"])
            self._give_up(source, "The finder failed on this site. Its log has the details")

    def _read(self, source: dict, profile: dict) -> tuple[list[feeds.Posting], list[str], int]:
        """New and refreshed postings, saved ones that weren't opened again but are still up, and how many the site lists."""
        if source["feed"] not in searched.SYSTEMS:
            postings = feeds.fetch(source["feed"], source["board"], self.web)
            feeds.link_to_own_site(postings, source["feed"], source["board"], source["url"], self.web)
            return postings, [], len(postings)
        jobs = self._core("GET", f"/api/sources/{source['id']}/jobs", source).json()
        saved = {job["url"]: job["open"] and job["status"] != "rejected" for job in jobs}
        return searched.read(
            source["feed"], source["board"], self.web, saved, fits(profile), MAX_AGE if source.get("imported") else None
        )

    # ── Companies nobody added ───────────────────────────────────────────────

    def look_for_companies(self) -> int:
        """Learn of new boards when it's time, then check some of the known ones. Returns how many it checked."""
        if not self.slow:
            if not self.shipped:
                self._report(discover.shipped())
                self.shipped = True
            self._search_the_web()
        limit = SLOW_AT_ONCE if self.slow else CANDIDATES_AT_ONCE
        due = self._core("GET", "/api/candidates/due", params={"feed": SLOW if self.slow else QUICK, "limit": limit}).json()
        if due:
            profile = self._core("GET", "/api/profile").json()
            with ThreadPoolExecutor(WORKERS) as workers:
                list(workers.map(lambda candidate: self._check(candidate, profile), due))
        return len(due)

    def _report(self, companies: list[dict], searched: bool = False) -> None:
        added = 0
        for start in range(0, len(companies), 5000):
            body = {"companies": companies[start : start + 5000], "searched": searched and start + 5000 >= len(companies)}
            added += self._core("POST", "/api/candidates", json=body).json()["added"]
        log.info("Learned of %d new company boards", added)

    def _search_the_web(self) -> None:
        now = datetime.now(UTC)
        if now < self.next_search:
            return
        last = self._core("GET", "/api/candidates").json()["last_search_at"]
        if last and datetime.fromisoformat(last) > now - SEARCH_EVERY:
            self.next_search = datetime.fromisoformat(last) + SEARCH_EVERY
            return
        self.next_search = now + RETRY_SEARCH_AFTER
        try:
            companies = discover.search_the_web(self.web)
        except (httpx.HTTPError, ValueError, KeyError, IndexError, zlib.error) as problem:
            log.warning("Couldn't search the web for companies (%s). Trying again tomorrow", type(problem).__name__)
            return
        if companies:
            self._report(companies, searched=True)

    def _check(self, candidate: dict, profile: dict) -> None:
        """See whether a company has a matching job. Problems leave it for its next turn, a month later."""
        feed, board = candidate["feed"], candidate["board"]
        matches, name, gone = 0, None, False
        try:
            if feed in searched.SYSTEMS:
                matches, name = searched.peek(feed, board, self.web, fits(profile, MAX_AGE))
            else:
                postings = [p for p in feeds.fetch(feed, board, self.web) if fits(profile, MAX_AGE)(p)]
                matches, name = len(postings), next((p.company for p in postings if p.company), None)
        except feeds.NoSuchBoard:
            gone = True
        except feeds.Busy:
            # Tried again soon, but not forever, or a few such boards would keep the others waiting.
            self.refused[candidate["id"]] += 1
            if self.refused[candidate["id"]] < 3:
                return
        except feeds.FeedError as problem:
            log.info("%s on %s: %s", board, feed, problem)
        except Exception:
            log.exception("Checking %s on %s failed", board, feed)
        body = {"url": feeds.board_url(feed, board), "matches": matches, "name": name, "gone": gone}
        try:
            if source := self._core("POST", f"/api/candidates/{candidate['id']}/checked", candidate, json=body).json()["source"]:
                log.info("Added %s, with %d matching jobs", source["name"], matches)
        except httpx.HTTPStatusError as problem:
            log.error("%s on %s: the core refused the result (error %d)", board, feed, problem.response.status_code)

    def _give_up(self, source: dict, error: str) -> None:
        """Mark the source as read with a problem, so it waits for its next turn and isn't retried in a loop."""
        log.error("%s: %s", source["name"], error)
        try:
            self._core("POST", f"/api/sources/{source['id']}/checked", source, json={"error": error})
        except httpx.HTTPError:
            log.warning("%s: couldn't report the problem to the core", source["name"])


def fits(profile: dict, max_age: timedelta | None = None) -> searched.Fits:
    """Whether a posting gets past the filter and isn't too old, as far as it says."""

    def check(p: feeds.Posting) -> bool:
        if max_age and p.posted_at and p.posted_at < datetime.now(UTC) - max_age:
            return False
        return filters.rejection(p.title, p.location, p.workplace, p.pay_max, profile, p.description) is None

    return check


def to_handover(posting: feeds.Posting, profile: dict, industry: str | None = None) -> dict:
    favored = industry is not None and industry in profile.get("industries", [])
    return asdict(posting) | {
        "posted_at": posting.posted_at.isoformat() if posting.posted_at else None,
        "preferred": filters.is_preferred(posting.location, posting.workplace, profile),
        "rejection": filters.rejection(
            posting.title, posting.location, posting.workplace, posting.pay_max, profile, posting.description
        ),
        "score": filters.score(posting.title, favored, profile),
    }


def main() -> None:
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(name)s: %(message)s")
    logging.getLogger("httpx").setLevel(logging.WARNING)
    core_url = os.getenv("CORE_URL", "http://localhost:8080")
    hours = float(os.getenv("FINDER_INTERVAL_HOURS", "6"))

    stop = threading.Event()
    for name in (signal.SIGTERM, signal.SIGINT):
        signal.signal(name, lambda *_: stop.set())

    with (
        httpx.Client(base_url=core_url, timeout=120, trust_env=False) as core,
        httpx.Client(headers=feeds.HEADERS, follow_redirects=True) as web,
    ):
        loops = [threading.Thread(target=run, args=(Finder(core, web, hours, slow), stop, core_url)) for slow in (False, True)]
        for loop in loops:
            loop.start()
        for loop in loops:
            loop.join()


def run(finder: Finder, stop: threading.Event, core_url: str) -> None:
    connected = None
    while not stop.is_set():
        busy = 0
        try:
            busy = finder.run_once() + finder.look_for_companies()
            if connected is not True:
                log.info("Connected to the core at %s", core_url)
            connected = True
        except httpx.HTTPError as problem:
            if connected is not False:
                log.warning("The core at %s isn't answering (%s). Trying again", core_url, type(problem).__name__)
            connected = False
        stop.wait(1 if busy else POLL_SECONDS)


if __name__ == "__main__":
    main()
