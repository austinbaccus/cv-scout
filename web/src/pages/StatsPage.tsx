import { ActivityGrid } from "../components/ActivityGrid";
import { StageTrack } from "../components/StageTrack";
import { Status } from "../components/Status";
import { Title } from "../components/Title";
import type { Application, Stats } from "../lib/api";
import { OUTCOME_LABELS, STAGE_LABELS, STAGES } from "../lib/format";
import { useApi } from "../lib/useApi";

const TIME_ZONE = Intl.DateTimeFormat().resolvedOptions().timeZone;

function Tile({ label, value, note }: { label: string; value: number; note?: string }) {
  return (
    <div className="tile">
      <dt className="micro-label">{label}</dt>
      <dd>{value.toLocaleString()}</dd>
      {note && <dd className="note">{note}</dd>}
    </div>
  );
}

export function StatsPage() {
  const { data: stats, error } = useApi<Stats>(`/stats?tz=${encodeURIComponent(TIME_ZONE)}`);
  const { data: applications } = useApi<Application[]>("/applications?state=all");

  if (!stats) return <Status error={error} loading />;

  const { outcomes, jobs, sources } = stats;
  const share = (n: number) => (stats.applications ? `${Math.round((n / stats.applications) * 100)}% of applications` : undefined);
  const furthest = (applications ?? [])
    .filter((a) => a.stage !== "applied")
    .sort((a, b) => STAGES.indexOf(b.stage) - STAGES.indexOf(a.stage))
    .slice(0, 6);

  return (
    <div className="page">
      <dl className="tiles">
        <Tile label="Applications" value={stats.applications} note={`${stats.applications_this_week} in the last 7 days`} />
        <Tile label="Waiting" value={outcomes.no_response} note="No response yet" />
        <Tile label="Got an interview" value={stats.interviews} note={share(stats.interviews)} />
        <Tile label="Interviewing now" value={outcomes.interviewing} />
        <Tile label="Offers" value={outcomes.offer} />
      </dl>

      <div className="columns">
        <section className="panel">
          <Title size="sm">How far they got</Title>
          <ul className="bars">
            {stats.reached.map(({ stage, count }) => (
              <li key={stage} title={`${count} of ${stats.applications} got to ${STAGE_LABELS[stage].toLowerCase()} or further`}>
                <span className="bars-label">{STAGE_LABELS[stage]}</span>
                <span className="bars-lane">
                  <span className="bars-fill" style={{ width: `${stats.applications ? (count / stats.applications) * 100 : 0}%` }} />
                </span>
                <span className="bars-value">{count}</span>
              </li>
            ))}
          </ul>
          <p className="note">Each bar counts the applications that got at least that far.</p>
        </section>

        <section className="panel">
          <Title size="sm">Furthest runs</Title>
          {furthest.length ? (
            <ul className="runs">
              {furthest.map((a) => (
                <li key={a.id}>
                  <span className="runs-name">
                    <strong>{a.company}</strong>
                    <span className="note">{a.title}</span>
                  </span>
                  <StageTrack stage={a.stage} outcome={a.outcome} />
                  <span className="micro-label runs-result">{STAGE_LABELS[a.stage]} · {OUTCOME_LABELS[a.outcome]}</span>
                </li>
              ))}
            </ul>
          ) : (
            <p className="note">The applications that get past the first step show up here.</p>
          )}
        </section>
      </div>

      <section className="panel">
        <Title size="sm">Applications per day</Title>
        <ActivityGrid data={stats.per_day} today={stats.today} />
      </section>

      <section className="panel">
        <Title size="sm">Job finder</Title>
        <dl className="facts">
          <div><dt>Ready to apply to</dt><dd>{jobs.to_apply.toLocaleString()}</dd></div>
          <div><dt>Waiting for review</dt><dd>{jobs.to_review.toLocaleString()}</dd></div>
          <div><dt>Matches found in 7 days</dt><dd>{jobs.found_this_week.toLocaleString()}</dd></div>
          <div><dt>Postings read in total</dt><dd>{jobs.read.toLocaleString()}</dd></div>
          <div><dt>Sources turned on</dt><dd>{sources.enabled} of {sources.total}</dd></div>
          <div><dt>Sources with a problem</dt><dd>{sources.failing}</dd></div>
        </dl>
      </section>
    </div>
  );
}
