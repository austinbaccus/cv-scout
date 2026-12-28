-- What a person decided is marked 'user'. Installations from before this app had its own repo, and files exported from them, have
-- another word for it. It's whatever isn't one of the known words.
ALTER TABLE jobs
  DROP CONSTRAINT IF EXISTS jobs_decided_by_check,
  DROP CONSTRAINT IF EXISTS jobs_difficulty_by_check;
UPDATE jobs SET decided_by = 'user' WHERE decided_by NOT IN ('filter', 'agent', 'user');
UPDATE jobs SET fit_by = 'user' WHERE fit_by NOT IN ('agent', 'user');
ALTER TABLE jobs
  ADD CONSTRAINT jobs_decided_by_check CHECK (decided_by IN ('filter', 'agent', 'user')),
  ADD CONSTRAINT jobs_fit_by_known CHECK (fit_by IN ('agent', 'user'));

ALTER TABLE drafts DROP CONSTRAINT IF EXISTS drafts_state_check;
UPDATE drafts SET state = 'needs_user'
 WHERE state NOT IN ('needs_user', 'ready', 'approved', 'sending', 'unknown', 'sent');
ALTER TABLE drafts
  ADD CONSTRAINT drafts_state_check CHECK (state IN ('needs_user', 'ready', 'approved', 'sending', 'unknown', 'sent'));

-- Each answer of a draft also says where it came from. Agents can only give one of these words.
UPDATE drafts SET answers = (
  SELECT jsonb_agg(
    CASE WHEN a->>'source' IN ('application-answers', 'experience', 'profile', 'posting', 'saved-answers', 'written', 'user')
         THEN a ELSE a || '{"source": "user"}' END ORDER BY n)
  FROM jsonb_array_elements(answers) WITH ORDINALITY AS list(a, n))
WHERE answers <> '[]';
