import Foundation
import GRDB

/// The database's tables. Never change a migration that was released: add another one.
///
/// Tables and columns have the names that the portable version's have, because exported files are the same for both. Times are
/// whole microseconds since 1970, which is as exact as PostgreSQL's. Lists and form answers are JSON.
enum Schema {
    static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("1 First version") { db in
            try db.execute(sql: first)
            try db.execute(sql: "INSERT INTO profile (updated_at) VALUES (?)", arguments: [Date.now.micros])
        }
        migrator.registerMigration("2 Resume screening") { db in try db.execute(sql: resumeScreening) }
        migrator.registerMigration("3 Kinds of blockers") { db in
            try db.execute(sql: blockerKind)
            try db.execute(sql: sortBlockers)
        }
        migrator.registerMigration("4 Accounts on job sites") { db in try db.execute(sql: siteAccounts) }
        migrator.registerMigration("5 Accounts on any site") { db in try db.execute(sql: accountForms) }
        return migrator
    }

    private static let blockerKind = """
        ALTER TABLE drafts ADD COLUMN blocker_kind TEXT
          CHECK (blocker_kind IN ('security_code', 'account_needed', 'application_limit', 'anti_ai', 'other'));
        """

    /// Finds the kind of each blocker without one from its text: those from before there were kinds, and those whose agent didn't say. Texts
    /// that aren't clear are `other`. shared/cases/blockers.json has examples.
    static let sortBlockers = """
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
         WHERE blocker IS NOT NULL AND blocker_kind IS NULL
        """

    private static let resumeScreening = """
        -- What an agent in the place of the employer's screening software said about one version of a resume.
        CREATE TABLE resume_screenings (
          id           INTEGER PRIMARY KEY AUTOINCREMENT,
          resume_id    INTEGER NOT NULL UNIQUE REFERENCES resumes ON DELETE CASCADE,
          -- improve: no interview, and a better resume could change that. unqualified: no interview, whatever the resume says.
          verdict      TEXT NOT NULL CHECK (verdict IN ('interview', 'improve', 'unqualified')),
          reasons      TEXT NOT NULL DEFAULT '[]' CHECK (json_valid(reasons)),
          changes      TEXT NOT NULL DEFAULT '[]' CHECK (json_valid(changes)),
          requirements TEXT NOT NULL DEFAULT '[]' CHECK (json_valid(requirements)),
          -- The user wants to use the resume although it didn't pass.
          overruled_at INTEGER,
          created_at   INTEGER NOT NULL
        ) STRICT;
        """

    /// These stay on this computer, as the passwords do. They aren't in the file of Export everything, and an import leaves them alone.
    private static let siteAccounts = """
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
        """

    private static let accountForms = """
        -- An account can be on another address than the form: many employers' forms share one sign-in page. form_site is where the form is.
        CREATE TABLE site_account_forms (
          form_site  TEXT PRIMARY KEY,
          account_id INTEGER NOT NULL REFERENCES site_accounts ON DELETE CASCADE
        ) STRICT;
        INSERT INTO site_account_forms (form_site, account_id) SELECT site, id FROM site_accounts;
        -- For sites that don't take the email address as the name to sign in with.
        ALTER TABLE site_accounts ADD COLUMN username TEXT;
        """

    private static let first = """
        CREATE TABLE sources (
          id              INTEGER PRIMARY KEY AUTOINCREMENT,
          name            TEXT NOT NULL,
          url             TEXT NOT NULL UNIQUE,
          enabled         INTEGER NOT NULL DEFAULT 1,
          -- How the finder reads the site: its notes, which nothing else understands.
          feed            TEXT,
          board           TEXT,
          check_requested INTEGER NOT NULL DEFAULT 0,
          last_checked_at INTEGER,
          last_error      TEXT,
          created_at      INTEGER NOT NULL,
          reader          TEXT NOT NULL DEFAULT 'detect' CHECK (reader IN ('detect', 'finder', 'agent')),
          kind            TEXT NOT NULL DEFAULT 'company' CHECK (kind IN ('company', 'board')),
          -- Added by the finder, not by the user or an agent. These are read less often and keep fewer records.
          imported        INTEGER NOT NULL DEFAULT 0,
          industry        TEXT,
          -- How many postings the site had when it was last read, whether they were kept or not.
          listed          INTEGER,
          CHECK ((feed IS NULL) = (board IS NULL))
        ) STRICT;

        CREATE TABLE jobs (
          id           INTEGER PRIMARY KEY AUTOINCREMENT,
          source_id    INTEGER REFERENCES sources ON DELETE SET NULL,
          url          TEXT NOT NULL UNIQUE,
          apply_url    TEXT,
          company      TEXT NOT NULL,
          title        TEXT NOT NULL,
          location     TEXT,
          workplace    TEXT CHECK (workplace IN ('remote', 'hybrid', 'onsite')),
          pay_min      INTEGER,
          pay_max      INTEGER,
          description  TEXT,
          fingerprint  TEXT NOT NULL,
          preferred    INTEGER NOT NULL DEFAULT 0,
          status       TEXT NOT NULL DEFAULT 'new' CHECK (status IN ('new', 'accepted', 'rejected')),
          decided_by   TEXT CHECK (decided_by IN ('filter', 'agent', 'user')),
          rank         INTEGER CHECK (rank BETWEEN 1 AND 4),
          reason       TEXT,
          posted_at    INTEGER,
          found_at     INTEGER NOT NULL,
          last_seen_at INTEGER NOT NULL,
          closed_at    INTEGER,
          -- How likely the user is to get it, from 1 (a long shot) to 5 (easy to get). 0 is not rated yet.
          fit          INTEGER NOT NULL DEFAULT 0 CHECK (fit BETWEEN 0 AND 5),
          fit_reason   TEXT,
          fit_by       TEXT CHECK (fit_by IN ('agent', 'user')),
          -- How well the finder thinks the title matches. It only shows as the order of the queue.
          score        INTEGER NOT NULL DEFAULT 1,
          -- The company in lower case, because SQLite only knows upper and lower case in English.
          company_key  TEXT NOT NULL,
          CHECK ((fit = 0) = (fit_by IS NULL))
        ) STRICT;
        CREATE INDEX jobs_queue ON jobs (status, rank, posted_at DESC);
        CREATE INDEX jobs_fingerprint ON jobs (fingerprint);
        CREATE INDEX jobs_source ON jobs (source_id);
        CREATE INDEX jobs_open ON jobs (status, company_key) WHERE closed_at IS NULL;

        CREATE TABLE applications (
          id         INTEGER PRIMARY KEY AUTOINCREMENT,
          job_id     INTEGER NOT NULL UNIQUE REFERENCES jobs,
          -- How far it got. It stays put when a decision arrives.
          stage      TEXT NOT NULL DEFAULT 'applied' CHECK (stage IN
                       ('applied', 'phone_screen', 'round_1', 'round_2', 'round_3', 'round_4', 'round_5', 'final')),
          outcome    TEXT NOT NULL DEFAULT 'no_response' CHECK (outcome IN
                       ('no_response', 'interviewing', 'no_interview', 'no_offer', 'offer', 'withdrawn')),
          resume     TEXT,
          notes      TEXT NOT NULL DEFAULT '',
          applied_at INTEGER NOT NULL,
          updated_at INTEGER NOT NULL
        ) STRICT;

        CREATE TABLE application_events (
          id             INTEGER PRIMARY KEY AUTOINCREMENT,
          application_id INTEGER NOT NULL REFERENCES applications ON DELETE CASCADE,
          stage          TEXT NOT NULL,
          outcome        TEXT NOT NULL,
          at             INTEGER NOT NULL
        ) STRICT;
        CREATE INDEX application_events_application ON application_events (application_id, at);

        -- What the user is looking for. One row.
        CREATE TABLE profile (
          only_row         INTEGER PRIMARY KEY DEFAULT 1 CHECK (only_row = 1),
          pay_min          INTEGER NOT NULL DEFAULT 50000 CHECK (pay_min >= 0),
          pay_max          INTEGER NOT NULL DEFAULT 500000,
          desired_salary   INTEGER NOT NULL DEFAULT 80000 CHECK (desired_salary >= 0),
          years_min        INTEGER NOT NULL DEFAULT 0 CHECK (years_min >= 0),
          years_max        INTEGER NOT NULL DEFAULT 10,
          workplaces       TEXT NOT NULL DEFAULT '["remote","hybrid","onsite"]' CHECK (json_array_length(workplaces) > 0),
          prefer_remote    INTEGER NOT NULL DEFAULT 1,
          preferred_places TEXT NOT NULL DEFAULT '[]' CHECK (json_valid(preferred_places)),
          anywhere_in_us   INTEGER NOT NULL DEFAULT 1,
          notes            TEXT NOT NULL DEFAULT '',
          updated_at       INTEGER NOT NULL,
          -- Empty means the finder's own rules for software and AI engineering.
          job_titles       TEXT NOT NULL DEFAULT '[]' CHECK (json_valid(job_titles)),
          industries       TEXT NOT NULL DEFAULT '[]' CHECK (json_valid(industries)),
          find_companies   INTEGER NOT NULL DEFAULT 1,
          CHECK (pay_max >= pay_min),
          CHECK (years_max >= years_min)
        ) STRICT;

        -- Every version of a job's resume. The newest one counts.
        CREATE TABLE resumes (
          id         INTEGER PRIMARY KEY AUTOINCREMENT,
          job_id     INTEGER NOT NULL REFERENCES jobs ON DELETE CASCADE,
          -- What the agent wrote, kept without knowing how a resume is laid out.
          content    TEXT NOT NULL CHECK (json_valid(content)),
          -- waiting: for the resume maker. sent_back: the user wants another one, and feedback says why.
          state      TEXT NOT NULL DEFAULT 'waiting' CHECK (state IN ('waiting', 'ready', 'failed', 'sent_back')),
          problems   TEXT NOT NULL DEFAULT '[]' CHECK (json_valid(problems)),
          file       TEXT,
          page_fill  INTEGER,
          feedback   TEXT,
          created_at INTEGER NOT NULL,
          CHECK (state <> 'ready' OR file IS NOT NULL)
        ) STRICT;
        CREATE INDEX resumes_job ON resumes (job_id, id DESC);

        -- An application that's written but not sent. `applications` holds the ones that were.
        CREATE TABLE drafts (
          job_id      INTEGER PRIMARY KEY REFERENCES jobs ON DELETE CASCADE,
          form_url    TEXT NOT NULL,
          answers     TEXT NOT NULL DEFAULT '[]' CHECK (json_valid(answers)),
          missing     TEXT NOT NULL DEFAULT '[]' CHECK (json_valid(missing)),
          -- Why an agent can't send it, such as a CAPTCHA. The user then sends it by hand.
          blocker     TEXT,
          -- unknown: it may have been sent, so it's never sent again without the user checking.
          state       TEXT NOT NULL CHECK (state IN ('needs_user', 'ready', 'approved', 'sending', 'unknown', 'sent')),
          -- Goes up with every change, so the user can only approve what they were shown.
          version     INTEGER NOT NULL DEFAULT 1,
          note        TEXT,
          approved_at INTEGER,
          started_at  INTEGER,
          updated_at  INTEGER NOT NULL,
          CHECK (state NOT IN ('ready', 'approved', 'sending') OR (blocker IS NULL AND json_array_length(missing) = 0))
        ) STRICT;

        -- The user's answers to questions the documents don't cover, so no form asks them twice.
        CREATE TABLE saved_answers (
          id       INTEGER PRIMARY KEY AUTOINCREMENT,
          job_id   INTEGER REFERENCES jobs ON DELETE SET NULL,
          question TEXT NOT NULL,
          answer   TEXT NOT NULL,
          at       INTEGER NOT NULL,
          -- The company an imported answer was given to, whose job isn't here.
          company  TEXT
        ) STRICT;

        -- Company boards the finder knows of. One becomes a source once it has a matching job.
        CREATE TABLE candidates (
          id         INTEGER PRIMARY KEY AUTOINCREMENT,
          feed       TEXT NOT NULL,
          board      TEXT NOT NULL,
          name       TEXT,
          industry   TEXT,
          found_at   INTEGER NOT NULL,
          checked_at INTEGER,
          -- added: it became a source, and doesn't come back if the user removes that. gone: no such board.
          state      TEXT NOT NULL DEFAULT 'waiting' CHECK (state IN ('waiting', 'added', 'gone'))
        ) STRICT;
        CREATE UNIQUE INDEX candidates_board ON candidates (feed, lower(board));
        CREATE INDEX candidates_due ON candidates (checked_at) WHERE state = 'waiting';
        CREATE TABLE candidate_searches (at INTEGER NOT NULL) STRICT;

        -- What the user wrote about themselves. Every save adds a row, so an earlier version can always be brought back.
        CREATE TABLE document_versions (
          id       INTEGER PRIMARY KEY AUTOINCREMENT,
          name     TEXT NOT NULL,
          text     TEXT NOT NULL,
          note     TEXT NOT NULL DEFAULT '',
          saved_at INTEGER NOT NULL
        ) STRICT;
        CREATE INDEX document_versions_newest ON document_versions (name, id DESC);
        """
}

extension Date {
    /// How the database keeps a time.
    package var micros: Int64 { Int64((timeIntervalSince1970 * 1_000_000).rounded()) }

    package init(micros: Int64) { self.init(timeIntervalSince1970: Double(micros) / 1_000_000) }
}
