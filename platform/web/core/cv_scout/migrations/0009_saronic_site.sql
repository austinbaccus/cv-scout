-- Saronic turned off its public Ashby pages and shows its jobs only on its own site. The finder now gives those addresses,
-- so move the jobs already found along with it. Otherwise they'd close, and come back without the user's decisions.
UPDATE jobs
SET apply_url = url || '/application?embed=js',
    url = 'https://www.saronic.com/careers/joblistings?ashby_jid=' || substring(url FROM '[^/]+$')
WHERE url ~ '^https://jobs\.ashbyhq\.com/saronic/[0-9a-f-]+$';

-- That page doesn't name its Ashby feed, so the feed already found is kept.
UPDATE sources
SET url = 'https://www.saronic.com/careers/joblistings', last_checked_at = NULL, last_error = NULL
WHERE url = 'https://jobs.ashbyhq.com/saronic'
  AND NOT EXISTS (SELECT 1 FROM sources WHERE url = 'https://www.saronic.com/careers/joblistings');
