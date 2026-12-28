import type { Outcome, Stage } from "../lib/api";
import { isActive, STAGE_LABELS, STAGES } from "../lib/format";

/** One cell per stage, filled up to the furthest one. Orange while it's alive or won, grey once it's over. */
export function StageTrack({ stage, outcome }: { stage: Stage; outcome: Outcome }) {
  const reached = STAGES.indexOf(stage);
  const live = isActive(outcome) || outcome === "offer";
  return (
    <span className="track" role="img" aria-label={`Got to: ${STAGE_LABELS[stage]}`} title={STAGE_LABELS[stage]}>
      {STAGES.map((s, i) => (
        <span key={s} className="cell" data-fill={i > reached ? "none" : live ? "live" : "over"} />
      ))}
    </span>
  );
}
