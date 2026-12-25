import { useState } from "react";
import { DataTransfer } from "../components/DataTransfer";
import { Dialog } from "../components/Dialog";
import { Status } from "../components/Status";
import { Title } from "../components/Title";
import { api, type CleanUp, type Cleared } from "../lib/api";
import { count, fileSize } from "../lib/format";
import { useAction, useApi } from "../lib/useApi";

export function SettingsPage() {
  const { data, error, reload } = useApi<CleanUp>("/clean-up");
  const { run, busy, error: problem } = useAction();
  const [asking, setAsking] = useState(false);
  const [cleared, setCleared] = useState<Cleared | null>(null);

  if (!data) return <Status error={error} loading />;

  const { old_resumes: resumes, old_descriptions: descriptions, keep_days: days } = data;
  const nothing = resumes.count + descriptions.count === 0;

  async function clear() {
    const ok = await run(async () => setCleared(await api<Cleared>("/clean-up", "POST")));
    if (!ok) return;
    setAsking(false);
    void reload();
  }

  return (
    <div className="page">
      <DataTransfer onImported={() => void reload()} />

      <section className="panel">
        <Title size="sm">Storage</Title>
        <dl className="facts facts--four">
          <div><dt>Database</dt><dd>{fileSize(data.database_bytes)}</dd></div>
          <div><dt>All resumes</dt><dd>{fileSize(data.resumes_bytes)}</dd></div>
          <div><dt>Old resumes</dt><dd>{resumes.count.toLocaleString()} · {fileSize(resumes.bytes)}</dd></div>
          <div><dt>Old job descriptions</dt><dd>{descriptions.count.toLocaleString()} · {fileSize(descriptions.bytes)}</dd></div>
        </dl>
        <p className="note">
          Old resumes are those a newer version replaced. Resumes and descriptions of jobs you didn't apply to are old {days} days
          after the posting closed, or after a job you rejected was last seen.
        </p>
        <div className="row">
          <button type="button" className="btn-secondary" disabled={nothing} onClick={() => setAsking(true)}>Clear old files</button>
          <span className="note" role="status">
            {cleared
              ? `Cleared ${count(cleared.resumes, "resume")} (${fileSize(cleared.resumes_bytes)}) and ${count(cleared.descriptions, "job description")}`
              : nothing && "There is nothing to clear"}
          </span>
        </div>
      </section>

      {asking && (
        <Dialog title="Clear old files?" onClose={() => setAsking(false)}>
          <p>
            This deletes {count(resumes.count, "old resume")} and {count(descriptions.count, "old job description")}. You can't undo it.
          </p>
          <p className="note">
            Your applications, the resumes sent with them, your documents and your saved answers stay. The database reuses the
            space of cleared descriptions for new ones, so its size doesn't go down right away.
          </p>
          {problem && <Status error={problem} />}
          <div className="row">
            <button type="button" className="btn-secondary btn-danger" disabled={busy} onClick={clear}>Clear old files</button>
            <button type="button" className="btn-secondary" data-first onClick={() => setAsking(false)}>Keep them</button>
          </div>
        </Dialog>
      )}
    </div>
  );
}
