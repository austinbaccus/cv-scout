import re
import shutil

from cv_scout import config
from cv_scout.mcp_server import OLD_NAME

# Fields, results and browser tools that the instructions mention.
NOT_TOOLS = {"resume_problems", 
    "job_titles", "pay_min", "pay_max", "desired_salary", "years_min", "years_max", "preferred_places", "anywhere_in_us",
    "find_companies",
    "source_id", "last_read_at", "resume_feedback", "others_at_company", "page_fill", "apply_url", "form_url", "not_sent",
    "resume_download", "browser_navigate",
    "phone_screen", "no_interview", "no_offer",
}

HEADERS = {"Accept": "application/json, text/event-stream", "Content-Type": "application/json"}


def rpc(client, method, params=None):
    response = client.post("/mcp", json={"jsonrpc": "2.0", "id": 1, "method": method, "params": params or {}}, headers=HEADERS)
    assert response.status_code == 200, response.text
    return response.json()["result"]


def call(client, tool, **arguments):
    result = rpc(client, "tools/call", {"name": tool, "arguments": arguments})
    text = "".join(c["text"] for c in result["content"])
    return result.get("structuredContent", {}).get("result", result.get("structuredContent")), result.get("isError", False), text


def test_an_agent_can_find_and_judge_a_job(client):
    client.post("/api/sources", json={"url": "https://www.ford.com/jobs"})
    client.put("/api/sources/1/reader", json={"url": "https://www.ford.com/jobs"})
    [source], *_ = call(client, "list_sources_to_browse")
    job = {"url": "https://www.ford.com/jobs/1", "title": "AI Engineer", "company": "Ford", "location": "Remote, US", "description": "Agents"}
    counts, *_ = call(client, "save_jobs", jobs=[job], source_id=source["id"])
    assert counts["to_review"] == 1
    call(client, "finish_source", source_id=source["id"])
    assert call(client, "list_sources_to_browse")[0] == []
    assert call(client, "find_known_urls", urls=[job["url"] + "?utm_source=x", "https://a.com/2"])[0] == [job["url"] + "?utm_source=x"]

    assert call(client, "get_job", job_id=1)[0]["description"] == "Agents"
    _, error, text = call(client, "judge_job", job_id=1, accept=True, reason="Fits")
    assert error and "rank" in text
    judged, *_ = call(client, "judge_job", job_id=1, accept=True, reason="Fits", rank=1)
    assert judged["status"] == "accepted"
    assert client.get("/api/jobs").json()["items"][0]["reason"] == "Fits"


def test_an_agent_starts_the_finder_and_follows_it(client):
    client.post("/api/sources", json={"url": "https://jobs.lever.co/acme"})
    client.post("/api/sources", json={"url": "https://www.ford.com/jobs"})
    client.put("/api/sources/1/reader", json={"url": "https://jobs.lever.co/acme", "feed": "lever", "board": "acme"})
    client.put("/api/sources/2/reader", json={"url": "https://www.ford.com/jobs"})
    client.post("/api/sources/1/checked", json={})
    call(client, "finish_source", source_id=2)
    progress = call(client, "finder_progress")[0]
    assert (progress["waiting"], progress["problems"]) == (0, [])
    assert progress["last_read_at"]

    assert call(client, "start_finder")[0]["waiting"] == 1
    assert call(client, "list_sources_to_browse")[0] == []
    client.post("/api/sources/1/checked", json={"error": "Down"})
    assert call(client, "finder_progress")[0]["problems"] == [{"name": "Acme", "problem": "Down"}]


def test_bad_input_comes_back_as_a_readable_error(client):
    _, error, text = call(client, "save_jobs", jobs=[{"url": "javascript:x", "title": "T", "company": "C"}])
    assert error and "Not a web address" in text
    _, error, text = call(client, "read_document", name="../README")
    assert error and "relevant-jobs" in text


def test_documents_are_readable(client):
    names = call(client, "list_documents")[0]
    assert {"relevant-jobs", "experience", "application-answers"} <= set(names)
    assert "What counts as a relevant job" in call(client, "read_document", name="relevant-jobs")[2]


