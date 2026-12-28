import base64
import io
import json
import re
from copy import deepcopy

import httpx
import pytest
from pypdf import PdfReader

from resume_maker import checks, document
from resume_maker.__main__ import make, run_once

EXPERIENCE = """# Experience

## Rules for using this document

1. Never invent anything.

## Contact

| Field | Value |
|---|---|
| Name | Sam Doe |
| Email | sam@example.com (for all resumes) |
| Phone | (555) 010-0000 |
| Location | Reno, NV |
| GitHub | https://github.com/samdoe |

## Professional experience

### Acme: Software Engineer (May 2022 – January 2025)

Reno, NV. Worked on the billing team.

**Backend**
- Led the move of 1.4M accounts to **PostgreSQL** in 3 months.
- Helped cut response time from 30 seconds to 3 with a Go service.
- Won an award in 2024. **[CONFIRM Q1]**
- Run workers on K3s with GPT-4o and OAuth 2.1.

**Technologies:** Go, PostgreSQL, AWS ECS

### Beta: Intern (2021 – 2022)

- Wrote test tools in Python for two teams.

## Education and university work

### State University: B.S. Computer Science (2018 – 2022)

GPA 3.5.

## Projects

### Games

**Chess \\*bot\\*** (https://github.com/samdoe/chess)
- Plays chess with PyTorch.

**Notes**
- A notes app in React.

## How the user works with AI

- Uses Claude daily for everything.

## Skills

| Group | Skills |
|---|---|
| Languages | Python, Go, C# |
| Cloud | AWS (ECS), Kubernetes (K3s), Docker |
"""

LED = "Led the move of 1.4M accounts to PostgreSQL in 3 months."
CUT = "Helped cut response time from 30 seconds to 3 with a Go service."
GOOD = {
    "summary": {"text": "Engineer from the billing team at Acme.", "sources": ["Worked on the billing team."]},
    "experience": [
        {
            "entry": "Acme",
            "bullets": [
                {"text": "Led the move of 1.4 million accounts to PostgreSQL in three months.", "sources": [LED]},
                {"text": "Helped cut response time from 30 seconds to 3.", "sources": [CUT]},
            ],
        }
    ],
    "projects": [{"entry": "Chess *bot*", "bullets": [{"text": "Plays chess with PyTorch.", "sources": ["Plays chess with PyTorch."]}]}],
    "skills": [{"group": "Languages", "items": ["Go", "C#"]}, {"group": "Cloud", "items": ["Kubernetes (K3s)"]}],
}


def with_lines(count):
    """GOOD with this many lines under Acme."""
    content = deepcopy(GOOD)
    bullets = content["experience"][0]["bullets"]
    content["experience"][0]["bullets"] = (bullets * count)[:count]
    return content


FULL = with_lines(34)


def last_line(pdf):
    """How far down the page the text goes, in inches."""
    [page] = PdfReader(io.BytesIO(base64.b64decode(pdf))).pages
    heights = []
    page.extract_text(visitor_text=lambda text, cm, tm, *_: text.strip() and heights.append(tm[5] * cm[3] + cm[5]))
    return 11 - min(heights) / 72


def test_a_good_resume_becomes_a_readable_page():
    result = make(FULL, EXPERIENCE)
    assert result["problems"] == []
    assert 95 <= result["page_fill"] <= 100
    # The bottom margin starts at 10.45 inches, and the text ends right above it.
    assert 10.2 < last_line(result["pdf"]) < 10.5
    [page] = PdfReader(io.BytesIO(base64.b64decode(result["pdf"]))).pages
    text = page.extract_text()
    for part in ("Sam Doe", "sam@example.com", "Acme", "Software Engineer", "May 2022 – January 2025", "GPA 3.5", "github.com/samdoe/chess"):
        assert part in text
    assert "for all resumes" not in text


def problems_with(text, source=CUT, entry="Acme"):
    content = deepcopy(GOOD)
    content["experience"] = [{"entry": entry, "bullets": [{"text": text, "sources": [source]}]}]
    return " ".join(checks.check(content, document.read(EXPERIENCE))[1])


@pytest.mark.parametrize(
    "text, source, problem",
    [
        ("Cut response time from 30 seconds to 2.", CUT, "number 2 "),
        ("Moved 14M accounts to PostgreSQL.", LED, "number 14,000,000"),
        ("Led work that cut response time.", CUT, '"led"'),
        ("Helped cut response time with Rust.", CUT, "Rust"),
        ("Helped cut response time with docker.", CUT, "Docker"),
        ("Helped cut response time with GPT-5.", CUT, "GPT-5"),
        ("Helped cut response time.", "Cut response time all alone, really.", "word for word"),
        ("Wrote test tools in Python.", "Wrote test tools in Python for two teams.", "word for word"),
        ("Won an award in 2024.", "Won an award in 2024. [CONFIRM Q1]", "confirm"),
        ("Helped cut response time.", "Helped", "word for word"),
        (" ", CUT, "empty"),
    ],
)
def test_claims_without_backing_are_refused(text, source, problem):
    assert problem in problems_with(text, source)


@pytest.mark.parametrize(
    "text, source",
    [
        ("Helped cut response time from 30 seconds to 3 with a Go service on AWS.", CUT),
        ("Run workers on Kubernetes with GPT-4o and OAuth 2.1.", "Run workers on K3s with GPT-4o and OAuth 2.1."),
    ],
)
def test_fair_rewording_is_allowed(text, source):
    assert problems_with(text, source) == ""


