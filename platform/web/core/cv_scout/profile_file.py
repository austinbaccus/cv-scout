"""The person's profile as one file: their experience, their answers for forms and the jobs they want.

It moves a profile to another installation, or keeps a copy. Only the website uses it. Agents have no tool for it.
"""

from datetime import UTC, datetime
from typing import Annotated, Any, Literal

from psycopg import DataError
from pydantic import AwareDatetime, BaseModel, Field, ValidationError

from . import documents, steps, store
from .db import pool
from .store import Invalid

FORMAT = "cv-scout-profile"
# What it was before the app got its new name. Files from then still work.
OLD_FORMAT = "career-blops-profile"
VERSION = 1
Part = Literal["experience", "form_answers", "job_preferences"]


class GivenAnswer(BaseModel):
    question: str = Field(min_length=1)
    answer: str = Field(min_length=1)
    company: str | None = None
    at: AwareDatetime


class FormAnswers(BaseModel):
    document: str | None = None
    # What the person answered on the website, for questions the document doesn't cover.
    given: list[GivenAnswer] = Field([], max_length=20_000)


class JobPreferences(BaseModel):
    document: str | None = None
    # Checked together with the current settings, because a file from an older version may not have all of them.
    settings: dict[str, Any] = {}


class ProfileFile(BaseModel):
    format: Literal[FORMAT, OLD_FORMAT]
    version: Annotated[int, Field(ge=1)]
    experience: str | None = None
    form_answers: FormAnswers | None = None
    job_preferences: JobPreferences | None = None


def export() -> dict:
    """Everything the person has written. A part they haven't written yet is left out."""
    missing = documents.missing()
    texts = {name: documents.read(name) for name in documents.PERSONAL if name not in missing}
    settings = store.get_profile()
    del settings["updated_at"]
    given = steps.saved_answers(limit=None)
    file = {"format": FORMAT, "version": VERSION, "exported_at": datetime.now(UTC)}
    if "experience" in texts:
        file["experience"] = texts["experience"]
    if "application-answers" in texts or given:
        file["form_answers"] = {"document": texts.get("application-answers"), "given": given}
    file["job_preferences"] = {"document": texts.get("relevant-jobs"), "settings": settings}
    return file


def load(content: dict, parts: list[Part]) -> None:
    """Replace the chosen parts with those in the file. All of them, or none."""
    if content.get("format") not in (FORMAT, OLD_FORMAT):
        raise Invalid("This isn't a profile that was exported from CV Scout")
    try:
        file = ProfileFile.model_validate(content)
        if file.version > VERSION:
            raise Invalid("This file is from a newer version of CV Scout. Update this one first")
        if absent := [part for part in parts if getattr(file, part) is None]:
            raise Invalid(f"The file doesn't have this part: {', '.join(absent).replace('_', ' ')}")
        settings = None
        if "job_preferences" in parts and file.job_preferences.settings:
            settings = store.Profile.model_validate(store.get_profile() | file.job_preferences.settings).model_dump()
    except ValidationError as error:
        first = error.errors()[0]
        raise Invalid(f"The file has a mistake in {' → '.join(str(p) for p in first['loc'])}: {first['msg']}") from error

    try:
        with pool.connection() as conn:
            if "experience" in parts:
                documents.replace(conn, "experience", file.experience, "Imported from a file")
            if "form_answers" in parts:
                if file.form_answers.document is not None:
                    documents.replace(conn, "application-answers", file.form_answers.document, "Imported from a file")
                steps.add_saved_answers(conn, [answer.model_dump() for answer in file.form_answers.given])
            if "job_preferences" in parts:
                changed = store.write_profile(conn, settings) if settings else False
                if file.job_preferences.document is not None:
                    documents.replace(conn, "relevant-jobs", file.job_preferences.document, "Imported from a file")
    except DataError as error:
        raise Invalid("The file has characters that can't be saved") from error
    if "job_preferences" in parts and changed:
        store.request_check(reader="finder")
