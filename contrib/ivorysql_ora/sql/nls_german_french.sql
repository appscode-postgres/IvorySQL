--
-- NLS settings of German and French clients
--
SET client_encoding = 'UTF8';
SET client_min_messages = error;

-- what OCI sends on a German computer
ALTER SESSION SET NLS_LANGUAGE= 'GERMAN' NLS_TERRITORY= 'GERMANY' NLS_CURRENCY= '€' NLS_ISO_CURRENCY= 'GERMANY' NLS_NUMERIC_CHARACTERS= ',.' NLS_CALENDAR= 'GREGORIAN' NLS_DATE_FORMAT= 'DD.MM.RR' NLS_DATE_LANGUAGE= 'GERMAN' NLS_SORT= 'GERMAN' TIME_ZONE= '+00:00' NLS_COMP= 'BINARY' NLS_DUAL_CURRENCY= '€' NLS_TIME_FORMAT= 'HH24:MI:SSXFF' NLS_TIMESTAMP_FORMAT= 'DD.MM.RR HH24:MI:SSXFF' NLS_TIME_TZ_FORMAT= 'HH24:MI:SSXFF TZR' NLS_TIMESTAMP_TZ_FORMAT= 'DD.MM.RR HH24:MI:SSXFF TZR';
SELECT parameter, value FROM nls_session_parameters
  WHERE parameter NOT IN ('NLS_SORT', 'NLS_COMP', 'NLS_LENGTH_SEMANTICS') ORDER BY parameter COLLATE "C";

-- implicit conversions of numbers
SELECT 1.5 AS num, 1.5 || 'x' AS concat, TO_CHAR(1.5) AS to_char, CAST(-0.25 AS VARCHAR2(10)) AS cast,
  TO_CHAR(1.5f) AS binary_float, 2.25d || '' AS binary_double, CONCAT(1.5, 2.5) AS concat2, LENGTH(10.25) AS len,
  SUBSTR(1.75, 2) AS sub, TO_NCHAR(3.5) AS nchar, TO_CLOB(4.5) AS clob, 7 || '' AS int FROM dual;
SELECT TO_NUMBER('1,5') AS a, CAST('2,5' AS NUMBER) AS b, TO_BINARY_DOUBLE('3,5') AS c, CAST('-4,5' AS BINARY_FLOAT) AS d,
  '2.5'::number AS pg, NVL(TO_NUMBER(',5'), 0) AS e FROM dual;
SELECT TO_NUMBER('1.5') FROM dual;
SELECT CAST('1.5' AS NUMBER) FROM dual;
SELECT TO_NUMBER('1.234,5') FROM dual;
SELECT * FROM dual WHERE '1,5' = 1.5;
SELECT LISTAGG(n, ';') WITHIN GROUP (ORDER BY n) AS list FROM (SELECT 1.5 AS n FROM dual UNION ALL SELECT 2.5 FROM dual);
SELECT TO_NUMBER('1,5' DEFAULT 0 ON CONVERSION ERROR) AS a, TO_NUMBER('1.5' DEFAULT '-1,5' ON CONVERSION ERROR) AS b,
  VALIDATE_CONVERSION('1,5' AS NUMBER) AS c, VALIDATE_CONVERSION('1.5' AS NUMBER) AS d FROM dual;

-- formats
SELECT TO_CHAR(1234567.891, '9G999G999D99') AS dg, TO_CHAR(1234.5, '9,999.99') AS fixed, TO_CHAR(1234.5, 'TM') AS tm,
  TO_CHAR(-1234.5, 'L9G999D99') AS l, TO_CHAR(1234.5, 'FM9G999D99L') AS l2, TO_CHAR(1234.5, '9G999D99C') AS c,
  TO_CHAR(-5, 'FMU990D00PR') AS u, TO_CHAR(12345, 'L999') AS full FROM dual;
SELECT TO_NUMBER('1.234,5', '9G999D9') AS a, TO_NUMBER('-€5,5', 'L9D9') AS b, TO_NUMBER('7,25 €', '9D99') AS c FROM dual;
SELECT TO_NUMBER('1.234,50€', '9G999D99L') AS a, TO_NUMBER('EUR5', 'C9') AS b,
  TO_BINARY_FLOAT('1,5', '9D9') AS c FROM dual;
