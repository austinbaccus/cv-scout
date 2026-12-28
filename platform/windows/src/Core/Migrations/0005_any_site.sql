-- An account can be on another address than the form: many employers' forms share one sign-in page. form_site is where the form is.
CREATE TABLE site_account_forms (
  form_site  TEXT PRIMARY KEY,
  account_id INTEGER NOT NULL REFERENCES site_accounts ON DELETE CASCADE
) STRICT;
INSERT INTO site_account_forms (form_site, account_id) SELECT site, id FROM site_accounts;
-- For sites that don't take the email address as the name to sign in with.
ALTER TABLE site_accounts ADD COLUMN username TEXT;
