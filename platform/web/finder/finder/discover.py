"""Finds the boards of companies nobody added: from a list that comes with the finder, and once a month from the web.

Common Crawl publishes an index of the pages it has visited, sorted by address. The part about one hiring system is
small, and the addresses in it name the companies.
"""

import csv
import io
import json
import logging
import os
import re
import zlib
from collections import Counter
from collections.abc import Iterator
from pathlib import Path
from urllib.parse import unquote

import httpx

log = logging.getLogger("finder")

# The list is the same for every platform.
COMPANIES_FILE = Path(os.getenv("COMPANIES_FILE") or Path(__file__).resolve().parents[4] / "shared" / "companies.csv")

COLLECTIONS = "https://data.commoncrawl.org/cc-index/collections/index.html"
INDEXES = "https://data.commoncrawl.org/cc-index/collections/{}/indexes/"

# Where each system's addresses are in the index, and which part of one names the board.
_PLACES = [
    ("greenhouse", "io,greenhouse,boards)", re.compile(r"https?://boards\.greenhouse\.io/([\w-]+)", re.I)),
    ("greenhouse", "io,greenhouse,job-boards)", re.compile(r"https?://job-boards\.greenhouse\.io/([\w-]+)", re.I)),
    ("ashby", "com,ashbyhq,jobs)", re.compile(r"https?://jobs\.ashbyhq\.com/([\w.%-]+)", re.I)),
    ("lever", "co,lever,jobs)", re.compile(r"https?://jobs\.lever\.co/([\w.%-]+)", re.I)),
    ("smartrecruiters", "com,smartrecruiters,", re.compile(r"https?://(?:jobs|careers)\.smartrecruiters\.com/([\w-]+)", re.I)),
    (
        "workday",
        "com,myworkdayjobs,",
        re.compile(r"https?://([\w-]+\.wd\d+)\.myworkdayjobs\.com/(?:[a-z]{2}-[a-z]{2}(?=/)/)?([\w-]+)", re.I),
    ),
]
_NOT_A_BOARD = re.compile(r"(embed|v1|robots|favicon|sitemap|wday|_next|api|static|assets|oneclick-ui|sr-jobs|[a-z]{2}|[a-z]{2}-[a-z]{2})", re.I)
# Workday sites that aren't open to everyone, or hold only jobs for few people.
_NOT_FOR_MOST = re.compile(r"private|referral|confidential|internal|redeploy|agency|campus|early|student|intern|universit|co-?op|emea|apac", re.I)
_SITES_PER_TENANT = 2


def shipped() -> list[dict]:
    text = COMPANIES_FILE.read_text("utf-8")
    return [{key: value or None for key, value in row.items()} for row in csv.DictReader(io.StringIO(text))]


def search_the_web(client: httpx.Client) -> list[dict]:
    """Every board in the newest index. Raises httpx.HTTPError or ValueError if it can't be read."""
    newest = max(re.findall(r"CC-MAIN-\d{4}-\d{2}", client.get(COLLECTIONS, timeout=60).raise_for_status().text))
    index = _Index(client, INDEXES.format(newest))
    companies = []
    for feed, prefix, pattern in _PLACES:
        seen: Counter[tuple[str, ...]] = Counter()
        for url in index.urls(prefix):
            if found := pattern.match(url):
                seen[tuple(unquote(part) for part in found.groups())] += 1
        boards = _workday_sites(seen) if feed == "workday" else [name for (name,) in seen if not _NOT_A_BOARD.fullmatch(name)]
        log.info("Common Crawl %s knows %d %s boards under %s", newest, len(boards), feed, prefix)
        companies += [{"feed": feed, "board": board} for board in boards]
    return companies


def _workday_sites(seen: Counter) -> list[str]:
    """The busiest public sites of each company. The same site can appear in several spellings."""
    sites: dict[str, dict[str, list]] = {}
    for (host, site), count in seen.most_common():
        if not _NOT_A_BOARD.fullmatch(site) and not _NOT_FOR_MOST.search(site):
            entry = sites.setdefault(host.lower(), {}).setdefault(site.lower(), [site, 0])
            entry[1] += count
    return [
        f"{host}/{site}"
        for host, found in sites.items()
        for site, _ in sorted(found.values(), key=lambda entry: -entry[1])[:_SITES_PER_TENANT]
    ]


class _Index:
    """The index is split into blocks of 3,000 addresses. `cluster.idx` holds the first address of each block, in order."""

    STEP = 400_000

    def __init__(self, client: httpx.Client, base: str) -> None:
        self.client = client
        self.base = base
        self.size = int(client.head(base + "cluster.idx", timeout=30).raise_for_status().headers["content-length"])

    def _range(self, file: str, start: int, end: int) -> bytes:
        headers = {"Range": f"bytes={start}-{end}"}
        for attempt in range(3):
            try:
                response = self.client.get(self.base + file, headers=headers, timeout=60).raise_for_status()
            except httpx.HTTPError:
                if attempt == 2:
                    raise
                continue
            if response.status_code != 206:
                raise ValueError("Common Crawl ignored the range and sent a whole file")
            return response.content
        raise AssertionError

    def _start(self, prefix: bytes) -> int:
        """Somewhere shortly before the first block with this prefix."""
        low, high = 0, self.size
        while high - low > 50_000:
            middle = (low + high) // 2
            lines = self._range("cluster.idx", middle, middle + 4_000).split(b"\n")
            if len(lines) > 2 and lines[1] < prefix:
                low = middle
            else:
                high = middle
        return low

    def _blocks(self, prefix: bytes) -> Iterator[bytes]:
        position, before = self._start(prefix), None
        midway = position > 0
        while position < self.size:
            data = self._range("cluster.idx", position, min(position + self.STEP, self.size) - 1)
            lines = data.split(b"\n")
            rest = lines.pop()
            position += len(data) - len(rest)
            if midway:
                lines = lines[1:]  # The first line is probably cut off.
            midway = False
            for line in lines:
                if line.startswith(prefix):
                    if before:
                        yield before  # The first addresses can be at the end of the block before.
                        before = None
                    yield line
                elif line < prefix:
                    before = line
                else:
                    if before:
                        yield before
                    return
            if not rest and not lines:
                return

    def urls(self, prefix: str) -> Iterator[str]:
        for block in self._blocks(prefix.encode()):
            _, file, offset, length, _ = block.decode().split("\t")
            text = zlib.decompress(self._range(file, int(offset), int(offset) + int(length) - 1), 31).decode("utf-8", "replace")
            for line in text.splitlines():
                if line.startswith(prefix):
                    yield json.loads(line.split(" ", 2)[2])["url"]
