import { useEffect, useState, type FormEvent } from "react";
import { Dialog } from "../components/Dialog";
import { Status } from "../components/Status";
import { api, type Source } from "../lib/api";
import { ago } from "../lib/format";
import { useAction, useApi } from "../lib/useApi";

/** Whether the finder, a separate service, still has to get to this source. */
function awaitsFinder(source: Source) {
  return source.enabled && source.reader !== "agent" && (source.reader === "detect" || source.check_requested || !source.last_checked_at);
}

function state(source: Source) {
  if (!source.enabled) return "Paused";
  if (awaitsFinder(source)) return "Waiting for the finder";
  if (source.check_requested) return "Waiting for an agent";
  return source.last_checked_at ? ago(source.last_checked_at) : "Not yet";
}

const KINDS: Record<Source["kind"], string> = { company: "Company", board: "Job board" };

type Column = "name" | "kind" | "industry" | "reader" | "checked" | "matches";
type Sort = { column: Column; descending: boolean };

const COLUMNS: { id: Column; label: string; number?: boolean }[] = [
  { id: "name", label: "Site" },
  { id: "kind", label: "Type" },
  { id: "industry", label: "Industry" },
  { id: "reader", label: "Read by" },
  { id: "checked", label: "Last checked" },
  { id: "matches", label: "Open matches", number: true },
];

function sorted(sources: Source[], { column, descending }: Sort) {
  const direction = descending ? -1 : 1;
  const byName = (a: Source, b: Source) => a.name.localeCompare(b.name, "en", { sensitivity: "base" });
  return [...sources].sort((a, b) => {
    let order = 0;
    if (column === "name") return byName(a, b) * direction;
    if (column === "industry") {
      // Most sites have no industry, so those stay at the bottom either way.
      if (!a.industry || !b.industry) return Number(!a.industry) - Number(!b.industry) || byName(a, b);
      order = a.industry.localeCompare(b.industry);
    }
    if (column === "kind") order = KINDS[a.kind].localeCompare(KINDS[b.kind]);
    if (column === "reader") order = readBy(a).localeCompare(readBy(b));
    if (column === "matches") order = a.open_jobs - b.open_jobs;
    if (column === "checked") {
      // Sites that were never checked have no date to compare, so they stay at the bottom either way.
      if (!a.last_checked_at || !b.last_checked_at) {
        return Number(!a.last_checked_at) - Number(!b.last_checked_at) || byName(a, b);
      }
      order = Date.parse(a.last_checked_at) - Date.parse(b.last_checked_at);
    }
    return order * direction || byName(a, b);
  });
}

function readBy(source: Source) {
  if (source.reader === "detect") return "Finding out";
  if (source.reader === "agent" || !source.feed) return "AI agent";
  if (source.feed === "smartrecruiters") return "SmartRecruiters feed";
  return `${source.feed[0].toUpperCase()}${source.feed.slice(1)} feed`;
}

const ROWS = 50;

