import type { Outcome, Progress, Stage, Workplace } from "./api";

export const STAGES: Stage[] = [
  "applied", "phone_screen", "round_1", "round_2", "round_3", "round_4", "round_5", "final",
];

export const STAGE_LABELS: Record<Stage, string> = {
  applied: "Applied",
  phone_screen: "Phone screen",
  round_1: "Round 1",
  round_2: "Round 2",
  round_3: "Round 3",
  round_4: "Round 4",
  round_5: "Round 5",
  final: "Final round",
};

export const OUTCOME_LABELS: Record<Outcome, string> = {
  no_response: "No response",
  interviewing: "Interviewing",
  no_interview: "No interview",
  no_offer: "No offer",
  offer: "Offer",
  withdrawn: "Withdrawn",
};

export const PROGRESS_LABELS: Record<Progress, string> = {
  needs_resume: "Needs resume",
  making_resume: "Making resume",
  resume_problem: "Resume problem",
  resume_ready: "Resume ready",
  needs_you: "Needs you",
  to_approve: "To approve",
  approved: "Approved",
  sending: "Sending",
  check_sent: "Check if sent",
  applied: "Applied",
};

/** Whether nothing more happens until the user does something. */
export function waitsForYou(progress: Progress | null) {
  return progress === "needs_you" || progress === "to_approve" || progress === "check_sent";
}

export const FIT_LABELS = ["0 · Not rated yet", "1 · Long shot", "2 · Hard", "3 · Fair chance", "4 · Likely", "5 · Easy"];

/** The results that make sense for how far an application got. The server checks the same thing. */
export function outcomesFor(stage: Stage): Outcome[] {
  return stage === "applied"
    ? ["no_response", "no_interview", "offer", "withdrawn"]
    : ["interviewing", "no_response", "no_offer", "offer", "withdrawn"];
}

export function isActive(outcome: Outcome) {
  return outcome === "no_response" || outcome === "interviewing";
}

const WORKPLACES: Record<Workplace, string> = { remote: "Remote", hybrid: "Hybrid", onsite: "On-site" };

/** Some postings only say it in the location. */
export function workMode(job: { location: string | null; workplace: Workplace | null }) {
  if (job.workplace) return WORKPLACES[job.workplace];
  return /\bremote\b/i.test(job.location ?? "") ? WORKPLACES.remote : null;
}

export function place(job: { location: string | null; workplace: Workplace | null }) {
  const workplace = job.workplace && WORKPLACES[job.workplace];
  if (!job.location) return workplace || "Location not stated";
  return workplace && !job.location.toLowerCase().includes(workplace.toLowerCase())
    ? `${job.location} · ${workplace}`
    : job.location;
}

export function pay(job: { pay_min: number | null; pay_max: number | null }) {
  const thousands = (n: number) => `$${Math.round(n / 1000)}k`;
  if (job.pay_min && job.pay_max) return `${thousands(job.pay_min)}–${thousands(job.pay_max)}`;
  const one = job.pay_min ?? job.pay_max;
  return one ? thousands(one) : null;
}

export function day(iso: string) {
  const date = new Date(iso);
  const sameYear = date.getFullYear() === new Date().getFullYear();
  return date.toLocaleDateString("en-US", { month: "short", day: "numeric", year: sameYear ? undefined : "numeric" });
}

export function fileSize(bytes: number) {
  const units = ["bytes", "KB", "MB", "GB"];
  let unit = 0;
  while (bytes >= 1000 && unit < units.length - 1) {
    bytes /= 1000;
    unit++;
  }
  return `${bytes.toLocaleString(undefined, { maximumFractionDigits: bytes < 10 && unit > 0 ? 1 : 0 })} ${units[unit]}`;
}

export function ago(iso: string) {
  const minutes = Math.floor((Date.now() - new Date(iso).getTime()) / 60_000);
  if (minutes < 1) return "just now";
  if (minutes < 60) return `${minutes} min ago`;
  if (minutes < 60 * 24) return `${Math.floor(minutes / 60)} h ago`;
  const days = Math.floor(minutes / (60 * 24));
  return days < 31 ? `${days} d ago` : day(iso);
}

export function count(n: number, thing: string) {
  return `${n.toLocaleString()} ${thing}${n === 1 ? "" : "s"}`;
}
