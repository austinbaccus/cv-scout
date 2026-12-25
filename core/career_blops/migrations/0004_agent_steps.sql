-- What agents need to rate jobs, write resumes, and prepare and send applications.

-- How hard the job would be to get: 1 (easy) to 5 (difficult). Separate from rank, which is how well it fits.
ALTER TABLE jobs
  ADD COLUMN difficulty        smallint CHECK (difficulty BETWEEN 1 AND 5),
  ADD COLUMN difficulty_reason text,
  ADD COLUMN difficulty_by     text,
  ADD CHECK ((difficulty IS NULL) = (difficulty_by IS NULL));

-- Every version of a job's resume. The newest one counts.
CREATE TABLE resumes (
  id         bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  job_id     bigint NOT NULL REFERENCES jobs ON DELETE CASCADE,
  -- What the agent wrote. The core stores it without knowing how a resume is laid out.
  content    jsonb NOT NULL,
  -- waiting: for the resume maker. sent_back: the user wants another one, and feedback says why
  state      text NOT NULL DEFAULT 'waiting' CHECK (state IN ('waiting', 'ready', 'failed', 'sent_back')),
  problems   text[] NOT NULL DEFAULT '{}',
  file       text,
  page_fill  smallint,
  feedback   text,
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK (state <> 'ready' OR file IS NOT NULL)
);
CREATE INDEX resumes_job ON resumes (job_id, id DESC);

-- An application that's written but not sent. `applications` holds the ones that were.
CREATE TABLE drafts (
  job_id      bigint PRIMARY KEY REFERENCES jobs ON DELETE CASCADE,
  form_url    text NOT NULL,
  answers     jsonb NOT NULL DEFAULT '[]',
  missing     jsonb NOT NULL DEFAULT '[]',
  -- Why an agent can't send it, such as a CAPTCHA. The user then sends it by hand.
  blocker     text,
  -- unknown: it may have been sent, so it's never sent again without the user checking
  state       text NOT NULL,
  -- Goes up with every change, so the user can only approve what they were shown.
  version     integer NOT NULL DEFAULT 1,
  note        text,
  approved_at timestamptz,
  started_at  timestamptz,
  updated_at  timestamptz NOT NULL DEFAULT now(),
  CHECK (state NOT IN ('ready', 'approved', 'sending') OR (blocker IS NULL AND missing = '[]'))
);

-- The user's answers to questions the documents don't cover, so no form asks them twice.
CREATE TABLE saved_answers (
  id       bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  job_id   bigint REFERENCES jobs ON DELETE SET NULL,
  question text NOT NULL,
  answer   text NOT NULL,
  at       timestamptz NOT NULL DEFAULT now()
);
