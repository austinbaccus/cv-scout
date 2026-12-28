"""Everything in one file: made in one installation, and imported in another."""

import io
import json
import zipfile

import pytest

from cv_scout import config, data_file, db, documents, store
from cv_scout.db import pool

TABLES = (
    "sources, jobs, applications, application_events, resumes, resume_screenings, drafts, saved_answers, candidates, candidate_searches,"
    " document_versions, profile"
).split(", ")
JOB = {"url": "https://example.com/jobs/1", "title": "Nurse\twith tab", "company": "Acme \\N Käse\nCo"}


def contents():
    with pool.connection() as conn:
        return {t: sorted(map(repr, conn.execute(f"SELECT * FROM {t}").fetchall())) for t in TABLES}


def load(client, data):
    return client.post("/api/data-file", content=data)


def changed(data, name, change):
    """The same file with one entry changed. None takes the entry out."""
    out = io.BytesIO()
    with zipfile.ZipFile(io.BytesIO(data)) as old, zipfile.ZipFile(out, "w") as new:
        for entry in old.namelist():
            text = change(old.read(entry)) if entry == name else old.read(entry)
            if text is not None:
                new.writestr(entry, text)
    return out.getvalue()


def about(**changes):
    return lambda text: json.dumps(json.loads(text) | changes)


@pytest.fixture(autouse=True)
def resumes(tmp_path, monkeypatch):
    monkeypatch.setattr(config, "RESUMES_DIR", tmp_path / "resumes")
    return tmp_path / "resumes"


@pytest.fixture
def exported(client, resumes):
    """An installation with a bit of everything. Returns its file and its tables."""
    (resumes / "acme").mkdir(parents=True)
    (resumes / "acme" / "Resume.pdf").write_bytes(b"%PDF mine")
    client.post("/api/sources", json={"url": "https://boards.greenhouse.io/acme"})
    job = client.post("/api/jobs", json=JOB).json()["id"]
    client.post("/api/applications", json={"job_id": job, "resume": "acme/Resume.pdf", "notes": "Called"})
    other = client.post("/api/jobs", json={"url": "https://example.com/jobs/2", "title": "Cook", "company": "Diner"}).json()["id"]
    with pool.connection() as conn:
        conn.execute("INSERT INTO saved_answers (job_id, question, answer) VALUES (%s, 'Why?', 'Because')", (job,))
        conn.execute("INSERT INTO candidates (feed, board) VALUES ('lever', 'acme')")
        conn.execute("INSERT INTO resumes (job_id, content) VALUES (%s, '{\"a\": \"\\\\n\"}')", (other,))
        conn.execute("INSERT INTO resume_screenings (resume_id, verdict, reasons) SELECT id, 'interview', '{Fits}' FROM resumes")
        conn.execute("INSERT INTO drafts (job_id, form_url, state) VALUES (%s, 'https://example.com', 'ready')", (other,))
    before = contents()
    answer = client.get("/api/data-file")
    assert answer.status_code == 200 and ".cvscout" in answer.headers["content-disposition"]
    return answer.content, before


@pytest.fixture
def emptied(exported, resumes):
    """The file and tables, with the installation made new again."""
    with pool.connection() as conn:
        conn.execute(f"TRUNCATE {', '.join(TABLES)} RESTART IDENTITY")
        conn.execute("INSERT INTO profile DEFAULT VALUES")
    (resumes / "acme" / "Resume.pdf").unlink()
    return exported


def test_everything_moves_to_a_new_installation(client, emptied, resumes):
    data, before = emptied
    # Often enough for the database to remember these queries, which mustn't break when the tables are made again.
    for _ in range(8):
        client.get("/api/jobs"), client.get("/api/stats"), client.get("/api/sources"), client.get("/api/profile")
    look = client.post("/api/data-file/look", content=data).json()
    assert look["here"] == {"applications": 0, "jobs": 0, "sources": 0}
    assert {k: look["file"][k] for k in ("applications", "jobs", "sources", "resumes")} == {
        "applications": 1, "jobs": 2, "sources": 1, "resumes": 1,
    }  # fmt: skip
    assert load(client, data).status_code == 204
    assert contents() == before
    assert (resumes / "acme" / "Resume.pdf").read_bytes() == b"%PDF mine"
    assert [p.name for p in resumes.iterdir()] == ["acme"]
    for _ in range(20):
        for path in ("jobs", "stats", "sources", "profile", "applications"):
            assert client.get(f"/api/{path}").status_code == 200
    # New records get numbers that aren't taken.
    assert client.post("/api/jobs", json=JOB | {"url": "https://example.com/jobs/3", "title": "New"}).status_code == 201


def test_a_file_from_when_the_app_was_called_career_blops_still_works(client, emptied):
    data, before = emptied
    assert load(client, changed(data, "about.json", about(format="career-blops-data"))).status_code == 204
    assert contents() == before


