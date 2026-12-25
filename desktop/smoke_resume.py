"""Has a running, empty app make one resume, as an agent would. Used by smoke_test.sh.

Usage: python smoke_resume.py http://127.0.0.1:8080
"""

import json
import sys
import time
import urllib.request

SITE = sys.argv[1]
WORK = "Cared for 20 patients a day."
EXPERIENCE = f"""# Sam Doe

## Contact

| Field | Value |
|---|---|
| Name | Sam Doe |
| Email | sam@example.com |
| Phone | (555) 010-0000 |
| Location | Reno, NV |

## Professional experience

### Acme: Nurse (2020 – 2024)

- {WORK}

## Education and university work

## Projects

## Skills

| Group | Skills |
|---|---|
| Care | Triage |
"""
RESUME = {
    "summary": {"text": WORK, "sources": [WORK]},
    "experience": [{"entry": "Acme", "bullets": [{"text": WORK, "sources": [WORK]}]}],
    "skills": [{"group": "Care", "items": ["Triage"]}],
}


def post(path: str, body: dict) -> dict:
    headers = {"Content-Type": "application/json", "Accept": "application/json, text/event-stream"}
    with urllib.request.urlopen(urllib.request.Request(SITE + path, json.dumps(body).encode(), headers), timeout=20) as answer:
        return json.load(answer)


def tool(name: str, /, **arguments) -> dict:
    call = {"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {"name": name, "arguments": arguments}}
    result = post("/mcp", call)["result"]
    if result.get("isError"):
        raise SystemExit(f"{name}: {result['content']}")
    return result["structuredContent"]


tool("save_document", name="experience", text=EXPERIENCE, note="Smoke test")
job = post("/api/jobs", {"url": "https://example.com/jobs/1", "title": "Nurse", "company": "Acme"})["id"]
tool("save_resume", job_id=job, resume=RESUME)
for _ in range(60):
    status = tool("check_resume", job_id=job)
    if status["state"] != "waiting":
        break
    time.sleep(1)
if status["page_fill"] is None:
    raise SystemExit(f"No resume was made: {status}")
print(f"Resume {status['state']}, {status['page_fill']}% of the page. {status['problems']}")
