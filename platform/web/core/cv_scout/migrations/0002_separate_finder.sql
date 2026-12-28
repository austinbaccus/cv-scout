-- The finder became its own service. It now works out how each site is read, and `feed` and `board` are its notes:
-- the core stores them without knowing which feeds exist.
ALTER TABLE sources
  ADD COLUMN reader text NOT NULL DEFAULT 'detect' CHECK (reader IN ('detect', 'finder', 'agent'));
UPDATE sources SET reader = 'finder' WHERE feed IS NOT NULL;
ALTER TABLE sources DROP CONSTRAINT sources_feed_check;