SELECT TO_NUMBER('5', 'L9') FROM dual;
SELECT TO_CHAR(1234.5, '9G999D99', 'NLS_NUMERIC_CHARACTERS = ''.,''') AS a,
  TO_CHAR(-10000, 'L99G999D99MI', 'NLS_NUMERIC_CHARACTERS = '',.'' NLS_CURRENCY = ''AusDollars'' ') AS b,
  TO_CHAR(5, 'FMC9', 'NLS_ISO_CURRENCY = AMERICA') AS c, TO_NUMBER('1,234.5', '9G999D9', 'NLS_NUMERIC_CHARACTERS = ''.,''') AS d FROM dual;
SELECT TO_CHAR(1, '9', 'NLS_DATE_LANGUAGE = GERMAN') FROM dual;

-- dates
SELECT DATE '2026-03-02' || '' AS d, TO_CHAR(TIMESTAMP '2026-03-02 13:14:15.25') AS ts,
  TIMESTAMP '2026-03-02 13:14:15.25 +02:00' || '' AS tz, TO_DATE('24.12.26') AS td, CAST('24.12.26' AS DATE) AS c FROM dual;
SELECT TO_CHAR(DATE '2026-03-02' + level - 1, 'DAY|Day|day|DY|Dy|dy|fmDay|D') AS days FROM dual CONNECT BY level <= 7;
SELECT TO_CHAR(ADD_MONTHS(DATE '2026-01-15', level - 1), 'MONTH|Month|month|MON|Mon|mon|fmMonth') AS months FROM dual CONNECT BY level <= 12;
SELECT TO_CHAR(TIMESTAMP '2026-03-02 13:14:15.25', 'DS TS SSXFF2') AS ds FROM dual;
SELECT TO_CHAR(DATE '2026-03-05', 'DL') AS dl, TO_CHAR(DATE '2026-03-05', 'DL TS') AS dl_ts FROM dual;
SELECT TO_DATE('2. März 2026', 'DD. MONTH YYYY') AS a, TO_DATE('02-DEZ-26', 'DD-MON-RR') AS b,
  TO_DATE('Montag, 02 mrz 2026', 'DAY, DD MON YYYY') AS c, TO_TIMESTAMP('01.OKT.26 01:02:03,5', 'DD.MON.RR HH24:MI:SSXFF') AS d FROM dual;
SELECT TO_DATE('02-DEC-26', 'DD-MON-RR') FROM dual;
SELECT NEXT_DAY(DATE '2026-03-02', 'MITTWOCH') AS a, NEXT_DAY(DATE '2026-03-02', 'So') AS b,
  TRUNC(DATE '2026-03-01', 'D') AS c, ROUND(DATE '2026-03-06', 'DAY') AS d FROM dual;
SELECT NEXT_DAY(DATE '2026-03-02', 'WEDNESDAY') FROM dual;
SELECT TO_CHAR(DATE '2026-12-02', 'DD-MON-YYYY', 'NLS_DATE_LANGUAGE=AMERICAN') AS a,
  TO_CHAR(DATE '2026-12-02', 'fmDay DD Month', 'NLS_DATE_LANGUAGE = FRENCH') AS b,
  TO_DATE('02-DEC-26', 'DD-MON-RR', 'NLS_DATE_LANGUAGE = ''ENGLISH''') AS c,
  TO_TIMESTAMP('02-AOÛT-26', 'DD-MON-RR', 'NLS_DATE_LANGUAGE = FRENCH') AS d FROM dual;
SELECT TO_CHAR(SYSDATE, 'MON', 'NLS_DATE_LANGUAGE = KLINGON') FROM dual;
SELECT TO_CHAR(SYSDATE, 'MON', 'NLS_CURRENCY = X') FROM dual;

-- what belongs to a table always has the default settings
CREATE TABLE regress_nls (id int PRIMARY KEY, n number, d date, f binary_double, v varchar2(30),
  g varchar2(30) GENERATED ALWAYS AS (TO_CHAR(n)) STORED, w varchar2(30) GENERATED ALWAYS AS ('v' || n) VIRTUAL,
  CONSTRAINT regress_nls_c CHECK (TO_CHAR(n) <> '7.5'));
