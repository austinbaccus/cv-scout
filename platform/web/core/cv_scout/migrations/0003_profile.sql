-- What the user is looking for. One row, edited on the website and read by every step.
CREATE TABLE profile (
  only_row         boolean PRIMARY KEY DEFAULT true CHECK (only_row),
  pay_min          integer NOT NULL DEFAULT 50000 CHECK (pay_min >= 0),
  pay_max          integer NOT NULL DEFAULT 500000,
  desired_salary   integer NOT NULL DEFAULT 80000 CHECK (desired_salary >= 0),
  years_min        smallint NOT NULL DEFAULT 0 CHECK (years_min >= 0),
  years_max        smallint NOT NULL DEFAULT 10,
  workplaces       text[] NOT NULL DEFAULT '{remote,hybrid,onsite}'
                     CHECK (workplaces <@ '{remote,hybrid,onsite}' AND cardinality(workplaces) > 0),
  prefer_remote    boolean NOT NULL DEFAULT true,
  preferred_places text[] NOT NULL DEFAULT '{}',
  anywhere_in_us   boolean NOT NULL DEFAULT true,
  notes            text NOT NULL DEFAULT '',
  updated_at       timestamptz NOT NULL DEFAULT now(),
  CHECK (pay_max >= pay_min),
  CHECK (years_max >= years_min)
);
INSERT INTO profile DEFAULT VALUES;
