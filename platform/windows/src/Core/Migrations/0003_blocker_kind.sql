-- What kind of thing the blocker is. Schema.SortBlockers finds it for the applications that wait already.
ALTER TABLE drafts ADD COLUMN blocker_kind TEXT
  CHECK (blocker_kind IN ('security_code', 'account_needed', 'application_limit', 'anti_ai', 'other'));
