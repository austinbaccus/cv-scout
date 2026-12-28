import { useState, type FormEvent } from "react";
import { api, resumeUrl, type Draft } from "../lib/api";
import { pay, place, PROGRESS_LABELS, waitsForYou } from "../lib/format";
import { useAction } from "../lib/useApi";
import { CopyBlock } from "./CopyBlock";
import { Dialog } from "./Dialog";
import { Status } from "./Status";

/** One prepared application: what will be sent, what is missing, and what you can do about it. */
export function DraftDialog({ draft: d, onClose, reload }: { draft: Draft; onClose: () => void; reload: () => Promise<unknown> }) {
  const { run, busy, error } = useAction();
  const [editing, setEditing] = useState(false);
  const editable = ["needs_you", "to_approve", "approved"].includes(d.progress);
  const asks = editable && (editing || d.missing.length > 0);

  async function act(action: () => Promise<unknown>, close = true) {
    const done = await run(async () => {
      await action();
      await reload();
    });
    if (done && close) onClose();
  }

  function save(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    const answers = Object.fromEntries(new FormData(event.currentTarget));
    void act(() => api(`/drafts/${d.job_id}`, "PATCH", { version: d.version, answers }), false);
  }

  const path = `/drafts/${d.job_id}`;
  const applied = () => act(() => api("/applications", "POST", { job_id: d.job_id }));

  return (
    <Dialog title={d.company} wide onClose={onClose}>
      <p className="dialog-lead">{d.title}</p>
      <p className="job-facts">
        <span className="progress" data-yours={waitsForYou(d.progress) || undefined}>{PROGRESS_LABELS[d.progress]}</span>
        <span>{place(d)}</span>
        {pay(d) && <span>{pay(d)}</span>}
      </p>
      <p className="row">
        {d.resume && <a className="btn-secondary btn-small" href={resumeUrl(d.resume)} target="_blank" rel="noreferrer">Open resume</a>}
        <a className="btn-secondary btn-small" href={d.form_url} target="_blank" rel="noreferrer">Open form</a>
        <a className="link" href={d.url} target="_blank" rel="noreferrer">View posting</a>
      </p>
      {d.progress === "check_sent" && (
        <p className="banner">An agent may have sent this, but saw no confirmation. Look for a confirmation email first, then say what happened.</p>
      )}
      {d.blocker && (
        <p className="banner">{d.blocker} You have to send this one yourself: open the form, copy the answers below, and press “I applied”.</p>
      )}
      {d.note && d.note !== d.blocker && <p className="note">{d.note}</p>}

      <form className="form" onSubmit={save}>
        {editable && d.missing.map((m) => (
          <label key={m.question} className="form-field">
            <span>{m.question}{!m.required && <span className="note"> (optional)</span>}</span>
            {m.options?.length ? (
              <select className="select" name={m.question} defaultValue="">
                <option value="">Choose</option>
                {m.options.map((option) => <option key={option}>{option}</option>)}
              </select>
            ) : (
              <textarea className="textarea" name={m.question} rows={2} />
            )}
            {m.why && <span className="note">{m.why}</span>}
          </label>
        ))}
        <dl className="answers">
          {d.answers.map((a) => (
            <div key={a.question}>
              <dt>
                {a.question}
                {a.source === "written" && <span className="note"> · Written by the agent</span>}
              </dt>
              {editing && editable ? (
                <dd><textarea className="textarea" name={a.question} rows={a.answer.length > 120 ? 6 : 2} defaultValue={a.answer} aria-label={a.question} /></dd>
              ) : (
                <dd><CopyBlock text={a.answer} label={`the answer to ${a.question}`} /></dd>
              )}
            </div>
          ))}
        </dl>
        {asks && (
          <span className="row">
            <button className="btn-primary" disabled={busy}>Save answers</button>
            {editing && <button type="button" className="btn-secondary" onClick={() => setEditing(false)}>Cancel</button>}
          </span>
        )}
      </form>
      {error && <Status error={error} />}

      <div className="row row--spread">
        <span className="row">
          {editable && !editing && d.answers.length > 0 && (
            <button type="button" className="btn-secondary" onClick={() => setEditing(true)}>Edit answers</button>
          )}
          {editable && (
            <button type="button" className="btn-secondary" disabled={busy} title="An agent reads the form and fills it in from scratch" onClick={() => act(() => api(path, "DELETE"))}>
              Prepare again
            </button>
          )}
          {editable && (
            <button type="button" className="btn-secondary" disabled={busy} onClick={() => act(() => api(`/jobs/${d.job_id}`, "PATCH", { status: "rejected" }))}>
              Not interested
            </button>
          )}
        </span>
        <span className="row">
          {d.progress === "needs_you" && (
            <button type="button" className={d.blocker ? "btn-primary" : "btn-secondary"} disabled={busy} onClick={applied}>I applied</button>
          )}
          {d.progress === "to_approve" && !editing && (
            <button
              type="button"
              className="btn-primary"
              disabled={busy}
              onClick={() => act(() => api("/drafts/approve", "POST", { drafts: [{ job_id: d.job_id, version: d.version }] }))}
            >
              Approve
            </button>
          )}
          {d.progress === "approved" && (
            <button type="button" className="btn-secondary" disabled={busy} onClick={() => act(() => api(`${path}/unapprove`, "POST"), false)}>
              Don't send it yet
            </button>
          )}
          {d.progress === "check_sent" && (
            <>
              <button type="button" className="btn-secondary" disabled={busy} onClick={() => act(() => api(`${path}/settle`, "POST", { sent: false }), false)}>It wasn't sent</button>
              <button type="button" className="btn-primary" disabled={busy} onClick={() => act(() => api(`${path}/settle`, "POST", { sent: true }))}>It was sent</button>
            </>
          )}
        </span>
      </div>
    </Dialog>
  );
}
