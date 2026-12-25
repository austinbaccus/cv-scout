"""The person's profile as one file, to import somewhere else."""

import pytest
from conftest import DOCUMENTS, EXPERIENCE
from test_mcp import call

from cv_scout import documents, steps, store
from cv_scout.db import pool

ALL = ["experience", "form_answers", "job_preferences"]


def load(client, file, parts=ALL):
    return client.post("/api/profile-file", json={"file": file, "parts": parts})


def add_answer(question, company, at="2026-12-01T00:00:00Z"):
    with pool.connection() as conn:
        conn.execute(
            "INSERT INTO saved_answers (question, answer, company, at) VALUES (%s, 'Yes', %s, %s)", (question, company, at)
        )


@pytest.fixture
def exported(client):
    """A profile with something in every part. The installation is then emptied, like a new one."""
    client.put("/api/profile", json=client.get("/api/profile").json() | {"job_titles": ["Nurse"], "pay_min": 60_000, "notes": "Käse"})
    add_answer("Can you lift 50 lbs?", None)
    add_answer("Why here?", "Acme", "2026-12-02T00:00:00Z")
    file = client.get("/api/profile-file").json()
    with pool.connection() as conn:
        conn.execute("TRUNCATE document_versions, saved_answers")
        conn.execute("DELETE FROM profile")
        conn.execute("INSERT INTO profile DEFAULT VALUES")
    return file


def test_a_profile_moves_to_a_new_installation(client, exported):
    assert load(client, exported).status_code == 204
    assert {name: documents.read(name) for name in documents.PERSONAL} == DOCUMENTS
    profile = client.get("/api/profile").json()
    assert (profile["job_titles"], profile["pay_min"], profile["notes"]) == (["Nurse"], 60_000, "Käse")
    # An agent has to see which company an answer was for, although that job isn't here.
    assert [(a["question"], a["company"]) for a in call(client, "get_saved_answers")[0]] == [
        ("Why here?", "Acme"),
        ("Can you lift 50 lbs?", None),
    ]
    again = client.get("/api/profile-file").json()
    assert again | {"exported_at": None} == exported | {"exported_at": None}


def test_a_file_from_when_the_app_was_called_career_blops_still_works(client, exported):
    assert load(client, exported | {"format": "career-blops-profile"}).status_code == 204
    assert documents.read("experience") == DOCUMENTS["experience"]


def test_importing_twice_changes_nothing(client, exported):
    for _ in range(2):
        assert load(client, exported).status_code == 204
    assert len(documents.versions("experience")) == 1
    assert len(steps.saved_answers()) == 2


def test_only_the_chosen_parts_are_imported(client, exported):
    assert load(client, exported, ["experience"]).status_code == 204
    assert documents.missing() == ["application-answers", "relevant-jobs"]
    assert store.get_profile()["job_titles"] == [] and steps.saved_answers() == []


def test_new_preferences_make_the_finder_read_its_sites_again(client, exported):
    source = client.post("/api/sources", json={"url": "https://boards.greenhouse.io/acme"}).json()
    with pool.connection() as conn:
        conn.execute("UPDATE sources SET reader = 'finder', check_requested = false")
    load(client, exported, ["experience", "form_answers"])
    assert not store.get_source(source["id"])["check_requested"]
    load(client, exported, ["job_preferences"])
    assert store.get_source(source["id"])["check_requested"]


def test_an_older_file_keeps_the_settings_it_does_not_have(client, exported):
    del exported["job_preferences"]["settings"]["notes"]
    client.put("/api/profile", json=client.get("/api/profile").json() | {"notes": "No nights"})
    assert load(client, exported).status_code == 204
    profile = store.get_profile()
    assert (profile["notes"], profile["job_titles"]) == ("No nights", ["Nurse"])


@pytest.mark.parametrize(
    "change, problem",
    [
        ({"format": "other"}, "isn't a profile"),
        ({"version": 2}, "newer version"),
        ({"form_answers": None}, "form answers"),
        ({"experience": EXPERIENCE.replace("## Skills", "## Talents")}, 'no "## Skills" section'),
        ({"experience": EXPERIENCE + "\0"}, "characters"),
        ({"experience": 5}, "mistake in experience"),
        ({"job_preferences": {"document": "x", "settings": {"pay_min": "lots"}}}, "mistake in pay_min"),
        ({"job_preferences": {"document": "x", "settings": {"pay_min": 900_000}}}, "highest pay"),
        ({"job_preferences": {"document": " "}}, "empty"),
    ],
)
def test_a_bad_file_changes_nothing(client, exported, change, problem):
    before = store.get_profile()
    answer = load(client, exported | change)
    assert answer.status_code == 409 and problem in answer.json()["detail"]
    assert documents.missing() == list(documents.PERSONAL)
    assert store.get_profile() == before and steps.saved_answers() == []


def test_a_new_installation_exports_only_what_there_is(client):
    with pool.connection() as conn:
        conn.execute("DELETE FROM document_versions")
    file = client.get("/api/profile-file").json()
    assert "experience" not in file and "form_answers" not in file
    assert file["job_preferences"]["document"] is None
    assert load(client, file, ["job_preferences"]).status_code == 204
    assert documents.missing() == list(documents.PERSONAL)
