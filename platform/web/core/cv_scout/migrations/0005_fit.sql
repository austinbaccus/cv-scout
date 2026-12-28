-- The user wants the scale the other way round: 5 is easy to get, 1 is a long shot. Ratings already given are turned around.
ALTER TABLE jobs RENAME COLUMN difficulty TO fit;
ALTER TABLE jobs RENAME COLUMN difficulty_reason TO fit_reason;
ALTER TABLE jobs RENAME COLUMN difficulty_by TO fit_by;
UPDATE jobs SET fit = 6 - fit WHERE fit IS NOT NULL;
