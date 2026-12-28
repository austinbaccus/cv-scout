from datetime import UTC, datetime, timedelta

import pytest

from cv_scout import config, documents, store
from cv_scout.app import host_allowed
from cv_scout.postings import Posting


def posting(n=1, **changes):
    values = {"url": f"https://acme.com/jobs/{n}", "title": f"Software Engineer {n + 1}", "company": "Acme", "location": "Seattle, WA", "description": "Do it"}
    return Posting(**values | changes)


def new_source(client, url="https://jobs.lever.co/acme"):
    return client.post("/api/sources", json={"url": url}).json()


def test_sources_can_be_added_edited_and_removed(client):
    source = new_source(client, "www.ford.com/jobs")
    assert (source["name"], source["reader"], source["url"]) == ("Ford", "detect", "https://www.ford.com/jobs")
    assert client.post("/api/sources", json={"url": "https://www.ford.com/jobs/"}).status_code == 409

    path = f"/api/sources/{source['id']}"
    changed = client.patch(path, json={"url": "https://jobs.lever.co/ford", "name": "Ford Motor", "enabled": False}).json()
    assert (changed["reader"], changed["name"], changed["enabled"]) == ("detect", "Ford Motor", False)
    assert client.post(path + "/check").status_code == 409
    assert client.patch(path, json={"method": "agent"}).json()["reader"] == "agent"

    assert client.delete(path).status_code == 204
    assert client.get("/api/sources").json() == []
    assert client.post("/api/sources", json={"url": "javascript:alert(1)"}).status_code == 409


def test_a_source_is_a_company_or_a_job_board(client):
    def kind(url, **more):
        return client.post("/api/sources", json={"url": url} | more).json()["kind"]

    assert kind("https://www.linkedin.com/jobs") == kind("https://uk.indeed.com/jobs?q=ai") == "board"
    assert kind("https://job-boards.greenhouse.io/stripe") == kind("https://careers.linkedin.com") == "company"
    assert kind("https://notindeed.com") == "company"
    assert kind("https://jobs.example.com", kind="board") == "board"
    assert client.post("/api/sources", json={"url": "https://a.example.com", "kind": "agency"}).status_code == 422

    path = f"/api/sources/{client.get('/api/sources').json()[0]['id']}"
    before = client.get("/api/sources").json()[0]
    other = "company" if before["kind"] == "board" else "board"
    assert client.patch(path, json={"kind": other}).json() == before | {"kind": other}
    assert client.patch(path, json={"name": "New name"}).json()["kind"] == other


def due(client, reader, hours=6):
    return [s["name"] for s in client.get("/api/sources/due", params={"reader": reader, "hours": hours}).json()]


def test_the_finder_decides_who_reads_a_source(client):
    source = new_source(client)
    path, found = f"/api/sources/{source['id']}", {"url": source["url"], "feed": "lever", "board": "acme"}
    assert (due(client, "finder"), due(client, "agent")) == (["Acme"], [])
    assert client.put(path + "/reader", json=found | {"url": "https://old.com"}).status_code == 409
    assert client.put(path + "/reader", json=found).json()["reader"] == "finder"
    assert client.post(path + "/checked", json={"error": "Down"}).status_code == 204
    assert client.get("/api/sources").json()[0]["last_error"] == "Down"
    assert due(client, "finder") == []
    client.post(path + "/check")
    assert due(client, "finder") == ["Acme"]

    client.patch(path, json={"method": "auto"})
    assert client.put(path + "/reader", json={"url": source["url"]}).json()["reader"] == "agent"
    assert (due(client, "finder"), due(client, "agent")) == ([], ["Acme"])


def test_due_sources_follow_the_interval(client):
    source = new_source(client)
    client.put(f"/api/sources/{source['id']}/reader", json={"url": source["url"], "feed": "lever", "board": "acme"})
    client.post(f"/api/sources/{source['id']}/checked", json={})
    with store.pool.connection() as conn:
        conn.execute("UPDATE sources SET last_checked_at = now() - interval '7 hours'")
    assert due(client, "finder", hours=6) == ["Acme"]
    assert due(client, "finder", hours=8) == []
    assert due(client, "finder", hours=0) == []


