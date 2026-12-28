export type Stage =
  | "applied" | "phone_screen" | "round_1" | "round_2" | "round_3" | "round_4" | "round_5" | "final";
export type Outcome = "no_response" | "interviewing" | "no_interview" | "no_offer" | "offer" | "withdrawn";
export type JobList = "new" | "held" | "accepted" | "rejected";
export type Progress =
  | "needs_resume" | "making_resume" | "resume_problem" | "resume_ready" | "needs_you" | "to_approve" | "approved"
  | "sending" | "check_sent" | "applied";
export type Workplace = "remote" | "hybrid" | "onsite";

export type Job = {
  id: number;
  source_name: string | null;
  url: string;
  apply_url: string | null;
  company: string;
  title: string;
  location: string | null;
  workplace: Workplace | null;
  pay_min: number | null;
  pay_max: number | null;
  status: "new" | "accepted" | "rejected";
  decided_by: "filter" | "agent" | "user" | null;
  rank: number | null;
  reason: string | null;
  posted_at: string | null;
  found_at: string;
  closed_at: string | null;
  application_id: number | null;
  /** 1 (a long shot) to 5 (easy to get), or 0 when nobody has rated it. */
  fit: number;
  fit_reason: string | null;
  fit_by: "agent" | "user" | null;
  progress: Progress | null;
};

export type JobDetail = Job & { description: string | null };

export type Resume = {
  id: number;
  state: "waiting" | "ready" | "failed" | "sent_back";
  problems: string[];
  file: string | null;
  feedback: string | null;
};

/** An application that's written but not sent. */
export type Draft = {
  job_id: number;
  version: number;
  form_url: string;
  answers: { question: string; answer: string; source: string }[];
  missing: { question: string; required: boolean; options?: string[]; why?: string | null }[];
  blocker: string | null;
  note: string | null;
  progress: Progress;
  resume: string | null;
  company: string;
  title: string;
  location: string | null;
  workplace: Workplace | null;
  pay_min: number | null;
  pay_max: number | null;
  url: string;
  /** 1 (a long shot) to 5 (easy to get), or 0 when nobody has rated it. */
  fit: number;
};

export type Application = {
  id: number;
  job_id: number;
  stage: Stage;
  outcome: Outcome;
  resume: string | null;
  notes: string;
  applied_at: string;
  company: string;
  title: string;
  fit: number;
  location: string | null;
  workplace: Workplace | null;
  pay_min: number | null;
  pay_max: number | null;
  url: string;
  apply_url: string | null;
  source_name: string | null;
  events: { stage: Stage; outcome: Outcome; at: string }[];
};

export type Source = {
  id: number;
  name: string;
  url: string;
  enabled: boolean;
  kind: "company" | "board";
  reader: "detect" | "finder" | "agent";
  feed: string | null;
  /** The finder found it by itself. */
  imported: boolean;
  /** Such as "space". It counts when the profile has it too. */
  industry: string | null;
  check_requested: boolean;
  last_checked_at: string | null;
  last_error: string | null;
  open_jobs: number;
};

export type Profile = {
  pay_min: number;
  pay_max: number;
  desired_salary: number;
  years_min: number;
  years_max: number;
  workplaces: Workplace[];
  prefer_remote: boolean;
  preferred_places: string[];
  anywhere_in_us: boolean;
  notes: string;
  /** Titles the finder looks for. Empty means software and AI engineering. */
  job_titles: string[];
  /** Companies in these are checked first and always added. */
  industries: string[];
  /** Whether the finder may add companies by itself. */
  find_companies: boolean;
  updated_at: string;
};

export type ProfilePart = "experience" | "form_answers" | "job_preferences";

/** An exported profile. The core checks the rest of it. */
/** The second one is from before the app was called CV Scout. */
export const PROFILE_FORMATS = ["cv-scout-profile", "career-blops-profile"] as const;
export type ProfileFile = { format: (typeof PROFILE_FORMATS)[number]; exported_at?: string } & Partial<Record<ProfilePart, unknown>>;

export type Stats = {
  applications: number;
  applications_this_week: number;
  interviews: number;
  outcomes: Record<Outcome, number>;
  reached: { stage: Stage; count: number }[];
  per_day: { date: string; count: number }[];
  today: string;
  jobs: { to_apply: number; to_review: number; held: number; found_this_week: number; read: number };
  sources: { total: number; enabled: number; failing: number };
};

/** The space in use, and what clearing old files would free. */
export type CleanUp = {
  keep_days: number;
  database_bytes: number;
  resumes_bytes: number;
  old_resumes: { count: number; bytes: number };
  old_descriptions: { count: number; bytes: number };
};

export type Cleared = { resumes: number; resumes_bytes: number; descriptions: number };

export type DataCounts = { applications: number; jobs: number; sources: number };

/** What's in a file with exported data, and what's here now. */
export type DataFile = { file: DataCounts & { resumes: number; exported_at: string }; here: DataCounts };

export function resumeUrl(file: string) {
  return `/api/resumes/${file.split("/").map(encodeURIComponent).join("/")}`;
}

/** Sends a file as it is, and anything else as JSON. */
export async function api<T>(path: string, method = "GET", body?: unknown): Promise<T> {
  let response: Response;
  try {
    response = await fetch(`/api${path}`, {
      method,
      headers: body === undefined || body instanceof File ? undefined : { "Content-Type": "application/json" },
      body: body === undefined || body instanceof File ? body : JSON.stringify(body),
    });
  } catch {
    throw new Error("Couldn't reach the server");
  }
  if (!response.ok) {
    const detail = await response.json().then((data) => data.detail, () => null);
    throw new Error(typeof detail === "string" ? detail : `The server answered with error ${response.status}`);
  }
  if (response.status === 204 || response.headers.get("content-length") === "0") return undefined as T;
  return (await response.json()) as T;
}
