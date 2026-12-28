import base64
import hashlib

import pytest

from cv_scout import config, links, steps, store
from test_api import posting
from test_mcp import call, rpc

PDF = base64.b64encode(b"%PDF-1.7 test").decode()
RESUME = {
    "experience": [{"entry": "Acme", "bullets": [{"text": "Did it.", "sources": ["Did it, really."]}]}],
    "skills": [{"group": "Languages", "items": ["Go"]}],
}
ANSWER = {"question": "Are you a U.S. citizen?", "answer": "Yes", "source": "application-answers"}
MISSING = {"question": "Notice period?", "required": True}


def accepted(n=1, **changes):
    store.save_postings([posting(n, **changes)], None)
    job = next(j for j in store.list_jobs("all", limit=200)["items"] if j["url"].endswith(f"/{n}"))
    return store.judge_job(job["id"], True, "agent", "Fits", 2)["id"]


def progress(job_id):
    return store.get_job(job_id)["progress"]


def make_resume(client, job_id):
    assert not call(client, "save_resume", job_id=job_id, resume=RESUME)[1]
    [request] = [r for r in client.get("/api/resume-requests").json() if r["job_id"] == job_id]
    assert client.post(f"/api/resume-requests/{request['id']}/result", json={"pdf": PDF, "page_fill": 90}).status_code == 204


def prepare(client, job_id, **changes):
    body = {"form_url": "https://acme.com/apply", "answers": [ANSWER]} | changes
    result, error, text = call(client, "save_prepared_application", job_id=job_id, **body)
    assert not error, text
    return result


def approve(client, *drafts):
    return client.post("/api/drafts/approve", json={"drafts": [{"job_id": d["job_id"], "version": d["version"]} for d in drafts]})


def approved(client, n=1):
    job_id = accepted(n)
    make_resume(client, job_id)
    assert approve(client, prepare(client, job_id)).status_code == 200
    return job_id


def needing(client, step):
    return [j["id"] for j in call(client, "list_jobs_needing", step=step)[0]["items"]]


def test_rating(client):
    first, second = accepted(1), accepted(2)
    assert store.get_job(first)["fit"] == 0
    assert needing(client, "rate") == [second, first]
    assert call(client, "rate_job", job_id=first, fit=4, reason="Wants Rust")[0]["fit"] == 4
    assert needing(client, "rate") == [second]
    assert client.put(f"/api/jobs/{second}/fit", json={"fit": 2}).json()["fit_by"] == "user"
    assert call(client, "rate_job", job_id=second, fit=5, reason="No")[1]
    assert client.put(f"/api/jobs/{second}/fit", json={"fit": 6}).status_code == 422
    listed = lambda **q: [j["id"] for j in client.get("/api/jobs", params=q).json()["items"]]  # noqa: E731
    assert listed(sort="fit") == [second, first] and listed(sort="-fit") == [first, second]
    assert listed(min_fit=3) == [first] and listed(max_fit=0) == []


def test_jobs_to_review_are_rated_and_keep_their_rating(client):
    store.save_postings([posting(1, company="Beta"), posting(2, company="Zeta")], None)
    ids = {j["url"][-1]: j["id"] for j in client.get("/api/jobs", params={"status": "new"}).json()["items"]}
    liked, unrated = ids["1"], ids["2"]
    already_accepted = accepted(3)
    assert needing(client, "rate")[0] == already_accepted and set(needing(client, "rate")) == {already_accepted, liked, unrated}
    call(client, "rate_job", job_id=liked, fit=1, reason="Wants 10 years")
    listed = lambda **q: [j["id"] for j in client.get("/api/jobs", params={"status": "new"} | q).json()["items"]]  # noqa: E731
    assert listed(sort="fit") == [unrated, liked] and listed(sort="-fit") == [liked, unrated]
    assert listed(max_fit=0) == [unrated] and listed(min_fit=1) == [liked]
    # Reading the posting again, or moving the job to another list, keeps its rating.
    store.save_postings([posting(1, company="Beta", description="New text")], None)
    for status in ("rejected", "accepted"):
        client.patch(f"/api/jobs/{liked}", json={"status": status})
        assert listed(status=status, min_fit=1, max_fit=1) == [liked]
    assert client.post("/api/applications", json={"job_id": liked}).json()["fit"] == 1


