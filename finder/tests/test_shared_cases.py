"""The cases in shared/cases, which every version of CV Scout has to pass. The Mac app's tests read the same files."""

import json
from pathlib import Path

from finder import feeds, filters

CASES = Path(__file__).parents[2] / "shared" / "cases"


def test_judgments():
    cases = json.loads((CASES / "filter.json").read_text())
    for case in cases["judged"]:
        profile = cases["settings"] | case.get("settings", {})
        title, place, workplace = case["title"], case.get("location"), case.get("workplace")
        judged = (
            filters.rejection(title, place, workplace, case.get("pay_max"), profile, case.get("description")),
            filters.is_preferred(place, workplace, profile),
            filters.score(title, case.get("industry") in profile["industries"], profile),
        )
        assert judged == (case.get("rejection"), case["preferred"], case["score"]), case


def test_postings():
    cases = json.loads((CASES / "postings.json").read_text())
    for case in cases["text"]:
        assert feeds.to_text(case["html"]) == case["text"]
    for case in cases["pay"]:
        assert feeds.pay_from_text(case["text"]) == (tuple(case["range"]) if case["range"] else None)
    for case in cases["board"]:
        assert feeds.find_board(case["text"]) == (tuple(case["board"]) if case["board"] else None)
