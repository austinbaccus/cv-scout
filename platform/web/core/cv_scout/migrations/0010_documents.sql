-- What the person using this installation wrote about themselves: their experience, form answers and relevant jobs.
-- Every save adds a row, so an earlier version can always be brought back. The newest row of a name is the current one.
CREATE TABLE document_versions (
  id       bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  name     text NOT NULL,
  text     text NOT NULL,
  note     text NOT NULL DEFAULT '',
  saved_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX document_versions_newest ON document_versions (name, id DESC);

-- Titles the finder looks for. Empty means its built-in rules for software and AI engineering.
ALTER TABLE profile ADD COLUMN job_titles text[] NOT NULL DEFAULT '{}';
