-- Whether a source lists one company's jobs, or is a job board with jobs from many companies.
ALTER TABLE sources
  ADD COLUMN kind text NOT NULL DEFAULT 'company' CHECK (kind IN ('company', 'board'));
-- The sources already there. New ones get theirs from postings.kind_from_url, which knows the same sites.
UPDATE sources SET kind = 'board'
WHERE url ~ '^https?://([^/]+\.)?(builtin\.com|dice\.com|glassdoor\.com|hiring\.cafe|himalayas\.app|indeed\.com|joinhandshake\.com|linkedin\.com|monster\.com|remoteok\.com|remotive\.com|simplyhired\.com|usajobs\.gov|wellfound\.com|welcometothejungle\.com|weworkremotely\.com|workatastartup\.com|ziprecruiter\.com)([:/?#]|$)'
  AND url !~ '^https?://careers\.';
