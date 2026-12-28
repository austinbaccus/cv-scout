import { useCallback, useDeferredValue, useEffect, useState, type FormEvent, type MouseEvent } from "react";
import { Dialog } from "../components/Dialog";
import { DraftDialog } from "../components/DraftDialog";
import { Fit } from "../components/Fit";
import { Check, OpenOutside, ThumbDown, ThumbUp } from "../components/icons";
import { Loading } from "../components/Loading";
import { Status } from "../components/Status";
import { Tabs } from "../components/Tabs";
import { Title } from "../components/Title";
import { api, resumeUrl, type Draft, type Job, type JobDetail, type JobList, type Resume } from "../lib/api";
import { ago, day, FIT_LABELS, pay, place, PROGRESS_LABELS, waitsForYou, workMode } from "../lib/format";
import { useAction, useApi } from "../lib/useApi";

type Decision = "accepted" | "rejected";

/** How many rows fit in the list without scrolling. Every row, the header too, is 2rem tall in app.css. */
function useRowsThatFit() {
  const [rows, setRows] = useState<number | null>(null);
  const ref = useCallback((list: HTMLElement | null) => {
    if (!list) return;
    const observer = new ResizeObserver(() => {
      const rowHeight = 2 * parseFloat(getComputedStyle(document.documentElement).fontSize);
      // The server answers with 200 jobs at most, and the page asks for one more than it shows.
      setRows(Math.min(Math.max(Math.floor(list.clientHeight / rowHeight) - 1, 1), 199));
    });
    observer.observe(list);
    return () => observer.disconnect();
  }, []);
  return { ref, rows };
}

const TABS: { id: JobList; label: string }[] = [
  { id: "new", label: "To review" },
  { id: "held", label: "Held" },
  { id: "accepted", label: "Interested" },
  { id: "rejected", label: "Not interested" },
];

const EMPTY: Record<JobList, string> = {
  new: "Every job found so far has been reviewed.",
  held: "Nothing is held back. “To review” shows twelve jobs per company, and any others wait here until it’s their turn.",
  accepted: "Nothing here yet. Jobs that you or an agent pick, and jobs with a resume, wait here until you apply.",
  rejected: "No jobs here.",
};

type Column = "title" | "company" | "location" | "workplace" | "pay" | "posted" | "fit" | "progress";

const COLUMNS: { id: Column; label: string }[] = [
  { id: "title", label: "Title" },
  { id: "company", label: "Company" },
  { id: "location", label: "Location" },
  { id: "workplace", label: "Mode" },
  { id: "pay", label: "Pay" },
  { id: "posted", label: "Posted" },
  { id: "fit", label: "Fit" },
];

/** Only jobs you're interested in are applied to. */
const INTERESTED_COLUMNS: typeof COLUMNS = [
  ...COLUMNS,
  { id: "progress", label: "Progress" },
];

/** Pay, dates and fit start from the highest, the newest and the best. */
const STARTS_DOWN: Column[] = ["pay", "posted", "fit"];

const DECIDERS = { filter: "Rejected by the filter", agent: "Reviewed by an agent", user: "Decided by you" };

const BACK = ["a", "w", "arrowleft", "arrowup"];
const FORWARD = ["d", "s", "arrowright", "arrowdown"];

/** Q and E turn the page. A, W, D, S and the arrow keys move between jobs. */
function useListKeys(enabled: boolean, turnPage: (by: 1 | -1) => void, step: (by: 1 | -1) => void) {
  useEffect(() => {
    function onKey(event: KeyboardEvent) {
      if (!enabled || event.ctrlKey || event.metaKey || event.altKey) return;
      if ((event.target as Element).closest("input, textarea, select")) return;
      const key = event.key.toLowerCase();
      if (key === "q") turnPage(-1);
      else if (key === "e") turnPage(1);
      else if (BACK.includes(key)) step(-1);
      else if (FORWARD.includes(key)) step(1);
      else return;
      event.preventDefault();
      // A row that was clicked earlier would otherwise light up as if it were still the open one.
      const focused = document.activeElement;
      if (focused instanceof HTMLElement && focused.closest(".job-table")) focused.blur();
    }
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
  });
}

