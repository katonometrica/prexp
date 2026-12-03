-- 010_code_changes.sql: presentations whose BNF code changed, joined into one
-- series (spec sections 3.2, 3.3 and 4; P6-06, measured in docs/dataset.md).
--
-- NHSBSA changes some presentation codes once a year, with January's data,
-- and EPD keeps the old code in the months before. core.presentation_change
-- holds NHSBSA's lists of those changes: the loader copies them from the
-- package's inst/extdata/bnf_code_changes.csv, and after a load moves the
-- earlier months' rows of an old code to its new one (inst/sql/load/
-- join_codes.sql). changed is the first month published with the new code.
-- An old code that became two new ones has two rows, and is not joined.
CREATE TABLE core.presentation_change (
  changed int4 NOT NULL CHECK (changed BETWEEN 201401 AND 999912 AND changed % 100 BETWEEN 1 AND 12),
  old_code text NOT NULL,
  new_code text NOT NULL,
  bnf_description text,
  PRIMARY KEY (changed, old_code, new_code),
  CHECK (old_code <> new_code)
);
CREATE INDEX presentation_change_old_idx ON core.presentation_change (old_code);

-- When a month's rows were last moved to new codes, and how many rows of the
-- month have been moved since it was loaded. NULL for a month never joined.
ALTER TABLE core.load_log
  ADD COLUMN joined_at timestamptz,
  ADD COLUMN joined_rows int8;

-- loaded_at is the app's cache key with the months: it now also changes when
-- a month's rows are joined, which changes what the app shows without a load.
CREATE OR REPLACE VIEW app.v_window AS
SELECT min(year_month) AS first_month,
       max(year_month) AS last_month,
       count(*)::int4 AS months,
       max(greatest(finished_at, joined_at)) AS loaded_at
FROM core.load_log
WHERE status = 'loaded';

-- For a report's link that names an old code (fetch_subject()).
CREATE VIEW app.v_presentation_change AS
SELECT changed, old_code, new_code
FROM core.presentation_change;