def test_postings_are_handed_over_through_the_api(client):
    source = new_source(client)
    good = {"url": "https://jobs.lever.co/acme/1?utm_source=x", "title": "AI Engineer", "preferred": True}
    body = {"postings": [good, good | {"url": "javascript:alert(1)"}], "complete": True}
    counts = client.post(f"/api/sources/{source['id']}/postings", json=body).json()
    assert (counts["to_review"], counts["invalid"]) == (1, 1)
    [job] = client.get("/api/jobs?status=new").json()["items"]
    assert (job["company"], job["url"], job["preferred"]) == ("Acme", "https://jobs.lever.co/acme/1", True)


def test_collecting_twice_adds_nothing_and_closes_what_is_gone(client):
    source = new_source(client)
    first = [posting(1), posting(2), posting(3, title="Staff Engineer", rejection="Too senior")]
    counts = store.save_postings(first, source, complete=True)
    assert (counts["added"], counts["to_review"]) == (3, 2)
    counts = store.save_postings(first[1:], source, complete=True)
    assert (counts["added"], counts["updated"], counts["closed"]) == (0, 2, 1)
    assert client.get("/api/jobs?status=new").json()["total"] == 1
    store.save_postings(first, source, complete=True)
    assert client.get("/api/jobs?status=new").json()["total"] == 2


def test_the_same_job_at_two_addresses_is_saved_once(client):
    store.save_postings([posting(1)], None)
    twin = posting(9, title="Software Engineer 2", company="Acme, Inc.")
    assert store.save_postings([twin], None)["duplicates"] == 1


def test_a_refresh_never_overrides_a_decision(client):
    store.save_postings([posting(1), posting(2, title="Chef", rejection="Not a software title")], None)
    client.patch("/api/jobs/1", json={"status": "rejected", "reason": "No"})
    client.patch("/api/jobs/2", json={"status": "accepted"})
    store.save_postings([posting(1), posting(2, title="Chef", rejection="Not a software title")], None)
    assert client.get("/api/jobs/1").json()["reason"] == "No"
    chef = client.get("/api/jobs/2").json()
    assert (chef["status"], chef["description"]) == ("accepted", "Do it")
    with pytest.raises(store.Invalid):
        store.judge_job(1, True, "agent", "Better", 1)


def test_queue_puts_rank_then_preferred_places_first(client):
    store.save_postings([posting(1), posting(2, preferred=True), posting(3)], None)
    store.judge_job(1, True, "agent", "", 2)
    store.judge_job(2, True, "agent", "", 2)
    store.judge_job(3, True, "agent", "", 1)
    assert [j["id"] for j in client.get("/api/jobs").json()["items"]] == [3, 2, 1]


def test_jobs_sort_by_any_column(client):
    store.save_postings(
        [
            posting(1, title="backend engineer", company="acme", location="Miami, FL", workplace="hybrid", pay_min=100_000, pay_max=300_000, posted_at="2026-12-01T00:00:00Z"),
            posting(2, title="AI Engineer", company="Zeta", location=None),
            posting(3, title="Web Engineer", company="Beta", location="Austin, TX or remote", pay_min=150_000, pay_max=200_000, posted_at="2026-12-05T00:00:00Z"),
        ],
        None,
    )

    def order(sort):
        items = client.get("/api/jobs", params={"status": "new", "sort": sort}).json()["items"]
        return [int(j["url"].rsplit("/", 1)[1]) for j in items]

    assert order("title") == [2, 1, 3]
    assert order("-title") == [3, 1, 2]
    # Jobs that don't state something come last both ways.
    assert order("location") == [3, 1, 2]
    assert order("-location") == [1, 3, 2]
    assert order("pay") == [1, 3, 2]
    assert order("-pay") == [1, 3, 2]
    assert order("company") == [1, 3, 2]
    assert order("workplace") == [1, 3, 2]
    assert order("-workplace") == [3, 1, 2]
    assert order("posted") == [1, 3, 2]
    assert order("-posted") == [3, 1, 2]
    assert client.get("/api/jobs?sort=source").status_code == 409