def test_an_agent_gets_the_resume_file_through_mcp(client):
    job_id = accepted()
    ask = lambda: rpc(client, "tools/call", {"name": "get_resume_file", "arguments": {"job_id": job_id}})  # noqa: E731
    assert ask()["isError"]
    call(client, "save_resume", job_id=job_id, resume=RESUME)
    assert ask()["isError"]
    [request] = client.get("/api/resume-requests").json()
    client.post(f"/api/resume-requests/{request['id']}/result", json={"pdf": PDF, "page_fill": 90})
    result = ask()
    about, file = result["content"]
    pdf = base64.b64decode(file["resource"]["blob"])
    assert pdf == b"%PDF-1.7 test" and file["resource"]["mimeType"] == "application/pdf"
    assert "Name: Sam-Doe-Resume-Acme.pdf" in about["text"] and hashlib.sha256(pdf).hexdigest() in about["text"]
    assert "structuredContent" not in result
    # A resume that the user sent back isn't handed out.
    steps.send_back_resume(job_id, "Shorter")
    assert ask()["isError"]


def test_a_job_goes_from_accepted_to_sent(client):
    job_id = accepted()
    assert progress(job_id) == "needs_resume" and needing(client, "resume") == [job_id]
    assert call(client, "save_prepared_application", job_id=job_id, form_url="https://a.com", answers=[ANSWER])[1]

    call(client, "save_resume", job_id=job_id, resume=RESUME)
    assert progress(job_id) == "making_resume" and needing(client, "resume") == []
    [request] = client.get("/api/resume-requests").json()
    client.post(f"/api/resume-requests/{request['id']}/result", json={"problems": ["Too long"]})
    assert progress(job_id) == "resume_problem"
    assert call(client, "list_jobs_needing", step="resume")[0]["items"][0]["resume_problems"] == ["Too long"]
    make_resume(client, job_id)
    status = call(client, "check_resume", job_id=job_id)[0]
    assert (status["state"], status["page_fill"]) == ("ready", 90)
    assert status["download"].startswith("http://localhost:8080/api/resumes/")
    download = client.get(status["download"])
    assert download.content == b"%PDF-1.7 test" and download.headers["content-disposition"].startswith("attachment")

    assert progress(job_id) == "resume_ready" and needing(client, "prepare") == [job_id]
    draft = prepare(client, job_id)
    assert progress(job_id) == "to_approve" and needing(client, "submit") == []
    assert call(client, "start_submission", job_id=job_id)[1]
    assert approve(client, draft).json() == {"approved": 1}
    assert progress(job_id) == "approved" and needing(client, "submit") == [job_id]

    started = call(client, "start_submission", job_id=job_id)[0]
    assert started["answers"] == [ANSWER] and started["resume_download"].endswith("/Sam-Doe-Resume-Acme.pdf?download=true")
    assert progress(job_id) == "sending" and call(client, "start_submission", job_id=job_id)[1]
    result = call(client, "finish_submission", job_id=job_id, result="sent", note="Thanks for applying")[0]
    assert result["progress"] == "applied"
    [application] = client.get("/api/applications").json()
    assert application["resume"] == status["file"] and "Thanks for applying" in application["notes"]
    assert client.get("/api/drafts").json() == [] and client.get("/api/jobs").json()["total"] == 0

    # Undoing it never leaves an approval behind.
    client.delete(f"/api/applications/{application['id']}")
    assert progress(job_id) == "to_approve"


def test_agents_have_no_way_to_approve(client):
    assert not [t["name"] for t in rpc(client, "tools/list")["tools"] if "approve" in t["name"]]


def test_the_user_answers_what_is_missing(client):
    job_id = accepted()
    make_resume(client, job_id)
    optional = {"question": "Pronouns?", "required": False}
    draft = prepare(client, job_id, missing=[MISSING, optional])
    assert progress(job_id) == "needs_you" and approve(client, draft).status_code == 409
    path = f"/api/drafts/{job_id}"
    body = {"version": draft["version"], "answers": {"Notice period?": "", "Pronouns?": ""}}
    draft = client.patch(path, json=body).json()
    assert [m["question"] for m in draft["missing"]] == ["Notice period?"]
    assert client.patch(path, json=body).status_code == 409
    draft = client.patch(path, json={"version": draft["version"], "answers": {"Notice period?": "None", ANSWER["question"]: "Yes, I am"}}).json()
    assert draft["state"] == "ready"
    assert [(a["answer"], a["source"]) for a in draft["answers"]] == [("Yes, I am", "user"), ("None", "user")]
    assert {a["question"] for a in call(client, "get_saved_answers")[0]} == {"Notice period?", ANSWER["question"]}
    # Preparing it again keeps the user's words.
    again = prepare(client, job_id, missing=[MISSING])
    assert again["missing"] == [] and [a["answer"] for a in again["answers"]] == ["Yes, I am", "None"]


