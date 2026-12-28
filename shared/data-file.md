# The file of Export everything

One file with a whole installation: all records and the finished resumes. Every version of CV Scout reads and writes the same file, so data can move between them in both directions. `cases/portable.cvscout`, `cases/mac.cvscout` and `cases/windows.cvscout` are examples with made-up data, which the tests import.

It's a zip file with the ending `.cvscout`:

| Entry | What it is |
|---|---|
| `about.json` | What's in the file |
| `tables/<name>` | One file per table |
| `resumes/<path>` | The files of the resumes folder |

## about.json

| Field | Meaning |
|---|---|
| `format` | `cv-scout-data`. Files from before the app got its new name have `career-blops-data` |
| `version` | `1`. A higher one is from a newer app, and is refused |
| `exported_at` | Time with offset, such as `2026-12-25T04:52:00.123456+00:00` |
| `migrations` | The portable version's database migrations that the tables had, in order. A reader that doesn't know one refuses the file |
| `tables` | The columns of each table, in the order they're written |
| `applications`, `jobs`, `sources`, `resumes` | How many there are |

The tables and columns are those of the portable version, in [`platform/web/core/cv_scout/migrations`](../platform/web/core/cv_scout/migrations). [`DataFile.swift`](../platform/macos/Sources/CVScoutCore/DataFile.swift) and [`DataFile.cs`](../platform/windows/src/Core/DataFile.cs) list them with their types.

## Tables

The text format of PostgreSQL's [`COPY`](https://www.postgresql.org/docs/17/sql-copy.html): UTF-8, one line per row, and tabs between the values.

| Value | Written as |
|---|---|
| None | `\N` |
| Text | Itself, with `\\`, `\n`, `\t` and `\r` for a backslash, line break, tab and carriage return. A reader also has to know `\b`, `\f` and `\v` |
| Yes or no | `t` or `f` |
| Time | `2026-12-25 04:52:00.123456+00`, exact to the microsecond. The offset can be another one |
| List | `{remote,"Reno, NV"}`. An item in quotation marks has `\"` and `\\` for a quotation mark and a backslash |
| Form answers, resume content, the requirements of a screening | JSON |

## What changed

| Migration | Change |
|---|---|
| `0012_answer_company.sql` | The first version that could export |
| `0013_decided_by_user.sql` | What a person decided is marked `user`. Before, it was another word, which is any that isn't known: in `decided_by` and `fit_by` of `jobs`, the `source` of each answer in `drafts`, and the `state` of `drafts`, where the word is now `needs_user` |
| `0014_resume_screenings.sql` | The table `resume_screenings`. A file from before doesn't have it, and no resume in it was screened |
| `0015_blocker_kind.sql` | The column `blocker_kind` of `drafts`: what kind of thing its `blocker` is. An importer finds it from the text of `blocker` where it's missing, by the rules in `cases/blockers.json` |

## Importing

- It replaces everything, or changes nothing if something is wrong.
- An approval doesn't travel: an approved application becomes `ready`, with a new version number. In an old copy it may have been sent since.
- Work that was handed to a step before the import is refused afterwards.
- A resume's path must stay inside the resumes folder.
