"""The cases in shared/cases, which every version of CV Scout has to pass. The Mac app's tests read the same files."""

import asyncio
import io
import json

import pytest

from cv_scout import config, links, store
from cv_scout.mcp_server import mcp
from cv_scout.postings import clean_url, kind_from_url, name_from_url

CASES = config.ROOT / "shared" / "cases"


def cases(file, group):
    return json.loads((CASES / file).read_text())[group]


@pytest.mark.parametrize("case", cases("addresses.json", "clean"), ids=lambda c: c["given"])
def test_clean_url(case):
    if case["cleaned"] is None:
        with pytest.raises(ValueError):
            clean_url(case["given"])
    else:
        assert clean_url(case["given"]) == case["cleaned"]


def test_names_and_kinds():
    for case in cases("addresses.json", "name"):
        assert name_from_url(case["url"]) == case["name"]
    for case in cases("addresses.json", "kind"):
        assert kind_from_url(case["url"]) == case["kind"]


def test_fingerprints():
    for case in cases("fingerprints.json", "fingerprint"):
        assert store.fingerprint(case["company"], case["title"], case["location"]) == case["fingerprint"]


def test_stages():
    for case in cases("stages.json", "change"):
        change = (case["stage"], case["outcome"], case["new_stage"], case["new_outcome"])
        if case["result"] is None:
            with pytest.raises(store.Invalid):
                store.next_state(*change)
        else:
            assert list(store.next_state(*change)) == case["result"]


def test_repositories():
    for case in cases("repositories.json", "found"):
        assert links.repos_in(case["text"]) == case["repositories"]


@pytest.mark.parametrize("file", ["portable.cvscout", "mac.cvscout", "windows.cvscout"])
def test_a_file_from_every_app_can_be_imported(client, monkeypatch, tmp_path, file):
    """portable.cvscout was exported from here. The others are what the native apps exported after importing it."""
    monkeypatch.setattr(config, "RESUMES_DIR", tmp_path)
    assert client.post("/api/data-file", content=io.BytesIO((CASES / file).read_bytes())).status_code == 204
    job = next(j for j in store.list_jobs("all")["items"] if j["url"].endswith("/1"))
    assert store.get_job(job["id"])["description"] == "Tab\there\nand \\backslash\\ and 日本"
    assert (job["progress"], job["fit"], job["posted_at"].isoformat()) == ("to_approve", 4, "2026-12-01T10:20:30.123456+00:00")
    [draft] = client.get("/api/drafts").json()
    assert [(a["answer"], a["source"]) for a in draft["answers"]] == [("Yes", "application-answers"), ("None", "user")]
    assert (tmp_path / draft["resume"]).read_bytes() == b"%PDF-1.7 example"
    [application] = client.get("/api/applications").json()
    assert (application["stage"], len(application["events"])) == ("phone_screen", 2)
    profile = store.get_profile()
    assert profile["job_titles"] == ["Nurse", 'Käse, "quoted" \\ slash']
    assert (profile["notes"], profile["workplaces"]) == ("Line one\nLine\ttwo \\N", ["remote", "hybrid"])
    # New records get numbers that aren't taken.
    assert client.post("/api/sources", json={"url": "https://new.example.com"}).status_code == 201


# The native apps also screen resumes and use accounts on job sites, so they have more tools, and say more about these.
DIFFERENT = {"get_instructions", "list_jobs_needing"}


def test_the_native_apps_tell_agents_the_same():
    """After changing a tool here, change it in shared/mcp.json too."""
    there = {tool["name"]: tool for tool in json.loads((CASES.parent / "mcp.json").read_text())["tools"]}
    here = {tool.name: tool.model_dump(mode="json", by_alias=True, exclude_none=True) for tool in asyncio.run(mcp.list_tools())}
    assert there.keys() - here.keys() == {"get_resume_to_screen", "save_screening", "get_site_account", "save_site_account"}
    for name, tool in here.items():
        assert there[name] == tool or name in DIFFERENT
