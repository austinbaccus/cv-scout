"""The finder against a pretend core and pretend job sites."""

import json
import time

import httpx
import pytest

from finder import discover
from finder.__main__ import Finder

from test_filters import PROFILE

JOB = {"text": "AI Engineer", "hostedUrl": "https://jobs.lever.co/acme/1", "categories": {"location": "Remote, US"}, "createdAt": 1786469891368}


class Core:
    def __init__(self, source, broken=()):
        self.source = {"id": 1, "name": "Acme", "feed": None, "board": None, "reader": "detect"} | source
        self.broken = broken
        self.calls = {}

    def __call__(self, request):
        name = request.url.path.rsplit("/", 1)[1]
        if name in self.broken:
            return httpx.Response(self.broken[name])
        if name == "due":
            self.asked = dict(request.url.params)
            return httpx.Response(200, json=[self.source])
        if name == "profile":
            return httpx.Response(200, json=PROFILE)
        self.calls[name] = json.loads(request.content)
        if name == "reader":
            self.source |= self.calls[name] | {"reader": "finder"}
            return httpx.Response(200, json=self.source)
        return httpx.Response(200, json={})


def run(core, site):
    clients = [httpx.Client(transport=httpx.MockTransport(h), base_url="http://core") for h in (core, site)]
    return Finder(*clients, hours=6).run_once()


def test_a_new_source_is_detected_read_and_handed_over():
    core = Core({"url": "https://jobs.lever.co/acme"})
    staff = JOB | {"text": "Staff Engineer", "hostedUrl": "https://jobs.lever.co/acme/2"}
    assert run(core, lambda r: httpx.Response(200, json=[JOB, staff])) == 1
    assert core.asked == {"reader": "finder", "hours": "6"}
    assert core.calls["reader"] == {"url": "https://jobs.lever.co/acme", "feed": "lever", "board": "acme"}
    handed = core.calls["postings"]
    assert handed["complete"] is True
    assert [(p["rejection"], p["preferred"]) for p in handed["postings"]] == [(None, True), ("Too senior", True)]
    assert core.calls["checked"] == {"error": None, "gone": False}


def test_a_site_without_a_feed_is_left_to_an_agent():
    core = Core({"url": "https://acme.com/careers"})
    run(core, lambda r: httpx.Response(200, text="<p>Join us</p>"))
    assert core.calls == {"reader": {"url": "https://acme.com/careers", "feed": None, "board": None}}


def test_a_broken_feed_is_reported_and_closes_nothing():
    core = Core({"url": "https://jobs.lever.co/acme", "reader": "finder", "feed": "lever", "board": "acme"})
    run(core, lambda r: httpx.Response(500))
    assert core.calls == {"checked": {"error": "The lever feed answered with error 500", "gone": False}}


def test_results_carry_the_id_of_the_data_they_belong_to():
    core = Core({"url": "https://jobs.lever.co/acme", "data_id": "abc"})
    ids = {}

    def spy(request):
        ids[request.url.path.rsplit("/", 1)[1]] = request.headers.get("x-data-id")
        return core(request)

    run(spy, lambda r: httpx.Response(200, json=[JOB]))
    assert ids == {"due": None, "profile": None, "reader": "abc", "postings": "abc", "checked": "abc"}


@pytest.mark.parametrize("status, reported", [(500, True), (409, False)])
def test_when_the_core_refuses_the_jobs(status, reported):
    core = Core({"url": "x", "reader": "finder", "feed": "lever", "board": "acme"}, broken={"postings": status})
    run(core, lambda r: httpx.Response(200, json=[JOB]))
    assert ("checked" in core.calls) is reported


def test_a_missing_core_raises_so_the_loop_can_wait():
    with pytest.raises(httpx.HTTPError):
        run(Core({}, broken={"due": 503}), lambda r: httpx.Response(200))


def test_a_workday_source_waits_for_the_slow_loop():
    core = Core({"url": "https://acme.wd1.myworkdayjobs.com/en-US/Jobs"})
    run(core, None)
    assert core.calls == {"reader": {"url": "https://acme.wd1.myworkdayjobs.com/en-US/Jobs", "feed": "workday", "board": "acme.wd1/Jobs"}}
    assert run(core, None) == 0


def test_an_imported_board_leaves_out_the_text_of_mismatches():
    core = Core({"url": "https://jobs.lever.co/acme", "reader": "finder", "feed": "lever", "board": "acme", "imported": True, "industry": "space"})
    jobs = [JOB | {"descriptionPlain": "Text"}, JOB | {"text": "Chef", "hostedUrl": "https://jobs.lever.co/acme/2", "descriptionPlain": "Text"}]
    run(core, lambda r: httpx.Response(200, json=jobs))
    handed = core.calls["postings"]
    assert [(p["description"], p["score"]) for p in handed["postings"]] == [("Text", 4), (None, 1)]
    assert handed["listed"] == 2


def test_companies_are_checked_and_reported(monkeypatch):
    monkeypatch.setattr(discover, "shipped", lambda: [{"feed": "lever", "board": "acme", "name": "Acme", "industry": None}])
    monkeypatch.setattr(discover, "search_the_web", lambda client: [{"feed": "ashby", "board": "zeta"}])
    learned, results = [], {}

    def core(request):
        path = request.url.path
        if path == "/api/profile":
            return httpx.Response(200, json=PROFILE)
        if path == "/api/candidates/due":
            assert request.url.params.get_list("feed") == ["greenhouse", "lever", "ashby"]
            return httpx.Response(200, json=[{"id": i, "feed": "lever", "board": b, "name": None} for i, b in enumerate(["good", "old", "gone", "down"])])
        if path == "/api/candidates" and request.method == "GET":
            return httpx.Response(200, json={"last_search_at": None})
        body = json.loads(request.content)
        if path == "/api/candidates":
            learned.append((body["companies"][0]["board"], body["searched"]))
            return httpx.Response(200, json={"added": 1})
        results[int(path.split("/")[3])] = body
        return httpx.Response(200, json={"source": None})

    def site(request):
        board = request.url.path.rsplit("/", 1)[1]
        if board == "good":
            return httpx.Response(200, json=[JOB | {"createdAt": time.time() * 1000}])
        return httpx.Response({"old": 200, "gone": 404, "down": 500}[board], json=[JOB | {"createdAt": 1000}])

    clients = [httpx.Client(transport=httpx.MockTransport(h), base_url="http://core") for h in (core, site)]
    finder = Finder(*clients, hours=6)
    assert finder.look_for_companies() == 4
    assert learned == [("acme", False), ("zeta", True)]
    assert {i: (r["matches"], r["gone"]) for i, r in results.items()} == {0: (1, False), 1: (0, False), 2: (0, True), 3: (0, False)}
    assert results[0]["url"] == "https://jobs.lever.co/good"
    # The list and the search aren't needed again on the next round.
    finder.look_for_companies()
    assert len(learned) == 2
