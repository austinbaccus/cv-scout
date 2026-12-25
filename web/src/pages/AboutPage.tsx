import { lazy, Suspense, useState, type FormEvent, type KeyboardEvent } from "react";
import { CopyBlock } from "../components/CopyBlock";
import { Loading } from "../components/Loading";
import { ProfileTransfer } from "../components/ProfileTransfer";
import { Status } from "../components/Status";
import { Tabs } from "../components/Tabs";
import { Title } from "../components/Title";
import { SET_UP_PROMPT } from "../lib/setUp";
import { api, type Profile, type Workplace } from "../lib/api";
import { useAction, useApi } from "../lib/useApi";

const Markdown = lazy(() => import("../components/Markdown").then((m) => ({ default: m.Markdown })));

const DOCUMENTS = [
  { id: "experience", label: "Experience", example: "add my new certificate to my experience" },
  { id: "application-answers", label: "Form answers", example: "change my form answers: I can start two weeks after an offer" },
  { id: "relevant-jobs", label: "Relevant jobs", example: "change the jobs I want: no night shifts" },
] as const;

const WORKPLACES: { id: Workplace; label: string }[] = [
  { id: "remote", label: "Remote" },
  { id: "hybrid", label: "Hybrid" },
  { id: "onsite", label: "On-site" },
];

export function AboutPage() {
  const { data, error, reload } = useApi<Profile>("/profile");
  return (
    <div className="split split--about">
      <section className="split-detail split-side" aria-label="What you're looking for">
        {data ? <ProfileForm key={data.updated_at} initial={data} /> : <Status error={error} loading />}
      </section>
      <Documents onPreferencesImported={() => void reload()} />
    </div>
  );
}

function ProfileForm({ initial }: { initial: Profile }) {
  const [saved, setSaved] = useState(initial);
  const [draft, setDraft] = useState(initial);
  const [place, setPlace] = useState("");
  const [done, setDone] = useState(false);
  const { run, busy, error } = useAction();

  const changed = JSON.stringify(draft) !== JSON.stringify(saved) || place.trim() !== "";

  function set(changes: Partial<Profile>) {
    setDraft((now) => ({ ...now, ...changes }));
    setDone(false);
  }

  function withPlace(name: string) {
    const known = draft.preferred_places.some((p) => p.toLowerCase() === name.toLowerCase());
    return name && !known ? [...draft.preferred_places, name] : draft.preferred_places;
  }

  function addPlace() {
    set({ preferred_places: withPlace(place.trim()) });
    setPlace("");
  }

  async function save(event: FormEvent) {
    event.preventDefault();
    // A place that was typed but not added yet counts too.
    const next = { ...draft, preferred_places: withPlace(place.trim()) };
    const ok = await run(async () => {
      const answer = await api<Profile>("/profile", "PUT", next);
      setSaved(answer);
      setDraft(answer);
      setPlace("");
    });
    setDone(ok);
  }

  const number = (key: "pay_min" | "pay_max" | "desired_salary" | "years_min" | "years_max", label: string, money = false) => (
    <label className="form-field">
      <span className="micro-label">{label}</span>
      <span className="text-field">
        {money && <span className="note">$</span>}
        <input
          className="text-field-input"
          type="number"
          min={0}
          step={1}
          required
          value={Number.isNaN(draft[key]) ? "" : draft[key]}
          onChange={(event) => set({ [key]: event.target.valueAsNumber })}
        />
      </span>
    </label>
  );

  return (
    <form className="profile" onSubmit={save}>
      <fieldset>
        <legend><Title size="sm">Job titles</Title></legend>
        <Lines label="One per line" initial={initial.job_titles} placeholder={"Dental Hygienist\nDental Assistant"} onChange={(job_titles) => set({ job_titles })} />
        <p className="note">The finder keeps postings whose title has all the words of one of these. Leave it empty for software and AI engineering jobs.</p>
      </fieldset>

      <fieldset>
        <legend><Title size="sm">Companies</Title></legend>
        <Check label="Add companies that have a matching job" checked={draft.find_companies} onChange={(on) => set({ find_companies: on })} />
        <p className="note">
          {draft.find_companies
            ? "The finder looks through thousands of company job boards and adds those that fit to your sources."
            : "Only the sites on your Sources page are read."}
        </p>
        <Lines label="Industries you like most, one per line" initial={initial.industries} placeholder={"healthcare\nspace"} onChange={(industries) => set({ industries })} />
        <p className="note">Their jobs come earlier. Set a site's industry on the Sources page.</p>
      </fieldset>

      <fieldset>
        <legend><Title size="sm">Pay</Title></legend>
        <div className="pair">
          {number("pay_min", "Lowest per year", true)}
          {number("pay_max", "Highest per year", true)}
        </div>
        <p className="note">Jobs that pay less than the lowest are rejected.</p>
        {number("desired_salary", "Desired salary on forms", true)}
        <p className="note">Used when a posting gives no range. Otherwise the answer is the middle of the range.</p>
      </fieldset>

      <fieldset>
        <legend><Title size="sm">Where</Title></legend>
        <div className="row checks">
          {WORKPLACES.map(({ id, label }) => (
            <Check
              key={id}
              label={label}
              checked={draft.workplaces.includes(id)}
              onChange={(on) => set({ workplaces: on ? [...draft.workplaces, id] : draft.workplaces.filter((w) => w !== id) })}
            />
          ))}
        </div>
        <div className="form-field">
          <span className="micro-label">Preferred places</span>
          <ul className="pills">
            {draft.preferred_places.map((name) => (
              <li key={name} className="pill">
                {name}
                <button type="button" aria-label={`Remove ${name}`} onClick={() => set({ preferred_places: draft.preferred_places.filter((p) => p !== name) })}>×</button>
              </li>
            ))}
          </ul>
          <div className="row">
            <label className="text-field">
              <span className="visually-hidden">Add a place</span>
              <input
                className="text-field-input"
                placeholder="City, state"
                value={place}
                maxLength={100}
                onChange={(event) => { setPlace(event.target.value); setDone(false); }}
                onKeyDown={(event: KeyboardEvent) => {
                  if (event.key !== "Enter" || !place.trim()) return;
                  event.preventDefault();
                  addPlace();
                }}
              />
            </label>
            <button type="button" className="btn-secondary" disabled={!place.trim()} onClick={addPlace}>Add</button>
          </div>
        </div>
        <Check label="Rank remote jobs as preferred" checked={draft.prefer_remote} onChange={(on) => set({ prefer_remote: on })} />
        <Check label="Accept jobs anywhere in the US" checked={draft.anywhere_in_us} onChange={(on) => set({ anywhere_in_us: on })} />
        <p className="note">
          {draft.anywhere_in_us
            ? "Preferred places come first in the queue. The rest of the US still counts."
            : "On-site and hybrid jobs outside your preferred places are rejected."}
        </p>
      </fieldset>

      <fieldset>
        <legend><Title size="sm">Years of experience asked for</Title></legend>
        <div className="pair">
          {number("years_min", "From")}
          {number("years_max", "To")}
        </div>
      </fieldset>

      <fieldset>
        <legend><Title size="sm">Anything else</Title></legend>
        <label className="form-field">
          <span className="visually-hidden">Notes for the agents</span>
          <textarea
            className="textarea"
            rows={4}
            maxLength={5000}
            placeholder="Agents read this when they review jobs. For example: no crypto companies."
            value={draft.notes}
            onChange={(event) => set({ notes: event.target.value })}
          />
        </label>
      </fieldset>

      <div className="profile-foot">
        {error && <Status error={error} />}
        <div className="row row--spread">
          <span className="note" role="status">{done && !changed ? "Saved" : changed ? "Not saved yet" : ""}</span>
          <button className="btn-primary" disabled={busy || !changed}>Save</button>
        </div>
      </div>
    </form>
  );
}