def test_jobs_filter_by_remote(client):
    store.save_postings(
        [
            posting(1, company="A", workplace="remote"),
            posting(2, company="B", location="Remote, US"),
            posting(3, company="C", location="Remote or Seattle, WA", workplace="hybrid"),
            posting(4, company="D"),
            posting(5, company="E", location=None),
        ],
        None,
    )

    def found(remote):
        items = client.get("/api/jobs", params={"status": "new", "remote": remote}).json()["items"]
        return {int(j["url"].rsplit("/", 1)[1]) for j in items}

    assert found("true") == {1, 2}
    assert found("false") == {3, 4, 5}


def test_search_treats_wildcards_as_text(client):
    store.save_postings([posting(1)], None)
    assert client.get("/api/jobs", params={"status": "all", "q": "acme seattle"}).json()["total"] == 1
    assert client.get("/api/jobs", params={"status": "all", "q": "%"}).json()["total"] == 0


def apply(client, n=1):
    store.save_postings([posting(n)], None)
    job = next(j for j in client.get("/api/jobs?status=all").json()["items"] if j["url"].endswith(f"/{n}"))
    return client.post("/api/applications", json={"job_id": job["id"]}).json()


def test_an_application_keeps_its_stage_after_a_rejection(client):
    application = apply(client)
    assert (application["stage"], application["outcome"]) == ("applied", "no_response")
    path = f"/api/applications/{application['id']}"
    assert client.patch(path, json={"stage": "round_3"}).json()["outcome"] == "interviewing"
    assert client.patch(path, json={"outcome": "no_interview"}).status_code == 409
    done = client.patch(path, json={"outcome": "no_offer"}).json()
    assert (done["stage"], done["outcome"]) == ("round_3", "no_offer")
    assert [e["stage"] for e in done["events"]] == ["applied", "round_3", "round_3"]
    assert client.get("/api/applications?state=active").json() == []
    assert len(client.get("/api/applications?state=decided").json()) == 1


def test_no_offer_needs_an_interview(client):
    path = f"/api/applications/{apply(client)['id']}"
    assert client.patch(path, json={"outcome": "no_offer"}).status_code == 409
    assert client.patch(path, json={"stage": "round_9"}).status_code == 409
    assert client.patch(path, json={"outcome": "no_interview"}).status_code == 200


def test_undoing_an_application_returns_the_job_to_the_queue(client):
    application = apply(client)
    assert client.post("/api/applications", json={"job_id": application["job_id"]}).status_code == 409
    assert client.get("/api/jobs").json()["total"] == 0
    assert client.delete(f"/api/applications/{application['id']}").status_code == 204
    assert client.get("/api/jobs").json()["total"] == 1


def test_stats(client):
    first, second, _ = apply(client, 1), apply(client, 2), apply(client, 3)
    client.patch(f"/api/applications/{first['id']}", json={"stage": "round_2"})
    client.patch(f"/api/applications/{first['id']}", json={"outcome": "offer"})
    client.patch(f"/api/applications/{second['id']}", json={"outcome": "no_interview"})
    stats = client.get("/api/stats?tz=America/Los_Angeles").json()
    assert (stats["applications"], stats["applications_this_week"], stats["interviews"]) == (3, 3, 1)
    assert stats["outcomes"]["offer"] == 1
    assert [r["count"] for r in stats["reached"]] == [3, 1, 1, 1, 0, 0, 0, 0]
    assert client.get("/api/stats?tz=../nonsense").status_code == 200


def test_adding_a_job_by_hand(client):
    body = {"url": "https://x.com/1", "title": "Chief Tinkerer", "company": "X"}
    assert client.post("/api/jobs", json=body).json()["status"] == "accepted"
    assert client.post("/api/jobs", json=body).status_code == 409


