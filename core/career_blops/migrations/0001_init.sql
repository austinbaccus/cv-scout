CREATE TABLE sources (
  id              bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  name            text NOT NULL,
  url             text NOT NULL UNIQUE,
  enabled         boolean NOT NULL DEFAULT true,
  -- The public feed behind the site, found from its URL. NULL means an agent browses it.
  feed            text CHECK (feed IN ('greenhouse', 'lever', 'ashby')),
  board           text,
  check_requested boolean NOT NULL DEFAULT false,
  last_checked_at timestamptz,
  last_error      text,
  created_at      timestamptz NOT NULL DEFAULT now(),
  CHECK ((feed IS NULL) = (board IS NULL))
);

CREATE TABLE jobs (
  id           bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  source_id    bigint REFERENCES sources ON DELETE SET NULL,
  url          text NOT NULL UNIQUE,
  apply_url    text,
  company      text NOT NULL,
  title        text NOT NULL,
  location     text,
  workplace    text CHECK (workplace IN ('remote', 'hybrid', 'onsite')),
  pay_min      integer,
  pay_max      integer,
  description  text,
  fingerprint  text NOT NULL,
  preferred    boolean NOT NULL DEFAULT false,
  -- new: passed the code filter and waits for a decision
  status       text NOT NULL DEFAULT 'new' CHECK (status IN ('new', 'accepted', 'rejected')),
  decided_by   text,
  rank         smallint CHECK (rank BETWEEN 1 AND 4),
  reason       text,
  posted_at    timestamptz,
  found_at     timestamptz NOT NULL DEFAULT now(),
  last_seen_at timestamptz NOT NULL DEFAULT now(),
  closed_at    timestamptz
);
CREATE INDEX jobs_queue ON jobs (status, rank, posted_at DESC);
CREATE INDEX jobs_fingerprint ON jobs (fingerprint);
CREATE INDEX jobs_source ON jobs (source_id);

CREATE TABLE applications (
  id         bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  job_id     bigint NOT NULL UNIQUE REFERENCES jobs,
  -- stage is how far it got, and it stays put when a decision arrives
  stage      text NOT NULL DEFAULT 'applied' CHECK (stage IN
               ('applied', 'phone_screen', 'round_1', 'round_2', 'round_3', 'round_4', 'round_5', 'final')),
  outcome    text NOT NULL DEFAULT 'no_response' CHECK (outcome IN
               ('no_response', 'interviewing', 'no_interview', 'no_offer', 'offer', 'withdrawn')),
  resume     text,
  notes      text NOT NULL DEFAULT '',
  applied_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE application_events (
  id             bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  application_id bigint NOT NULL REFERENCES applications ON DELETE CASCADE,
  stage          text NOT NULL,
  outcome        text NOT NULL,
  at             timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX application_events_application ON application_events (application_id, at);
