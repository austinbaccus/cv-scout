# CV Scout

An app for Mac and Windows that helps you get a job. It finds relevant jobs, makes a one-page resume for each one, and prepares and submits the application, with as little manual work as possible. Nothing is sent until you approve it.

1. **Find** jobs that match what you told it you want.
2. **Make a resume** for each job from a master document of your experience.
3. **Submit** the application, or prepare as much of it as possible when a person has to finish it.

Steps 2 and 3 are new and haven't been tried on many real job sites yet, so start with a few jobs.

## Run it

You need an AI agent such as Claude Code, Claude Desktop or Codex, and a Mac with an Apple chip and macOS 15 or newer. There is also a version [for Windows](#on-windows).

1. Download `CV-Scout-….dmg` from the [latest release](https://github.com/austinbaccus/cv-scout/releases/latest), open it, and drag CV Scout to Applications.
2. Open it. The app isn't signed with an Apple developer account, so macOS blocks it the first time. Go to System Settings, Privacy & Security, and press **Open Anyway**.
3. Set it up for yourself, as [below](#set-it-up).

Closing the window keeps the app running in the Dock, so the finder and your agents go on working. Quitting stops everything.

**To update**, press **Update** when the app says that a new version is available. It looks for one when it opens and every 6 hours, and **CV Scout > Check for Updates…** looks right away. The app downloads the release, restarts and keeps your data. If it can't replace itself, download the new release and replace the old app.

Everything is saved in `~/Library/Application Support/CV Scout for Mac`, which **Go > Show Data Folder** opens.

**If you had CV Scout Preview**, which is what this app was called up to version 0.3, update it the same way. It takes the new name and keeps your data. If you download CV Scout yourself instead, quit the Preview first. CV Scout finds your data, and puts a Preview in the same folder in the Trash.

### On Windows

You need Windows 11, or Windows 10 version 2004 or newer, on a PC with an Intel or AMD chip.

1. Download `CV-Scout-Setup.exe` from the [latest release](https://github.com/austinbaccus/cv-scout/releases/latest) and open it. It isn't signed, so Windows may warn you. Press **More info** and **Run anyway**.
2. Set it up for yourself, as [below](#set-it-up).

Closing the window keeps the app running, with its icon in the corner of the taskbar. Right click that icon to quit. Updating works as on the Mac, and **Check for updates** is on the Settings page.

Everything is saved in `%LOCALAPPDATA%\CV Scout`, which **Show data folder** on the Settings page opens. Uninstalling the app leaves that folder.

### The portable version

CV Scout Portable is the older version of the app, which shows a website in a window. It goes away once there are native apps for the Mac and Windows. It is `CV-Scout-Portable-….dmg` in the [latest release](https://github.com/austinbaccus/cv-scout/releases/latest).

**To move to CV Scout**, update the portable version first. Up to version 0.2.24 it was also called CV Scout, and Applications can't hold two apps with one name. Then open CV Scout while the portable version is running, and click **Bring Over from the Portable Version…** in **CV Scout > Settings…**, under Data. That copies everything and changes nothing in the old app. Then quit the old one, because agents reach both at the same address.

**If you had Career Blops**, which is what it was called up to version 0.2.5, update that too. It takes the new name and keeps your data, and agents that you connected as `career-blops` go on working.

It saves everything in `~/Library/Application Support/CV Scout`, which **Go > Show Data Folder** opens. That also has:

- `resumes/`: the finished resumes.
- `logs/`: what each program did.
- `settings.env`: the port, how often the finder runs, and who can connect. Only this Mac can open the website unless you set `HOST=0.0.0.0` there.

### Set it up

The pages are in the sidebar on the left, which the button at the top hides. Open the **MCP** page, connect your agent, and paste the prompt under "Set up". The agent asks for your resumes, your answers for application forms, the jobs you want and where to look for them, and writes everything down. The list of job sites starts empty, and nothing is searched until this is done. If that isn't done yet, every page says so.

**There is no login.** By default, only programs on this Mac can connect. If you let other computers connect, in the settings of CV Scout or with `HOST=0.0.0.0` in the portable version, anyone on your network can, so never forward the port to the internet.

The portable version shows the same pages as a website, which you can also open in a browser at `http://localhost:8080`.

## How it works

This describes the portable version. CV Scout has the same parts in one program, as [below](#the-native-mac-app).

Every step is a separate program that only talks to the core, so each can be stopped, changed or replaced by itself. [The architecture document](docs/architecture.md) has the rules.

The programs are in [`platform/web/`](platform/web), and the instructions for agents in [`instructions/`](instructions).

| Part | What it does |
|---|---|
| [`core/`](platform/web/core) | Keeps the records in PostgreSQL. Serves the API, the MCP server and the website |
| [`website/`](platform/web/website) | The website: stats, jobs, applications, sources, your preferences, MCP setup and settings |
| [`finder/`](platform/web/finder) | Step 1. Reads sources on Greenhouse, Lever, Ashby, Workday and SmartRecruiters by itself, every 6 hours, and marks clear mismatches on title, location and pay. Also finds companies with matching jobs and adds them as sources |
| [`desktop/`](platform/web/desktop) | The portable app: starts the database and the programs, and shows the website in a window |
| [`set-up`](instructions/set-up.md) | Once, before the rest. An AI agent asks about you, and writes your documents and preferences |
| [`find-jobs`](instructions/find-jobs.md) | Also step 1. An AI agent browses the other sites and decides which jobs are relevant |
| [`resume-maker/`](platform/web/resume-maker) | Step 2. Checks every line of a resume against the experience document and makes a one-page PDF |
| [`make-resumes`](instructions/make-resumes.md) | Also step 2. An AI agent picks and words the lines |
| [`screen-resumes`](instructions/screen-resumes.md) | Also step 2, and only in CV Scout, not in the portable version. An AI agent judges each resume as the employer's software would, and only the ones that would get an interview go on |
| [`rate-jobs`](instructions/rate-jobs.md) | An AI agent rates [how good a fit each job is](docs/job-fit.md), from 1 (a long shot) to 5 (easy to get) |
| [`prepare-applications`](instructions/prepare-applications.md) | Step 3. An AI agent reads the forms and writes the answers |
| [`submit-applications`](instructions/submit-applications.md) | Also step 3. An AI agent sends what you approved |
| [`check-email`](instructions/check-email.md) | After step 3. An AI agent reads your Gmail for answers from employers and updates those applications. It needs the Gmail connector, and only reads. The one thing it changes: if you have a Gmail label called "interviews", it adds that to emails about interviews and how they went |

A job starts under "To review", which shows at most twelve jobs per company, best first. The others wait under "Held" and move up when one of the twelve is rejected, or a month after an application. "Not interested" takes a job out. "Interested" is optional: it puts a job first in line for a resume. Pressing "I applied" makes it an application.

Agents make a resume for the jobs with the best fit first, 25 at a time unless you ask for another number, such as `/cv-make-resumes for the top 100 rated jobs`. You don't have to pick them, and a job without a rating can get one too. Then agents prepare the application. The "Progress" column shows how far each one is, and orange means it waits for you. Prepared applications are listed on the Applications page under "To send". **Nothing is sent until you approve it there**, or with the check mark next to a job under "Interested". If an agent can't tell whether an application went through, it asks you to check and never sends it again by itself.

**A resume has to pass a screening before its application is prepared.** An agent that only sees the posting and the resume plays the employer's AI and decides whether you'd get an interview. If a better resume could change a "no", it is written again, at most twice, and never with anything your experience document doesn't say. After that, or when the job requires something you don't have, you decide: the job's details have a button to use the resume anyway. The verdict is an estimate, because every employer's software is different.

### Accounts on job sites

Many job sites want an account before you can apply. In CV Scout, not in the portable version, agents can make those accounts and sign in. That works on any job application site with its own sign-up form, but never with accounts for more than jobs, such as Google, Apple, Microsoft or LinkedIn. It's off until you turn it on:

1. On the MCP page, follow the steps for the browser again if you connected it before this existed. Agents use a browser of its own for this, not yours. Restart the app that your agent runs in.
2. On the **Accounts** page, turn on "Let agents make and use accounts on job sites". Agents then accept each site's account terms for you, but only to send an application you approved.
3. Applications that were left to you because of an account can now go to agents. Try one first: open it under Applications, "To send", press "Let an agent sign in", approve it, and run `/cv-submit-applications`.

An agent signs up with the email address in your experience document, and opens the confirmation email if it can read your Gmail. The next application on the same site uses the same account. The Accounts page lists every account and copies its password for you. If a site refuses a password or locks an account, agents leave it alone until you say there that it works again.

**Treat every account that CV Scout uses as a throwaway.** Don't keep anything important in one, don't use its password anywhere else, and never put an account of your own in its place.

CV Scout makes the passwords, and the browser types them. An agent only sees a name such as `CV_SCOUT_PASSWORD_x7k2m9q4wz`. The passwords are in `site-passwords.env` in the data folder. It's a plain file that other user accounts on the computer can't open, but a program you run can, so an agent that may run commands could read it. The instructions forbid that.

### What runs by itself, and what needs a schedule

The finder needs no agent. While the app runs, it reads every site with a public feed every 6 hours. Change that with `FINDER_INTERVAL_HOURS` in `settings.env`.

Everything else needs an AI agent, started by a scheduled task. There are seven steps, in this order: `find-jobs`, `rate-jobs`, `make-resumes`, `screen-resumes`, `prepare-applications`, `submit-applications` and `check-email`. The portable version doesn't have `screen-resumes`. Give each its own task, a while apart. A step that finds nothing ready just ends. A step with work goes on until its list is empty, and never waits for an answer. If your AI plan's usage limit cuts it off, the next run carries on where it stopped.

The core hands out the instructions for each step, so any harness connected to its MCP server can run them, without a copy of this repo. The task's prompt is:

```
Call get_instructions("rate-jobs") on the cv-scout MCP server and follow what it returns.
```

The website's **MCP** page has the prompt for every step, and shows how to connect Claude Code, Codex, Claude Desktop, Antigravity and local harnesses, with the browser that finding and applying need. Any other MCP client can connect to `http://localhost:8080/mcp`.

In Claude Code you can also type each step as a slash command: `/cv-set-up`, `/cv-find-jobs`, `/cv-rate-jobs`, `/cv-make-resumes`, `/cv-screen-resumes`, `/cv-prepare-applications`, `/cv-submit-applications` and `/cv-check-email`. CV Scout adds them to `~/.claude/skills` when an agent connects from the same Mac, if you have Claude Code there. For another computer, the MCP page has a command that does it. They only point to the instructions in the app, so they stay right after an update.

The task has to run on this Mac, because cloud agents can't reach the core. With `HOST=0.0.0.0` it can also run on another computer in your network. In the Claude desktop app, that is a local scheduled task. It asks for a folder, and any folder will do. It only fires while the app is open and the computer is awake. Press **Run now** once after creating it and choose "always allow" for the tools it asks about, or later runs will stall ([guide](https://code.claude.com/docs/en/desktop-scheduled-tasks)).

To change what an agent does in a step, edit its file in [`instructions/`](instructions) and build the app again.

### What it knows about you

Your experience, your form answers and the jobs you want are three documents in the database on your Mac. Updating doesn't touch them. Read them on the website's **About me** page.

To change one, tell your agent, such as "In cv-scout, add my new certificate to my experience". Every version is kept, so you can also ask it to bring an earlier one back.

Set the job titles, pay range, places and work modes on the same page, or tell your agent. The finder follows those. With no job titles, it looks for software and AI engineering jobs.

To move your profile to another installation or keep a copy, press **Export** on the same page. You get one file with your experience, your form answers (also those you gave on the website) and your job preferences. **Import** reads it back, and lets you choose which of the three to take. It replaces your documents and preferences, and adds to the answers you gave on the website. Sources, jobs and applications aren't in the file: [export everything](#back-up-or-move-everything) for those. The file has personal details, so keep it to yourself.

### Where the companies come from

The finder knows about 15,000 company job boards. Some come with it, in [`companies.csv`](shared/companies.csv), and once a month it looks for more in [Common Crawl](https://commoncrawl.org)'s public index of the web. It checks each board once a month, and adds the ones with a matching job from the last 30 days to your sources. The first round takes about an hour for most boards, and about a day for those on Workday, which refuses fast readers.

- Companies in an industry you like, set on the **About me** page, are checked first and always added. Their jobs come up a little earlier. The list marks some boards as `defense`, `space` or `manufacturing`, and you can give any source an industry.
- To read only the sites you added, turn off "Add companies that have a matching job" on the same page.
- Added companies are read once a day. Their old postings and clear mismatches aren't saved.
- A company you remove doesn't come back. To stop reading one but keep it on the list, press "Pause".

Most of the list is the [LastRound AI company directory](https://datahub.io/lastroundai-hiring-data/lastroundai-hiring-data/ats-directory) of August 2026, used under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). Industries and the companies on Workday were added to it.

### Clear old files

The website's **Settings** page shows how much space the database and the resumes use, and has a button to clear what is no longer needed:

- Resumes that a newer version replaced.
- Resumes and descriptions of jobs you didn't apply to, 30 days after the posting closed, or after a job you rejected was last seen.

Your applications, the resumes sent with them, your documents and your saved answers are never cleared. Nothing is cleared until you press the button.

### Back up or move everything

On the website's **Settings** page, **Export everything** saves one file with your jobs, applications, sources, documents, answers, preferences and resumes. **Import** replaces everything with such a file. A file from an older version works in a newer one, but not the other way round.

- Import only while no agent is working.
- Applications you approved but that weren't sent have to be approved again, so an old copy never sends one twice.
- If the import fails, nothing changes.
- Accounts on job sites and their passwords aren't in the file, and an import leaves them alone.

To keep a copy without the website, quit the app and copy its data folder.

## Work on it

Code that belongs to one platform is in `platform/`, and what every platform uses is beside it:

| Folder | What's in it |
|---|---|
| [`platform/web/`](platform/web) | The portable app: Python programs and a website, in a window of its own. This is the app described above |
| [`platform/macos/`](platform/macos) | The [native Mac app](#the-native-mac-app), in Swift |
| [`platform/windows/`](platform/windows) | The [native Windows app](#the-native-windows-app), in C# |
| [`instructions/`](instructions) | What agents are told to do in each step |
| [`docs/`](docs) | How it works, and the templates of your documents, which the apps include |
| [`shared/`](shared) | The company list, the icon, the fonts of the native apps, what agents are told about each tool, and examples that all platforms must agree on |

A new platform gets its own folder in `platform/`. It takes what it needs from the last three, never from another platform.

### The portable app

You need Python 3.13 and Node.js 22. The database comes with the app, and the tests of `desktop/` start it by themselves. The ones of `core/` need a PostgreSQL 17 with an empty database called `cv_scout_test`: put its address in `TEST_DATABASE_URL`.

```sh
cd platform/web/website && npm install && npm run build
cd ../desktop && pip install -e '../core[test]' -e '../finder[test]' -e '../resume-maker[test]' -e '.[test]' && python fetch_postgres.py

python -m desktop                            # in desktop/, on a Mac: runs the app without building it
pytest                                       # in core/, finder/, resume-maker/ or desktop/
npm run dev                                  # in website/: the website, with /api from the app on port 8080
./build.sh 0.2.0                             # in desktop/, on a Mac: makes the .dmg
```

[This workflow](.github/workflows/mac-release.yml) builds and opens it for every pull request that changes it, and for every [release](#releases).

### The native Mac app

[`platform/macos/`](platform/macos) is CV Scout in Swift and SwiftUI, without Python, PostgreSQL or a web page. It keeps its data apart from the portable version's.

- `Sources/CVScoutCore` has the records and rules, `Sources/JobFinder` reads the job sites, `Sources/ResumeMaker` makes the PDFs, `Sources/AgentServer` is the MCP server, `Sources/Updater` installs new versions, and `Sources/CVScout` is the window. `swift test` tests all but the window, on a Mac or Linux.
- What agents are told about each tool is in `shared/mcp.json`. The tests of the portable version's server check that it says the same about the tools that both have.
- `platform/macos/build.sh 0.4.0` builds the app on a Mac with Xcode 26.2 or newer. [This workflow](.github/workflows/mac-native.yml) builds and opens it for every pull request that changes it, and for every [release](#releases).
- [`shared/cases`](shared/cases) has examples that both apps must agree on, and [`shared/data-file.md`](shared/data-file.md) describes the file that moves everything between them.

### The native Windows app

[`platform/windows/`](platform/windows) is CV Scout in C# and WinUI 3, also without Python, PostgreSQL or a web page.

- `src/Core` has the records and rules, `src/JobFinder` reads the job sites, `src/ResumeMaker` makes the PDFs, `src/AgentServer` is the MCP server, `src/Updater` installs new versions, `src/Background` runs all of that, and `src/App` is the window. `dotnet test --project tests` tests all but the window, on Windows, a Mac or Linux.
- `platform/windows/build.ps1 0.4.0` builds the app on Windows with the .NET 10 SDK, and its installer if [Inno Setup 6](https://jrsoftware.org/isinfo.php) is there. [This workflow](.github/workflows/windows-native.yml) builds and opens it for every pull request that changes it, and for every [release](#releases).
- The window has no XAML files. Its pages are written in C#, so `dotnet build src/App -t:Compile` finds mistakes in them on every system.

### Releases

Every merge into `main` that changes an app builds all of them, opens each one to check that it works, and publishes them together as one [release](https://github.com/austinbaccus/cv-scout/releases) with one version number. If one app fails, nothing is published. [This workflow](.github/workflows/mac-native.yml) does that.

## Rules

- Nothing about a person goes in this repo: no resumes, experience documents, form answers or exported data. Those belong in the database.
- Resumes and applications never claim anything the experience document doesn't support.