def test_resumes_stay_inside_their_folder(client):
    (config.RESUMES_DIR / "acme.pdf").write_bytes(b"%PDF")
    assert [r["name"] for r in client.get("/api/resumes").json()] == ["acme.pdf"]
    assert client.get("/api/resumes/acme.pdf").status_code == 200
    assert client.get("/api/resumes/..%2F..%2Fetc%2Fpasswd").status_code == 404
    with pytest.raises(store.NotFound):
        store.resume_path("../../etc/passwd")


def test_the_profile_can_be_edited(client):
    profile = client.get("/api/profile").json()
    assert (profile["pay_min"], profile["desired_salary"], profile["preferred_places"]) == (50_000, 80_000, [])
    changed = profile | {"pay_min": 120_000, "preferred_places": [" Boise,  ID ", "", "boise, id", "Reno, NV"], "notes": "No crypto"}
    saved = client.put("/api/profile", json=changed).json()
    assert (saved["pay_min"], saved["preferred_places"], saved["notes"]) == (120_000, ["Boise, ID", "Reno, NV"], "No crypto")


@pytest.mark.parametrize(
    "change",
    [{"pay_max": 1}, {"years_min": 11}, {"workplaces": []}, {"preferred_places": [], "anywhere_in_us": False}],
)
def test_a_profile_that_contradicts_itself_is_refused(client, change):
    response = client.put("/api/profile", json=client.get("/api/profile").json() | change)
    assert response.status_code == 409


def test_only_changes_that_matter_to_the_finder_start_it(client):
    source = new_source(client)
    client.put(f"/api/sources/{source['id']}/reader", json={"url": source["url"], "feed": "lever", "board": "acme"})
    client.post(f"/api/sources/{source['id']}/checked", json={})
    profile = client.get("/api/profile").json()
    client.put("/api/profile", json=profile | {"notes": "x", "desired_salary": 1})
    assert due(client, "finder") == []
    client.put("/api/profile", json=profile | {"pay_min": 1})
    assert due(client, "finder") == ["Acme"]


def test_documents_and_tools_for_the_website(client):
    assert "Professional experience" in client.get("/api/documents/experience").json()["text"]
    assert client.get("/api/documents/nope").status_code == 404
    assert "judge_job" in [t["name"] for t in client.get("/api/mcp/tools").json()]


def test_other_websites_are_refused(client):
    body = {"url": "https://www.ford.com/jobs"}
    assert client.post("/api/sources", json=body, headers={"Origin": "https://evil.com"}).status_code == 403
    assert client.get("/api/stats", headers={"Host": "evil.com"}).status_code == 403
    assert client.post("/mcp", json={}, headers={"Origin": "https://evil.com"}).status_code == 403
    assert client.post("/api/sources", json=body, headers={"Origin": "http://localhost:8080"}).status_code == 201


@pytest.mark.parametrize(
    "host, allowed",
    [("192.168.1.20:8080", True), ("[::1]:8080", True), ("nas", True), ("nas.local:8080", True), ("evil.com", False), ("", False)],
)
def test_host_allowed(host, allowed):
    assert host_allowed(host) is allowed


def queue(client, status="new"):
    return [int(j["url"].rsplit("/", 1)[1]) for j in client.get("/api/jobs", params={"status": status}).json()["items"]]


def test_only_twelve_jobs_per_company_are_in_play(client):
    store.save_postings([posting(n, score=min(n, 10)) for n in range(1, 16)] + [posting(99, company="Zeta", score=0)], None)
    assert (queue(client), queue(client, "held")) == ([*range(15, 3, -1), 99], [3, 2, 1])
    assert client.get("/api/stats").json()["jobs"] | {"read": 0} == {"to_apply": 0, "to_review": 13, "held": 3, "found_this_week": 16, "read": 0}
    ids = {int(j["url"].rsplit("/", 1)[1]): j["id"] for j in client.get("/api/jobs?status=all").json()["items"]}
    # A rejected job makes room, and an accepted one keeps its place, also after applying.
    store.judge_job(ids[15], False, "agent", "No")
    assert queue(client) == [*range(14, 2, -1), 99]
    store.judge_job(ids[14], True, "agent", "Yes", 1)
    assert queue(client) == [*range(13, 2, -1), 99]
    application = client.post("/api/applications", json={"job_id": ids[14]}).json()
    assert queue(client) == [*range(13, 2, -1), 99]
    client.patch(f"/api/applications/{application['id']}", json={"applied_at": "2026-01-01T00:00:00Z"})
    assert queue(client) == [*range(13, 1, -1), 99]


