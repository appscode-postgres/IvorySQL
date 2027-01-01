--
-- FLOAT, REAL, DOUBLE PRECISION, NUMERIC and DECIMAL are NUMBER in Oracle's SQL
--

-- FLOAT(p) has p binary digits; NUMERIC and DECIMAL have no fraction by default
CREATE TABLE flt_t (a FLOAT, b FLOAT(10), c REAL, d DOUBLE PRECISION, e NUMERIC,
  f DECIMAL(5, 1), g DEC, h NUMERIC(*, 2), i FLOAT(1), j FLOAT(4));
\d flt_t
SELECT column_name, data_type, data_length, data_precision, data_scale
  FROM user_tab_columns WHERE table_name = 'FLT_T' ORDER BY column_id;
INSERT INTO flt_t VALUES (1/3, 123456.789, 1/3, 1/3, 1.5, 1.25, 2.5, 2.555, 0.0049, 9.95);
SELECT * FROM flt_t;
CREATE TABLE flt_round (id NUMBER, n NUMBER);
INSERT INTO flt_round VALUES (1, 1.25);
INSERT INTO flt_round VALUES (2, 125);
INSERT INTO flt_round VALUES (3, 19.49);
INSERT INTO flt_round VALUES (4, 194.9);
INSERT INTO flt_round VALUES (5, -0.0125);
INSERT INTO flt_round VALUES (6, 0);
INSERT INTO flt_round VALUES (7, 1e125);
INSERT INTO flt_round VALUES (8, 1e-130);
INSERT INTO flt_round VALUES (9, 99999);
INSERT INTO flt_round VALUES (10, NULL);
SELECT id, CAST(n AS FLOAT(4)) AS f4, CAST(n AS FLOAT(7)) AS f7, CAST(n AS FLOAT(8)) AS f8,
       CAST(n AS FLOAT) = n AS same FROM flt_round ORDER BY id;
DROP TABLE flt_round;
-- limits
CREATE TABLE flt_bad (a FLOAT(0));
CREATE TABLE flt_bad (a FLOAT(127));
CREATE TABLE flt_bad (a FLOAT(10, 2));
CREATE TABLE flt_bad (a REAL(5));
CREATE TABLE flt_bad (a NUMBER(5, -85));
INSERT INTO flt_t (f) VALUES (12345);
-- the types of expressions, views and copies
CREATE TABLE flt_copy AS SELECT a, b, a + 1 AS x, max(b) OVER () AS m, CAST(1.5 AS NUMERIC) AS n,
  CAST('2.55' AS FLOAT(4)) AS y FROM flt_t;
\d flt_copy
CREATE VIEW flt_v AS SELECT a, CAST(a AS FLOAT(10)) AS b, CAST(a AS DOUBLE PRECISION) AS c,
  CAST(a AS DECIMAL(5, 2)) AS d FROM flt_t;
SELECT definition FROM pg_views WHERE viewname = 'flt_v';
SELECT * FROM flt_v;
DROP VIEW flt_v;
ALTER TABLE flt_copy MODIFY a FLOAT(20);
ALTER TABLE flt_copy ADD z DOUBLE PRECISION DEFAULT 1/3;
SELECT column_name, data_type, data_precision, data_scale
  FROM user_tab_columns WHERE table_name = 'FLT_COPY' AND column_name IN ('A', 'Z') ORDER BY column_id;
DROP TABLE flt_copy;
-- keys, defaults, partitions
CREATE TABLE flt_p (k FLOAT PRIMARY KEY, v NUMERIC(3) DEFAULT 1.5 CHECK (v < 100))
  PARTITION BY RANGE (k) (PARTITION p1 VALUES LESS THAN (0.5), PARTITION p2 VALUES LESS THAN (MAXVALUE));