def test_an_approval_covers_only_what_was_shown(client):
    job_id = accepted()
    make_resume(client, job_id)
    old = prepare(client, job_id)
    new = prepare(client, job_id, answers=[ANSWER | {"answer": "Of course"}])
    assert approve(client, old).status_code == 409
    assert approve(client, new).status_code == 200
    make_resume(client, job_id)
    assert progress(job_id) == "to_approve" and approve(client, new).status_code == 409
    newest = client.get("/api/drafts").json()[0]
    assert approve(client, newest).status_code == 200
    client.post(f"/api/jobs/{job_id}/resume/send-back", json={"feedback": "Mention MCP"})
    assert progress(job_id) == "needs_resume" and call(client, "start_submission", job_id=job_id)[1]
    assert call(client, "list_jobs_needing", step="resume")[0]["items"][0]["resume_feedback"] == "Mention MCP"


def test_a_job_needs_no_decision_or_rating_to_be_sent(client):
    store.save_postings([posting(1)], None)
    [job_id] = needing(client, "resume")
    make_resume(client, job_id)
    job = store.get_job(job_id)
    assert (job["status"], job["decided_by"], job["fit"]) == ("accepted", None, 0) and store.list_jobs("new")["total"] == 0
    draft = prepare(client, job_id)
    assert call(client, "start_submission", job_id=job_id)[1]
    assert approve(client, draft).status_code == 200 and needing(client, "submit") == [job_id]


def test_resumes_are_made_for_the_best_fit_first(client):
    store.save_postings([posting(n, company=f"Company {n}") for n in range(1, 9)] + [posting(n, company="Big") for n in range(11, 17)], None)
    ids = {int(j["url"].split("/")[-1]): j["id"] for j in store.list_jobs("all")["items"]}
    for n, fit in ((1, 3), (2, 5), (3, 2), (4, 4), (5, 1), (6, 5), (7, 4)):
        store.rate_job(ids[n], fit, "agent", "x")
    store.judge_job(ids[5], True, "user")
    store.judge_job(ids[2], True, "agent", "Fits", 4)
    store.judge_job(ids[6], False, "user")
    assert needing(client, "resume") == [ids[n] for n in (5, 2, 7, 4, 1, 16, 15, 14, 13, 12, 8)]
    assert call(client, "save_resume", job_id=ids[6], resume=RESUME)[1]
    call(client, "save_resume", job_id=ids[3], resume=RESUME)
    [request] = client.get("/api/resume-requests").json()
    client.post(f"/api/resume-requests/{request['id']}/result", json={"problems": ["Too long"]})
    assert needing(client, "resume")[0] == ids[3]


def test_a_batch_is_approved_whole_or_not_at_all(client):
    jobs = [accepted(1), accepted(2)]
    for job_id in jobs:
        make_resume(client, job_id)
    first, second = (prepare(client, job_id) for job_id in jobs)
    assert approve(client, first, second | {"version": 9}).status_code == 409
    assert [progress(j) for j in jobs] == ["to_approve", "to_approve"]
    assert approve(client, first, second).json() == {"approved": 2}
    assert client.post(f"/api/drafts/{jobs[0]}/unapprove").json()["state"] == "ready"
    client.patch(f"/api/jobs/{jobs[1]}", json={"status": "rejected"})
    assert needing(client, "submit") == [] and call(client, "start_submission", job_id=jobs[1])[1]


def test_an_unknown_result_is_never_sent_again_by_an_agent(client):
    job_id = approved(client)
    call(client, "start_submission", job_id=job_id)
    call(client, "finish_submission", job_id=job_id, result="unknown", note="The page went blank")
    assert progress(job_id) == "check_sent" and needing(client, "submit") == []
    for tool, arguments in (
        ("start_submission", {}),
        ("save_resume", {"resume": RESUME}),
        ("save_prepared_application", {"form_url": "https://a.com", "answers": [ANSWER]}),
        ("finish_submission", {"result": "sent", "note": "x"}),
    ):
        assert call(client, tool, job_id=job_id, **arguments)[1], tool
    assert len(client.get("/api/drafts").json()) == 1
    assert client.post(f"/api/drafts/{job_id}/settle", json={"sent": False}).status_code == 204
    assert progress(job_id) == "to_approve"