def test_importing_replaces_what_was_there(client, exported):
    data, before = exported
    client.post("/api/jobs", json=JOB | {"url": "https://example.com/jobs/9", "title": "Extra"})
    assert load(client, data).status_code == 204
    assert contents() == before


def test_an_approval_does_not_travel(client, exported):
    with pool.connection() as conn:
        conn.execute("UPDATE drafts SET state = 'approved', approved_at = now()")
    assert load(client, client.get("/api/data-file").content).status_code == 204
    with pool.connection() as conn:
        assert conn.execute("SELECT state, version, approved_at FROM drafts").fetchone() == {
            "state": "ready", "version": 2, "approved_at": None,
        }  # fmt: skip


def test_a_file_from_an_older_version_gets_the_later_migrations(client, exported):
    data, before = exported
    # As if it was made before 0012, which added a column to saved_answers, before 0014, which added resume_screenings, and
    # before 0015, which added a column to drafts.
    old = json.loads(zipfile.ZipFile(io.BytesIO(data)).read("about.json"))
    names = [n for n in old["migrations"] if n < "0012"]
    tables = old["tables"] | {"saved_answers": [c for c in old["tables"]["saved_answers"] if c != "company"]}
    tables["drafts"] = [c for c in tables["drafts"] if c != "blocker_kind"]
    data = changed(data, "about.json", about(migrations=names, tables=tables))
    before["resume_screenings"] = []
    for table in ("saved_answers", "drafts"):
        data = changed(data, f"tables/{table}", lambda text: b"\t".join(text.rstrip(b"\n").split(b"\t")[:-1]) + b"\n")
    assert load(client, data).status_code == 204
    assert contents() == before
    with pool.connection() as conn:
        assert conn.execute("SELECT count(*) AS n FROM schema_migrations").fetchone()["n"] == len(db.migrations())


@pytest.mark.parametrize(
    "name, change, problem",
    [
        ("about.json", about(format="other"), "isn't a file"),
        ("about.json", lambda _: None, "isn't a file"),
        ("about.json", about(version=2), "newer version"),
        ("about.json", about(migrations=["9999_later.sql"]), "newer version"),
        ("about.json", about(migrations=["0002_separate_finder.sql"]), "damaged"),
        ("about.json", about(tables={}), "damaged"),
        ("tables/jobs", lambda _: None, "damaged"),
        ("tables/jobs", lambda text: text[:40], "damaged"),
        ("tables/jobs", lambda _: b"", "damaged"),
    ],
)
def test_a_bad_file_changes_nothing(client, exported, resumes, name, change, problem):
    data, before = exported
    (resumes / "acme" / "Resume.pdf").write_bytes(b"%PDF newer")
    answer = load(client, changed(data, name, change))
    assert answer.status_code == 409 and problem in answer.json()["detail"]
    assert contents() == before
    assert (resumes / "acme" / "Resume.pdf").read_bytes() == b"%PDF newer"
    assert [p.name for p in resumes.iterdir()] == ["acme"]


def test_a_file_that_is_no_export_is_refused(client):
    for path in ("/api/data-file", "/api/data-file/look"):
        assert client.post(path, content=b"hello").status_code == 409


def test_a_resume_cannot_be_written_elsewhere(client, exported, tmp_path):
    data, before = exported
    out = io.BytesIO(data)
    with zipfile.ZipFile(out, "a") as file:
        file.writestr("resumes/../../evil.pdf", "x")
    assert load(client, out.getvalue()).status_code == 409
    assert not list(tmp_path.rglob("evil.pdf")) and contents() == before


def test_work_from_before_an_import_is_refused(client, exported):
    data, _ = exported
    source = client.get("/api/sources/due", params={"reader": "finder"}).json()[0]
    resume = client.get("/api/resume-requests").json()[0]
    assert load(client, data).status_code == 204
    found = {"postings": [], "complete": True}
    paths = {f"/api/sources/{source['id']}/postings": found, f"/api/resume-requests/{resume['id']}/result": {"problems": ["x"]}}
    for path, body in paths.items():
        assert client.post(path, json=body, headers={"X-Data-Id": source["data_id"]}).status_code == 409
    # Handed out again, it goes through.
    now = client.get("/api/sources/due", params={"reader": "finder"}).json()[0]["data_id"]
    for path, body in paths.items():
        assert client.post(path, json=body, headers={"X-Data-Id": now}).status_code < 300


def test_a_new_installation_can_be_exported_too(client, resumes):
    with pool.connection() as conn:
        conn.execute("TRUNCATE document_versions")
    data = client.get("/api/data-file").content
    assert load(client, data).status_code == 204
    assert documents.missing() == list(documents.PERSONAL)
    assert not resumes.exists()


def test_agents_have_no_tool_for_it(client):
    names = {tool["name"] for tool in client.get("/api/mcp/tools").json()}
    assert not [n for n in names if "import" in n or "export" in n]
    assert store.get_profile() and data_file.data_id
