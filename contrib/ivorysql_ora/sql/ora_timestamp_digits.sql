--
-- FF without a digit writes as many digits as the value has
--
ALTER SESSION SET nls_timestamp_format = 'YYYY-MM-DD HH24:MI:SSXFF';
ALTER SESSION SET nls_timestamp_tz_format = 'YYYY-MM-DD HH24:MI:SSXFF TZH:TZM';
ALTER SESSION SET time_zone = '+00:00';
CREATE TABLE regress_digits(a timestamp, b timestamp(3), c timestamp(9), z timestamp(0),
  t timestamp(2) with time zone, l timestamp(1) with local time zone, d date);
INSERT INTO regress_digits VALUES (TIMESTAMP '2026-03-05 16:07:08.25', TIMESTAMP '2026-03-05 16:07:08.25',
  TIMESTAMP '2026-03-05 16:07:08.25', TIMESTAMP '2026-03-05 16:07:08.25', TIMESTAMP '2026-03-05 16:07:08.25 +02:00',
  TIMESTAMP '2026-03-05 16:07:08.25', DATE '2026-03-05');
-- columns, and literals
SELECT a, b, c FROM regress_digits;
SELECT z, t, l FROM regress_digits;
SELECT TIMESTAMP '2026-03-05 16:07:08.25' AS literal, TIMESTAMP '2026-03-05 16:07:08.25 +02:00' AS with_zone FROM dual;
-- as strings
SELECT TO_CHAR(a) AS a, TO_CHAR(b) AS b, TO_CHAR(c) AS c FROM regress_digits;
SELECT TO_CHAR(z) AS z, TO_CHAR(t) AS t, TO_CHAR(l) AS l FROM regress_digits;
SELECT '<' || b || '>' AS b, CAST(z AS varchar2(40)) AS z, CONCAT('x', t) AS t FROM regress_digits;
SELECT TO_CHAR(b, 'SSXFF') AS b, TO_CHAR(z, 'SSXFF') AS z, TO_CHAR(z, 'SS.FF') AS z2, TO_CHAR(c, 'SSXFF') AS c,
  TO_CHAR(b, 'SSXFF9') AS b9, TO_CHAR(z, 'SSXFF3') AS z3, TO_CHAR(t, 'SSXFF', 'NLS_DATE_LANGUAGE=GERMAN') AS t FROM regress_digits;
-- expressions
SELECT b + INTERVAL '1' HOUR AS nine, NVL(b, a) AS six, COALESCE(b, c) AS nine2, GREATEST(a, b) AS six2 FROM regress_digits;
SELECT CASE WHEN a = b THEN b ELSE a END AS six, NVL(b, NULL) AS three, DECODE(1, 1, b, a) AS six2, NULLIF(b, a) IS NULL AS is_null FROM regress_digits;
SELECT MAX(b) AS three, MIN(z) AS zero, MAX(c) AS nine, TO_CHAR(MAX(b), 'FF') AS ff FROM regress_digits;
SELECT FIRST_VALUE(b) OVER (ORDER BY a) AS three, LAG(b, 0) OVER (ORDER BY a) AS three2 FROM regress_digits;
SELECT TO_TIMESTAMP('08.25', 'SS.FF') - TO_TIMESTAMP('08', 'SS') AS diff,
  TO_CHAR(TO_TIMESTAMP('08.25', 'SS.FF'), 'SSXFF') AS nine, TO_CHAR(TO_TIMESTAMP_TZ('08.25', 'SS.FF'), 'SSXFF') AS nine2 FROM dual;
SELECT CAST(d AS timestamp) AS six, CAST(b AS timestamp) AS six2, CAST(c AS timestamp(2)) AS two, CAST(b AS timestamp(9)) AS nine FROM regress_digits;
SELECT TO_CHAR(b AT TIME ZONE '+01:00') AS three, TO_CHAR(FROM_TZ(b, '+01:00')) AS nine, TO_CHAR(SYS_EXTRACT_UTC(t)) AS two FROM regress_digits;
SELECT LENGTH(TO_CHAR(SYSTIMESTAMP, 'FF')) AS s, LENGTH(TO_CHAR(LOCALTIMESTAMP, 'FF')) AS l, LENGTH(TO_CHAR(LOCALTIMESTAMP(3), 'FF')) AS l3,
  LENGTH(TO_CHAR(CURRENT_TIMESTAMP, 'FF')) AS c, LENGTH(TO_CHAR(CURRENT_TIMESTAMP(2), 'FF')) AS c2 FROM dual;
SELECT b FROM regress_digits UNION ALL SELECT TIMESTAMP '2026-03-05 16:07:08.25' FROM dual;
SELECT x, TO_CHAR(x) AS y FROM (SELECT b AS x FROM regress_digits GROUP BY b);
WITH RECURSIVE r(n, x) AS (SELECT 1, TIMESTAMP '2026-03-05 16:07:08.25' FROM dual UNION ALL
  SELECT n + 1, x + INTERVAL '1' HOUR FROM r WHERE n < 3) SELECT x FROM r;
