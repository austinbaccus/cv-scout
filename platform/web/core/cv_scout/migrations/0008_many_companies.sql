-- Room for thousands of companies: the finder looks for them itself, and the queue shows only a few jobs of each.

ALTER TABLE sources
  -- Found by the finder, not added by the user or an agent. These are read less often and keep fewer records.
  ADD COLUMN imported boolean NOT NULL DEFAULT false,
  -- An industry the user asked for, such as "space". Its jobs come a little earlier in the queue.
  ADD COLUMN industry text,
  -- How many postings the site had when it was last read, whether they were kept or not.
  ADD COLUMN listed   integer;

-- How good a match the finder thinks this is, from the title alone. Agents and the user only see it as the order of the queue.
ALTER TABLE jobs ADD COLUMN score smallint NOT NULL DEFAULT 1;
CREATE INDEX jobs_waiting ON jobs (lower(company)) WHERE status = 'new' AND closed_at IS NULL;
CREATE INDEX jobs_accepted ON jobs (lower(company)) WHERE status = 'accepted' AND closed_at IS NULL;

-- Company boards the finder knows of. One becomes a source once it has a matching job. `feed` and `board` are the finder's
-- notes, as in sources.
CREATE TABLE candidates (
  id         bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  feed       text NOT NULL,
  board      text NOT NULL,
  name       text,
  industry   text,
  found_at   timestamptz NOT NULL DEFAULT now(),
  checked_at timestamptz,
  -- waiting: looked at now and then. added: it became a source, and doesn't come back if the user removes that. gone: no such board
  state      text NOT NULL DEFAULT 'waiting' CHECK (state IN ('waiting', 'added', 'gone'))
);
CREATE UNIQUE INDEX candidates_board ON candidates (feed, lower(board));
CREATE INDEX candidates_due ON candidates (checked_at) WHERE state = 'waiting';
CREATE TABLE candidate_searches (at timestamptz NOT NULL DEFAULT now());

-- The finder learned to read Workday and SmartRecruiters, so sites there go back to it. An agent used to browse them.
UPDATE sources SET reader = 'detect'
 WHERE reader = 'agent' AND url ~ '^https?://([a-z0-9-]+\.wd\d+\.myworkdayjobs|(jobs|careers)\.smartrecruiters)\.com/';
