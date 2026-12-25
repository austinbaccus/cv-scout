"""Tests run against a real PostgreSQL. Point TEST_DATABASE_URL at an empty database: its tables are wiped."""

import os
import tempfile

TEST_URL = os.getenv("TEST_DATABASE_URL", "postgresql://cv_scout:cv_scout@localhost:5432/cv_scout_test")
os.environ["DATABASE_URL"] = TEST_URL
os.environ["RESUMES_DIR"] = tempfile.mkdtemp()

import psycopg
import pytest
from fastapi.testclient import TestClient

from cv_scout.app import app
from cv_scout.db import pool


EXPERIENCE = """# Sam Doe

## Contact

| Field | Value |
|---|---|
| Name | Sam Doe |
| Email | sam@example.com |
| Phone | (555) 010-0000 |
| Location | Reno, NV |

## Professional experience

### Acme: Nurse (2020 – 2024)

- Cared for 20 patients a day.

## Education and university work

## Projects

## Skills
"""
DOCUMENTS = {
    "experience": EXPERIENCE,
    "application-answers": "# Standard answers\n",
    "relevant-jobs": "# What counts as a relevant job\n",
}


@pytest.fixture(scope="session")
def client():
    if not psycopg.conninfo.conninfo_to_dict(TEST_URL)["dbname"].endswith("_test"):
        pytest.exit("TEST_DATABASE_URL must name a database that ends in _test, because its tables are wiped")
    with TestClient(app, base_url="http://localhost:8080") as c:
        yield c


@pytest.fixture(autouse=True)
def clean(request):
    if "client" not in request.fixturenames:
        yield
        return
    request.getfixturevalue("client")
    with pool.connection() as conn:
        conn.execute("TRUNCATE sources, jobs, applications, application_events, resumes, drafts, saved_answers, candidates, candidate_searches, document_versions RESTART IDENTITY CASCADE")
        conn.execute("DELETE FROM profile")
        conn.execute("INSERT INTO profile DEFAULT VALUES")
        for name, text in DOCUMENTS.items():
            conn.execute("INSERT INTO document_versions (name, text) VALUES (%s, %s)", (name, text))
    yield