export function SourcesPage() {
  const { data, error, reload } = useApi<Source[]>("/sources");
  const { run, busy, error: actionError } = useAction();
  const [editing, setEditing] = useState<Source | null>(null);
  const [search, setSearch] = useState("");
  const [kind, setKind] = useState("");
  const [reader, setReader] = useState("");
  const [industry, setIndustry] = useState("");
  const [page, setPage] = useState(0);
  const [sort, setSort] = useState<Sort>({ column: "name", descending: false });
  const [adding, setAdding] = useState(false);

  const waiting = data?.some((source) => awaitsFinder(source)) ?? false;
  useEffect(() => {
    if (!waiting) return;
    const timer = setInterval(reload, 5000);
    return () => clearInterval(timer);
  }, [waiting, reload]);

  const act = (action: () => Promise<unknown>) =>
    run(async () => {
      await action();
      await reload();
    });

  if (!data) return <Status error={error} loading />;

  const readers = [...new Set(data.map(readBy))].sort();
  // The last source of a kind can change while its filter is on. Then the filter no longer applies.
  const picked = readers.includes(reader) ? reader : "";
  const industries = [...new Set(data.map((s) => s.industry ?? ""))].filter(Boolean).sort();
  const pickedIndustry = industries.includes(industry) ? industry : "";
  const rows = sorted(
    data.filter(
      (s) =>
        (!kind || s.kind === kind) &&
        (!picked || readBy(s) === picked) &&
        (!pickedIndustry || s.industry === pickedIndustry) &&
        `${s.name} ${s.url}`.toLowerCase().includes(search.trim().toLowerCase()),
    ),
    sort,
  );

  const pages = Math.max(Math.ceil(rows.length / ROWS), 1);
  const shown = Math.min(page, pages - 1);

  /** Text starts from A. Dates and counts start from the newest and the most. */
  function sortBy(column: Column) {
    setPage(0);
    setSort((now) =>
      now.column === column
        ? { column, descending: !now.descending }
        : { column, descending: column === "checked" || column === "matches" },
    );
  }

  function turnPage(by: 1 | -1) {
    const next = shown + by;
    if (next < 0 || next >= pages) return;
    setPage(next);
    window.scrollTo(0, 0);
  }

  return (
    <div className="page">
      {(actionError || error) && <Status error={actionError ?? error} />}
      <div className="toolbar">
        <p className="micro-label">{rows.length === data.length ? data.length : `${rows.length} of ${data.length}`} sources</p>
        <select className="select toolbar-filter" aria-label="Type" value={kind} onChange={(event) => { setKind(event.target.value); setPage(0); }}>
          <option value="">All types</option>
          <option value="company">Companies ({data.filter((s) => s.kind === "company").length})</option>
          <option value="board">Job boards ({data.filter((s) => s.kind === "board").length})</option>
        </select>
        <select className="select" aria-label="Read by" value={picked} onChange={(event) => { setReader(event.target.value); setPage(0); }}>
          <option value="">Read by anyone</option>
          {readers.map((name) => <option key={name} value={name}>{name} ({data.filter((s) => readBy(s) === name).length})</option>)}
        </select>
        <select className="select" aria-label="Industry" value={pickedIndustry} onChange={(event) => { setIndustry(event.target.value); setPage(0); }}>
          <option value="">Any industry</option>
          {industries.map((name) => <option key={name} value={name}>{capital(name)} ({data.filter((s) => s.industry === name).length})</option>)}
        </select>
        <label className="text-field toolbar-search">
          <span className="visually-hidden">Search sources</span>
          <input className="text-field-input" type="search" placeholder="Search" value={search} onChange={(event) => { setSearch(event.target.value); setPage(0); }} />
        </label>
        <button type="button" className="btn-secondary" disabled={busy} onClick={() => act(() => api("/sources/check", "POST"))}>
          Check all
        </button>
        <button type="button" className="btn-secondary" onClick={() => setAdding(true)}>Add source</button>
      </div>
      {rows.length === 0 ? (
        <Status>{data.length ? "No source matches that search and filter." : "No sources yet. Your agent adds them with you during the set-up, or press “Add source”."}</Status>
      ) : (
        <table className="table">
          <thead>
            <tr>
              {COLUMNS.map(({ id, label, number }) => (
                <th key={id} className={number ? "number" : undefined} aria-sort={sort.column !== id ? undefined : sort.descending ? "descending" : "ascending"}>
                  <button type="button" className="sort" onClick={() => sortBy(id)}>
                    {label}
                    <span aria-hidden="true">{sort.column !== id ? "" : sort.descending ? "↓" : "↑"}</span>
                  </button>
                </th>
              ))}
              <th><span className="visually-hidden">Actions</span></th>
            </tr>
          </thead>
          <tbody>
            {rows.slice(shown * ROWS, (shown + 1) * ROWS).map((source) => (
              <tr key={source.id} data-off={!source.enabled || undefined}>
                <td className="table-main">
                  <strong>{source.name}</strong>
                  <a className="note" href={source.url} target="_blank" rel="noreferrer">{source.url.replace(/^https?:\/\/(www\.)?/, "")}</a>
                </td>
                <td className="nowrap"><span className="kind" data-kind={source.kind}>{KINDS[source.kind]}</span></td>
                <td className="nowrap">{source.industry && capital(source.industry)}</td>
                <td className="nowrap">{readBy(source)}</td>
                <td>
                  {state(source)}
                  {source.last_error && <span className="problem">{source.last_error}</span>}
                </td>
                <td className="number">{source.open_jobs}</td>
                <td className="table-actions">
                  <button type="button" className="btn-secondary btn-small" disabled={!source.enabled || source.check_requested} onClick={() => act(() => api(`/sources/${source.id}/check`, "POST"))}>
                    Check
                  </button>
                  <button type="button" className="btn-secondary btn-small" onClick={() => act(() => api(`/sources/${source.id}`, "PATCH", { enabled: !source.enabled }))}>
                    {source.enabled ? "Pause" : "Turn on"}
                  </button>
                  <button type="button" className="btn-secondary btn-small" onClick={() => setEditing(source)}>Edit</button>
                </td>
              </tr>
            ))}
          </tbody>
        </table>
      )}
      {pages > 1 && (
        <nav className="pager" aria-label="Pages of sources">
          <button type="button" className="btn-secondary btn-small" aria-keyshortcuts="Q" disabled={shown === 0} onClick={() => turnPage(-1)}>Previous<kbd>Q</kbd></button>
          <span className="micro-label" aria-live="polite">Page {shown + 1} of {pages}</span>
          <button type="button" className="btn-secondary btn-small" aria-keyshortcuts="E" disabled={shown + 1 >= pages} onClick={() => turnPage(1)}>Next<kbd>E</kbd></button>
        </nav>
      )}
      <PageKeys enabled={!adding && !editing} turnPage={turnPage} />
      {adding && <AddSource onClose={() => setAdding(false)} reload={reload} />}
      {editing && <EditSource source={editing} onClose={() => setEditing(null)} reload={reload} />}
    </div>
  );
}

