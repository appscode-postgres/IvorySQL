--
-- CHAR values keep the blanks they are padded with
--
CREATE TABLE cb (c CHAR(5), b CHAR(5 BYTE), c8 CHAR(8), v VARCHAR2(10));
INSERT INTO cb VALUES ('ab', 'ab', 'ab', 'ab');

-- conversion to another string type
SELECT c || '|' AS c, b || '|' AS b, '[' || c || ']' AS mid, c || v || '|' AS cv,
       TO_CHAR(c) || '|' AS to_char, CAST(c AS VARCHAR2(10)) || '|' AS cast_v,
       CONCAT(c, '|') AS concat FROM cb;
SELECT LENGTH(c) AS len, LENGTH(c || v) AS len_cv, INSTR(c, ' ') AS instr,
       SUBSTR(c, 2, 3) || '|' AS substr, REPLACE(c, ' ', '_') AS replace,
       TRANSLATE(c, ' ', '_') AS translate, LPAD(c, 7, '*') AS lpad,
       RPAD(c, 7, '*') AS rpad FROM cb;
SELECT RTRIM(c) || '|' AS rtrim, TRIM(c) || '|' AS trim, NVL(c, 'x') || '|' AS nvl,
       DECODE(1, 1, c) || '|' AS decode, UPPER(c) || '|' AS upper,
       INITCAP(b) || '|' AS initcap, LISTAGG(c, ',') WITHIN GROUP (ORDER BY c) || '|' AS listagg
FROM cb GROUP BY c, b;
-- a number or date can be read from a padded string
SELECT TO_NUMBER(CAST('12.5' AS CHAR(8))) AS n,
       TO_NUMBER(CAST('12.5' AS CHAR(8)), '99.9') AS nf,
       TO_DATE(CAST('2020-01-02' AS CHAR(14)), 'YYYY-MM-DD') AS d FROM dual;

-- assignment
CREATE TABLE cb_v (v VARCHAR2(10));
INSERT INTO cb_v SELECT c FROM cb;
INSERT INTO cb_v SELECT c8 FROM cb;
SELECT v || '|' AS v, LENGTH(v) AS len FROM cb_v ORDER BY 2;
CREATE TABLE cb_short (v VARCHAR2(3));
INSERT INTO cb_short SELECT c FROM cb;		-- too long
DROP TABLE cb_short;
CREATE FUNCTION cb_arg(p VARCHAR2) RETURN VARCHAR2 IS
BEGIN
  RETURN '[' || p || ']' || LENGTH(p);
END;
/
SELECT cb_arg(c) AS arg FROM cb;
DECLARE
  c1 CHAR(5) := 'ab';
  v1 VARCHAR2(10);
  v2 VARCHAR2(3);
BEGIN
  v1 := c1;
  RAISE NOTICE '[%] %', v1, LENGTH(v1);
  SELECT c INTO v1 FROM cb;
  RAISE NOTICE '[%] %', v1, LENGTH(v1);
  RAISE NOTICE '%', cb_arg(c1);
  IF c1 = 'ab' THEN
    RAISE NOTICE 'equal';
  END IF;
  v2 := c1;		-- too long
END;
/

-- comparison with a literal, CHAR of another length and other strings
SELECT c = 'ab' AS lit, c = 'ab  ' AS lit2, c = c8 AS chr, c = b AS byte,
       c = v AS v, v = c AS v2, c = LOWER('AB') AS txt, c IN ('xy', 'ab') AS in_,
       c IN (SELECT v FROM cb) AS sub, c BETWEEN 'ab' AND 'ab' AS btw,
       c <> v AS ne, c < v AS lt FROM cb;
SELECT UPPER(c) = 'AB' AS upper, LOWER(c) = v AS lower, INITCAP(b) = 'Ab' AS initcap,
       CASE c WHEN 'ab' THEN 1 WHEN v THEN 2 END AS case_,
       DECODE(c, 'ab', 1, 0) AS decode, RTRIM(c) = 'ab' AS rtrim FROM cb;
-- overload resolution of these functions
SELECT UPPER(5) AS n, LOWER(NULL) AS nul, UPPER('ab') AS lit FROM dual;
-- an index of the column is used for any string
CREATE INDEX cb_c ON cb (c);
SET enable_seqscan = off;
SET enable_bitmapscan = off;
EXPLAIN (COSTS OFF) SELECT v FROM cb WHERE c = 'ab';
EXPLAIN (COSTS OFF) SELECT v FROM cb WHERE c = LOWER('AB');
SET plan_cache_mode = force_generic_plan;
PREPARE cb_p (VARCHAR2) AS SELECT v FROM cb WHERE c = $1;
EXPLAIN (COSTS OFF) EXECUTE cb_p('ab');
DEALLOCATE cb_p;
RESET plan_cache_mode;
RESET enable_bitmapscan;
RESET enable_seqscan;

-- joins, grouping and set operations
SELECT COUNT(*) FROM cb x JOIN cb y ON x.c = y.c8;
SELECT COUNT(*) FROM cb x JOIN cb y ON x.c = y.v;
INSERT INTO cb VALUES ('ab ', 'ab', 'ab', 'ab   ');
SELECT c || '|' AS c, COUNT(*) FROM cb GROUP BY c;
SELECT COUNT(*) FROM (SELECT DISTINCT c FROM cb) s;
SELECT COUNT(*) FROM (SELECT c FROM cb UNION SELECT c8 FROM cb) s;

-- the result type of UPPER survives in a view
CREATE VIEW cb_view AS SELECT v FROM cb WHERE UPPER(c) = 'AB';
SELECT pg_get_viewdef('cb_view');
SELECT COUNT(*) FROM cb_view;

DROP VIEW cb_view;
DROP FUNCTION cb_arg;
DROP TABLE cb_v;
DROP TABLE cb;

-- An index-only scan gives the blanks of each row, also if the values are equal
CREATE TABLE blanks_index (v sys.oracharchar);
CREATE INDEX blanks_index_v ON blanks_index (v);
INSERT INTO blanks_index
  SELECT (CASE WHEN g > 1000 THEN 'a' ELSE 'a  ' END)::sys.oracharchar FROM generate_series(1, 2000) g;
VACUUM ANALYZE blanks_index;
SET enable_seqscan = off;
SET enable_bitmapscan = off;
EXPLAIN (COSTS OFF) SELECT v FROM blanks_index ORDER BY v;
SELECT lengthb(v) AS length, count(*) AS n FROM (SELECT v FROM blanks_index ORDER BY v) s GROUP BY lengthb(v) ORDER BY 1;
RESET enable_seqscan;
RESET enable_bitmapscan;
DROP TABLE blanks_index;