INSERT INTO flt_p (k) VALUES (1/3);
INSERT INTO flt_p (k) VALUES (1/3);
INSERT INTO flt_p VALUES (2/3, 99.4);
INSERT INTO flt_p VALUES (4/3, 99.5);
SELECT count(*) FROM flt_p PARTITION (p1);
SELECT * FROM flt_p WHERE k = CAST(2/3 AS FLOAT);
DROP TABLE flt_p;

-- PL/iSQL
DECLARE
  a FLOAT := 1/3;
  b FLOAT(10) := 1/3;
  c REAL := 1/3;
  d NUMERIC := 1.5;
  e DECIMAL(5, 1) := 1.25;
  f flt_t.b%TYPE := 1/3;
  SUBTYPE short IS FLOAT(10);
  g short := 1/3;
  TYPE list IS TABLE OF FLOAT(4) INDEX BY PLS_INTEGER;
  h list;
BEGIN
  h(1) := 1.25;
  RAISE NOTICE '% % %', a, b, c;
  RAISE NOTICE '% % % % %', d, e, f, g, h(1);
  e := 123456;
END;
/
CREATE FUNCTION flt_f (x DOUBLE PRECISION, y NUMERIC) RETURN REAL IS
BEGIN
  RETURN x + y;
END;
/
SELECT flt_f(1.5, 1.5) FROM dual;
SELECT pg_get_function_arguments('flt_f'::regproc) AS args, pg_get_function_result('flt_f'::regproc) AS result
  FROM dual;
DROP FUNCTION flt_f(DOUBLE PRECISION, NUMERIC);

-- the types of PostgreSQL stay available
SELECT pg_typeof(1.5::double precision) AS a, pg_typeof(1.5::numeric(5, 2)) AS b, pg_typeof(real '1.5') AS c,
       pg_typeof(CAST(1.5 AS float8)) AS d, pg_typeof(CAST(1.5 AS pg_catalog.numeric)) AS e,
       pg_typeof(CAST(1.5 AS double precision)) AS f FROM dual;
SELECT 1.55::numeric(3, 1) AS a, '2.5'::numeric AS b FROM dual;
SELECT 'double precision'::regtype AS a, 'real'::regtype AS b, to_regtype('numeric') AS c,
       to_regprocedure('pg_catalog.round(numeric, integer)') IS NOT NULL AS d FROM dual;

-- functions in other languages mean the types of PostgreSQL, also in EXECUTE
CREATE FUNCTION flt_sql (x float8) RETURNS float8 LANGUAGE sql
AS $$ SELECT CAST(CAST(x AS double precision) * CAST(1.5 AS numeric) AS real) $$;
/
SELECT flt_sql(1.5), pg_typeof(flt_sql(1.5)) FROM dual;
CREATE FUNCTION flt_pg (x float8) RETURNS text LANGUAGE plpgsql AS $$
DECLARE
  a double precision := x / 3;
  b numeric := 1.5;
  c text;
  d text;
BEGIN
  EXECUTE 'SELECT pg_typeof(CAST(1.5 AS double precision))::text' INTO c;
  CREATE TEMPORARY TABLE flt_tmp (w double precision, y numeric, z numeric(4, 1));
  INSERT INTO flt_tmp VALUES (1.5, 1.5, 1.55);
  SELECT y || ' ' || z || ' ' || pg_typeof(w) INTO d FROM flt_tmp;
  DROP TABLE flt_tmp;
  RETURN pg_typeof(a) || ', ' || pg_typeof(b) || ', ' || c || ', ' || d;
END $$;
/
SELECT flt_pg(1) FROM dual;
DO LANGUAGE plpgsql $$
DECLARE
  a real := 1.5;
  b text;
BEGIN
  EXECUTE 'SELECT pg_typeof(CAST($1 AS numeric))' INTO b USING a;
  RAISE NOTICE '% %', pg_typeof(a), b;
END $$;
/
-- PL/iSQL calls PL/pgSQL, and the other way round; each has its own types
CREATE FUNCTION flt_ora RETURN VARCHAR2 IS
  a FLOAT := 1/3;
  b VARCHAR2(100);
