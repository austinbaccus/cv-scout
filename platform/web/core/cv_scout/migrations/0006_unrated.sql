-- A job nobody has rated yet has a fit of 0, below the worst rating.
ALTER TABLE jobs DROP CONSTRAINT jobs_difficulty_check, DROP CONSTRAINT jobs_check;
UPDATE jobs SET fit = 0 WHERE fit IS NULL;
ALTER TABLE jobs
  ALTER COLUMN fit SET DEFAULT 0,
  ALTER COLUMN fit SET NOT NULL,
  ADD CONSTRAINT jobs_fit_check CHECK (fit BETWEEN 0 AND 5),
  ADD CONSTRAINT jobs_fit_by_check CHECK ((fit = 0) = (fit_by IS NULL));