CREATE INDEX regress_nls_i ON regress_nls (TO_CHAR(n));
CREATE UNIQUE INDEX regress_nls_u ON regress_nls ((id || ':' || n));
CREATE INDEX regress_nls_p ON regress_nls (id) WHERE TO_CHAR(n) = '1.5';
CREATE STATISTICS regress_nls_s ON (TO_CHAR(n)), (n || '') FROM regress_nls;
INSERT INTO regress_nls (id, n, d, f, v) VALUES (1, '1,5', '24.12.26', '2,25', 3.75);
INSERT INTO regress_nls (id, n) VALUES (2, 7.5);
INSERT INTO regress_nls (id, n) SELECT i, i + 0.5 FROM generate_series(10, 20) i;
ANALYZE regress_nls;
SELECT id, n, d, f, v, g, w FROM regress_nls WHERE id = 1;
SELECT id || '|' || n || '|' || d || '|' || f AS line FROM regress_nls WHERE v = '3,75' AND TO_CHAR(n) = '1,5' AND w = 'v1.5';
SET enable_seqscan = off;
EXPLAIN (COSTS OFF) SELECT id FROM regress_nls WHERE TO_CHAR(n) = '1,5';
SELECT id FROM regress_nls WHERE TO_CHAR(n) = '1,5';
SELECT id FROM regress_nls WHERE TO_CHAR(n) = '1.5';
SELECT id FROM regress_nls WHERE id || ':' || n = '1:1,5';
INSERT INTO regress_nls (id, n) VALUES (1, 1.5) ON CONFLICT ((id || ':' || n)) DO UPDATE SET v = excluded.n RETURNING v;
REINDEX TABLE regress_nls;
SET constraint_exclusion = on;
SELECT COUNT(*) FROM regress_nls WHERE TO_CHAR(n) = '7.5';
RESET constraint_exclusion;
-- only the decimal character matters here
ALTER SESSION SET NLS_NUMERIC_CHARACTERS = '.,';
EXPLAIN (COSTS OFF) SELECT id FROM regress_nls WHERE TO_CHAR(n) = '1.5';
SELECT id FROM regress_nls WHERE TO_CHAR(n) = '1.5';
SELECT id FROM regress_nls WHERE id || ':' || n = '1:1.5';
ALTER SESSION SET NLS_NUMERIC_CHARACTERS = ',.';
RESET enable_seqscan;

-- views and SQL functions have the settings of the session, constants those of the time when they were made
CREATE VIEW regress_nls_v AS SELECT id, n || '' AS t FROM regress_nls WHERE n > '0,5' AND d = '24.12.26';
SELECT pg_get_viewdef('regress_nls_v'::regclass);
SELECT * FROM regress_nls_v;
CREATE FUNCTION regress_nls_sql(a number) RETURNS text LANGUAGE sql IMMUTABLE AS $$SELECT a || '!'$$;
CREATE FUNCTION regress_nls_set(a number) RETURNS SETOF text LANGUAGE sql STABLE AS $$SELECT a || '?'$$;
SELECT regress_nls_sql(1.5) AS a, regress_nls_sql(n) AS b, c FROM regress_nls, regress_nls_set(2.5) c WHERE id = 1;
EXPLAIN (VERBOSE, COSTS OFF) SELECT TO_CHAR(n, '9D9'), CAST(n AS varchar2(20)), n || d FROM regress_nls;

-- partitions
CREATE TABLE regress_nls_part (n number, v varchar2(10)) PARTITION BY LIST ((TO_CHAR(n)));
CREATE TABLE regress_nls_part1 PARTITION OF regress_nls_part FOR VALUES IN ('1.5');
CREATE TABLE regress_nls_part2 PARTITION OF regress_nls_part FOR VALUES IN ('1,5', '2.5');
INSERT INTO regress_nls_part VALUES (1.5, 'a'), (2.5, 'b');
SELECT tableoid::regclass, n, v FROM regress_nls_part WHERE TO_CHAR(n) = '1,5';
SELECT COUNT(*) FROM regress_nls_part WHERE TO_CHAR(n) = '1.5';

