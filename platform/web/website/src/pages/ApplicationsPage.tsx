import { useState, type FormEvent } from "react";
import { Dialog } from "../components/Dialog";
import { DraftDialog } from "../components/DraftDialog";
import { Fit } from "../components/Fit";
import { StageTrack } from "../components/StageTrack";
import { Status } from "../components/Status";
import { Tabs } from "../components/Tabs";
import { api, resumeUrl, type Application, type Draft, type Outcome, type Stage } from "../lib/api";
import {
  day, isActive, OUTCOME_LABELS, outcomesFor, pay, place, PROGRESS_LABELS, STAGE_LABELS, STAGES, waitsForYou,
} from "../lib/format";
import { useAction, useApi } from "../lib/useApi";

type View = "to_send" | "active" | "decided" | "all";

const EMPTY: Record<View, string> = {
  to_send: "Nothing is waiting to be sent. Applications an agent has prepared show up here for your approval.",
  active: "No active applications. When you apply to something, press “I applied” on the Jobs page.",
  decided: "No final answers yet.",
  all: "No applications yet. When you apply to something, press “I applied” on the Jobs page.",
};

export function ApplicationsPage() {
  const [picked, setView] = useState<View | null>(null);
  const [search, setSearch] = useState("");
  const [openId, setOpenId] = useState<number | null>(null);
  const { data, error, reload } = useApi<Application[]>("/applications?state=all");
  const { data: drafts, error: draftsError, reload: reloadDrafts } = useApi<Draft[]>("/drafts");
  const { run, error: actionError } = useAction();

  if (!data || !drafts) return <Status error={error ?? draftsError} loading />;

  // Opens on what is waiting for you, if anything is.
  const view = picked ?? (drafts.some((d) => waitsForYou(d.progress)) ? "to_send" : "active");

  const active = data.filter((a) => isActive(a.outcome));
  const inView = view === "all" ? data : view === "active" ? active : data.filter((a) => !isActive(a.outcome));
  const words = search.toLowerCase().split(/\s+/);
  const matches = (a: Application | Draft) => {
    const text = `${a.company} ${a.title} ${a.location ?? ""}`.toLowerCase();
    return words.every((word) => text.includes(word));
  };
  const rows = inView.filter(matches);
  const open = data.find((a) => a.id === openId);

  const change = (id: number, body: object) =>
    run(async () => {
      await api(`/applications/${id}`, "PATCH", body);
      await reload();
    });

  return (
    <div className="page">
      <div className="toolbar">
        <Tabs
          label="Which applications"
          current={view}
          onPick={setView}
          tabs={[
            { id: "to_send", label: `To send ${drafts.length}` },
            { id: "active", label: `Active ${active.length}` },
            { id: "decided", label: `Decided ${data.length - active.length}` },
            { id: "all", label: `All ${data.length}` },
          ]}
        />
        <label className="text-field toolbar-search">
          <span className="visually-hidden">Search applications</span>
          <input
            className="text-field-input"
            type="search"
            placeholder="Search"
            value={search}
            onChange={(event) => setSearch(event.target.value)}
          />
        </label>
      </div>
      {(actionError || error || draftsError) && <Status error={actionError ?? error ?? draftsError} />}
      {view === "to_send" ? (
        <ToSend
          drafts={drafts.filter(matches)}
          empty={search.trim() ? "Nothing matches that search." : EMPTY.to_send}
          reload={() => Promise.all([reload(), reloadDrafts()])}
        />
      ) : rows.length === 0 ? (
        <Status>{search.trim() ? "Nothing matches that search." : EMPTY[view]}</Status>
      ) : (
        <table className="table">
          <thead>
            <tr>
              <th>Job</th><th>Applied</th><th>Progress</th><th>Got to</th><th>Result</th><th>Fit</th><th><span className="visually-hidden">Actions</span></th>
            </tr>
          </thead>
          <tbody>
            {rows.map((a) => (
              <tr key={a.id}>
                <td className="table-main">
                  <button type="button" className="table-open" onClick={() => setOpenId(a.id)}>{a.company}</button>
                  <span className="note">{a.title}</span>
                </td>
                <td className="nowrap">{day(a.applied_at)}</td>
                <td><StageTrack stage={a.stage} outcome={a.outcome} /></td>
                <td><StageSelect application={a} onChange={(stage) => change(a.id, { stage })} /></td>
                <td><OutcomeSelect application={a} onChange={(outcome) => change(a.id, { outcome })} /></td>
                <td><Fit value={a.fit} /></td>
                <td className="table-actions">
                  <a className="btn-secondary btn-small" href={a.apply_url ?? a.url} target="_blank" rel="noreferrer">Open site</a>
                  <button type="button" className="btn-secondary btn-small" onClick={() => setOpenId(a.id)}>Details</button>
                </td>
              </tr>
            ))}
          </tbody>
        </table>
      )}
      {open && <Details key={open.id} application={open} onClose={() => setOpenId(null)} reload={reload} />}
    </div>
  );
}

