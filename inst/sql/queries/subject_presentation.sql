-- fetch_subject("presentation", code): a presentation's id and name by its
-- BNF code, as a report's link names it (spec section 5.5). Not only those
-- with data in the window: a link keeps its subjects after they leave it. No
-- row for an unknown code.
--
-- A code that NHSBSA has replaced gives the presentation it became: the
-- loader joins a replaced code's months to the new code and deletes its
-- dimension row (spec section 4, step 9), so a link made before the change
-- opens the same presentation under its new code. The code itself comes
-- first, while it is still in the dimension; then the code that replaced it,
-- and so on through later changes, a few steps at most.
--
-- $1 bnf_code.
WITH RECURSIVE named AS (
  SELECT $1::text AS code, 0 AS step
  UNION ALL
  SELECT c.new_code, n.step + 1
  FROM named n
  JOIN app.v_presentation_change c ON c.old_code = n.code
  WHERE n.step < 5
)
SELECT p.presentation_id AS id, p.bnf_code AS code, p.bnf_description AS name
FROM named n
JOIN app.v_presentation p ON p.bnf_code = n.code
ORDER BY n.step, p.bnf_code
LIMIT 1;