export function JobsPage() {
  const [list, setList] = useState<JobList>("new");
  const [search, setSearch] = useState("");
  const query = useDeferredValue(search);
  const [remote, setRemote] = useState("");
  const interested = list === "accepted";
  const columns = interested ? INTERESTED_COLUMNS : COLUMNS;
  // Without a picked column, the best matches come first.
  const [sort, setSort] = useState<{ column: Column; descending: boolean } | null>(null);
  const { ref: listRef, rows } = useRowsThatFit();
  // Kept as a position rather than a page number, so resizing the window stays at the same jobs.
  const [position, setPosition] = useState(0);
  const page = rows ? Math.floor(position / rows) : 0;
  // `lastAt` picks the last job of the page that starts there, for stepping back onto a page that isn't loaded yet.
  const [picked, setPicked] = useState<{ id: number | null; lastAt?: number }>({ id: null });
  const [adding, setAdding] = useState(false);
  const { run, error: actionError } = useAction();
  const order = sort ? `${sort.descending ? "-" : ""}${sort.column}` : "best";
  const { data, error, reload } = useApi<{ total: number; offset: number; items: Job[] }>(
    // One more than fits, to know which job slides in when the last row is decided.
    rows === null
      ? null
      : `/jobs?status=${list}&limit=${rows + 1}&offset=${page * rows}&sort=${order}&q=${encodeURIComponent(query)}${remote && `&remote=${remote}`}`,
  );

  const items = data?.items ?? [];
  const pages = data && rows ? Math.max(Math.ceil(data.total / rows), 1) : 1;
  // The last page can empty out while you decide on its jobs.
  if (data && position > 0 && position >= data.total) setPosition(Math.max(data.total - 1, 0));

  // Falls back to the first job, so the panel is never empty while the list isn't.
  const current =
    (data && data.offset === picked.lastAt ? items.slice(0, rows ?? 0).at(-1) : items.find((job) => job.id === picked.id)) ??
    items[0];

  function turnPage(by: 1 | -1) {
    const next = page + by;
    if (rows && next >= 0 && next < pages) setPosition(next * rows);
  }

  function step(by: 1 | -1) {
    // Until the new page is here, there is nothing to step through.
    if (!rows || !current || data?.offset !== page * rows) return;
    const index = items.indexOf(current) + by;
    if (index < 0) {
      if (page > 0) setPicked({ id: current.id, lastAt: (page - 1) * rows });
      turnPage(-1);
    } else if (items[index]) {
      setPicked({ id: items[index].id });
      if (index === rows) turnPage(1);
    }
  }

  useListKeys(!adding, turnPage, step);

  function fromTheTop() {
    setPosition(0);
    setPicked({ id: null });
  }

  function show(next: JobList) {
    setList(next);
    if (sort && !COLUMNS.some(({ id }) => id === sort.column)) setSort(null);
    fromTheTop();
  }

  /** A third click on the same column goes back to the best matches first. */
  function sortBy(column: Column) {
    const startsDown = STARTS_DOWN.includes(column);
    if (sort?.column !== column) setSort({ column, descending: startsDown });
    else setSort(sort.descending === startsDown ? { column, descending: !startsDown } : null);
    fromTheTop();
  }

  /** After a decision the job leaves the list. If it was the open one, move on to the one below it. */
  async function decided(id: number) {
    const index = items.findIndex((job) => job.id === id);
    setPicked({ id: (id === current?.id ? (items[index + 1] ?? items[index - 1]) : current)?.id ?? null });
    await reload();
  }

  const decide = (id: number, status: Decision) =>
    run(async () => {
      await api(`/jobs/${id}`, "PATCH", { status });
      await decided(id);
    });

  /** Approving clears the application to be sent. It can be taken back until an agent starts sending it. */
  const approve = (job: Job) =>
    run(async () => {
      if (job.progress === "approved") {
        await api(`/drafts/${job.id}/unapprove`, "POST");
      } else {
        const { version } = await api<Draft>(`/drafts/${job.id}`);
        await api("/drafts/approve", "POST", { drafts: [{ job_id: job.id, version }] });
      }
    }).finally(reload);

  return (
    <div className="split split--jobs">
      <section className="split-list" aria-label="Jobs">
        <div className="split-head">
          <div className="toolbar">
            <Tabs tabs={TABS} current={list} onPick={show} label="Which jobs" />
            <label className="text-field">
              <span className="visually-hidden">Search jobs</span>
              <input
                className="text-field-input"
                type="search"
                placeholder="Search company, title or place"
                value={search}
                onChange={(event) => { setSearch(event.target.value); setPosition(0); }}
              />
            </label>
            <select
              className="select"
              aria-label="Remote"
              value={remote}
              onChange={(event) => { setRemote(event.target.value); fromTheTop(); }}
            >
              <option value="">Remote or not</option>
              <option value="true">Remote: yes</option>
              <option value="false">Remote: no</option>
            </select>
            <button type="button" className="btn-secondary" onClick={() => setAdding(true)}>Add a job</button>
          </div>
          {actionError && <Status error={actionError} />}
        </div>
        <div className="job-list" ref={listRef}>
          {error || !data ? (
            <Status error={error} loading />
          ) : items.length === 0 ? (
            <Status>{query || remote ? "No job matches that search and filter." : EMPTY[list]}</Status>
          ) : (
            <table className="job-table" data-list={list}>
              <thead>
                <tr>
                  {columns.map(({ id, label }) => {
                    const active = sort?.column === id;
                    return (
                      <th key={id} data-column={id} aria-sort={active ? (sort.descending ? "descending" : "ascending") : undefined}>
                        <button type="button" className="sort" onClick={() => sortBy(id)}>
                          {label}
                          {active && <span aria-hidden="true">{sort.descending ? "↓" : "↑"}</span>}
                        </button>
                      </th>
                    );
                  })}
                  <th data-column="actions"><span className="visually-hidden">Actions</span></th>
                </tr>
              </thead>
              <tbody>
                {items.slice(0, rows ?? 0).map((job) => (
                  <JobRow
                    key={job.id}
                    job={job}
                    current={job.id === current?.id}
                    interested={interested}
                    onPick={() => setPicked({ id: job.id })}
                    onDecide={(status) => decide(job.id, status)}
                    onApprove={() => approve(job)}
                  />
                ))}
              </tbody>
            </table>
          )}
        </div>
        <nav className="pager" aria-label="Pages of jobs">
          <button type="button" className="btn-secondary btn-small" aria-keyshortcuts="Q" disabled={page === 0} onClick={() => turnPage(-1)}>Previous<kbd>Q</kbd></button>
          <span className="micro-label" aria-live="polite">Page {page + 1} of {pages}</span>
          <button type="button" className="btn-secondary btn-small" aria-keyshortcuts="E" disabled={page + 1 >= pages} onClick={() => turnPage(1)}>Next<kbd>E</kbd></button>
        </nav>
      </section>
      <section className="split-detail" aria-label="Job details">
        {current && <JobView key={current.id} id={current.id} progress={current.progress} onChange={() => decided(current.id)} onUpdate={reload} />}
      </section>
      {adding && (
        <AddJob
          onClose={() => setAdding(false)}
          onAdded={() => {
            setAdding(false);
            show("accepted");
            void reload();
          }}
        />
      )}
    </div>
  );
}

