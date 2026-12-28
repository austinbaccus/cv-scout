"""Checks that every line of a resume is backed by the experience document.

This catches what code can catch: a quote that isn't there, and numbers, names and claims of leading that the quote or
entry doesn't have. It can't tell whether a sentence is a fair summary, so the agent and the user still read the result.
"""

import re

from .document import Document, Entry, heading, plain

_SCALES = {"k": 1e3, "thousand": 1e3, "m": 1e6, "million": 1e6, "b": 1e9, "billion": 1e9}
_WORDS = {w: str(n) for n, w in enumerate("one two three four five six seven eight nine ten eleven twelve".split(), 1)}
_NUMBER = re.compile(r"(?<![\w.])(\d[\d,]*(?:\.\d+)?)\s?(k|m|b|thousand|million|billion)?\b", re.I)
# Names with a digit in them, such as GPT-4o, K3s and YOLOv8n.
_NAME_WITH_DIGIT = re.compile(r"\b[A-Za-z][A-Za-z.+#-]*\d(?:[\w.-]*\w)?")
# Capitals inside a word, or a capital at its start.
_NAME = re.compile(r"(?<![\w.])(?:[A-Z][\w+#]*|[a-z]+[A-Z][\w+#]*|\.NET)(?:[.-][A-Za-z][\w+#]*)*")
# Words that make a claim bigger. They need the same claim in the source.
_CLAIMS = {
    "led": r"\bled\b|\blead\b", "lead": r"\bled\b|\blead\b", "leading": r"\bled\b|\blead\b", "sole": r"\bsole\b",
    "solely": r"\bsole\b", "single-handedly": r"\bsole\b", "managed": r"\bmanag", "mentored": r"\bmentor",
    "spearheaded": r"\bled\b|\blead\b", "headed": r"\bled\b|\blead\b", "directed": r"\bdirect", "expert": r"\bexpert",
    "award-winning": r"\baward", "first": r"\bfirst\b", "best": r"\bbest\b", "largest": r"\blargest\b",
    "most": r"\bmost\b", "only": r"\bonly\b", "all": r"\ball\b", "every": r"\bevery\b", "senior": r"\bsenior\b",
    "principal": r"\bprincipal\b",
}
# Two names for one thing.
_ALIASES = {"kubernetes": "k3s", "k8s": "k3s", "postgres": "postgresql"}


def _numbers(text: str) -> set[float]:
    text = _NAME_WITH_DIGIT.sub(" ", text)
    text = re.sub(rf"\b({'|'.join(_WORDS)})\b", lambda m: _WORDS[m[0].lower()], text, flags=re.I)
    return {
        round(float(digits.replace(",", "")) * _SCALES.get(scale.lower(), 1), 6) for digits, scale in _NUMBER.findall(text)
    }


def _has(text: str, name: str) -> bool:
    return re.search(rf"(?<![\w+#]){re.escape(name)}(?![\w+#])", text, re.I) is not None


def _names(text: str) -> set[str]:
    """Words that look like the name of a product, technology or organization."""
    found = set(_NAME_WITH_DIGIT.findall(text))
    for match in _NAME.finditer(text):
        word = match[0]
        starts_sentence = match.start() == 0 or re.search(r"[.:;!?]\s+$", text[: match.start()])
        # "Built" at the start of a sentence isn't a name, but "FastAPI" and "AWS" are.
        if not (starts_sentence and word[1:].islower()):
            found.add(word)
    return found


def _known(name: str, text: str) -> bool:
    if _has(text, name) or _has(text, _ALIASES.get(name.lower(), name)):
        return True
    # LLMs for LLM, and Python-based for Python.
    if name.endswith("s") and _has(text, name[:-1]) or _has(text, name + "s"):
        return True
    if re.search(r"-\d", name):
        return False  # GPT-5 isn't covered by another GPT.
    parts = [part for part in re.split(r"[-/]", name) if part[:1].isupper()]
    return len(parts) > 0 and parts != [name] and all(_known(part, text) for part in parts)


def _skills_in(document: Document) -> list[str]:
    cells = re.findall(r"^\| [^|]+ \| ([^|]+) \|$", document.skills, flags=re.M)
    return [s for cell in cells for s in re.split(r",\s*|\s*[()]\s*|\s+and\s+", plain(cell)) if len(s) > 3 and s != "Skills"]


