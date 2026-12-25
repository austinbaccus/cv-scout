"""The cases in shared/cases, which every version of CV Scout has to pass. The Mac app's tests read the same file."""

import json
from pathlib import Path

from resume_maker import checks, document, layout

CASES = json.loads((Path(__file__).parents[2] / "shared" / "cases" / "resumes.json").read_text())


def test_every_line_needs_backing():
    source = document.read(CASES["experience"])
    for case in CASES["checked"]:
        assert checks.check(case["content"], source)[1] == case["problems"]
        assert checks.more_to_tell(case["content"], source) == case["more_to_tell"]


def test_pages_are_as_full():
    for case in CASES["pages"]:
        assert layout.make(case["resume"])[1] == case["fill"], case["name"]