function JobRow({ job, current, interested, onPick, onDecide, onApprove }: {
  job: Job;
  current: boolean;
  interested: boolean;
  onPick: () => void;
  onDecide: (status: Decision) => void;
  onApprove: () => void;
}) {
  const approved = job.progress === "approved";
  // The next row slides under the pointer after a decision, so the second half of a double click must not decide it too.
  const decide = (status: Decision) => (event: MouseEvent) => {
    event.stopPropagation();
    if (event.detail < 2) onDecide(status);
  };

  return (
    <tr aria-current={current || undefined} onClick={onPick}>
      <td><button type="button" className="job-open" title={job.title}>{job.title}</button></td>
      <td title={job.company}>{job.company}</td>
      <td title={job.location ?? undefined}>{job.location}</td>
      <td>{workMode(job)}</td>
      <td className="number">{pay(job)}</td>
      <td className="number">{job.posted_at && ago(job.posted_at)}</td>
      <td><Fit value={job.fit} reason={job.fit_reason} /></td>
      {interested && (
        <td>
          {job.progress && (
            <span className="progress" data-yours={waitsForYou(job.progress) || undefined}>{PROGRESS_LABELS[job.progress]}</span>
          )}
        </td>
      )}
      <td className="job-actions">
        {!job.application_id && job.status !== "accepted" && (
          <button type="button" className="icon-button" title="I'm interested" aria-label={`Interested in ${job.title}`} onClick={decide("accepted")}>
            <ThumbUp />
          </button>
        )}
        {interested && !job.application_id && (
          <button
            type="button"
            className="icon-button"
            aria-pressed={approved}
            disabled={!approved && (job.progress !== "to_approve" || job.closed_at !== null)}
            title={
              approved ? "Approved. Click to undo"
                : job.closed_at ? "This posting was taken down"
                : job.progress === "to_approve" ? "Approve the application, so an agent sends it"
                : "Can be approved once the application is prepared"
            }
            aria-label={`Approve the application for ${job.title}`}
            onClick={(event) => {
              event.stopPropagation();
              if (event.detail < 2) onApprove();
            }}
          >
            <Check />
          </button>
        )}
        {!job.application_id && job.status !== "rejected" && (
          <button type="button" className="icon-button" title="Not interested" aria-label={`Not interested in ${job.title}`} onClick={decide("rejected")}>
            <ThumbDown />
          </button>
        )}
        <a
          className="icon-button"
          href={job.url}
          target="_blank"
          rel="noreferrer"
          title="Open the posting"
          aria-label={`Open the posting for ${job.title}`}
          onClick={(event) => event.stopPropagation()}
        >
          <OpenOutside />
        </a>
      </td>
    </tr>
  );
}

