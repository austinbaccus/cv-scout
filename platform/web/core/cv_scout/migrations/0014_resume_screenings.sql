-- What an agent in the place of the employer's screening software said about one version of a resume.
-- Only the native apps have this step. The table is here so that files with everything can move between them and this app.
CREATE TABLE resume_screenings (
  id           bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  resume_id    bigint NOT NULL UNIQUE REFERENCES resumes ON DELETE CASCADE,
  verdict      text NOT NULL CHECK (verdict IN ('interview', 'improve', 'unqualified')),
  reasons      text[] NOT NULL DEFAULT '{}',
  changes      text[] NOT NULL DEFAULT '{}',
  requirements jsonb NOT NULL DEFAULT '[]',
  overruled_at timestamptz,
  created_at   timestamptz NOT NULL DEFAULT now()
);
