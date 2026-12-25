import { useRef, useState, type ChangeEvent } from "react";
import { Dialog } from "./Dialog";
import { Status } from "./Status";
import { Title } from "./Title";
import { api, type DataCounts, type DataFile } from "../lib/api";
import { count } from "../lib/format";
import { useAction } from "../lib/useApi";

type Picked = { file: File; content: DataFile };

/** Saves everything in this installation as one file, and replaces everything with such a file. */
export function DataTransfer({ onImported }: { onImported: () => void }) {
  const input = useRef<HTMLInputElement>(null);
  const [picked, setPicked] = useState<Picked | null>(null);
  const [done, setDone] = useState(false);
  const looking = useAction();

  async function open(event: ChangeEvent<HTMLInputElement>) {
    const file = event.target.files?.[0];
    // So picking the same file again counts as a change.
    event.target.value = "";
    if (!file) return;
    setDone(false);
    await looking.run(async () => setPicked({ file, content: await api<DataFile>("/data-file/look", "POST", file) }));
  }

  return (
    <section className="panel">
      <Title size="sm">All your data</Title>
      <p className="note">
        One file with your jobs, applications, sources, documents, answers, preferences and resumes. Use it to move to another
        Mac, or to keep a copy. It has personal details, so keep it to yourself.
      </p>
      <div className="row">
        <a className="btn-secondary" href="/api/data-file" download="career-blops.blops">Export everything</a>
        <button type="button" className="btn-secondary" disabled={looking.busy} onClick={() => input.current?.click()}>Import</button>
        <input ref={input} type="file" aria-label="File to import" hidden onChange={open} />
        <span className="note" role="status">{looking.busy ? "Reading the file…" : done && "Imported"}</span>
      </div>
      {looking.error && <Status error={looking.error} />}

      {picked && (
        <ImportDialog
          {...picked}
          onClose={() => setPicked(null)}
          onImported={() => {
            setPicked(null);
            setDone(true);
            onImported();
          }}
        />
      )}
    </section>
  );
}

function ImportDialog({ file, content, onClose, onImported }: Picked & { onClose: () => void; onImported: () => void }) {
  const { run, busy, error } = useAction();
  // Closing it wouldn't stop the import.
  const close = () => { if (!busy) onClose(); };

  async function load() {
    if (await run(() => api("/data-file", "POST", file))) onImported();
  }

  return (
    <Dialog title="Replace everything?" onClose={close}>
      <p>
        The file has {summary(content.file)}, exported on {new Date(content.file.exported_at).toLocaleString()}.
      </p>
      <p>
        It replaces everything here: {summary(content.here)}, and your documents, answers and preferences. You can't undo it, so
        export first if you want to keep any of that.
      </p>
      <p className="note">
        Don't do this while an agent is working. Applications you approved but that weren't sent have to be approved again.
      </p>
      {error && <Status error={error} />}
      <div className="row">
        <button type="button" className="btn-secondary btn-danger" disabled={busy} onClick={load}>
          {busy ? "Importing…" : "Replace everything"}
        </button>
        <button type="button" className="btn-secondary" data-first disabled={busy} onClick={close}>Cancel</button>
      </div>
    </Dialog>
  );
}

function summary({ applications, jobs, sources }: DataCounts) {
  return `${count(applications, "application")}, ${count(jobs, "job")} and ${count(sources, "source")}`;
}