function JobView({ id, progress, onChange, onUpdate }: { id: number; progress: Job["progress"]; onChange: () => Promise<void>; onUpdate: () => Promise<void> }) {
  const { data: job, error, reload } = useApi<JobDetail>(`/jobs/${id}`);
  const { run, busy, error: actionError } = useAction();
  const [opened, setOpened] = useState(false);

  useEffect(() => {
    if (actionError) void reload();
  }, [actionError, reload]);

  // The list can approve the open job.
  useEffect(() => void reload(), [progress, reload]);

  if (!job) return error ? <Status error={error} /> : <div className="center"><Loading /></div>;

  const act = (action: () => Promise<unknown>) =>
    run(async () => {
      await action();
      await Promise.all([reload(), onChange()]);
    });
  const decide = (status: Decision) => act(() => api(`/jobs/${id}`, "PATCH", { status }));
  const update = async () => { await Promise.all([reload(), onUpdate()]); };

  return (
    <article className="job">
      <header className="job-head">
        <p className="micro-label">{job.company}</p>
        <Title size="md">{job.title}</Title>
        <p className="job-facts">
          <span>{place(job)}</span>
          <span>{pay(job) ?? "Pay not stated"}</span>
          {job.posted_at && <span>Posted {day(job.posted_at)}</span>}
          {job.source_name && <span>From {job.source_name}</span>}
        </p>
        <div className="row">
          <a className="btn-primary" href={job.apply_url ?? job.url} target="_blank" rel="noreferrer" onClick={() => setOpened(true)}>
            Open application
          </a>
          {job.application_id ? (
            <span className="micro-label">Applied</span>
          ) : (
            <>
              <button
                type="button"
                className={opened ? "btn-primary btn-accent" : "btn-secondary"}
                disabled={busy}
                onClick={() => act(() => api("/applications", "POST", { job_id: id }))}
              >
                I applied
              </button>
              {job.status !== "accepted" && (
                <button type="button" className="btn-secondary" disabled={busy} onClick={() => decide("accepted")}>Interested</button>
              )}
              {job.status !== "rejected" && (
                <button type="button" className="btn-secondary" disabled={busy} onClick={() => decide("rejected")}>Not interested</button>
              )}
            </>
          )}
          {job.apply_url && job.apply_url !== job.url && (
            <a className="link" href={job.url} target="_blank" rel="noreferrer">View posting</a>
          )}
        </div>
        {actionError && <Status error={actionError} />}
        {job.closed_at && <p className="banner">This posting was taken down {ago(job.closed_at)}.</p>}
        {job.decided_by && (
          <p className="note">
            {DECIDERS[job.decided_by]}{job.rank ? `, rank ${job.rank}` : ""}{job.reason ? `: ${job.reason}` : ""}
          </p>
        )}
        <Steps job={job} onUpdate={update} />
      </header>
      <div className="job-text">
        {job.description ?? (
          job.decided_by === "filter"
            ? "The description isn't kept for jobs the filter rejects. View the posting to read it."
            : "No description was saved. View the posting to read it."
        )}
      </div>
    </article>
  );
}