function capital(text: string) {
  return text[0].toUpperCase() + text.slice(1);
}

/** Q and E turn the page, as on the Jobs page. */
function PageKeys({ enabled, turnPage }: { enabled: boolean; turnPage: (by: 1 | -1) => void }) {
  useEffect(() => {
    function onKey(event: KeyboardEvent) {
      if (!enabled || event.ctrlKey || event.metaKey || event.altKey) return;
      if ((event.target as Element).closest("input, textarea, select")) return;
      const key = event.key.toLowerCase();
      if (key === "q") turnPage(-1);
      if (key === "e") turnPage(1);
    }
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
  });
  return null;
}

function AddSource({ onClose, reload }: { onClose: () => void; reload: () => Promise<void> }) {
  const { run, busy, error } = useAction();

  async function add(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    const { kind, ...values } = Object.fromEntries(new FormData(event.currentTarget));
    const added = await run(async () => {
      await api("/sources", "POST", { ...values, kind: kind || null });
      await reload();
    });
    if (added) onClose();
  }

  return (
    <Dialog title="Add a source" onClose={onClose}>
      <form className="form" onSubmit={add}>
        <label className="form-field">
          <span className="micro-label">Address of a job site or careers page</span>
          <span className="text-field"><input className="text-field-input" name="url" required autoComplete="off" data-first /></span>
        </label>
        <label className="form-field">
          <span className="micro-label">Name (optional)</span>
          <span className="text-field"><input className="text-field-input" name="name" autoComplete="off" /></span>
        </label>
        <label className="form-field">
          <span className="micro-label">Type</span>
          <select className="select" name="kind">
            <option value="">Work it out from the address</option>
            <option value="company">Company: its own jobs</option>
            <option value="board">Job board: jobs from many companies</option>
          </select>
        </label>
        <p className="note">
          Sites with a public feed are read automatically every few hours. Your scheduled find-jobs agent browses the rest.
        </p>
        {error && <Status error={error} />}
        <button className="btn-primary" disabled={busy}>Add source</button>
      </form>
    </Dialog>
  );
}

function EditSource({ source, onClose, reload }: { source: Source; onClose: () => void; reload: () => Promise<void> }) {
  const { run, busy, error } = useAction();
  const [removing, setRemoving] = useState(false);

  async function finish(action: () => Promise<unknown>) {
    const done = await run(async () => {
      await action();
      await reload();
    });
    if (done) onClose();
  }

  function save(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    const { method, ...values } = Object.fromEntries(new FormData(event.currentTarget));
    const before = source.reader === "agent" ? "agent" : "auto";
    void finish(() => api(`/sources/${source.id}`, "PATCH", method === before ? values : { ...values, method }));
  }

  return (
    <Dialog title="Edit source" onClose={onClose}>
      <form className="form" onSubmit={save}>
        <label className="form-field">
          <span className="micro-label">Name</span>
          <span className="text-field"><input className="text-field-input" name="name" defaultValue={source.name} required /></span>
        </label>
        <label className="form-field">
          <span className="micro-label">Web address</span>
          <span className="text-field"><input className="text-field-input" name="url" defaultValue={source.url} required /></span>
        </label>
        <label className="form-field">
          <span className="micro-label">Type</span>
          <select className="select" name="kind" defaultValue={source.kind}>
            <option value="company">Company: its own jobs</option>
            <option value="board">Job board: jobs from many companies</option>
          </select>
        </label>
        <label className="form-field">
          <span className="micro-label">Industry (its jobs come up a little earlier)</span>
          <span className="text-field"><input className="text-field-input" name="industry" defaultValue={source.industry ?? ""} maxLength={60} autoComplete="off" /></span>
        </label>
        <label className="form-field">
          <span className="micro-label">Read by</span>
          <select className="select" name="method" defaultValue={source.reader === "agent" ? "agent" : "auto"}>
            <option value="auto">Public feed, if it has one</option>
            <option value="agent">AI agent</option>
          </select>
        </label>
        {error && <Status error={error} />}
        <div className="row row--spread">
          {removing ? (
            <span className="row">
              <button type="button" className="btn-secondary btn-danger" disabled={busy} onClick={() => finish(() => api(`/sources/${source.id}`, "DELETE"))}>Remove it</button>
              <button type="button" className="btn-secondary" onClick={() => setRemoving(false)}>Keep it</button>
            </span>
          ) : (
            <button type="button" className="btn-secondary" onClick={() => setRemoving(true)}>Remove</button>
          )}
          <button className="btn-primary" disabled={busy}>Save</button>
        </div>
        {removing && <p className="note">Jobs already found on this site stay.</p>}
      </form>
    </Dialog>
  );
}