def test_agents_find_an_application_by_its_company_title_or_notes(client):
    jobs = [{"url": f"https://x.com/{n}", "title": "Data Engineer", "company": c} for n, c in enumerate(["Acme Robotics", "100% Co"])]
    call(client, "save_jobs", jobs=jobs)
    ids = {j["company"]: j["id"] for j in call(client, "list_jobs")[0]["items"]}
    for job in ids.values():
        call(client, "record_application", job_id=job, notes="Sent by an agent.")

    def found(query, state="all"):
        return [a["company"] for a in call(client, "list_applications", state=state, query=query)[0]]

    assert found("engineer ACME") == ["Acme Robotics"] and found("100%") == ["100% Co"]
    assert found("Email 20") == [] and len(found("")) == 2
    application = next(a for a in call(client, "list_applications", query="acme")[0])
    notes = application["notes"] + "\nEmail 2026-03-14: Turned down."
    call(client, "update_application", application_id=application["id"], outcome="no_interview", notes=notes)
    assert found("Email 20") == ["Acme Robotics"] and found("acme", "active") == []


def test_every_tool_is_listed(client):
    assert len(rpc(client, "tools/list")["tools"]) >= 17


COMMANDS = ["set-up", "find-jobs", "rate-jobs", "make-resumes", "prepare-applications", "submit-applications", "check-email"]


def test_agents_get_every_command_from_the_server(client):
    assert [c["name"] for c in client.get("/api/commands").json()] == COMMANDS
    prompts = {p["name"] for p in rpc(client, "prompts/list")["prompts"]}
    tools = {t["name"] for t in rpc(client, "tools/list")["tools"]}
    for name in COMMANDS:
        text = call(client, "get_instructions", command=name)[2]
        assert text.startswith(OLD_NAME + "# ") and "SKILL" not in text and ".mcp.json" not in text
        # Every tool the instructions name has to exist.
        named = set(re.findall(r"`([a-z]+(?:_[a-z]+)+)\(?", text)) - NOT_TOOLS
        assert named <= tools, named - tools
        assert f"cv-{name}" in prompts
        assert rpc(client, "prompts/get", {"name": f"cv-{name}"})["messages"][0]["content"]["text"] == text
    for name in ("/rate-jobs", "/cv-rate-jobs"):
        assert call(client, "get_instructions", command=name)[2].startswith(OLD_NAME + "# Rate")
    _, error, text = call(client, "get_instructions", command="../README")
    assert error and "rate-jobs" in text


def test_claude_code_gets_each_command_as_a_skill(client):
    for name in COMMANDS:
        answer = client.get(f"/api/commands/cv-{name}.md")
        assert answer.headers["content-type"].startswith("text/markdown")
        assert answer.text.startswith(f'---\nname: cv-{name}\ndescription: "CV Scout: ')
        assert f'get_instructions("{name}")' in answer.text
    assert client.get("/api/commands/cv-nothing.md").status_code == 404


def test_connecting_claude_code_adds_the_slash_commands(client, monkeypatch, tmp_path):
    skills = tmp_path / "skills"

    def prompts(agent="claude-code/2.1.358 (cli)", address="localhost"):
        monkeypatch.setitem(client.headers, "User-Agent", agent)
        monkeypatch.setattr(client._transport, "client", (address, 50000))
        return len(rpc(client, "prompts/list")["prompts"])

    # Nothing is written unless the app says where. The prompts stay, so there is always something in the menu.
    monkeypatch.setattr(config, "CLAUDE_DIR", None)
    assert prompts() == len(COMMANDS)
    monkeypatch.setattr(config, "CLAUDE_DIR", tmp_path / "missing")
    assert prompts() == len(COMMANDS) and not (tmp_path / "missing").exists()

    monkeypatch.setattr(config, "CLAUDE_DIR", tmp_path)
    assert prompts(address="192.168.1.30") == len(COMMANDS) and not skills.exists()
    # Claude Desktop connects through mcp-remote, which calls itself this.
    assert prompts("node") == len(COMMANDS) and skills.exists()
    # Not every program asks for the prompts.
    shutil.rmtree(skills)
    rpc(client, "tools/list")
    assert skills.exists()
    # They replace the prompts, which would show next to them with the server's name in front.
    assert prompts() == 0
    assert {f.parent.name for f in skills.glob("*/SKILL.md")} == {f"cv-{name}" for name in COMMANDS}

    (skills / "cv-find-jobs" / "SKILL.md").write_text("My own")
    assert prompts() == 0
    assert (skills / "cv-find-jobs" / "SKILL.md").read_text() == "My own"
    # One from before email was blocked is brought up to date.
    file = skills / "cv-check-email" / "SKILL.md"
    new = file.read_text()
    assert '\ndisallowed-tools: "mcp__*mail*__*send*, ' in new
    file.write_text("".join(line for line in new.splitlines(True) if not line.startswith("disallowed-tools")))
    assert prompts() == 0 and file.read_text() == new