/** Applications an agent prepared. Nothing is sent until it's approved here. */
function ToSend({ drafts, empty, reload }: { drafts: Draft[]; empty: string; reload: () => Promise<unknown> }) {
  const [openId, setOpenId] = useState<number | null>(null);
  const [skipped, setSkipped] = useState<number[]>([]);
  const { run, busy, error } = useAction();

  if (drafts.length === 0) return <Status>{empty}</Status>;

  const ready = drafts.filter((d) => d.progress === "to_approve");
  const chosen = ready.filter((d) => !skipped.includes(d.job_id));
  const open = drafts.find((d) => d.job_id === openId);

  const approve = () =>
    run(async () => {
      try {
        await api("/drafts/approve", "POST", { drafts: chosen.map(({ job_id, version }) => ({ job_id, version })) });
      } finally {
        await reload();
      }
    });

  return (
    <>
      <div className="row row--spread">
        <p className="note">
          {ready.length > 0
            ? "Look through these and untick any you don't want. An agent sends the approved ones on its next run."
            : "Nothing is waiting for your approval right now."}
        </p>
        {ready.length > 0 && (
          <button type="button" className="btn-primary" disabled={busy || chosen.length === 0} onClick={approve}>
            Approve {chosen.length}
          </button>
        )}
      </div>
      {error && <Status error={error} />}
      <table className="table">
        <thead>
          <tr>
            <th><span className="visually-hidden">Include</span></th>
            <th>Job</th><th>Progress</th><th>Left to do</th><th>Fit</th><th>Resume</th>
            <th><span className="visually-hidden">Actions</span></th>
          </tr>
        </thead>
        <tbody>
          {drafts.map((d) => (
            <tr key={d.job_id}>
              <td>
                {d.progress === "to_approve" && (
                  <input
                    type="checkbox"
                    className="checkbox-input"
                    aria-label={`Include ${d.title} at ${d.company}`}
                    checked={!skipped.includes(d.job_id)}
                    onChange={(event) =>
                      setSkipped(event.target.checked ? skipped.filter((id) => id !== d.job_id) : [...skipped, d.job_id])}
                  />
                )}
              </td>
              <td className="table-main">
                <button type="button" className="table-open" onClick={() => setOpenId(d.job_id)}>{d.company}</button>
                <span className="note">{d.title}</span>
              </td>
              <td className="nowrap"><span className="progress" data-yours={waitsForYou(d.progress) || undefined}>{PROGRESS_LABELS[d.progress]}</span></td>
              <td>{leftToDo(d)}</td>
              <td><Fit value={d.fit} /></td>
              <td>{d.resume && <a className="link" href={resumeUrl(d.resume)} target="_blank" rel="noreferrer">Open</a>}</td>
              <td className="table-actions">
                <button type="button" className="btn-secondary btn-small" onClick={() => setOpenId(d.job_id)}>Look</button>
              </td>
            </tr>
          ))}
        </tbody>
      </table>
      {open && <DraftDialog key={`${open.job_id}-${open.version}`} draft={open} onClose={() => setOpenId(null)} reload={reload} />}
    </>
  );
}

function leftToDo(d: Draft) {
  if (d.progress === "check_sent") return "Find out whether it was sent";
  if (d.progress !== "needs_you") return d.note;
  const questions = d.missing.length && `Answer ${d.missing.length} ${d.missing.length === 1 ? "question" : "questions"}`;
  return [questions, d.blocker].filter(Boolean).join(". ");
}

function StageSelect({ application, onChange }: { application: Application; onChange: (stage: Stage) => void }) {
  return (
    <select
      className="select"
      aria-label={`How far ${application.company} got`}
      value={application.stage}
      onChange={(event) => onChange(event.target.value as Stage)}
    >
      {STAGES.map((stage) => <option key={stage} value={stage}>{STAGE_LABELS[stage]}</option>)}
    </select>
  );
}

