"""Turns a checked resume into a PDF, and checks the PDF."""

import io
import json
import math
import re
from importlib import resources

import typst
from pypdf import PdfReader

PAGE_TOP, PAGE_BOTTOM = 0.55, 10.45  # Inches. The margins in resume.typ.
# The whole page should be used. The layout spreads what is left below this over the gaps between sections.
FULL = 95
LINE = 1.8  # Percent of the page that one line of text takes.


def make(resume: dict, more_to_tell: bool = True) -> tuple[bytes, int, list[str]]:
    """The PDF, how much of one page it needs in percent, and what is wrong with it. A page may stay partly empty when there is
    nothing `more_to_tell`."""
    template = resources.files(__package__).joinpath("resume.typ").read_bytes()
    inputs = {"resume": json.dumps(resume)}
    # Measured on one endless page, because a block that moves to the next page leaves a gap behind.
    options = {"sys_inputs": inputs | {"mode": "measure"}, "ignore_system_fonts": True}
    end = json.loads(typst.query(template, "<end>", field="value", one=True, **options))
    fill = math.ceil(100 * (end - PAGE_TOP) / (PAGE_BOTTOM - PAGE_TOP))
    # Spread out only when it's full, so a page with too little on it still looks that way.
    options["sys_inputs"] = inputs | {"mode": "spread" if FULL <= fill <= 100 else "plain"}
    pdf = typst.compile(template, format="pdf", **options)
    pages = PdfReader(io.BytesIO(pdf)).pages
    if len(pages) > 1:
        return pdf, fill, [
            f"It needs {fill}% of a page. Shorten or drop about {max(1, math.ceil((fill - 100) / LINE))} of the least relevant lines"
            " until it fits on one"
        ]
    problems = _unreadable(pages[0].extract_text(), resume)
    if fill < FULL and more_to_tell:
        problems.append(
            f"It fills only {fill}% of the page, and has to fill {FULL}% or more. There is room for about"
            f" {math.floor((100 - fill) / LINE)} more lines of text. Add the most impressive things from the experience document that"
            " aren't on it yet"
        )
    return pdf, fill, problems


def _unreadable(text: str, resume: dict) -> list[str]:
    """Whether hiring software would get everything out of the PDF, in order."""
    contact = resume["contact"]
    expected = [contact["Name"], contact["Phone"], contact["Email"], resume["summary"]]
    for key, title in (("experience", "Experience"), ("projects", "Projects")):
        if resume[key]:
            expected.append(title)
        for entry in resume[key]:
            expected += [entry["name"], entry["title"], entry["dates"], *entry["bullets"]]
    expected += ["Skills", *(s["items"] for s in resume["skills"])]
    if resume["education"]:
        expected += ["Education", resume["education"][0]["name"]]
    # Line breaks and spacing differ between readers, so compare letters and digits only.
    found, at = _letters(text), 0
    for part in expected:
        at = found.find(_letters(part), at)
        if at < 0:
            return [f'The PDF\'s text can\'t be read back at "{part[:60]}". Try plainer characters there']
        at += len(_letters(part))
    return []


def _letters(text: str) -> str:
    return re.sub(r"[\W_]+", "", text.lower())