/** A list typed as lines. It keeps the text as typed, so a new empty line doesn't vanish. */
function Lines({ label, initial, placeholder, onChange }: { label: string; initial: string[]; placeholder: string; onChange: (lines: string[]) => void }) {
  const [text, setText] = useState(initial.join("\n"));
  return (
    <label className="form-field">
      <span className="micro-label">{label}</span>
      <textarea
        className="textarea"
        rows={3}
        placeholder={placeholder}
        value={text}
        onChange={(event) => {
          setText(event.target.value);
          onChange(event.target.value.split("\n").map((line) => line.trim()).filter(Boolean));
        }}
      />
    </label>
  );
}

function Check({ label, checked, onChange }: { label: string; checked: boolean; onChange: (on: boolean) => void }) {
  return (
    <label className="checkbox">
      <input className="checkbox-input" type="checkbox" checked={checked} onChange={(event) => onChange(event.target.checked)} />
      <span className="checkbox-label">{label}</span>
    </label>
  );
}

function Documents({ onPreferencesImported }: { onPreferencesImported: () => void }) {
  const [name, setName] = useState<(typeof DOCUMENTS)[number]["id"]>("experience");
  const { data: setUp, error: setUpError, reload: reloadSetUp } = useApi<{ missing: string[] }>("/set-up");
  const missing = setUp?.missing.includes(name) ?? true;
  const { data, error, reload } = useApi<{ name: string; text: string }>(missing ? null : `/documents/${name}`);
  const ready = data?.name === name;
  const { example } = DOCUMENTS.find((d) => d.id === name)!;

  return (
    <section className="split-detail" aria-label="Your documents">
      <div className="about-head">
        <Tabs tabs={[...DOCUMENTS]} current={name} onPick={setName} label="Which document" />
        <ProfileTransfer
          onImported={(parts) => {
            void reloadSetUp();
            void reload();
            // Only then, because it drops changes in the form that aren't saved yet.
            if (parts.includes("job_preferences")) onPreferencesImported();
          }}
        />
      </div>
      {setUp && missing ? (
        <div className="about-intro">
          <p>This isn't written yet. Your agent writes it with you: it asks for your resumes and a few answers. Paste this into it:</p>
          <CopyBlock text={SET_UP_PROMPT} label="set-up prompt" />
        </div>
      ) : setUpError || error || !ready ? (
        <Status error={setUpError ?? error} loading />
      ) : (
        <Suspense fallback={<div className="center"><Loading /></div>}>
          <p className="note about-intro">To change this, tell your agent. For example: “In career-blops, {example}.”</p>
          <Markdown key={name} text={data.text} />
        </Suspense>
      )}
    </section>
  );
}
