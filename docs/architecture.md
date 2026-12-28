# Architecture

The pipeline has three steps: find jobs, make a resume, apply. Each step is separate. The parts that need no judgment run by themselves, and a scheduled agent does the rest. They share no code, never call each other, and only meet through the core.

```
             ┌──────────────── core ────────────────┐
             │  database · API · MCP server · site  │
             └───▲───────────────▲──────────────▲───┘
                 │               │              │
              finder       resume maker      applier
```

`core/`, `website/`, `finder/` and `resume-maker/` below are in `platform/web/`. The native apps, for the Mac in `platform/macos/` and for Windows in `platform/windows/`, have the same parts as modules of one program. The instructions are the same for every platform.

| Part | Folder | Its only job | Takes from the core | Hands to the core |
|---|---|---|---|---|
| Core | `core/`, `website/` | Keep records and show them | | |
| Finder | `finder/` | Read public job feeds every few hours, and drop clear mismatches. Find companies that have matching jobs | Sources and candidates that are due, your profile | Postings, company boards |
| Set-up agent | `instructions/set-up.md` | Once: ask the person about their experience, form answers and the jobs they want | The templates | Three documents, your profile |
| Finding agent | `instructions/find-jobs.md` | Browse sites without a feed, and decide which jobs are relevant | Sources to browse, jobs to review | Postings, decisions |
| Rating agent | `instructions/rate-jobs.md` | Judge how likely you are to get each job | Jobs to review and accepted jobs, the experience document | A fit from 1 (long shot) to 5 (easy to get) |
| Resume agent | `instructions/make-resumes.md` | Pick and word the lines of a resume | Open jobs that weren't turned down, best fit first, and the experience document | The lines, each with its source |
| Resume maker | `resume-maker/` | Check those lines against the experience document and make a one-page PDF | The lines, the experience document | A PDF, or what to fix |
| Screening agent | `instructions/screen-resumes.md` | Judge a resume as the employer's software would. Only in the native apps | The posting and the resume's text, nothing else | Whether it would get an interview, and why |
| Applier, preparing | `instructions/prepare-applications.md` | Read each form and write its answers | Jobs with a resume, your answers | A prepared application |
| Applier, sending | `instructions/submit-applications.md` | Send what you approved | Approved applications | What came of each one |
| Email agent | `instructions/check-email.md` | Find employers' answers in the user's Gmail | Applications | How far each one got, and a note about the email |

## Rules

1. **A step never imports another step or the core.** Each has its own folder, dependencies, tests and process.
2. **A step uses only the core's HTTP API or MCP server.** Only the core connects to the database.
3. **Work is handed over as records in the core.** A step asks for what is ready, does it, and reports back. If a step is stopped, its work waits.
4. **Work that doesn't need an agent runs by itself.** A step's program keeps its own timer, as the finder does. Only work that needs an agent, such as browsing a site or judging a job, is started from a scheduled task. The task's agent gets the step's instructions from the core with `get_instructions`, so it needs no copy of this repo. Neither waits for the other: they meet through records in the core.
5. **The core doesn't do a step's work.** It stores, checks and shows records. It doesn't know how a job site is read or how a resume is made.
6. **What is about one person lives in the database, never in the repo.** That is the documents `experience`, `application-answers` and `relevant-jobs`, and the profile. `docs/` holds what is the same for everybody, such as `job-fit` and the templates.
7. **Any step can be replaced**, or done by hand on the website, without changing the others.

The core itself is one program on purpose. The database, API, MCP server and website change together and serve one person, so splitting them would add work without making anything easier to replace.

`GET /api/links/public?url=` tells a step whether an employer can open a link to a GitHub repository. The resume maker leaves out the link of a private project, and the core refuses form answers that link one.

## The app

`platform/web/desktop/` starts its own PostgreSQL, the core, the finder and the resume maker as separate processes, starts one again if it stops, and shows the website in a window. The parts don't know about it. They only share one Python inside the app, so their dependencies have to work together. A new step that runs by itself also goes in `PROGRAMS` in `platform/web/desktop/desktop/services.py`, and in `build.sh` and `cv-scout.spec`.

## The finder's contract

| Request | Meaning |
|---|---|
| `GET /api/sources/due?reader=finder&hours=6` | Sources to read now: new ones, those last read over 6 hours ago, and those you or an agent asked for |
| `GET /api/profile` | Your job titles, pay, place and work mode settings, which the filter uses |
| `PUT /api/sources/{id}/reader` | How a new source is read: `{url, feed, board}`, or no feed to leave it to an agent |
| `POST /api/sources/{id}/postings` | The postings found. `complete: true` means a job that's missing has closed. `rejection` explains a clear mismatch |
| `GET /api/sources/{id}/jobs` | What is already saved from a source, so those postings aren't opened again. They come back in `still_open` |
| `POST /api/sources/{id}/checked` | Finished, with an `error` if the site couldn't be read. `gone: true` pauses an imported source |
| `POST /api/candidates` | Company boards the finder has learned of: `{feed, board, name, industry}` |
| `GET /api/candidates/due?feed=…` | Boards to check now: new ones, and those last checked a month ago |
| `POST /api/candidates/{id}/checked` | How many jobs matched. The core makes a source of a board with a match |
| `start_finder`, `finder_progress` (MCP) | Read every feed now, and see how the finder is doing. The normal schedule doesn't need them |