def test_the_queue_weighs_score_place_and_age(client):
    new, old = datetime.now(UTC).isoformat(), "2026-01-01T00:00:00Z"
    store.save_postings(
        [
            posting(1, company="A", score=3, posted_at=old),
            posting(2, company="B", score=2, posted_at=new),
            posting(3, company="C", score=2, posted_at=old, preferred=True),
            posting(4, company="D", score=2, posted_at=new, preferred=True),
        ],
        None,
    )
    assert queue(client) == [4, 2, 3, 1]


def candidates(client, *companies, searched=False):
    return client.post("/api/candidates", json={"companies": list(companies), "searched": searched}).json()["added"]


def due_boards(client, feed="lever"):
    return [c["board"] for c in client.get("/api/candidates/due", params={"feed": feed}).json()]


def set_profile(client, **changes):
    return client.put("/api/profile", json=client.get("/api/profile").json() | changes).json()


def test_a_company_with_a_match_becomes_a_source(client):
    assert set_profile(client, industries=[" Space ", "space", ""])["industries"] == ["space"]
    acme, zeta, orbit, dead = ({"feed": "lever", "board": b} for b in ("Acme", "zeta", "orbit", "dead"))
    assert candidates(client, acme | {"name": "Acme Inc."}, zeta, orbit | {"industry": "space"}, dead, zeta | {"board": "ZETA"}) == 4
    assert candidates(client, acme, zeta | {"name": "Zeta"}, searched=True) == 0
    totals = client.get("/api/candidates").json()
    assert (totals["known"], totals["unchecked"], totals["added"]) == (4, 4, 0) and totals["last_search_at"]
    assert due_boards(client)[0] == "orbit" and due_boards(client, "ashby") == []

    ids = {c["board"]: c["id"] for c in client.get("/api/candidates/due?feed=lever").json()}

    def check(board, **result):
        return client.post(f"/api/candidates/{ids[board]}/checked", json={"url": f"https://jobs.lever.co/{board}"} | result).json()["source"]

    assert check("Acme", matches=2, name="acme")["name"] == "Acme Inc."
    assert check("ZETA", matches=0) is None
    assert check("dead", gone=True) is None
    assert check("orbit", matches=0)["name"] == "Orbit"
    assert due_boards(client) == []
    acme, orbit = client.get("/api/sources").json()
    assert (acme["imported"], acme["reader"], acme["board"], acme["industry"], orbit["industry"]) == (True, "finder", "Acme", None, "space")

    # One without a match is looked at again after a month. One that the user removed doesn't come back.
    client.delete(f"/api/sources/{acme['id']}")
    with store.pool.connection() as conn:
        conn.execute("UPDATE candidates SET checked_at = now() - interval '31 days'")
    assert due_boards(client) == ["ZETA"]


def test_only_the_industries_someone_likes_are_favored(client):
    """The finder's list marks some companies, but that means nothing until the person picks the industry."""
    candidates(client, {"feed": "lever", "board": "plain"}, {"feed": "lever", "board": "orbit", "industry": "space"})
    assert due_boards(client) == ["plain", "orbit"]
    set_profile(client, industries=["space"])
    assert due_boards(client) == ["orbit", "plain"]
    set_profile(client, industries=["healthcare"])
    [orbit] = [c for c in client.get("/api/candidates/due?feed=lever").json() if c["board"] == "orbit"]
    body = {"url": "https://jobs.lever.co/orbit", "matches": 0}
    assert client.post(f"/api/candidates/{orbit['id']}/checked", json=body).json() == {"source": None}
    # It was just looked at, but not for the titles that are wanted now.
    assert due_boards(client) == ["plain"]
    set_profile(client, job_titles=["Nurse"])
    assert sorted(due_boards(client)) == ["orbit", "plain"]
    set_profile(client, find_companies=False)
    assert due_boards(client) == []