def test_a_run_that_stopped_halfway_has_to_be_checked(client):
    job_id = approved(client)
    call(client, "start_submission", job_id=job_id)
    with store.pool.connection() as conn:
        conn.execute("UPDATE drafts SET started_at = now() - interval '31 minutes'")
    assert progress(job_id) == "check_sent"
    client.post(f"/api/drafts/{job_id}/settle", json={"sent": True})
    assert progress(job_id) == "applied" and len(client.get("/api/applications").json()) == 1


def test_an_application_that_could_not_be_sent_comes_back(client):
    first, second, third = approved(client, 1), approved(client, 2), approved(client, 3)
    for job_id in (first, second, third):
        call(client, "start_submission", job_id=job_id)
    call(client, "finish_submission", job_id=first, result="not_sent", note="New question", missing=[MISSING])
    call(client, "finish_submission", job_id=second, result="not_sent", note="A CAPTCHA", blocker_kind="anti_ai")
    call(client, "finish_submission", job_id=third, result="not_sent", note="The site was down")
    assert [progress(j) for j in (first, second, third)] == ["needs_you", "needs_you", "to_approve"]
    draft = steps.get_draft(second)
    assert (draft["blocker"], draft["blocker_kind"]) == ("A CAPTCHA", "anti_ai")
    assert store.list_applications("all") == []
    assert client.delete(f"/api/drafts/{second}").status_code == 204
    assert progress(second) == "resume_ready"


def test_applying_by_hand_while_an_agent_sends(client):
    job_id = approved(client)
    call(client, "start_submission", job_id=job_id)
    client.post("/api/applications", json={"job_id": job_id})
    assert not call(client, "finish_submission", job_id=job_id, result="sent", note="Thanks")[1]
    assert len(client.get("/api/applications").json()) == 1


def test_applications_at_the_same_company_are_counted(client):
    approved(client, 1)
    second = accepted(2, company="ACME")
    accepted(3, company="Beta")
    counts = {j["id"]: j["others_at_company"] for j in steps.jobs_needing("resume")["items"]}
    assert counts[second] == 1 and sum(counts.values()) == 1


def test_an_unwritable_resume_folder_is_reported(client, monkeypatch, tmp_path):
    (tmp_path / "file").write_text("")
    monkeypatch.setattr(config, "RESUMES_DIR", tmp_path / "file")
    job_id = accepted()
    make_resume(client, job_id)
    assert progress(job_id) == "resume_problem"
    assert "can't write" in call(client, "check_resume", job_id=job_id)[0]["problems"][0]


@pytest.mark.parametrize("body", [{}, {"pdf": PDF, "problems": ["x"]}, {"pdf": "%%%"}, {"pdf": base64.b64encode(b"<html>").decode()}])
def test_bad_resume_results_are_refused(client, body):
    job_id = accepted()
    call(client, "save_resume", job_id=job_id, resume=RESUME)
    [request] = client.get("/api/resume-requests").json()
    assert client.post(f"/api/resume-requests/{request['id']}/result", json=body).status_code == 409
    assert progress(job_id) == "making_resume"


def test_jobs_sort_and_filter_by_progress(client):
    first, second = accepted(1), accepted(2)
    make_resume(client, first)
    listed = lambda **q: [j["id"] for j in client.get("/api/jobs", params=q).json()["items"]]  # noqa: E731
    assert listed(sort="progress") == [second, first] and listed(sort="-progress") == [first, second]
    assert listed(progress="resume_ready") == [first]
    assert client.get("/api/jobs?progress=x").status_code == 409


def test_private_repositories_are_never_linked(client, monkeypatch):
    asked = []

    def status(url):
        asked.append(url)
        if "down" in url:
            raise links.URLError("no network")
        return 200 if "/open" in url else 404

    monkeypatch.setattr(links, "_seen", {})
    monkeypatch.setattr(links, "_status", status)
    job_id = accepted()
    make_resume(client, job_id)
    save = lambda text: call(client, "save_prepared_application", job_id=job_id, form_url="https://a.com", answers=[ANSWER | {"answer": text}])  # noqa: E731
    _, error, text = save("https://github.com/me/open, https://github.com/me/secret, and github.com/me/down.")
    assert error and "me/secret, me/down" in text and "me/open" not in text
    assert not save("https://github.com/me/open.git, my profile https://github.com/me, and Secret, which is private")[1]
    assert asked == ["https://github.com/me/open", "https://github.com/me/secret", "https://github.com/me/down"]
    public = lambda url: client.get("/api/links/public", params={"url": url}).json()["public"]  # noqa: E731
    assert public("https://github.com/me/open") and public("https://example.com/x") and not public("https://github.com/me/secret")
