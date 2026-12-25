"""Finding company boards in a pretend Common Crawl index."""

import gzip
import json
import re

import httpx
import pytest

from finder import discover


def crawl(urls_by_block):
    """An index like Common Crawl's: a file of compressed blocks, and cluster.idx with where each one starts."""
    blob, index = b"", []
    for keys in urls_by_block:
        lines = [f'{key} 20261201 {json.dumps({"url": url})}' for key, url in keys]
        block = gzip.compress("\n".join(lines).encode())
        index.append(f"{keys[0][0]} 20261201\tcdx-00000.gz\t{len(blob)}\t{len(block)}\t{len(index) + 1}")
        blob += block
    return {"cdx-00000.gz": blob, "cluster.idx": ("\n".join(index) + "\n").encode()}


def serve(files):
    def site(request):
        name = request.url.path.rsplit("/", 1)[1]
        if name == "index.html":
            return httpx.Response(200, text="CC-MAIN-2026-47/ CC-MAIN-2026-51/ CC-MAIN-2025-05/")
        assert "/CC-MAIN-2026-51/" in request.url.path
        if request.method == "HEAD":
            return httpx.Response(200, headers={"content-length": str(len(files[name]))})
        start, end = map(int, re.fullmatch(r"bytes=(\d+)-(\d+)", request.headers["range"]).groups())
        return httpx.Response(206, content=files[name][start : end + 1])

    return httpx.Client(transport=httpx.MockTransport(site))


@pytest.mark.parametrize("padding", [0, 3000])
def test_boards_are_read_from_the_index(padding, monkeypatch):
    monkeypatch.setattr(discover._Index, "STEP", 5_000)
    before = [[(f"aa,site{n:06})/", "https://site.aa/")] for n in range(padding)]
    after = [[(f"zz,site{n:06})/", "https://site.zz/")] for n in range(padding)]
    greenhouse = "https://job-boards.greenhouse.io"
    blocks = [
        # A system's first addresses can share a block with the ones before it.
        [("com,ashbyhq,app)/", "https://app.ashbyhq.com/"), ("com,ashbyhq,jobs)/notion", "https://jobs.ashbyhq.com/Notion/1?x=2")],
        [("com,myworkdayjobs,wd1,acme)/careers", "https://acme.wd1.myworkdayjobs.com/en-US/Careers/job/1")]
        + [("com,myworkdayjobs,wd1,acme)/careers", f"https://acme.wd1.myworkdayjobs.com/{site}") for site in ("careers", "Private_Site", "Second", "wday/cxs", "en-US")],
        [("com,smartrecruiters,jobs)/visa", "https://jobs.smartrecruiters.com/Visa/123-engineer")],
        [("io,greenhouse,job-boards)/a", f"{greenhouse}/acme/jobs/1"), ("io,greenhouse,job-boards)/b", f"{greenhouse}/embed/job_app?for=x")],
        [("io,greenhouse,job-boards)/c", f"{greenhouse}/stripe"), ("io,other)/", "https://other.io/nothing")],
    ]
    found = discover.search_the_web(serve(crawl([*before, *blocks, *after])))
    assert [(c["feed"], c["board"]) for c in found] == [
        ("greenhouse", "acme"),
        ("greenhouse", "stripe"),
        ("ashby", "Notion"),
        ("smartrecruiters", "Visa"),
        ("workday", "acme.wd1/Careers"),
        ("workday", "acme.wd1/Second"),
    ]


def test_the_shipped_list_is_complete_and_has_no_board_twice():
    companies = discover.shipped()
    assert len(companies) > 9_000
    assert all(c["feed"] and c["board"] and c["name"] for c in companies)
    assert len({(c["feed"], c["board"].lower()) for c in companies}) == len(companies)
    assert {c["industry"] for c in companies} == {None, "defense", "space", "manufacturing"}
