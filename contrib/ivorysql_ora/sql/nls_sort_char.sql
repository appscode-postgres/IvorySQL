--
-- NLS_SORT and the blanks at the end of CHAR: they don't count, neither in the
-- keys nor in the operators, see nls_sort.c
--
SET client_min_messages = error;	-- not every database has a binary locale
CREATE TABLE regress_blank (id int, cb char(8 byte), cc char(8 char), bp pg_catalog.bpchar(8), v varchar2(8));
INSERT INTO regress_blank (id, v) VALUES (1, 'äpfel'), (2, 'apfel'), (3, 'Apfel'), (4, 'äpfelé'), (5, 'apfel b'), (6, 'apfel-'),
  (7, 'apfel' || CHR(9)), (8, 'apfel1');
UPDATE regress_blank SET cb = v, cc = v, bp = v;
SELECT LENGTHB(cb) AS cb, LENGTHB(cc) AS cc FROM regress_blank WHERE id = 1;

-- keys don't have the blanks, for each of the types
SELECT s AS sort, COUNT(*) AS n FROM regress_blank,
  unnest(ARRAY['GERMAN', 'FRENCH', 'SPANISH', 'GERMAN_CI', 'GENERIC_M', 'GENERIC_M_AI', 'BINARY_CI', 'BINARY_AI']) s
  WHERE NLSSORT(cb, 'NLS_SORT=' || s) = NLSSORT(v, 'NLS_SORT=' || s) AND NLSSORT(cc, 'NLS_SORT=' || s) = NLSSORT(v, 'NLS_SORT=' || s)
  AND NLSSORT(bp, 'NLS_SORT=' || s) = NLSSORT(v, 'NLS_SORT=' || s) GROUP BY s ORDER BY LENGTH(s), s;
SELECT COUNT(*) AS n FROM regress_blank WHERE NLSSORT(cb, 'NLS_SORT=GERMAN') = NLSSORT(v, 'NLS_SORT=GERMAN')
  AND NLSSORT(cc, 'NLS_SORT=GERMAN') = NLSSORT(v, 'NLS_SORT=GERMAN') AND NLSSORT(bp, 'NLS_SORT=GERMAN') = NLSSORT(v, 'NLS_SORT=GERMAN');
-- but in a VARCHAR2 they count
SELECT NLSSORT('apfel  ' || NULL, 'NLS_SORT=GERMAN') = NLSSORT('apfel', 'NLS_SORT=GERMAN') AS same,
  NLSSORT('apfel  ' || NULL, 'NLS_SORT=GERMAN') > NLSSORT('apfel', 'NLS_SORT=GERMAN') AS later FROM dual;
SELECT NLSSORT(CAST('ab' AS char(5)), 'NLS_SORT=GERMAN') AS c, NLSSORT(CAST(' ' AS char(5)), 'NLS_SORT=GERMAN') AS blanks,
  NLSSORT(CAST(NULL AS char(5)), 'NLS_SORT=GERMAN') AS none FROM dual;
SELECT NLSSORT(CAST('ab' AS char(5))) AS c, NLSSORT(CAST('ab' AS char(5)), 'NLS_SORT=BINARY') AS c2, NLSSORT(12) AS n,
  NLSSORT(1.5, 'NLS_SORT=GERMAN') AS n2, NLSSORT(DATE '2020-01-02', 'NLS_SORT=GERMAN') = NLSSORT(TO_CHAR(DATE '2020-01-02'), 'NLS_SORT=GERMAN') AS d FROM dual;

-- a literal is a CHAR, for each sort
SELECT s AS sort, CASE WHEN NLSSORT('ab  ', 'NLS_SORT=' || s) = NLSSORT('ab', 'NLS_SORT=' || s) THEN 1 END AS literal,
  CASE WHEN NLSSORT(CAST('ab  ' AS char(5)), 'NLS_SORT=' || s) = NLSSORT('ab', 'NLS_SORT=' || s) THEN 1 END AS c,
  CASE WHEN NLSSORT(CAST('ab  ' AS varchar2(5)), 'NLS_SORT=' || s) = NLSSORT('ab', 'NLS_SORT=' || s) THEN 1 END AS v,
  CASE WHEN NLSSORT('a b', 'NLS_SORT=' || s) = NLSSORT('ab', 'NLS_SORT=' || s) THEN 1 END AS inside,
  CASE WHEN NLSSORT(' ', 'NLS_SORT=' || s) = NLSSORT('   ', 'NLS_SORT=' || s) THEN 1 END AS blanks
  FROM unnest(ARRAY['GERMAN', 'BINARY_CI', 'GENERIC_M', 'BINARY']) s;