function OutcomeSelect({ application, onChange }: { application: Application; onChange: (outcome: Outcome) => void }) {
  return (
    <select
      className="select"
      data-outcome={application.outcome}
      aria-label={`Result at ${application.company}`}
      value={application.outcome}
      onChange={(event) => onChange(event.target.value as Outcome)}
    >
      {outcomesFor(application.stage).map((o) => <option key={o} value={o}>{OUTCOME_LABELS[o]}</option>)}
    </select>
  );
}

/** A date as an <input type="date"> wants it, in local time. */
function dateValue(iso: string) {
  const d = new Date(iso);
  return [d.getFullYear(), String(d.getMonth() + 1).padStart(2, "0"), String(d.getDate()).padStart(2, "0")].join("-");
}

function Details({ application: a, onClose, reload }: { application: Application; onClose: () => void; reload: () => Promise<void> }) {
  const { data: resumes } = useApi<{ name: string }[]>("/resumes");
  const { run, busy, error } = useAction();
  const [removing, setRemoving] = useState(false);

  async function save(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    const form = new FormData(event.currentTarget);
    const date = form.get("applied_at") as string;
    const saved = await run(async () => {
      await api(`/applications/${a.id}`, "PATCH", {
        notes: form.get("notes"),
        resume: form.get("resume") || null,
        // Noon, so the day can't shift with the time zone.
        applied_at: date && date !== dateValue(a.applied_at) ? new Date(`${date}T12:00`).toISOString() : null,
      });
      await reload();
    });
    if (saved) onClose();
  }

  async function remove() {
    const removed = await run(async () => {
      await api(`/applications/${a.id}`, "DELETE");
      await reload();
    });
    if (removed) onClose();
  }

  return (
    <Dialog title={a.company} wide onClose={onClose}>
      <p className="dialog-lead">{a.title}</p>
      <p className="job-facts">
        <span>{place(a)}</span>
        {pay(a) && <span>{pay(a)}</span>}
        <a className="link" href={a.url} target="_blank" rel="noreferrer">View posting</a>
      </p>
      <ol className="timeline">
        {a.events.map((event, i) => (
          <li key={i}>
            <span className="cell" data-fill={isActive(event.outcome) || event.outcome === "offer" ? "live" : "over"} />
            <span>{STAGE_LABELS[event.stage]}{event.outcome !== "no_response" && ` · ${OUTCOME_LABELS[event.outcome]}`}</span>
            <span className="note">{day(event.at)}</span>
          </li>
        ))}
      </ol>
      <form className="form" onSubmit={save}>
        <label className="form-field">
          <span className="micro-label">Applied on</span>
          <span className="text-field"><input className="text-field-input" type="date" name="applied_at" defaultValue={dateValue(a.applied_at)} /></span>
        </label>
        {(a.resume || !!resumes?.length) && (
          <label className="form-field">
            <span className="micro-label">Resume sent</span>
            <span className="row">
              <select className="select" name="resume" defaultValue={a.resume ?? ""} key={resumes?.length}>
                {!a.resume && <option value="">Not recorded</option>}
                {[...new Set([a.resume, ...(resumes ?? []).map((r) => r.name)])].filter((n) => n !== null).map((name) => (
                  <option key={name} value={name}>{name}</option>
                ))}
              </select>
              {a.resume && <a className="link" href={resumeUrl(a.resume)} target="_blank" rel="noreferrer">Open</a>}
            </span>
          </label>
        )}
        <label className="form-field">
          <span className="micro-label">Notes</span>
          <textarea className="textarea" name="notes" rows={4} defaultValue={a.notes} />
        </label>
        {error && <Status error={error} />}
        <div className="row row--spread">
          {removing ? (
            <span className="row">
              <button type="button" className="btn-secondary btn-danger" disabled={busy} onClick={remove}>Remove it</button>
              <button type="button" className="btn-secondary" onClick={() => setRemoving(false)}>Keep it</button>
            </span>
          ) : (
            <button type="button" className="btn-secondary" onClick={() => setRemoving(true)}>I didn't apply</button>
          )}
          <button className="btn-primary" disabled={busy}>Save</button>
        </div>
        {removing && <p className="note">This deletes the application with its history and notes. The job goes back to where it was before.</p>}
      </form>
    </Dialog>
  );
}