BEGIN
  EXECUTE IMMEDIATE 'SELECT CAST(1.5 AS NUMERIC) FROM dual' INTO b;
  RETURN b || ', ' || flt_pg(1) || ', ' || pg_typeof(a);
END;
/
SELECT flt_ora() FROM dual;
CREATE FUNCTION flt_both () RETURNS text LANGUAGE plpgsql AS $$
DECLARE
  a numeric := 1.5;
  b text;
BEGIN
  b := flt_ora();
  EXECUTE 'SELECT CAST(1.5 AS numeric)' INTO a;
  RETURN b || '; ' || a;
END $$;
/
SELECT flt_both() FROM dual;
-- after an error, too
CREATE FUNCTION flt_error () RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  EXECUTE 'SELECT CAST(1 AS double precision) / 0';
END $$;
/
SELECT flt_error() FROM dual;
CREATE TABLE flt_after (a DOUBLE PRECISION, b NUMERIC);
SELECT format_type(atttypid, atttypmod) FROM pg_attribute
 WHERE attrelid = 'flt_after'::regclass AND attnum > 0 ORDER BY attnum;
DROP TABLE flt_after;

-- the scripts of extensions
CREATE SCHEMA flt_x;
CREATE EXTENSION tablefunc SCHEMA flt_x;
SELECT pg_get_function_arguments(oid) FROM pg_proc
 WHERE pronamespace = 'flt_x'::regnamespace AND proname = 'normal_rand';
DROP EXTENSION tablefunc;
BEGIN
  EXECUTE IMMEDIATE 'CREATE EXTENSION tablefunc SCHEMA flt_x';
  EXECUTE IMMEDIATE 'CREATE TABLE flt_after (a DOUBLE PRECISION, b NUMERIC)';
END;
/
SELECT pg_get_function_arguments(oid) FROM pg_proc
 WHERE pronamespace = 'flt_x'::regnamespace AND proname = 'normal_rand';
SELECT format_type(atttypid, atttypmod) FROM pg_attribute
 WHERE attrelid = 'flt_after'::regclass AND attnum > 0 ORDER BY attnum;
DROP TABLE flt_after;
DROP EXTENSION tablefunc;
-- an error in the middle of a script
CREATE FUNCTION flt_x.crosstab4 (text) RETURNS int LANGUAGE sql AS 'SELECT 1';
/
CREATE EXTENSION tablefunc SCHEMA flt_x;
CREATE TABLE flt_after (a DOUBLE PRECISION, b NUMERIC);
SELECT format_type(atttypid, atttypmod) FROM pg_attribute
 WHERE attrelid = 'flt_after'::regclass AND attnum > 0 ORDER BY attnum;
DROP TABLE flt_after;
DROP FUNCTION flt_x.crosstab4(text);
-- through the other port the names are those of PostgreSQL
SET ivorysql.compatible_mode = pg;
CREATE EXTENSION tablefunc SCHEMA flt_x;
CREATE TABLE flt_after (a DOUBLE PRECISION, b NUMERIC);
SELECT format_type(atttypid, atttypmod) FROM pg_attribute
 WHERE attrelid = 'flt_after'::regclass AND attnum > 0 ORDER BY attnum;
SET ivorysql.compatible_mode = oracle;
SELECT pg_get_function_arguments(oid) FROM pg_proc
 WHERE pronamespace = 'flt_x'::regnamespace AND proname = 'normal_rand';
SELECT column_name, data_type FROM user_tab_columns WHERE table_name = 'FLT_AFTER' ORDER BY column_id;
DROP TABLE flt_after;
DROP EXTENSION tablefunc;
DROP SCHEMA flt_x;

DROP FUNCTION flt_both();
DROP FUNCTION flt_ora;
DROP FUNCTION flt_pg(float8);
DROP FUNCTION flt_sql(float8);
DROP FUNCTION flt_error();
DROP TABLE flt_t;
