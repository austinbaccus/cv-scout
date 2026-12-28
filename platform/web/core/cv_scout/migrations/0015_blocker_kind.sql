-- What kind of thing keeps an agent from sending an application. The native apps show it and sort by it. This app only keeps it, so that files with
-- everything can move between them.
ALTER TABLE drafts ADD COLUMN blocker_kind text
  CHECK (blocker_kind IN ('security_code', 'account_needed', 'application_limit', 'anti_ai', 'other'));

-- Those that wait already are sorted by what the agent wrote. shared/cases/blockers.json has examples.
UPDATE drafts SET blocker_kind = (
  SELECT CASE
    WHEN said LIKE '%passcode%' OR said LIKE '% one time password %' OR (said LIKE '% code %' AND (said LIKE '%security%'
      OR said LIKE '%verification%' OR said LIKE '%confirmation%' OR said LIKE '%character%' OR said LIKE '%digit%' OR said LIKE '%email%'))
      THEN 'security_code'
    WHEN said LIKE '%too many applications%' OR said LIKE '%limit%applications%' OR said LIKE '%applications%limit%'
      OR said LIKE '%application limit%' OR said LIKE '%applications per %' OR said LIKE '%maximum%applications%' THEN 'application_limit'
    WHEN (said LIKE '% account %' AND said NOT LIKE '% into account %' AND said NOT LIKE '% no account %') OR said LIKE '% login %'
      OR said LIKE '% log in %' OR said LIKE '% logged in %' OR said LIKE '% logging in %' OR said LIKE '% sign in %'
      OR said LIKE '% signed in %' OR said LIKE '% signing in %' OR said LIKE '% sign up %' OR said LIKE '% easy apply %' THEN 'account_needed'
    WHEN said LIKE '%captcha%' OR said LIKE '% not a robot %' OR said LIKE '%are human %' OR said LIKE '% anti ai %' OR said LIKE '% bot check %'
      OR said LIKE '% bot detection %' OR said LIKE '% turnstile %' OR said LIKE '%cloudflare%' OR (said LIKE '% ai %' AND (said LIKE '%forbid%'
      OR said LIKE '%prohibit%' OR said LIKE '%not allow%' OR said LIKE '%n''t allow%' OR said LIKE '%not use%' OR said LIKE '%not to use%'
      OR said LIKE '%n''t use%' OR said LIKE '% without %' OR said LIKE '% no ai %' OR said LIKE '% bans %')) THEN 'anti_ai'
    ELSE 'other' END
  FROM (SELECT ' ' || replace(replace(replace(replace(replace(replace(replace(replace(lower(blocker),
    '.', ' '), ',', ' '), ':', ' '), ';', ' '), '/', ' '), '-', ' '), '(', ' '), ')', ' ') || ' ' AS said) AS words)
 WHERE blocker IS NOT NULL AND blocker_kind IS NULL;