-- PL/iSQL, with a change in between
CREATE FUNCTION regress_nls_f(a number) RETURN varchar2 IS BEGIN RETURN a; END;
/
CREATE PROCEDURE regress_nls_show(s varchar2) IS BEGIN RAISE INFO '%', s; END;
/
DECLARE
  x NUMBER := '1,25';
  s VARCHAR2(40);
  d DATE := '24.12.26';
  TYPE tab IS TABLE OF VARCHAR2(10) INDEX BY PLS_INTEGER;
  t tab;
  CURSOR c IS SELECT n || '' AS a FROM regress_nls WHERE id IN (1, 10) ORDER BY id;
  r c%ROWTYPE;
BEGIN
  FOR i IN 1 .. 2 LOOP
    s := x;
    t(1) := x * 2;
    RAISE INFO '% % % % %', s, t(1), x || '|' || d, TO_CHAR(d, 'DD MON'), regress_nls_f(x);
    regress_nls_show(x);
    EXECUTE IMMEDIATE 'SELECT :1 || '''' FROM dual' INTO s USING x;
    RAISE INFO '%', s;
    EXECUTE IMMEDIATE 'ALTER SESSION SET NLS_NUMERIC_CHARACTERS = ''.,'' NLS_DATE_LANGUAGE = AMERICAN';
  END LOOP;
  -- an open cursor keeps the settings that it was opened with
  OPEN c;
  FETCH c INTO r;
  EXECUTE IMMEDIATE 'ALTER SESSION SET NLS_NUMERIC_CHARACTERS = '',.'' NLS_DATE_LANGUAGE = GERMAN';
  RAISE INFO '%', r.a;
  FETCH c INTO r;
  RAISE INFO '%', r.a;
  CLOSE c;
  x := '1.25';
EXCEPTION WHEN INVALID_NUMBER OR VALUE_ERROR THEN
  RAISE INFO 'invalid number';
END;
/
CALL regress_nls_show(2.5);
CREATE FUNCTION regress_nls_own(a number) RETURNS text LANGUAGE sql AS $$SELECT a || ''$$ SET nls_numeric_characters = '.,';
/
SELECT regress_nls_own(1.5) AS own, 1.5 || '' AS session FROM dual;

-- prepared statements, whose parameters have the point
SET plan_cache_mode = force_generic_plan;
SELECT $1::number || '' AS a, TO_NUMBER($1::number || '') + 1 AS b, TO_CHAR(DATE '2026-12-02', 'MON') AS c FROM dual \parse regress_nls_ps
\bind_named regress_nls_ps 1.5 \g
ALTER SESSION SET NLS_LANGUAGE = FRENCH NLS_TERRITORY = FRANCE;
\bind_named regress_nls_ps 1.5 \g
ALTER SESSION SET NLS_LANGUAGE = AMERICAN NLS_TERRITORY = AMERICA;
\bind_named regress_nls_ps 1.5 \g
ALTER SESSION SET NLS_LANGUAGE = GERMAN NLS_TERRITORY = GERMANY;
\bind_named regress_nls_ps 1.5 \g
\close_prepared regress_nls_ps
RESET plan_cache_mode;

-- parallel workers
CREATE TABLE regress_nls_big AS SELECT i + 0.5 AS n FROM generate_series(1, 5000) i;
ALTER TABLE regress_nls_big SET (parallel_workers = 2);
BEGIN;
SET LOCAL parallel_setup_cost = 0;
SET LOCAL parallel_tuple_cost = 0;
SET LOCAL min_parallel_table_scan_size = 0;
SET LOCAL debug_parallel_query = on;
SELECT MIN((n || '') COLLATE "C") AS min, SUM(TO_NUMBER(n || '')) AS sum FROM regress_nls_big WHERE TO_CHAR(n) LIKE '%,5';
COMMIT;

-- COPY has the point
COPY (SELECT n, f, n || '' FROM regress_nls WHERE id = 1) TO STDOUT;
CREATE TABLE regress_nls_copy (n number, d date);
COPY regress_nls_copy FROM STDIN;
1.5	24.12.26
\.
SELECT n || '', TO_CHAR(d, 'DD MON YYYY') FROM regress_nls_copy;

-- other territories
CREATE PROCEDURE regress_nls_territory(t varchar2) IS
  s VARCHAR2(200);
BEGIN
  EXECUTE IMMEDIATE 'ALTER SESSION SET NLS_TERRITORY = ''' || t || '''';
  s := TIMESTAMP '2026-03-01 13:14:15.5';
  RAISE INFO '%: % % % % % %', t, TO_CHAR(DATE '2026-03-01', 'DS D'), s, 1.5 || '', TO_CHAR(1234567.5, 'FM9G999G999D00'),
    TO_CHAR(1, 'FML9'), TO_CHAR(1, 'FMC9');
END;
/
BEGIN
  regress_nls_territory('AMERICA');
  regress_nls_territory('GERMANY');
  regress_nls_territory('AUSTRIA');
  regress_nls_territory('SWITZERLAND');
  regress_nls_territory('FRANCE');
  regress_nls_territory('BELGIUM');
  regress_nls_territory('LUXEMBOURG');
  regress_nls_territory('UNITED KINGDOM');
END;
/

-- French
ALTER SESSION SET TIME_ZONE='Etc/UTC' NLS_LANGUAGE='FRENCH'  NLS_TERRITORY='FRANCE';
SELECT TO_CHAR(1234567.891, '9G999G999D99') AS n, 1.5 || '' AS i, TO_NUMBER('1 234,5', '9G999D9') AS t FROM dual;
SELECT TO_CHAR(DATE '2026-03-02' + level - 1, 'DAY|Day|dy|fmDy') AS days FROM dual CONNECT BY level <= 7;
SELECT TO_CHAR(ADD_MONTHS(DATE '2026-01-15', level - 1), 'MONTH|MON|fmMon') AS months FROM dual CONNECT BY level <= 12;
SELECT TO_DATE('14 JUILLET 2026', 'DD MONTH YYYY') AS a, TO_DATE('01-AOÛT-26', 'DD-MON-RR') AS b,
  TO_DATE('15 févr. 2026', 'DD MON YYYY') AS c, NEXT_DAY(DATE '2026-03-02', 'DIMANCHE') AS d FROM dual;
SELECT SYS_CONTEXT('USERENV', 'NLS_DATE_LANGUAGE') AS lang, SYS_CONTEXT('USERENV', 'NLS_CURRENCY') AS currency FROM dual;

-- what is wrong
ALTER SESSION SET NLS_NUMERIC_CHARACTERS = ',,';
ALTER SESSION SET NLS_NUMERIC_CHARACTERS = '1.';
ALTER SESSION SET NLS_NUMERIC_CHARACTERS = ',';
ALTER SESSION SET NLS_DATE_LANGUAGE = KLINGON;
ALTER SESSION SET NLS_SORT = XGERMAN;
ALTER SESSION SET NLS_TIME_FORMAT = 'HH24:MI:SS NN';
SELECT ora_nls_call(NULL);

-- PostgreSQL mode doesn't change
SET ivorysql.compatible_mode = pg;
SELECT 1.5 || '' AS n, to_char(1234.5, '9G999D9') AS f, to_char('2026-03-02'::pg_catalog.date, 'DAY') AS d, '2.5'::numeric AS i;
SET ivorysql.compatible_mode = oracle;

RESET ALL;
SET client_min_messages = error;
DROP PROCEDURE regress_nls_territory(varchar2);
DROP TABLE regress_nls_copy, regress_nls_big, regress_nls_part;
DROP VIEW regress_nls_v;
DROP TABLE regress_nls;
DROP PROCEDURE regress_nls_show(varchar2);
DROP FUNCTION regress_nls_f(number);
DROP FUNCTION regress_nls_sql(number);
DROP FUNCTION regress_nls_set(number);
DROP FUNCTION regress_nls_own(number);

-- the long date of all territories
DECLARE
  TYPE names IS TABLE OF varchar2(30);
  t names := names('AMERICA', 'AUSTRIA', 'BELGIUM', 'FRANCE', 'GERMANY', 'LUXEMBOURG', 'SWITZERLAND', 'UNITED KINGDOM', 'CHINA');
  s varchar2(60);
BEGIN
  FOR i IN 1 .. t.COUNT LOOP
    EXECUTE IMMEDIATE 'ALTER SESSION SET NLS_TERRITORY = "' || t(i) || '"';
    EXECUTE IMMEDIATE 'SELECT TO_CHAR(DATE ''2026-03-05'', ''DL'') FROM dual' INTO s;
    RAISE INFO '%: %', t(i), s;
  END LOOP;
EXCEPTION
  WHEN OTHERS THEN RAISE INFO '%', SQLERRM;
END;
/
ALTER SESSION SET NLS_TERRITORY = AMERICA;