/** A job's fit and, once you're interested, how far its resume and application are. */
function Steps({ job, onUpdate }: { job: JobDetail; onUpdate: () => Promise<void> }) {
  const interested = job.status === "accepted" && !job.application_id;
  const { run, busy, error } = useAction();
  const { data: resume, reload: reloadResume } = useApi<Resume | null>(interested ? `/jobs/${job.id}/resume` : null);
  const [asking, setAsking] = useState(false);
  const [draft, setDraft] = useState<Draft | null>(null);
  const prepared = ["needs_you", "to_approve", "approved", "sending", "check_sent"].includes(job.progress ?? "");

  const refresh = async () => { await Promise.all([onUpdate(), reloadResume()]); };
  const look = () => run(async () => setDraft(await api<Draft>(`/drafts/${job.id}`)));

  async function sendBack(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    const feedback = new FormData(event.currentTarget).get("feedback");
    const sent = await run(async () => {
      await api(`/jobs/${job.id}/resume/send-back`, "POST", { feedback });
      await refresh();
    });
    if (sent) setAsking(false);
  }

  return (
    <dl className="steps-left">
      <dt>Fit</dt>
      <dd>
        <span className="row">
          <select
            className="select"
            aria-label="Fit"
            disabled={busy}
            value={job.fit}
            onChange={(event) =>
              run(async () => {
                await api(`/jobs/${job.id}/fit`, "PUT", { fit: Number(event.target.value) });
                await onUpdate();
              })}
          >
            {!job.fit && <option value={0}>{FIT_LABELS[0]}</option>}
            {[5, 4, 3, 2, 1].map((n) => <option key={n} value={n}>{FIT_LABELS[n]}</option>)}
          </select>
          <Fit value={job.fit} />
          <span className="note">{job.fit_by === "user" ? "Rated by you" : job.fit_reason}</span>
        </span>
      </dd>
      {interested && (
        <>
          <dt>Resume</dt>
          <dd>
            {resume?.state === "ready" && resume.file ? (
              <span className="row">
                <a className="btn-secondary btn-small" href={resumeUrl(resume.file)} target="_blank" rel="noreferrer">Open resume</a>
                {!asking && <button type="button" className="link" onClick={() => setAsking(true)}>Ask for changes</button>}
              </span>
            ) : resume?.state === "waiting" ? (
              "Being checked and laid out"
            ) : resume?.state === "failed" ? (
              <>An agent will try again. {resume.problems.join(". ")}</>
            ) : resume?.state === "sent_back" ? (
              <>An agent will change it. You asked: {resume.feedback}</>
            ) : (
              "Not made yet"
            )}
            {asking && (
              <form className="form" onSubmit={sendBack}>
                <textarea className="textarea" name="feedback" rows={3} required aria-label="What should change" placeholder="What should change?" autoFocus />
                <span className="row">
                  <button className="btn-secondary btn-small" disabled={busy}>Send back</button>
                  <button type="button" className="link" onClick={() => setAsking(false)}>Cancel</button>
                </span>
              </form>
            )}
          </dd>
          <dt>Application</dt>
          <dd>
            {prepared ? (
              <span className="row">
                <span className="progress" data-yours={waitsForYou(job.progress) || undefined}>{PROGRESS_LABELS[job.progress!]}</span>
                <button type="button" className="btn-secondary btn-small" disabled={busy} onClick={look}>Look at it</button>
              </span>
            ) : (
              "Not started"
            )}
          </dd>
        </>
      )}
      {error && <dd className="steps-error"><Status error={error} /></dd>}
      {draft && (
        <DraftDialog
          key={draft.version}
          draft={draft}
          onClose={() => setDraft(null)}
          reload={async () => {
            await refresh();
            // Gone once it's been sent, or when it has to be prepared again.
            setDraft(await api<Draft>(`/drafts/${job.id}`).catch(() => null));
          }}
        />
      )}
    </dl>
  );
}

function AddJob({ onClose, onAdded }: { onClose: () => void; onAdded: () => void }) {
  const { run, busy, error } = useAction();

  async function submit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    const values = Object.fromEntries(new FormData(event.currentTarget));
    if (await run(() => api("/jobs", "POST", values))) onAdded();
  }

  return (
    <Dialog title="Add a job" onClose={onClose}>
      <form className="form" onSubmit={submit}>
        {[
          { name: "url", label: "Web address" },
          { name: "title", label: "Job title" },
          { name: "company", label: "Company" },
          { name: "location", label: "Location", optional: true },
        ].map((field) => (
          <label key={field.name} className="form-field">
            <span className="micro-label">{field.label}{field.optional && " (optional)"}</span>
            <span className="text-field">
              <input className="text-field-input" name={field.name} required={!field.optional} autoComplete="off" data-first={field.name === "url" || undefined} />
            </span>
          </label>
        ))}
        {error && <Status error={error} />}
        <button className="btn-primary" disabled={busy}>Add job</button>
      </form>
    </Dialog>
  );
}