Greenhouse, Lever and Ashby give a company's whole list with every description. Workday and SmartRecruiters don't, so the finder searches there, and opens only new postings whose title fits. It reads those two in a loop of their own, because Workday allows only a few requests a minute to each of its servers, which many companies share.

A source the finder added itself is `imported`. The core keeps only its recent matches, or each big employer would add thousands of rows.

## The review queue

"To review" holds at most five jobs per company, counting those already accepted or applied to in the last 30 days. The core works this out each time the list is read, so nothing has to move a job along. The order is the finder's score for the title, plus points for a preferred place, a new posting and an industry you asked for.

## From found to applied

A job needs no decision and no rating to get a resume. The resume agent's list has what was started, what you picked, and the jobs with a fit of 3 or higher, best first. Those without a rating come last, at most five per company. Bad fits only get one when you pick them or ask for it. Saving a resume makes a new job `accepted`, with nobody in `decided_by`, so it leaves the review queue and counts toward its company's five jobs.

`list_jobs_needing(step)` gives an agent the jobs that are ready for its step. The core works out each job's progress from its records, and the Jobs page shows it:

| Progress | What happens next |
|---|---|
| Needs resume, Resume problem | The resume agent writes one with `save_resume` |
| Making resume | The resume maker reads `GET /api/resume-requests` and answers with `POST /api/resume-requests/{id}/result` |
| To screen | The screening agent reads it with `get_resume_to_screen` and answers with `save_screening` |
| Needs rewrite | It didn't pass. The resume agent writes another one, with the reasons in `screening`, at most twice |
| Your call | It didn't pass, and another version wouldn't help or two didn't. You use it anyway, ask for changes, or drop the job |
| Resume ready | The applier reads the form and calls `save_prepared_application` |
| Needs you | You answer what the documents don't cover, or send it by hand if an agent can't |
| To approve | You approve the batch on the Applications page, or one job in the list of jobs |
| Approved | The applier calls `start_submission`, sends it, and calls `finish_submission`. Questions that only show up while sending are answered from your documents and earlier answers, and noted on the application |
| Check if sent | An agent may have sent it but saw no confirmation. You find out |

The core enforces these, whatever an agent does through MCP:

- No MCP tool can approve an application. Only the website's API does that.
- An approval covers one version. It ends when the answers or the resume change.
- An application can only be prepared with a resume that passed the screening, or that you chose to use anyway. No MCP tool can overrule a verdict.
- A verdict covers one version of a resume. One that was prepared before there was a screening goes on without it.
- An approved application is handed out once. If its result is unknown, or the agent stopped for 30 minutes, it isn't handed out again until you have checked.

Email is the other thing agents must not send. [`instructions/blocked-email-tools.txt`](../instructions/blocked-email-tools.txt) lists the tools to block as Claude Code's permission rules, one on each line. They go into each `/cv-…` command as `disallowed-tools`, and into `permissions.deny` of Claude Code's settings when the user turns on "Never let agents send email" (`EmailGuard` in the native apps). The Gmail connector is called `claude_ai_Gmail` in a terminal, but [an id such as `00f86eb0-3a3c-…`](https://github.com/anthropics/claude-code/issues/92787) in Claude Desktop, so there are rules for both. An id doesn't say which connector it is, so those rules name exact tools, and also block a tool called `send_message` or `reply` of another connector there. Add new tools of the Gmail connector to the list.

The portable version has no screening: a finished resume is ready there. [`shared/cases/screenings.json`](../shared/cases/screenings.json) has the examples that the native apps must agree on.

There is no login, so a program on the network that calls the website's API directly could still approve something. The instructions forbid that.

`GET /api/clean-up` counts old resumes and descriptions that nothing needs, and `POST` deletes them. Only the Settings page uses it. The jobs stay as records, or the finder would bring them back as new.

`GET /api/profile-file` gives the experience, form answers and job preferences as one JSON file, and `POST` imports the chosen parts of one, all of them or none. Only the About me page uses it. A file from an older version keeps working: settings it doesn't have stay as they are. If a change makes older files unreadable, raise `VERSION` in `platform/web/core/cv_scout/profile_file.py` and convert them there.

`GET /api/data-file` gives the whole database and the resumes as one file, and `POST` replaces everything with one. Only the Settings page uses it. The file says which migrations its tables had: an import makes the tables as they were then, fills them, and runs the later migrations. So never change a migration that was released, and a new table needs no extra work. The numbers of sources, companies and resumes mean something else after an import. For that reason the core hands out work with a `data_id`, and a step sends it back with the result in the `X-Data-Id` header. The core refuses results from before an import.

The full list of requests is at `/docs` on a running core.

## Adding a step

Make a folder in `platform/web/` with its own dependencies and tests. Add the records and requests it needs to the core, with a migration in `platform/web/core/cv_scout/migrations/`. If part of the step needs an agent, write its instructions in `instructions/`, which the core hands to agents. If it has a program, add that to [the app](#the-app). A step that is all judgment, such as rating, needs only the instructions.
