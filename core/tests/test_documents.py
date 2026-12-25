"""The person's own documents: written and changed through the server, and kept per installation."""

import pytest
from conftest import EXPERIENCE
from test_mcp import call

from career_blops import config, db, documents
from career_blops.db import pool


def empty():
    with pool.connection() as conn:
        conn.execute("DELETE FROM document_versions")


def test_an_agent_changes_one_passage_and_can_go_back(client):
    first = call(client, "list_document_versions", name="experience")[0][0]["version"]
    change = {"name": "experience", "old_text": "20 patients", "new_text": "25 patients", "note": "Corrected the number"}
    assert call(client, "edit_document", **change)[0]["name"] == "experience"
    assert "25 patients" in client.get("/api/documents/experience").json()["text"]
    versions = call(client, "list_document_versions", name="experience")[0]
    assert len(versions) == 2 and versions[0]["note"] == "Corrected the number"
    assert "20 patients" in call(client, "read_document", name="experience", version=first)[2]
    # The passage is gone now, and one that's there more than once is unclear.
    for old, problem in (("20 patients", "isn't in the document"), ("Acme", None), ("|", "times"), ("", "isn't in")):
        if problem:
            _, error, text = call(client, "edit_document", name="experience", old_text=old, new_text="x", note="")
            assert error and problem in text


@pytest.mark.parametrize("name", ["job-fit", "architecture", "../README"])
def test_shared_documents_cannot_be_changed(client, name):
    _, error, text = call(client, "save_document", name=name, text="x", note="")
    assert error and "Only these documents" in text


def test_an_experience_the_resume_maker_cannot_read_is_refused(client):
    for text, problem in (
        (EXPERIENCE.replace("## Skills", "## Talents"), 'no "## Skills" section'),
        (EXPERIENCE.replace("| Phone |", "| Mobile |"), "Phone"),
        ("", "empty"),
    ):
        _, error, answer = call(client, "save_document", name="experience", text=text, note="")
        assert error and problem in answer
    assert documents.read("experience") == EXPERIENCE


def test_a_new_installation_says_what_is_missing(client):
    assert client.get("/api/set-up").json() == {"missing": []}
    empty()
    assert client.get("/api/set-up").json() == {"missing": ["experience", "application-answers", "relevant-jobs"]}
    assert "experience" not in call(client, "list_documents")[0]
    _, error, text = call(client, "read_document", name="experience")
    assert error and "set-up" in text
    assert client.get("/api/documents/experience").status_code == 404
    call(client, "save_document", name="experience", text=EXPERIENCE, note="First version")
    assert client.get("/api/set-up").json() == {"missing": ["application-answers", "relevant-jobs"]}


def test_a_new_installation_starts_without_anyone_elses_details(client):
    with pool.connection() as conn:
        conn.execute("DROP SCHEMA public CASCADE")
        conn.execute("CREATE SCHEMA public")
    pool.check()
    db.migrate()
    assert client.get("/api/set-up").json()["missing"] == list(documents.PERSONAL)
    profile = client.get("/api/profile").json()
    assert (profile["preferred_places"], profile["industries"], profile["job_titles"]) == ([], [], [])
    assert client.get("/api/sources").json() == []


def test_an_agent_changes_the_profile(client):
    saved = call(client, "save_profile", changes={"job_titles": [" Dental  Hygienist", ""], "pay_min": 60_000})[0]
    assert (saved["job_titles"], saved["pay_min"], saved["pay_max"]) == (["Dental Hygienist"], 60_000, 500_000)
    _, error, text = call(client, "save_profile", changes={"pay_min": 900_000})
    assert error and "highest pay" in text


def test_an_agent_builds_the_pool_of_sites(client):
    site = {"url": "https://www.stlukesonline.org/careers", "name": "St. Luke's", "industry": "Healthcare"}
    source = call(client, "add_source", **site)[0]
    assert source["industry"] == "healthcare" and source["enabled"]
    assert call(client, "change_source", source_id=source["id"], enabled=False)[0]["enabled"] is False
    assert call(client, "change_source", source_id=source["id"], industry="hospitals")[0]["industry"] == "hospitals"


def test_the_templates_have_the_layout_that_is_asked_for():
    template = (config.DOCS_DIR / "experience-template.md").read_text()
    assert documents._experience_problems(template) == []
