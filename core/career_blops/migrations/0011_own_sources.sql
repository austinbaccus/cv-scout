-- Every installation builds its own pool of job sites. These two used to be fixed for everybody.
ALTER TABLE profile
  -- Companies in these industries are checked first and always added, and their jobs come a little earlier.
  ADD COLUMN industries     text[]  NOT NULL DEFAULT '{}',
  -- Whether the finder may add companies by itself.
  ADD COLUMN find_companies boolean NOT NULL DEFAULT true;

-- An installation that already has a pool keeps the industries it favored. A new one has none yet.
UPDATE profile SET industries = coalesce(
  (SELECT array_agg(DISTINCT industry ORDER BY industry)
     FROM (SELECT industry FROM sources UNION ALL SELECT industry FROM candidates) known WHERE industry IS NOT NULL), '{}');