-- a value never has more digits than its type says
UPDATE regress_digits SET a = TIMESTAMP '2026-03-05 16:07:08.256789';
UPDATE regress_digits SET b = NVL(a, b) RETURNING b, TO_CHAR(b, 'FF6') AS ff6;
UPDATE regress_digits SET b = a + INTERVAL '1' SECOND RETURNING b, TO_CHAR(b, 'FF6') AS ff6;
UPDATE regress_digits SET b = GREATEST(a, b - INTERVAL '1' HOUR) RETURNING b, TO_CHAR(b, 'FF6') AS ff6;
-- the plan makes no difference
CREATE INDEX regress_digits_i ON regress_digits (b);
SET enable_seqscan = off;
SELECT MIN(b) AS three, TO_CHAR(MAX(b), 'SSXFF') AS three2 FROM regress_digits;
RESET enable_seqscan;
SELECT MIN(b) AS three, TO_CHAR(MAX(b), 'SSXFF') AS three2 FROM regress_digits;
SELECT TO_CHAR(x, 'SSXFF') AS nine FROM (SELECT b AS x FROM regress_digits UNION ALL SELECT TIMESTAMP '2026-03-05 16:07:08.25' FROM dual);
SELECT TO_CHAR(x, 'SSXFF') AS nine FROM (SELECT b AS x FROM regress_digits UNION SELECT TIMESTAMP '2026-03-05 16:07:08.25' FROM dual) ORDER BY 1;
SELECT TO_CHAR(TIMESTAMP '2026-03-05 16:07:08.25' + INTERVAL '1' DAY, 'SSXFF') AS nine FROM dual;
SET ivorysql.compatible_mode = pg;
CREATE FUNCTION regress_digits_f(sys.oratimestamp) RETURNS sys.oratimestamp LANGUAGE sql IMMUTABLE AS 'SELECT $1';
/
CREATE FUNCTION regress_digits_g(sys.oratimestamp) RETURNS text LANGUAGE sql STABLE AS $$SELECT sys.to_char($1, 'SSXFF')$$;
/
CREATE FUNCTION regress_digits_h(sys.oratimestamp) RETURNS text LANGUAGE sql VOLATILE AS $$SELECT sys.to_char($1, 'SSXFF')$$;
/
CREATE FUNCTION regress_digits_s() RETURNS SETOF sys.oratimestamp LANGUAGE sql STABLE AS 'SELECT b FROM regress_digits';
/
SET ivorysql.compatible_mode = oracle;
SELECT TO_CHAR(regress_digits_f(b), 'SSXFF') AS six, regress_digits_g(b) AS six2, regress_digits_h(b) AS six3 FROM regress_digits;
SELECT TO_CHAR(x, 'SSXFF') AS six FROM regress_digits_s() x;
DROP FUNCTION regress_digits_f(timestamp);
DROP FUNCTION regress_digits_g(timestamp);
DROP FUNCTION regress_digits_h(timestamp);
DROP FUNCTION regress_digits_s();
SELECT LOCALTIMESTAMP(10) FROM dual;
SELECT CURRENT_TIMESTAMP(100) FROM dual;
-- the columns of a view and of a new table
CREATE VIEW regress_digits_v AS SELECT TIMESTAMP '2026-03-05 16:07:08.25' AS literal, b, MAX(b) OVER () AS m, NVL(b, a) AS n FROM regress_digits;
SELECT * FROM regress_digits_v;
CREATE TABLE regress_digits_c AS SELECT TIMESTAMP '2026-03-05 16:07:08.25' AS literal, MAX(b) AS m, MIN(a + INTERVAL '1' DAY) AS d FROM regress_digits;
SELECT column_name, data_type, data_scale FROM user_tab_columns WHERE LOWER(table_name) = 'regress_digits_c' ORDER BY column_id;
-- only columns are worth a warning
ALTER TABLE regress_digits_c ADD x timestamp(7) with time zone;
ALTER TABLE regress_digits_c MODIFY m timestamp(8);
-- variables
DECLARE
  v1 timestamp := TIMESTAMP '2026-03-05 16:07:08.25';
  v2 timestamp(2) := v1;
  v3 timestamp(9) := v1;
  v4 timestamp(0) := v1;
  s varchar2(60);
BEGIN
  s := v1; raise info '%', s;
  s := v2; raise info '%', s;
  s := TO_CHAR(v3); raise info '%', s;
  s := 'x' || v4; raise info '%', s;
  FOR r IN (SELECT b, a FROM regress_digits) LOOP
    s := r.b || ' ' || r.a; raise info '%', s;
  END LOOP;
END;
/
-- with the settings of another territory
ALTER SESSION SET nls_territory = 'GERMANY';
SELECT TO_CHAR(b) AS b, '<' || z AS z, TO_CHAR(TO_TIMESTAMP('05.03.26 16:07:08,25')) AS nine FROM regress_digits;
ALTER SESSION SET nls_territory = 'AMERICA';
DROP VIEW regress_digits_v;
DROP TABLE regress_digits_c;
DROP TABLE regress_digits;
