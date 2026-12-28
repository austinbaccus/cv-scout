"""The Workday and SmartRecruiters readers against pretend sites."""

import json
from collections import defaultdict
from datetime import UTC, datetime, timedelta

import httpx
import pytest

from finder import feeds, searched
from finder.__main__ import fits

from test_filters import PROFILE

FITS = fits(PROFILE)
SITE = "https://acme.wd1.myworkdayjobs.com/Jobs"


@pytest.fixture(autouse=True)
def quick(monkeypatch):
    monkeypatch.setattr(searched.Workday, "paces", defaultdict(lambda: searched.Pace(0)))
    monkeypatch.setattr(searched.SmartRecruiters, "pace", searched.Pace(0))
    monkeypatch.setattr(searched.Pace, "BREAK", 0.0)


class Workday:
    """Jobs by path, as (title, place in the list, country)."""

    def __init__(self, jobs, country_filter=False):
        self.jobs = jobs
        self.country_filter = country_filter
        self.opened = []
        self.filters = []

    def __call__(self, request):
        path = request.url.path.removeprefix("/wday/cxs/acme/Jobs")
        if path == "/jobs":
            asked = json.loads(request.content)
            assert asked["limit"] == 20
            self.filters.append(asked["appliedFacets"])
            listed = [
                {"title": title, "externalPath": key, "locationsText": place, "postedOn": "Posted 3 Days Ago"}
                for key, (title, place, _) in self.jobs.items()
            ]
            facets = [{"facetParameter": "locationMainGroup", "values": [{"facetParameter": "locationCountry", "values": [{"id": searched._US_ID}]}]}]
            start = asked["offset"]
            return httpx.Response(200, json={"total": len(listed), "jobPostings": listed[start : start + 20], "facets": facets if self.country_filter else []})
        self.opened.append(path)
        if path not in self.jobs:
            return httpx.Response(404, json={"errorCode": "S21"})
        title, place, country = self.jobs[path]
        info = {"title": title, "location": place, "startDate": "2026-12-01", "country": {"descriptor": country}}
        info["jobDescription"] = "<p>Build software for $150,000 - $180,000</p>"
        return httpx.Response(200, json={"jobPostingInfo": info, "hiringOrganization": {"name": "0100 Acme Inc."}})


def web(site):
    return httpx.Client(transport=httpx.MockTransport(site))


US, INDIA = "United States of America", "India"
JOBS = {
    "/job/Reno/Software-Engineer_1": ("Software Engineer", "Reno", US),
    "/job/Pune/Software-Engineer_2": ("Software Engineer", "2 Locations", INDIA),
    "/job/Reno/Welder_3": ("Welder", "Reno", US),
}


def test_workday_opens_only_titles_that_fit():
    site = Workday(JOBS)
    postings, still_open, listed = searched.read("workday", "acme.wd1/Jobs", web(site), {}, FITS)
    assert (still_open, listed) == ([], 3)
    assert site.opened == ["/job/Reno/Software-Engineer_1", "/job/Pune/Software-Engineer_2"]
    engineer, abroad, welder = postings
    assert (engineer.url, engineer.company) == (f"{SITE}/job/Reno/Software-Engineer_1", "Acme Inc.")
    assert (engineer.location, engineer.pay_max) == ("Reno, United States of America", 180_000)
    assert FITS(engineer) and not FITS(abroad) and welder.description is None


def test_workday_uses_the_sites_country_filter_when_it_has_one():
    site = Workday(JOBS, country_filter=True)
    searched.read("workday", "acme.wd1/Jobs", web(site), {}, FITS)
    assert site.filters[0] == {} and site.filters[1:] == [{"locationCountry": [searched._US_ID]}] * 3


def test_saved_postings_are_not_opened_again_unless_the_search_misses_them():
    site = Workday(JOBS | {"/job/Reno/Old_9": ("Old", "Reno", US)})
    saved = {
        "https://acme.wd1.myworkdayjobs.com/en-US/jobs/job/Reno/Software-Engineer_1": True,
        f"{SITE}/job/Pune/Software-Engineer_2": False,
        f"{SITE}/job/Reno/Gone_7": True,
        f"{SITE}/job/Reno/Rejected-and-gone_8": False,
        "https://acme.com/careers/5": True,
    }
    postings, still_open, _ = searched.read("workday", "acme.wd1/Jobs", web(site), saved, FITS)
    assert [p.title for p in postings] == ["Welder", "Old"]
    assert site.opened == ["/job/Reno/Gone_7"]
    urls = list(saved)
    assert still_open == [urls[0], urls[1], urls[4]]


def test_old_postings_stay_unopened_when_there_is_an_age_limit():
    site = Workday(JOBS)
    searched.read("workday", "acme.wd1/Jobs", web(site), {}, FITS, timedelta(days=2))
    assert site.opened == []