def check_line(where: str, line: dict, scope: str, document: Document) -> list[str]:
    """What is wrong with one line. `scope` is the part of the document it may draw on."""
    text, scope = plain(line["text"]), plain(scope)
    problems = []
    if not text:
        return [f"{where} is empty"]
    quotes = [plain(source) for source in line["sources"]]
    for quote in quotes:
        if len(quote) < 15 or quote.lower() not in scope.lower():
            problems.append(f'{where}: the source "{quote[:80]}" isn\'t in this part of the experience document, word for word')
        elif "[CONFIRM" in quote:
            problems.append(f"{where}: its source is waiting for the user to confirm it, so leave it off")
    if problems:
        return problems
    backing = " ".join(quotes)
    for number in sorted(_numbers(text) - _numbers(backing)):
        problems.append(f"{where}: the number {number:,.10g} isn't in its source")
    names = _names(text) | {skill for skill in _skills_in(document) if _has(text, skill)}
    unknown = sorted({name for name in names if not _known(name, scope)}, key=str.lower)
    if unknown:
        problems.append(f"{where}: {', '.join(unknown)} isn't mentioned in this part of the experience document")
    for word in re.findall(r"[a-z][a-z-]*", text.lower()):
        if word in _CLAIMS and not re.search(_CLAIMS[word], backing, re.I):
            problems.append(f'{where}: its source doesn\'t say "{word}"')
    return list(dict.fromkeys(problems))


def _entries(kind: str, items: list[dict], document: Document) -> tuple[list[tuple[Entry, dict]], list[str]]:
    found, problems = [], []
    for item in items:
        entry = document.find(kind, item["entry"])
        if entry is None:
            options = document.jobs if kind == "job" else document.projects
            problems.append(f'There is no {kind} called "{item["entry"]}". There are: {"; ".join(e.name for e in options)}')
        elif any(entry is other for other, _ in found):
            problems.append(f"{entry.name} is listed twice")
        else:
            found.append((entry, item))
    return found, problems


def check(content: dict, document: Document) -> tuple[dict, list[str]]:
    """The resume ready for layout, with the document's own names and dates, and everything wrong with it."""
    problems = []
    laid_out = {
        "contact": document.contact,
        "education": [_shown(entry, []) | {"gpa": _gpa(entry)} for entry in document.education],
        "summary": "",
        "skills": [],
    }
    if summary := content.get("summary"):
        problems += check_line("The summary", summary, document.text, document)
        laid_out["summary"] = summary["text"].strip()
    for kind, key in (("job", "experience"), ("project", "projects")):
        found, missing = _entries(kind, content.get(key) or [], document)
        problems += missing
        for entry, item in found:
            for n, bullet in enumerate(item["bullets"], 1):
                scope = f"{heading(entry)}\n{entry.text}"
                problems += check_line(f"{entry.name}, bullet {n}", bullet, scope, document)
        laid_out[key] = [_shown(entry, [b["text"].strip() for b in item["bullets"]]) for entry, item in found]
    skills = plain(document.skills)
    for group in content["skills"]:
        unknown = [item for item in group["items"] if not _has(skills, plain(item))]
        if unknown:
            problems.append(f"Skills: {', '.join(unknown)} isn't in the experience document's Skills table")
        laid_out["skills"].append({"group": group["group"], "items": ", ".join(group["items"])})
    return laid_out, problems


def more_to_tell(content: dict, document: Document) -> bool:
    """Whether the experience document has lines that aren't on this resume. Someone early in their career may have too few to fill a page."""
    used = {plain(source) for key in ("experience", "projects") for item in content.get(key) or [] for b in item["bullets"] for source in b["sources"]}
    lines = [plain(line) for entry in [*document.jobs, *document.projects] for line in re.findall(r"^[-*] .+$", entry.text, flags=re.M)]
    return any(not any(source in line or line in source for source in used) for line in lines if "[CONFIRM" not in line)


def _shown(entry: Entry, bullets: list[str]) -> dict:
    return {"name": entry.name, "title": entry.title, "dates": entry.dates, "link": entry.link, "bullets": bullets}


def _gpa(entry: Entry) -> str:
    match = re.search(r"GPA (\d\.\d+)", entry.text)
    return match[1] if match else ""
