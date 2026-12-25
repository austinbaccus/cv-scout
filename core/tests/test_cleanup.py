import pytest

from career_blops import config, steps, store
from career_blops.db import pool
from test_steps import accepted, approved, make_resume


def change(sql, *values):
    with pool.connection() as conn:
        conn.execute(sql, values)


def close(job_id, days):
    change("UPDATE jobs SET closed_at = now() - make_interval(days => %s), description = 'Text' WHERE id = %s", days, job_id)


def resume(job_id):
    return steps.resume_for_job(job_id)["file"]


def exists(file):
    return (config.RESUMES_DIR / file).is_file()


def clear(client):
    response = client.post("/api/clean-up")
    assert response.status_code == 200, response.text
    return response.json()


def test_a_replaced_resume_is_cleared_and_the_newest_stays(client):
    job_id = accepted()
    make_resume(client, job_id)
    old = resume(job_id)
    # A new version that isn't finished doesn't replace anything yet.
    steps.send_back_resume(job_id, "Shorter")
    assert client.get("/api/clean-up").json()["old_resumes"]["count"] == 0
    make_resume(client, job_id)
    new = resume(job_id)
    counted = client.get("/api/clean-up").json()["old_resumes"]
    assert counted == {"count": 1, "bytes": (config.RESUMES_DIR / old).stat().st_size}
    assert clear(client)["resumes"] == 1
    assert not (config.RESUMES_DIR / old).parent.exists()
    assert exists(new) and store.get_job(job_id)["progress"] == "resume_ready"
    assert clear(client) == {"resumes": 0, "resumes_bytes": 0, "descriptions": 0}


def test_jobs_that_are_over_lose_their_files_but_stay_known(client):
    over, recent, open_job = accepted(1), accepted(2), accepted(3)
    for job_id in (over, recent, open_job):
        make_resume(client, job_id)
    files = {job_id: resume(job_id) for job_id in (over, recent, open_job)}
    close(over, 31)
    close(recent, 29)
    change("UPDATE jobs SET description = 'Text', last_seen_at = now() - interval '90 days' WHERE id = %s", open_job)
    assert client.get("/api/clean-up").json()["old_descriptions"]["count"] == 1
    cleared = clear(client)
    assert (cleared["resumes"], cleared["descriptions"]) == (1, 1)
    assert [exists(files[j]) for j in (over, recent, open_job)] == [False, True, True]
    assert [store.get_job(j)["description"] for j in (over, recent, open_job)] == [None, "Text", "Text"]
    assert store.known_urls([store.get_job(over)["url"]])


def test_a_rejected_job_counts_once_its_site_stops_listing_it(client):
    job_id = accepted()
    store.judge_job(job_id, False, "user")
    change("UPDATE jobs SET description = 'Text' WHERE id = %s", job_id)
    assert clear(client)["descriptions"] == 0
    change("UPDATE jobs SET last_seen_at = now() - interval '31 days' WHERE id = %s", job_id)
    assert clear(client)["descriptions"] == 1


def test_what_was_sent_is_kept(client):
    job_id = accepted()
    make_resume(client, job_id)
    sent = resume(job_id)
    make_resume(client, job_id)
    store.add_application(job_id, resume=sent)
    close(job_id, 400)
    # A newer resume replaced the sent one, but the sent one is part of the application.
    assert clear(client) == {"resumes": 0, "resumes_bytes": 0, "descriptions": 0}
    assert exists(sent) and store.get_job(job_id)["description"] == "Text"


@pytest.mark.parametrize("state", ["sending", "unknown"])
def test_an_application_that_may_have_been_sent_is_kept(client, state):
    job_id = approved(client)
    change("UPDATE drafts SET state = %s, started_at = now() WHERE job_id = %s", state, job_id)
    close(job_id, 400)
    assert clear(client) == {"resumes": 0, "resumes_bytes": 0, "descriptions": 0}


def test_other_files_in_the_folder_are_left_alone(client):
    job_id = accepted()
    make_resume(client, job_id)
    folder = (config.RESUMES_DIR / resume(job_id)).parent
    (folder / "notes.txt").write_text("Mine")
    own = config.RESUMES_DIR / "My-Resume.pdf"
    own.write_bytes(b"%PDF")
    close(job_id, 31)
    assert clear(client)["resumes"] == 1
    assert own.is_file() and [p.name for p in folder.iterdir()] == ["notes.txt"]


def test_a_file_that_is_already_gone_is_no_problem(client):
    job_id = accepted()
    make_resume(client, job_id)
    (config.RESUMES_DIR / resume(job_id)).unlink()
    close(job_id, 31)
    assert clear(client)["resumes"] == 0
    assert steps.resume_for_job(job_id) is None


def test_records_stay_when_a_file_cannot_be_deleted(client, monkeypatch):
    job_id = accepted()
    make_resume(client, job_id)
    close(job_id, 31)

    def refuse(self, missing_ok=False):
        raise PermissionError(13, "Permission denied")

    monkeypatch.setattr("pathlib.Path.unlink", refuse)
    response = client.post("/api/clean-up")
    assert response.status_code == 409 and "Permission denied" in response.json()["detail"]
    assert exists(resume(job_id)) and store.get_job(job_id)["description"] == "Text"


def test_agents_have_no_tool_for_it(client):
    names = [t["name"] for t in client.get("/api/mcp/tools").json()]
    assert names and not [n for n in names if "clean" in n or "clear" in n]