def test_a_big_company_is_read_a_part_at_a_time():
    site = Workday({f"/job/Reno/Software-Engineer_{n}": ("Software Engineer", "Reno", US) for n in range(14)})
    first, _, _ = searched.read("workday", "acme.wd1/Jobs", web(site), {}, FITS)
    rest, still_open, _ = searched.read("workday", "acme.wd1/Jobs", web(site), {p.url: True for p in first}, FITS)
    assert (len(first), len(still_open), len(rest)) == (10, 10, 4)
    assert len(site.opened) == len(set(site.opened)) == 14


def test_peek_needs_a_job_that_still_fits_when_opened():
    assert searched.peek("workday", "acme.wd1/Jobs", web(Workday(JOBS)), FITS) == (2, "Acme Inc.")
    abroad = {key: job for key, job in JOBS.items() if job[2] == INDIA}
    assert searched.peek("workday", "acme.wd1/Jobs", web(Workday(abroad)), FITS) == (0, None)


def test_a_site_that_is_gone_differs_from_one_that_is_down():
    with pytest.raises(feeds.NoSuchBoard):
        searched.read("workday", "acme.wd1/Jobs", web(lambda r: httpx.Response(404)), {}, FITS)
    for answer in (httpx.Response(500), httpx.Response(200, text="<html>"), httpx.Response(200, json={}), httpx.Response(429)):
        with pytest.raises(feeds.FeedError) as problem:
            searched.read("workday", "acme.wd1/Jobs", web(lambda r, a=answer: a), {}, FITS)
        assert not isinstance(problem.value, feeds.NoSuchBoard)


def test_too_many_requests_is_tried_again():
    site, answers = Workday(JOBS), iter([429, 429])
    client = web(lambda r: httpx.Response(status) if (status := next(answers, None)) else site(r))
    assert searched.read("workday", "acme.wd1/Jobs", client, {}, FITS)[2] == 3


@pytest.mark.parametrize("text, days", [("Posted Today", 0), ("Posted Yesterday", 1), ("Posted 5 Days Ago", 5), ("Posted 30+ Days Ago", 31)])
def test_workday_dates(text, days):
    assert abs(datetime.now(UTC) - timedelta(days=days) - searched._posted(text)) < timedelta(minutes=1)


def test_smartrecruiters():
    job = {
        "id": "74400016", "name": "Data Engineer ", "company": {"name": "Acme"}, "releasedDate": "2026-12-20T10:00:00.000Z",
        "location": {"fullLocation": "Reno, NV, United States", "hybrid": True},
    }

    def site(request):
        if request.url.path == "/v1/companies/Acme/postings":
            assert request.url.params["country"] == "us"
            return httpx.Response(200, json={"totalFound": 1, "content": [job]})
        assert request.url.path == "/v1/companies/Acme/postings/74400016"
        ad = {"sections": {"jobDescription": {"title": "Job", "text": "<p>Pipelines</p>"}, "videos": {"urls": []}}}
        return httpx.Response(200, json=job | {"jobAd": ad, "applyUrl": "https://jobs.smartrecruiters.com/Acme/74400016-data?oga=true"})

    [posting], still_open, listed = searched.read("smartrecruiters", "Acme", web(site), {}, FITS)
    assert (posting.url, posting.title, listed) == ("https://jobs.smartrecruiters.com/Acme/74400016", "Data Engineer", 1)
    assert (posting.workplace, posting.location, posting.description) == ("hybrid", "Reno, NV, United States", "Job\nPipelines")
    saved = {"https://jobs.smartrecruiters.com/Acme/74400016-data-engineer": True}
    assert searched.read("smartrecruiters", "Acme", web(site), saved, FITS)[:2] == ([], list(saved))


def test_the_pace_slows_when_refused_and_recovers_slowly():
    pace = searched.Pace(2.0)
    pace.BREAK = 60.0
    pace.refused()
    pace.refused()  # On its way when the first one was refused.
    assert pace.seconds == 4.0 and pace.next > searched.time.monotonic() + 59
    for _ in range(100):
        pace.allowed()
    assert 3 < pace.seconds < 4
    for _ in range(1000):
        pace.allowed()
    assert pace.seconds == 2.0


def test_companies_on_one_workday_server_share_a_pace():
    first, second, other = (searched.Workday(f"{name}/jobs", None) for name in ("a.wd1", "b.wd1", "c.wd5"))
    assert first.pace is second.pace and first.pace is not other.pace


def test_a_request_waiting_its_turn_stays_back_when_the_server_refuses_another(monkeypatch):
    now = [100.0]
    pace = searched.Pace(10.0)
    pace.BREAK = 65.0
    sleeps = []

    def sleep(seconds):
        sleeps.append(seconds)
        now[0] += seconds
        if len(sleeps) == 1:
            pace.refused()

    monkeypatch.setattr(searched.time, "monotonic", lambda: now[0])
    monkeypatch.setattr(searched.time, "sleep", sleep)
    pace.next = 110.0  # Another request took the turn at 100.
    pace.wait()
    assert sleeps == [10.0, pace.BREAK]
