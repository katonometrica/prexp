-- Join the months of a presentation whose BNF code changed (spec section 4,
-- step 9; P6-06). Run by join_codes() on an owner connection, in one
-- transaction, after a load has committed: the app sees every month joined or
-- none. {ym} is a month as YYYYMM, an integer checked before it is put in the
-- text.
--
-- NHSBSA changes some presentation codes with each January's data and EPD
-- keeps the old code in the months before (docs/dataset.md), so a month is
-- loaded as published, under the old code. core.presentation_change holds
-- NHSBSA's lists of the changes. Here a month's rows under an old code move to
-- the new one, summed with any rows the new code already has for the same
-- practice; then the month's three rollups are rebuilt from its rows, with the
-- dimensions as they are now, as a reload of the month would build them.
--
-- A change is joined only once its new code has been published (the new
-- presentation is in the dimension, last seen in the month of the change or
-- later), so the new code's name and chemical substance are the source's own.
-- It is not joined when the old code became two new codes, or when one of its
-- codes is on both sides of the same list: neither has one answer. A month is
-- joined across the first change after it; a window of twelve months never
-- holds a month that is before two.

-- name: drop_tables
DROP TABLE IF EXISTS pg_temp.code_change_file, pg_temp.join_pairs, pg_temp.join_ids;

-- name: list_differs
-- Whether core.presentation_change differs from the package's list, which
-- join_codes() has written to the temporary table code_change_file.
SELECT (
  SELECT count(*) FROM (
    (SELECT changed, old_code, new_code, bnf_description FROM pg_temp.code_change_file
     EXCEPT
     SELECT changed, old_code, new_code, bnf_description FROM core.presentation_change)
    UNION ALL
    (SELECT changed, old_code, new_code, bnf_description FROM core.presentation_change
     EXCEPT
     SELECT changed, old_code, new_code, bnf_description FROM pg_temp.code_change_file)
  ) d
)::int4 AS rows;

-- name: clear_list
DELETE FROM core.presentation_change;

-- name: fill_list
INSERT INTO core.presentation_change (changed, old_code, new_code, bnf_description)
SELECT changed, old_code, new_code, bnf_description FROM pg_temp.code_change_file;

-- name: pairs
-- The changes that can be joined now, by id.
CREATE TEMP TABLE join_pairs AS
SELECT c.changed, o.presentation_id AS old_id, n.presentation_id AS new_id
FROM core.presentation_change c
JOIN core.dim_presentation o ON o.bnf_code = c.old_code
JOIN core.dim_presentation n ON n.bnf_code = c.new_code
WHERE n.last_seen >= c.changed
  AND NOT EXISTS (
    SELECT 1 FROM core.presentation_change x
    WHERE x.changed = c.changed
      AND ((x.old_code = c.old_code AND x.new_code <> c.new_code)
           OR x.old_code = c.new_code OR x.new_code = c.old_code)
  );

-- name: months
-- The live months with rows under an old code of the first change after them.
-- The rollup has rows only for live months, and its key starts with the
-- presentation.
SELECT DISTINCT a.year_month
FROM pg_temp.join_pairs p
JOIN core.agg_presentation_month a
  ON a.presentation_id = p.old_id AND a.year_month < p.changed
WHERE p.changed = (
  SELECT min(c.changed) FROM core.presentation_change c WHERE c.changed > a.year_month
)
ORDER BY 1;

-- name: drop_ids
DROP TABLE IF EXISTS pg_temp.join_ids;

-- name: month_ids
-- For one month: each old id with its new one, and each new id with itself,
-- so that rows the new code already has in the month are summed with those
-- that arrive.
CREATE TEMP TABLE join_ids AS
SELECT p.old_id AS id, p.new_id AS target_id
FROM pg_temp.join_pairs p
WHERE p.changed = (SELECT min(c.changed) FROM core.presentation_change c WHERE c.changed > {ym})
UNION
SELECT p.new_id, p.new_id
FROM pg_temp.join_pairs p
WHERE p.changed = (SELECT min(c.changed) FROM core.presentation_change c WHERE c.changed > {ym});

