import { useRef, useState, type ChangeEvent } from "react";
import { Dialog } from "./Dialog";
import { Status } from "./Status";
import { api, PROFILE_FORMATS, type ProfileFile, type ProfilePart } from "../lib/api";
import { useAction } from "../lib/useApi";

const PARTS: { id: ProfilePart; label: string; effect: string }[] = [
  { id: "experience", label: "Experience", effect: "Replaces your experience." },
  {
    id: "form_answers",
    label: "Common answers for forms",
    effect: "Replaces your form answers. Answers you gave on applications are added to the ones here.",
  },
  {
    id: "job_preferences",
    label: "Job preferences",
    effect: "Replaces the jobs you want, with the pay, places and other settings on this page. The finder then uses them.",
  },
];

function partsIn(file: ProfileFile) {
  return PARTS.filter(({ id }) => file[id]);
}

/** Buttons that save the whole profile as one file, and read one back. */
export function ProfileTransfer({ onImported }: { onImported: (parts: ProfilePart[]) => void }) {
  const input = useRef<HTMLInputElement>(null);
  const [file, setFile] = useState<ProfileFile | null>(null);
  const [unreadable, setUnreadable] = useState(false);
  const [done, setDone] = useState(false);

  async function open(event: ChangeEvent<HTMLInputElement>) {
    const picked = event.target.files?.[0];
    // So picking the same file again counts as a change.
    event.target.value = "";
    if (!picked) return;
    setDone(false);
    const content = await picked.text().then(JSON.parse).catch(() => null);
    const usable = PROFILE_FORMATS.includes(content?.format) && partsIn(content).length > 0;
    setUnreadable(!usable);
    if (usable) setFile(content);
  }

  return (
    <div className="row">
      <span className="note" role="status">
        {unreadable ? "That file isn't an exported profile" : done && "Imported"}
      </span>
      <input ref={input} type="file" accept=".json,application/json" hidden onChange={open} />
      <button type="button" className="btn-secondary btn-small" onClick={() => input.current?.click()}>Import</button>
      <a
        className="btn-secondary btn-small"
        href="/api/profile-file"
        download="cv-scout-profile.json"
        title="Save your experience, form answers and job preferences as one file"
      >
        Export
      </a>

      {file && (
        <ImportDialog
          file={file}
          onClose={() => setFile(null)}
          onImported={(parts) => {
            setFile(null);
            setDone(true);
            onImported(parts);
          }}
        />
      )}
    </div>
  );
}

function ImportDialog({ file, onClose, onImported }: {
  file: ProfileFile;
  onClose: () => void;
  onImported: (parts: ProfilePart[]) => void;
}) {
  const [parts, setParts] = useState(() => partsIn(file).map(({ id }) => id));
  const { run, busy, error } = useAction();

  async function load() {
    if (await run(() => api("/profile-file", "POST", { file, parts }))) onImported(parts);
  }

  return (
    <Dialog title="Import profile" onClose={onClose}>
      <p>
        {file.exported_at ? `Exported on ${new Date(file.exported_at).toLocaleDateString()}. ` : ""}
        Choose what to take from it.
      </p>
      {partsIn(file).map(({ id, label, effect }) => (
        <div key={id}>
          <label className="checkbox">
            <input
              className="checkbox-input"
              type="checkbox"
              checked={parts.includes(id)}
              onChange={(event) => setParts(event.target.checked ? [...parts, id] : parts.filter((p) => p !== id))}
            />
            <span className="checkbox-label">{label}</span>
          </label>
          <p className="note">{effect}</p>
        </div>
      ))}
      <p className="note">
        Your agent can bring back an earlier version of a document, but not the old settings. Export first if you may want them again.
      </p>
      {error && <Status error={error} />}
      <div className="row">
        <button type="button" className="btn-primary" disabled={busy || parts.length === 0} onClick={load}>Import</button>
        <button type="button" className="btn-secondary" onClick={onClose}>Cancel</button>
      </div>
    </Dialog>
  );
}
