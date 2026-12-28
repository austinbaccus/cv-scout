"""Reads the experience document: the only source for what a resume may say.

Its layout is fixed by the headings it uses: "### Organization: Title (dates)" for jobs and education, and "**Name** (link)"
for projects. Names, titles, dates and contact details on a resume always come from here, never from an agent.
"""

import re
from dataclasses import dataclass

JOB_SECTIONS = ("Professional experience", "Education and university work")
PROJECT_SECTION = "Projects"
# Background for interviews. The document says to keep it off resumes.
NOT_FOR_RESUMES = re.compile(r"Rules for using this document|How .+ works with AI|Open questions")

# Entries under Education with one of these as their title go in the resume's Education section. The rest there are jobs, such as a
# teaching assistant.
_DEGREE = re.compile(
    r"(A|B|M)\.? ?(A|S|Ed|Eng|F\.?A|B\.?A|S\.?N|S\.?W|P\.?H)\b|(Ph|Ed|Pharm)\.? ?D\b|(J|M)\.? ?D\b|GED\b"
    r"|(Associate|Bachelor|Master|Doctor)('s|s)?( of| in| degree|$)|(High school )?diploma|Certificate|Certification|Licen[sc]e"
)

_BOLD = r"(?:\\\*|[^*\n])+"  # What's between ** and **. An asterisk in a name is written as \*.


class DocumentError(Exception):
    """The experience document isn't laid out as expected."""


@dataclass
class Entry:
    name: str
    title: str
    dates: str
    link: str
    text: str


@dataclass
class Document:
    contact: dict[str, str]
    education: list[Entry]
    jobs: list[Entry]
    projects: list[Entry]
    skills: str
    text: str

    def find(self, kind: str, name: str) -> Entry | None:
        """The entry called `name`. Its full heading works too."""
        wanted = plain(name).lower()
        for entry in self.jobs if kind == "job" else self.projects:
            if wanted in (entry.name.lower(), f"{entry.name}: {entry.title}".lower(), heading(entry).lower()):
                return entry
        return None


def heading(entry: Entry) -> str:
    title = f": {entry.title}" if entry.title else ""
    return f"{entry.name}{title}" + (f" ({entry.dates})" if entry.dates else "")


def plain(markdown: str) -> str:
    """Text without Markdown marks, on one line."""
    text = re.sub(r"\[([^\]]+)\]\([^)]+\)", r"\1", markdown)
    text = re.sub(r"^\s*(?:[-*]|\d+\.)\s+", "", text, flags=re.M)
    text = re.sub(r"\*\*|`|\\(?=[*_])", "", text)
    text = text.replace("’", "'").replace("“", '"').replace("”", '"')
    return re.sub(r"\s+", " ", text).strip()


def _split(text: str, marker: str) -> list[tuple[str, str]]:
    """The (heading, body) pairs at one heading level."""
    parts = re.split(rf"^{marker} (.+)$", text, flags=re.M)
    return list(zip(parts[1::2], parts[2::2], strict=True))


def _entry(title: str, body: str) -> Entry:
    match = re.fullmatch(r"(.*?)(?: \(([^()]*\d{4}[^()]*)\))?", plain(title))
    name, _, role = match[1].partition(": ")
    return Entry(name, role, match[2] or "", "", body)


def _projects(body: str) -> list[Entry]:
    projects = []
    for block in re.split(rf"^(?=\*\*{_BOLD}\*\*(?: \([^\n]*\))?\s*$)", body, flags=re.M)[1:]:
        first, _, rest = block.partition("\n")
        name = re.match(rf"\*\*({_BOLD})\*\*", first)[1]
        link = re.search(r"https?://[^\s)]+", first)
        projects.append(Entry(plain(name), "", "", link[0] if link else "", re.split(r"^### ", rest, flags=re.M)[0]))
    return projects


def read(markdown: str) -> Document:
    sections = dict(_split(markdown, "##"))
    for needed in ("Contact", *JOB_SECTIONS, PROJECT_SECTION, "Skills"):
        if needed not in sections:
            raise DocumentError(f'The experience document has no "{needed}" section')
    contact = dict(re.findall(r"^\| ([^|]+?) \| ([^|]+?) \|$", sections["Contact"], flags=re.M))
    # "sam@example.com (for all applications)" is an address with a note.
    contact = {key: value.split(" (")[0] if key != "Phone" else value for key, value in contact.items()}
    for needed in ("Name", "Email", "Phone", "Location"):
        if needed not in contact:
            raise DocumentError(f'The experience document has no "{needed}" under Contact')
    jobs = [_entry(*pair) for section in JOB_SECTIONS for pair in _split(sections[section], "###")]
    schooling = [_entry(*pair).title for pair in _split(sections[JOB_SECTIONS[1]], "###")]
    education = [e for e in jobs if e.title in schooling and _DEGREE.match(e.title)]
    return Document(
        contact=contact,
        education=education,
        jobs=[e for e in jobs if e not in education],
        projects=_projects(sections[PROJECT_SECTION]),
        skills=sections["Skills"],
        text="\n".join(body for name, body in sections.items() if not NOT_FOR_RESUMES.fullmatch(name)),
    )