-- name: totals
-- The month's totals in the fact table and in each rollup, as exact text.
-- join_month() compares them before and after.
SELECT f.*, p.*, c.*, r.*
FROM (
  SELECT count(*)::float8 AS fact_rows, sum(items::int8)::text AS fact_items,
         trim_scale(sum(total_quantity))::text AS fact_total_quantity,
         trim_scale(coalesce(sum(adq_usage), 0))::text AS fact_adq_usage,
         trim_scale(sum(nic))::text AS fact_nic,
         trim_scale(sum(actual_cost))::text AS fact_actual_cost
  FROM core.prescribing WHERE year_month = {ym}
) f, (
  SELECT sum(items)::text AS presentation_items,
         trim_scale(sum(total_quantity))::text AS presentation_total_quantity,
         trim_scale(coalesce(sum(adq_usage), 0))::text AS presentation_adq_usage,
         trim_scale(sum(nic))::text AS presentation_nic,
         trim_scale(sum(actual_cost))::text AS presentation_actual_cost
  FROM core.agg_presentation_month WHERE year_month = {ym}
) p, (
  SELECT sum(items)::text AS chemical_items,
         trim_scale(coalesce(sum(adq_usage), 0))::text AS chemical_adq_usage,
         trim_scale(sum(nic))::text AS chemical_nic,
         trim_scale(sum(actual_cost))::text AS chemical_actual_cost
  FROM core.agg_chemical_month WHERE year_month = {ym}
) c, (
  SELECT sum(items)::text AS practice_items, trim_scale(sum(nic))::text AS practice_nic,
         trim_scale(sum(actual_cost))::text AS practice_actual_cost
  FROM core.agg_practice_month WHERE year_month = {ym}
) r;

-- name: move_rows
-- Deletes the month's rows under the old and the new ids and writes them back
-- under the new ids, one row per practice and presentation, as the build
-- does. A sum of ADQ_USAGE stays NULL where no row has one. Returns how many
-- rows changed presentation.
WITH gone AS (
  DELETE FROM core.prescribing f
  USING pg_temp.join_ids k
  WHERE f.year_month = {ym} AND f.presentation_id = k.id
  RETURNING f.practice_id, k.target_id, f.presentation_id <> k.target_id AS moved,
            f.items, f.total_quantity, f.adq_usage, f.nic, f.actual_cost
), back AS (
  INSERT INTO core.prescribing (
    year_month, practice_id, presentation_id, items, total_quantity, adq_usage, nic, actual_cost
  )
  SELECT {ym}, practice_id, target_id, sum(items)::int4, sum(total_quantity), sum(adq_usage),
         sum(nic), sum(actual_cost)
  FROM gone
  GROUP BY practice_id, target_id
  RETURNING 1
)
SELECT (SELECT count(*) FROM gone WHERE moved)::float8 AS moved,
       (SELECT count(*) FROM back)::float8 AS written;

-- name: rollup_presentation
-- The month's rollups from its rows, as build_month.sql computes them, with
-- each practice's region and each presentation's chemical substance from the
-- dimensions: what the build's rollup_region and rollup_chemical_id give when
-- the month is loaded again.
INSERT INTO core.agg_presentation_month (
  year_month, presentation_id, region_code, practices, items,
  total_quantity, adq_usage, nic, actual_cost
)
SELECT f.year_month, f.presentation_id, coalesce(pr.region_code, '-'),
       count(*)::int4, sum(f.items)::int8, sum(f.total_quantity), sum(f.adq_usage),
       sum(f.nic), sum(f.actual_cost)
FROM core.prescribing f
JOIN core.dim_practice pr ON pr.practice_id = f.practice_id
WHERE f.year_month = {ym}
GROUP BY f.year_month, f.presentation_id, coalesce(pr.region_code, '-');

