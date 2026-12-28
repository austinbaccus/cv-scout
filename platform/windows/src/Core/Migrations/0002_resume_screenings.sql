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