def test_nothing_is_searched_before_the_set_up(client):
    new_source(client)
    candidates(client, {"feed": "lever", "board": "zeta"})
    with store.pool.connection() as conn:
        conn.execute("DELETE FROM document_versions WHERE name = 'relevant-jobs'")
    assert (due(client, "finder"), due_boards(client)) == ([], [])
    documents.save("relevant-jobs", "# Nursing")
    assert (due(client, "finder"), due_boards(client)) == (["Acme"], ["zeta"])


def test_a_known_source_only_gains_the_industry(client):
    source = new_source(client)
    client.put(f"/api/sources/{source['id']}/reader", json={"url": source["url"], "feed": "lever", "board": "acme"})
    candidates(client, {"feed": "lever", "board": "ACME", "industry": "defense"})
    [candidate] = client.get("/api/candidates/due?feed=lever").json()
    result = client.post(f"/api/candidates/{candidate['id']}/checked", json={"url": "https://jobs.lever.co/ACME", "matches": 1}).json()
    assert result == {"source": None}
    [source] = client.get("/api/sources").json()
    assert (source["industry"], source["imported"]) == ("defense", False)
    assert client.patch(f"/api/sources/{source['id']}", json={"industry": ""}).json()["industry"] is None


def imported(client, name="acme"):
    candidates(client, {"feed": "lever", "board": name})
    [candidate] = client.get("/api/candidates/due?feed=lever").json()
    return client.post(f"/api/candidates/{candidate['id']}/checked", json={"url": f"https://jobs.lever.co/{name}", "matches": 1}).json()["source"]


def test_imported_sites_keep_only_what_matters(client):
    source = store.get_source(imported(client)["id"])
    postings = [
        posting(1, posted_at=datetime.now(UTC)),
        posting(2, posted_at=datetime.now(UTC) - timedelta(days=40)),
        posting(3, description=None, rejection="Not a software title"),
        posting(4, rejection="Outside the US"),
        posting(5),
    ]
    counts = store.save_postings(postings, source, complete=True, listed=5)
    assert (counts["added"], counts["skipped"]) == (3, 2)
    assert client.get("/api/sources").json()[0]["listed"] == 5
    # A saved job that gets old, or stops fitting, is still updated.
    old = [posting(1, posted_at=datetime.now(UTC) - timedelta(days=40)), posting(5, description=None, rejection="Pays too little")]
    counts = store.save_postings(old, source, complete=True)
    assert (counts["updated"], counts["closed"], queue(client)) == (2, 1, [1])


def test_postings_that_were_not_opened_again_stay_open(client):
    source = new_source(client)
    store.save_postings([posting(1), posting(2)], source, complete=True)
    path = f"/api/sources/{source['id']}"
    assert {j["url"][-1]: (j["status"], j["open"]) for j in client.get(path + "/jobs").json()} == {"1": ("new", True), "2": ("new", True)}
    body = {"postings": [], "complete": True, "still_open": [posting(1).url]}
    assert client.post(path + "/postings", json=body).json()["closed"] == 1
    assert queue(client) == [1]
    client.post(path + "/postings", json=body | {"still_open": [posting(2).url]})
    assert queue(client) == [2]


def test_imported_sites_are_read_less_often_and_pause_when_gone(client):
    source = imported(client)
    path = f"/api/sources/{source['id']}"
    client.post(path + "/checked", json={})
    for hours, names in ((7, []), (25, ["Acme"])):
        with store.pool.connection() as conn:
            conn.execute("UPDATE sources SET last_checked_at = now() - make_interval(hours => %s)", (hours,))
        assert due(client, "finder") == names
    client.post(path + "/checked", json={"error": "No such board", "gone": True})
    assert client.get("/api/sources").json()[0]["enabled"] is False