-- name: rollup_chemical
INSERT INTO core.agg_chemical_month (
  year_month, chemical_id, region_code, practices, items, adq_usage, nic, actual_cost
)
SELECT f.year_month, p.chemical_id, coalesce(pr.region_code, '-'),
       count(DISTINCT f.practice_id)::int4, sum(f.items)::int8, sum(f.adq_usage),
       sum(f.nic), sum(f.actual_cost)
FROM core.prescribing f
JOIN core.dim_presentation p ON p.presentation_id = f.presentation_id
JOIN core.dim_practice pr ON pr.practice_id = f.practice_id
WHERE f.year_month = {ym}
GROUP BY f.year_month, p.chemical_id, coalesce(pr.region_code, '-');

-- name: rollup_practice
INSERT INTO core.agg_practice_month (
  year_month, practice_id, presentations, items, nic, actual_cost
)
SELECT f.year_month, f.practice_id, count(*)::int4, sum(f.items)::int8, sum(f.nic),
       sum(f.actual_cost)
FROM core.prescribing f
WHERE f.year_month = {ym}
GROUP BY f.year_month, f.practice_id;

-- name: widen_presentations
-- A new code now has rows in the month: it was first seen then.
UPDATE core.dim_presentation n
SET first_seen = {ym}
FROM (SELECT DISTINCT target_id FROM pg_temp.join_ids WHERE id <> target_id) k
WHERE n.presentation_id = k.target_id AND n.first_seen > {ym}
  AND EXISTS (
    SELECT 1 FROM core.agg_presentation_month a
    WHERE a.presentation_id = n.presentation_id AND a.year_month = {ym}
  );

-- name: widen_chemicals
UPDATE core.dim_chemical c
SET first_seen = {ym}
WHERE c.first_seen > {ym}
  AND EXISTS (
    SELECT 1 FROM core.agg_chemical_month a
    WHERE a.chemical_id = c.chemical_id AND a.year_month = {ym}
  );

-- name: joined_log
-- joined_at moves the app's cache key (app.v_window). clock_timestamp(): later
-- than the load that made the month live, whenever this transaction began.
UPDATE core.load_log
SET joined_at = clock_timestamp(), joined_rows = coalesce(joined_rows, 0) + $1
WHERE year_month = {ym} AND status = 'loaded';

-- name: drop_replaced
-- An old code's dimension row goes once its new code has been published and
-- no live month has rows under it: the search would list it with nothing to
-- show. A report's link that names it opens the new code (fetch_subject()).
-- Returns the chemical substances the rows belonged to.
DELETE FROM core.dim_presentation o
USING core.presentation_change c
WHERE o.bnf_code = c.old_code AND o.last_seen < c.changed
  AND EXISTS (
    SELECT 1 FROM core.dim_presentation n
    WHERE n.bnf_code = c.new_code AND n.last_seen >= c.changed
  )
  AND NOT EXISTS (
    SELECT 1 FROM core.agg_presentation_month a WHERE a.presentation_id = o.presentation_id
  )
RETURNING o.chemical_id;

-- name: drop_empty_chemicals
-- A chemical substance all of whose presentations were replaced, with no
-- rows left in any live month. $1 the chemical ids drop_replaced returned, as
-- an array's text.
DELETE FROM core.dim_chemical c
WHERE c.chemical_id = ANY ($1::int4[])
  AND NOT EXISTS (SELECT 1 FROM core.dim_presentation p WHERE p.chemical_id = c.chemical_id)
  AND NOT EXISTS (SELECT 1 FROM core.agg_chemical_month a WHERE a.chemical_id = c.chemical_id);

-- name: vacuum_month
-- After the commit: the rows moved are dead tuples in the month's partition,
-- and its lookups are index-only scans only where the visibility map is set.
-- Cannot run in a transaction.
VACUUM (ANALYZE) core.prescribing_{ym};
