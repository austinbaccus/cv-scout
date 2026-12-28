-- Accounts on job sites. These stay on this computer, as the passwords do. They aren't in the file of Export everything, and an import leaves them alone.
CREATE TABLE site_accounts (
  id            INTEGER PRIMARY KEY AUTOINCREMENT,
  site          TEXT NOT NULL UNIQUE,
  company       TEXT NOT NULL,
  email         TEXT NOT NULL,
  state         TEXT NOT NULL DEFAULT 'new' CHECK (state IN ('new', 'waiting', 'working', 'locked')),
  -- Which password it has. The password itself is only in the file that the agent's browser reads.
  password_name TEXT NOT NULL UNIQUE,
  note          TEXT,
  created_at    INTEGER NOT NULL,
  used_at       INTEGER NOT NULL
) STRICT;
-- Whether agents may make and use accounts. One row.
CREATE TABLE site_account_rules (
  only_row INTEGER PRIMARY KEY DEFAULT 1 CHECK (only_row = 1),
  allowed  INTEGER NOT NULL DEFAULT 0
) STRICT;
INSERT INTO site_account_rules DEFAULT VALUES;