def test_unknown_entries_and_skills_are_refused():
    assert "Acme; Beta" in problems_with("Built it.", entry="Gamma")
    content = deepcopy(GOOD)
    content["skills"][0]["items"] = ["Go", "Haskell"]
    content["summary"] = {"text": "Uses Claude daily.", "sources": ["Uses Claude daily for everything."]}
    problems = " ".join(checks.check(content, document.read(EXPERIENCE))[1])
    assert "Haskell" in problems and "word for word" in problems


def test_more_than_a_page_is_refused():
    content = deepcopy(GOOD)
    content["experience"][0]["bullets"] *= 40
    result = make(content, EXPERIENCE)
    assert "Shorten" in result["problems"][-1] and result["page_fill"] > 100 and "pdf" not in result


def test_a_page_with_room_left_is_refused():
    result = make(GOOD, EXPERIENCE)
    assert "more lines" in result["problems"][-1] and result["page_fill"] < 60 and "pdf" not in result
    # Adding as many lines as it says there is room for fills the page.
    room = int(result["problems"][-1].split("about ")[1].split()[0])
    assert make(with_lines(2 + room), EXPERIENCE)["problems"] == []


def test_text_never_runs_as_typst():
    content = deepcopy(FULL)
    content["skills"][0]["group"] = '#read("/etc/passwd") *x* $y$'
    result = make(content, EXPERIENCE)
    assert '#read("/etc/passwd")' in PdfReader(io.BytesIO(base64.b64decode(result["pdf"]))).pages[0].extract_text()


def test_a_document_without_a_section_is_reported():
    assert "The user has to fix this" in make(GOOD, EXPERIENCE.replace("## Projects", "## Stuff"))["problems"][0]


@pytest.mark.parametrize(
    "title",
    ["B.S. Computer Science", "BSN", "MBA", "Associate degree in Accounting", "Bachelor of Arts", "High school diploma", "Certificate in Welding", "Ph.D. History"],
)
def test_any_kind_of_education_counts(title):
    doc = document.read(EXPERIENCE.replace("B.S. Computer Science", title))
    assert [e.title for e in doc.education] == [title]


@pytest.mark.parametrize("title", ["Teaching Assistant", "Associate Editor", "Master Scheduler"])
def test_a_job_at_a_school_is_not_a_degree(title):
    doc = document.read(EXPERIENCE.replace("B.S. Computer Science", title))
    assert doc.education == [] and "State University" in [e.name for e in doc.jobs]


def test_a_resume_works_without_any_education():
    without = EXPERIENCE.replace("### State University: B.S. Computer Science (2018 – 2022)\n\nGPA 3.5.\n", "")
    result = make(FULL, without)
    assert not [p for p in result["problems"] if "page" not in p]


def test_a_short_history_may_leave_the_page_partly_empty():
    """Once every line of the document is used, there is nothing to fill the page with."""
    text = re.sub(r"\n\*\*Notes\*\*.*?\n\n", "\n\n", EXPERIENCE, flags=re.S).replace("- Run workers on K3s with GPT-4o and OAuth 2.1.\n", "")
    assert "It fills only" in make(GOOD, text)["problems"][0]
    content = deepcopy(GOOD)
    line = "Wrote test tools in Python for two teams."
    content["experience"].append({"entry": "Beta", "bullets": [{"text": line, "sources": [line]}]})
    result = make(content, text)
    assert result["problems"] == [] and result["page_fill"] < 95 and result["pdf"]


def test_a_document_backs_its_own_lines():
    """Every line, copied unchanged, has to pass, apart from one that still waits to be confirmed."""
    doc = document.read(EXPERIENCE)
    lines = [(entry, line) for entry in [*doc.jobs, *doc.projects] for line in re.findall(r"^- (.+)$", entry.text, flags=re.M)]
    assert len(lines) == 7
    for entry, line in lines:
        problems = checks.check_line("x", {"text": document.plain(line), "sources": [document.plain(line)]}, f"{document.heading(entry)}\n{entry.text}", doc)
        assert bool(problems) == ("[CONFIRM" in line), problems


def test_it_hands_results_to_the_core_and_survives_bad_input():
    posted = {}

    def core(request):
        if request.url.path == "/api/resume-requests":
            return httpx.Response(200, json=[{"id": 1, "content": FULL}, {"id": 2, "content": {}}, {"id": 3, "content": FULL}])
        if request.url.path == "/api/documents/experience":
            return httpx.Response(200, json={"text": EXPERIENCE})
        if request.url.path == "/api/links/public":
            return httpx.Response(200, json={"public": False})
        posted[request.url.path.split("/")[3]] = json.loads(request.content)
        return httpx.Response(409 if "/1/" in request.url.path else 204)

    assert run_once(httpx.Client(transport=httpx.MockTransport(core), base_url="http://core")) == 3
    assert posted["1"]["pdf"] and posted["3"]["pdf"]
    assert "failed" in posted["2"]["problems"][0]
    text = PdfReader(io.BytesIO(base64.b64decode(posted["3"]["pdf"]))).pages[0].extract_text()
    assert "Chess" in text and "samdoe/chess" not in text  # Private, so it's named without its link.