SELECT NLSSORT('ab  ') AS one, NLSSORT('ab  ', 'NLS_SORT=BINARY') AS two, NLSSORT('ab  ', 'NLS_SORT=GERMAN') AS three FROM dual;
-- in PL/iSQL the blanks count, except in the statements of SQL
DECLARE
  c char(5) := 'ab';
  v varchar2(5) := 'ab';
  k raw(100);
  n int;
BEGIN
  IF NLSSORT(c, 'NLS_SORT=GERMAN') = NLSSORT(v, 'NLS_SORT=GERMAN') THEN RAISE INFO 'the same'; ELSE RAISE INFO 'different'; END IF;
  k := NLSSORT(c, 'NLS_SORT=BINARY');
  RAISE INFO '%', k;
  SELECT COUNT(*) INTO n FROM dual WHERE NLSSORT(c, 'NLS_SORT=GERMAN') = NLSSORT(v, 'NLS_SORT=GERMAN');
  RAISE INFO '%', n;
END;
/

-- ORDER BY has the same order with a key and in place, where the operators do it
CREATE FUNCTION regress_blank_cb(s char) RETURN char IS BEGIN RETURN s; END;
/
CREATE PROCEDURE regress_blank_orders(sort varchar2) IS
  kinds pg_catalog.text[] := ARRAY['v', 'cb', 'cc', 'bp', 'NLSSORT(cb)', 'NLSSORT(cc)', 'NLSSORT(bp)',
    'NLSSORT(cb, ''NLS_SORT=' || sort || ''')', 'regress_blank_cb(cb)', 'regress_blank_cb(cc)'];
  ids varchar2(100);
  one int;
  c sys_refcursor;
  result varchar2(400);
  first_ids varchar2(100);
BEGIN
  FOR i IN 1 .. array_length(kinds, 1) LOOP
    FOR for_update IN 0 .. 1 LOOP
      ids := NULL;
      OPEN c FOR 'SELECT id FROM regress_blank ORDER BY ' || kinds[i] || ', id' || CASE for_update WHEN 1 THEN ' FOR UPDATE' END;
      LOOP
        FETCH c INTO one;
        EXIT WHEN c%NOTFOUND;
        ids := ids || one;
      END LOOP;
      CLOSE c;
      IF first_ids IS NULL THEN
        first_ids := ids;
      ELSIF first_ids <> ids THEN
        RAISE NOTICE '% differs: %', kinds[i], ids;
      END IF;
    END LOOP;
  END LOOP;
  RAISE NOTICE '%: %', sort, first_ids;
END;
/
SET client_min_messages = notice;
SET nls_sort = german;
CALL regress_blank_orders('GERMAN');
SET nls_sort = german_ci;
CALL regress_blank_orders('GERMAN_CI');
SET nls_sort = generic_m;
CALL regress_blank_orders('GENERIC_M');
SET nls_sort = binary_ai;
CALL regress_blank_orders('BINARY_AI');

-- an index on NLSSORT serves ORDER BY
SET nls_sort = german;
SET enable_seqscan = off;
SET enable_sort = off;
CREATE INDEX regress_blank_i ON regress_blank (NLSSORT(cb, 'NLS_SORT=GERMAN'));
CREATE INDEX regress_blank_j ON regress_blank (NLSSORT(cc, 'NLS_SORT=GERMAN'));
CREATE INDEX regress_blank_k ON regress_blank (NLSSORT(bp, 'NLS_SORT=GERMAN'));
EXPLAIN (COSTS OFF) SELECT id FROM regress_blank ORDER BY cb;
EXPLAIN (COSTS OFF) SELECT id FROM regress_blank ORDER BY cc;
EXPLAIN (COSTS OFF) SELECT id FROM regress_blank ORDER BY bp;
EXPLAIN (COSTS OFF) SELECT id FROM regress_blank WHERE NLSSORT(cb, 'NLS_SORT=GERMAN') = NLSSORT('apfel', 'NLS_SORT=GERMAN');
SELECT id FROM regress_blank WHERE NLSSORT(cb, 'NLS_SORT=GERMAN') = NLSSORT('apfel', 'NLS_SORT=GERMAN');
-- definitions can be read again
SELECT pg_get_indexdef('regress_blank_i'::regclass) AS definition FROM dual;
CREATE VIEW regress_blank_v AS SELECT id, NLSSORT(cb, 'NLS_SORT=GERMAN') AS k FROM regress_blank ORDER BY NLSSORT(cc, 'NLS_SORT=GERMAN');
SELECT pg_get_viewdef('regress_blank_v'::regclass) AS definition FROM dual;
DROP VIEW regress_blank_v;
RESET enable_seqscan;
RESET enable_sort;

SET client_min_messages = error;
ALTER SESSION SET NLS_SORT = BINARY;
DROP TABLE regress_blank;
DROP PROCEDURE regress_blank_orders(varchar2);
DROP FUNCTION regress_blank_cb(char);
