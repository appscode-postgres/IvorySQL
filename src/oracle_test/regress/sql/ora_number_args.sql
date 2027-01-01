--
-- Implicit conversion of routine arguments between NUMBER, the integer types,
-- VARCHAR2 and DATE.  It is used only if a call would fail otherwise.
--
CREATE SCHEMA ora_args;
SET search_path = ora_args, public;
SET nls_date_format = 'YYYY-MM-DD';

CREATE TABLE t (x NUMBER, v VARCHAR2(20), tx TEXT, d DATE, i INT PRIMARY KEY,
  b BIGINT, s SMALLINT, f BINARY_DOUBLE, f4 BINARY_FLOAT);
INSERT INTO t VALUES (2.5, '2.5', '3.5', DATE '2024-01-02', 3, 4, 7, 2.5, 3.5);

CREATE FUNCTION sf(n INT) RETURN INT IMMUTABLE IS BEGIN RETURN n * 2; END;
/
CREATE FUNCTION rnd(n INT) RETURN INT IS BEGIN RETURN n; END;
/
CREATE FUNCTION rnd8(n BIGINT) RETURN BIGINT IS BEGIN RETURN n; END;
/
CREATE FUNCTION rnd2(n SMALLINT) RETURN SMALLINT IS BEGIN RETURN n; END;
/

-- the cases this is all about
SELECT sf(x) FROM t;
SELECT sf(LEVEL) FROM dual CONNECT BY LEVEL <= 2;
DECLARE
  v NUMBER := 4;
BEGIN
  RAISE NOTICE '%', sf(v);
END;
/

-- a fraction is rounded, and a half away from zero
SELECT rnd(2.4999), rnd(2.5), rnd(-2.5), rnd(x), rnd(f), rnd(-f), rnd(f4), rnd(v), rnd(tx) FROM t;
SELECT rnd8(2.5), rnd8(tx), rnd8(9007199254740991::BINARY_DOUBLE), rnd2(x), rnd2(i), rnd2(4) FROM t;
SELECT rnd(NULL::NUMBER) IS NULL AS n, rnd(''::VARCHAR2(5)) IS NULL AS e;
-- errors
SELECT rnd(3000000000);
SELECT rnd2(x * 100000) FROM t;
SELECT rnd(1e20::BINARY_DOUBLE);
SELECT rnd('NaN'::BINARY_DOUBLE);
SELECT rnd(v || 'x') FROM t;
SELECT rnd(d) FROM t;
SELECT rnd(true);
SELECT rnd(x, x) FROM t;
SELECT rnd(m => x) FROM t;

-- other types of parameters
CREATE FUNCTION f_num(n NUMERIC) RETURN VARCHAR2 IS BEGIN RETURN n; END;
/
CREATE FUNCTION f_real(n REAL) RETURN VARCHAR2 IS BEGIN RETURN n; END;
/
CREATE FUNCTION f_text(n TEXT) RETURN VARCHAR2 IS BEGIN RETURN n; END;
/
CREATE FUNCTION f_date(n DATE) RETURN VARCHAR2 IS BEGIN RETURN n; END;
/
SELECT f_num(f), f_num(v), f_num(tx), f_real(f), f_real(v) FROM t;
SELECT f_text(x), f_text(i), f_text(d) FROM t;
SELECT f_date('2024-02-29'::TEXT);
SELECT f_date(x) FROM t;
SELECT f_date(v || 'x') FROM t;
CREATE DOMAIN posint AS INT CHECK (VALUE > 0);
CREATE FUNCTION f_dom(n posint) RETURN INT IS BEGIN RETURN n; END;
/
SELECT f_dom(x) FROM t;
SELECT f_dom(-x) FROM t;

-- named, default and variadic arguments, set-returning functions
CREATE FUNCTION f_def(a INT, b INT DEFAULT 5, c VARCHAR2 DEFAULT 'q') RETURN VARCHAR2 IS
BEGIN
  RETURN a || ',' || b || ',' || c;
END;
/
SELECT f_def(x), f_def(x, f4), f_def(a => x), f_def(c => x, a => v), f_def(x, c => 'z', b => x) FROM t;
CREATE FUNCTION f_var(a TEXT, VARIADIC b INT[]) RETURNS TEXT LANGUAGE sql
  AS $$ SELECT a || ':' || array_to_string(b, ',') $$;
/
SELECT f_var('a', x), f_var(x, x, i, v) FROM t;
CREATE FUNCTION f_srf(n INT) RETURNS SETOF INT LANGUAGE sql AS 'SELECT generate_series(1, n)';
/
SELECT q.* FROM t, f_srf(t.x) q;

-- the closest type wins
CREATE FUNCTION o1(n INT) RETURN VARCHAR2 IS BEGIN RETURN 'int'; END;
/
CREATE FUNCTION o1(n SMALLINT) RETURN VARCHAR2 IS BEGIN RETURN 'smallint'; END;
/
SELECT o1(x), o1(i), o1(s), o1(b), o1(f), o1(v) FROM t;
CREATE FUNCTION o1(n BIGINT) RETURN VARCHAR2 IS BEGIN RETURN 'bigint'; END;
/
SELECT o1(x), o1(i), o1(s), o1(b), o1(f), o1(tx) FROM t;
-- with an exact match, the conversions are not considered
CREATE FUNCTION o1(n NUMBER) RETURN VARCHAR2 IS BEGIN RETURN 'number'; END;
/
SELECT o1(x), o1(i), o1(s), o1(b) FROM t;
CREATE FUNCTION o2(a INT, b VARCHAR2) RETURN VARCHAR2 IS BEGIN RETURN 'int,varchar2'; END;
/
CREATE FUNCTION o2(a INT, b INT) RETURN VARCHAR2 IS BEGIN RETURN 'int,int'; END;
/
SELECT o2(x, x), o2(x, v), o2(x, 'a'), o2(x, NULL), o2(x, i), o2(x, f), o2(i, x), o2(v, v) FROM t;
CREATE FUNCTION o3(a BIGINT, b INT) RETURN VARCHAR2 IS BEGIN RETURN 'bigint,int'; END;
/
CREATE FUNCTION o3(a INT, b BIGINT) RETURN VARCHAR2 IS BEGIN RETURN 'int,bigint'; END;
/
SELECT o3(x, b), o3(b, x) FROM t;
-- ambiguous
SELECT o3(x, x) FROM t;
SELECT o3(v, v) FROM t;
CREATE FUNCTION o4(a INT) RETURN VARCHAR2 IS BEGIN RETURN 'int'; END;
/
CREATE FUNCTION o4(a DATE) RETURN VARCHAR2 IS BEGIN RETURN 'date'; END;
/
SELECT o4(x), o4(d) FROM t;
SELECT o4(tx) FROM t;
-- among equal ones, the first schema in the search path
CREATE SCHEMA ora_args2;
CREATE FUNCTION ora_args2.sf(n INT) RETURN INT IS BEGIN RETURN -1; END;
/
SET search_path = ora_args2, ora_args;
SELECT sf(x), ora_args.sf(x) FROM t;
SET search_path = ora_args, public;
SELECT sf(x), ora_args2.sf(x) FROM t;

-- built-in functions; these ignore the fraction of an integer argument
SELECT substr('abcdef', x), substr('abcdef', x, x), substr('abcdef', f), substr(tx, x), instr('abcabc', 'b', x) FROM t;
SELECT lpad('a', x), rpad('a', x, 'z'), lpad(x, 5, '0'), chr(x + 65), repeat('a', x) FROM t;
SELECT regexp_replace('abcabc', 'b', 'X', x), regexp_instr('abcabc', 'b', x), regexp_substr('abcabc', '[a-z]', x),
  regexp_count('abcabc', 'b', x) FROM t;
SELECT trunc(123.456, x), round(123.456, x), round(f, x), round(v, x), power(x, x), mod(x, f), mod(f, 2) FROM t;
SELECT add_months(d, x), to_date(x * 0 + 20240131, 'yyyymmdd') FROM t;
SELECT upper(x), length(x), translate(x, '5', '6'), sum(tx) OVER (), lag(i, x, 0) OVER (ORDER BY i),
  ntile(x) OVER (ORDER BY i) FROM t;
-- but this is not the decode() of PostgreSQL
SELECT decode(x, 1) FROM t;

-- procedures, and a synonym
CREATE PROCEDURE pr(a INT, b VARCHAR2) IS BEGIN RAISE NOTICE '% %', a, b; END;
/
CALL pr(2.5, 3);
CALL pr(b => 2.5, a => '3.4'::VARCHAR2(4));
CREATE SYNONYM sfs FOR sf;
CREATE SYNONYM prs FOR pr;
SELECT sfs(x) FROM t;
BEGIN
  pr(2.5, 3);
  prs(2.6, 1);
END;
/

-- OUT and IN OUT arguments are converted back
CREATE PROCEDURE p_out(a IN OUT INT, b OUT INT) IS BEGIN a := a + 1; b := a * 2; END;
/
CREATE PROCEDURE p_num(a IN OUT NUMBER) IS BEGIN a := a + 0.25; END;
/
CREATE FUNCTION f_out(a IN OUT INT, b OUT INT) RETURN INT IS BEGIN a := a + 1; b := a * 2; RETURN 7; END;
/
DECLARE
  n NUMBER := 1.5;
  m NUMBER;
  w VARCHAR2(10) := 'junk';
  k INT := 1;
  r NUMBER;
  row t%ROWTYPE;
BEGIN
  p_out(n, m);
  RAISE NOTICE '% %', n, m;
  CALL p_out(n, w);
  RAISE NOTICE '% %', n, w;
  p_out(b => w, a => n);
  RAISE NOTICE '% %', n, w;
  r := f_out(n, m);
  RAISE NOTICE '% % %', r, n, m;
  p_num(k);
  RAISE NOTICE '%', k;
  row.x := 9.75;
  p_out(row.x, row.v);
  RAISE NOTICE '% %', row.x, row.v;
END;
/
-- but must be variables that can take the value
DECLARE
  n NUMBER := 1;
BEGIN
  p_out(n::INT, n);
END;
/
DECLARE
  n NUMBER := 1;
BEGIN
  p_out(n, n + 1);
END;
/
DECLARE
  n CONSTANT NUMBER := 1;
BEGIN
  p_num(n);
  p_out(n, n);
END;
/
DECLARE
  n NUMBER := 7;
  w VARCHAR2(1);
BEGIN
  p_out(n, w);
END;
/
DECLARE
  n NUMBER := 7;
  w DATE;
BEGIN
  p_out(n, w);
END;
/

-- package routines
CREATE PACKAGE pk IS
  FUNCTION f(n INT) RETURN INT;
  FUNCTION f(a INT, b BIGINT) RETURN VARCHAR2;
  FUNCTION f(a BIGINT, b INT) RETURN VARCHAR2;
  FUNCTION g(a INT DEFAULT 3, b VARCHAR2 DEFAULT 'x', c INT DEFAULT 4) RETURN VARCHAR2;
  PROCEDURE p(a IN OUT INT, b OUT INT);
  FUNCTION own(x NUMBER) RETURN INT;
END;
/
CREATE PACKAGE BODY pk IS
  FUNCTION f(n INT) RETURN INT IS BEGIN RETURN n * 2; END;
  FUNCTION f(a INT, b BIGINT) RETURN VARCHAR2 IS BEGIN RETURN 'int,bigint'; END;
  FUNCTION f(a BIGINT, b INT) RETURN VARCHAR2 IS BEGIN RETURN 'bigint,int'; END;
  FUNCTION g(a INT DEFAULT 3, b VARCHAR2 DEFAULT 'x', c INT DEFAULT 4) RETURN VARCHAR2 IS
  BEGIN
    RETURN a || b || c;
  END;
  PROCEDURE p(a IN OUT INT, b OUT INT) IS
  BEGIN
    a := a + 1;
    b := a * 2;
  END;
  FUNCTION own(x NUMBER) RETURN INT IS BEGIN RETURN f(x) + pk.f(x); END;
END;
/
CREATE SYNONYM pks FOR pk;
SELECT pk.f(x), pk.f(v), pks.f(x), pk.f(LEVEL), pk.own(x), pk.f(x, b) FROM t CONNECT BY LEVEL <= 1;
SELECT pk.g(x), pk.g(c => x), pk.g(x, c => v, b => x) FROM t;
SELECT pk.f(d) FROM t;
SELECT pk.f(x, x) FROM t;
DECLARE
  n NUMBER := 1.5;
  w VARCHAR2(10) := 'junk';
BEGIN
  pk.p(n, w);
  RAISE NOTICE '% %', n, w;
  pks.p(b => n, a => w);
  RAISE NOTICE '% %', n, w;
END;
/
CALL pk.p(1.5, 'junk'::VARCHAR2(5));

-- nested subprograms hide the functions of the schema
DECLARE
  n NUMBER := 2.5;
  w VARCHAR2(10) := '3.5';
  FUNCTION sf(a INT) RETURN VARCHAR2 IS BEGIN RETURN 'nested ' || a; END;
  PROCEDURE np(a IN OUT INT, b OUT SMALLINT, c INT DEFAULT 2) IS
  BEGIN
    a := a + 1;
    b := a + c;
  END;
BEGIN
  RAISE NOTICE '% %', sf(n), sf(w);
  np(n, w);
  RAISE NOTICE '% %', n, w;
  np(b => n, a => w, c => w);
  RAISE NOTICE '% %', n, w;
END;
/

-- methods of object types
CREATE TYPE ot AS OBJECT (a INT, MEMBER FUNCTION m(k INT) RETURN INT);
/
CREATE TYPE BODY ot AS MEMBER FUNCTION m(k INT) RETURN INT IS BEGIN RETURN self.a * k; END; END;
/
DECLARE
  o ot := ot(4);
  n NUMBER := 2;
BEGIN
  RAISE NOTICE '%', o.m(n);
END;
/

-- functions in a WITH clause
WITH FUNCTION w(a INT, b INT DEFAULT 7) RETURN VARCHAR2 IS BEGIN RETURN a || ',' || b; END;
SELECT w(x), w(v, f), (SELECT w(x)) FROM t;
/
WITH FUNCTION w(a INT, b BIGINT) RETURN VARCHAR2 IS BEGIN RETURN 'int'; END;
FUNCTION w(a BIGINT, b INT) RETURN VARCHAR2 IS BEGIN RETURN 'bigint'; END;
SELECT w(x, b), w(b, x) FROM t;
/
WITH FUNCTION w(a INT, b BIGINT) RETURN VARCHAR2 IS BEGIN RETURN 'int'; END;
FUNCTION w(a BIGINT, b INT) RETURN VARCHAR2 IS BEGIN RETURN 'bigint'; END;
SELECT w(x, x) FROM t;
/
-- one that does not accept the arguments does not hide the others
WITH FUNCTION sf(a INT, b INT) RETURN INT IS BEGIN RETURN 0; END;
SELECT sf(x), sf(x, x) FROM t;
/

-- dynamic SQL, prepared statements and SQL functions
DECLARE
  n NUMBER := 2;
  r INT;
BEGIN
  EXECUTE IMMEDIATE 'SELECT sf(:1) FROM dual' INTO r USING n;
  RAISE NOTICE '%', r;
END;
/
-- (in a line of its own, EXECUTE calls a procedure)
PREPARE q(NUMBER) AS SELECT sf($1); EXECUTE q(2.5);
DEALLOCATE q;
CREATE FUNCTION f_sql(n NUMBER) RETURNS INT LANGUAGE sql BEGIN ATOMIC SELECT sf(n); END;
/
SELECT f_sql(2.5);

-- an index on the column or expression can be used
CREATE INDEX t_sf ON t (sf(x));
CREATE INDEX t_sfv ON t (sf(v));
SET enable_seqscan = off;
SET enable_bitmapscan = off;
EXPLAIN (COSTS OFF) SELECT * FROM t WHERE i = sf(2.5);
EXPLAIN (COSTS OFF) SELECT * FROM t WHERE sf(x) = 6;
EXPLAIN (COSTS OFF) SELECT * FROM t WHERE sf(v) = 6;
RESET enable_seqscan;
RESET enable_bitmapscan;

-- the conversions are part of stored expressions
CREATE TABLE t2 (a NUMBER, c INT DEFAULT sf(2.5), CHECK (sf(a) > 1));
INSERT INTO t2 (a) VALUES (1.5);
INSERT INTO t2 (a) VALUES (0.4);
CREATE FUNCTION best(a INT) RETURN VARCHAR2 IS BEGIN RETURN 'int'; END;
/
CREATE VIEW vw AS
  SELECT best(x) AS b, sf(x) AS f1, sf(v) AS f2, sf(f) AS f3, sf(b) AS f4, sf(n => x) AS f5,
    pk.f(x) AS f6, pk.f(v) AS f7, substr('abcdef', x) AS f8, round(f, x) AS f9, upper(x) AS f10, upper(d) AS f11
  FROM t;
SELECT * FROM vw;
SELECT pg_get_viewdef('vw');
\d t2
-- a better function does not take over the view
CREATE FUNCTION best(a NUMBER) RETURN VARCHAR2 IS BEGIN RETURN 'number'; END;
/
SELECT b FROM vw;
SELECT best(x) FROM t;

-- not even in a dump
SELECT pg_get_viewdef('vw') AS viewdef, pg_get_indexdef('t_sfv'::regclass) AS indexdef \gset
\getenv abs_builddir PG_ABS_BUILDDIR
\set dumpfile :abs_builddir '/results/ora_number_args.dump'
\setenv DUMPFILE :dumpfile
\setenv PGHOST :HOST
\setenv PGPORT :PORT
\setenv PGDATABASE :DBNAME
\! pg_dump -Fc -n ora_args -f "$DUMPFILE" 2>/dev/null || echo "pg_dump failed"
SET client_min_messages = warning;
DROP SCHEMA ora_args CASCADE;
RESET client_min_messages;
\! pg_restore -d "$PGDATABASE" "$DUMPFILE"
SELECT pg_get_viewdef('vw') = :'viewdef' AS same_view, pg_get_indexdef('t_sfv'::regclass) = :'indexdef' AS same_index;
SELECT * FROM vw;
SELECT * FROM t2;
SELECT f_sql(2.5);

-- PostgreSQL mode has none of this
CREATE FUNCTION f_pg(n INT) RETURNS INT LANGUAGE sql AS 'SELECT n';
/
SELECT f_pg(2.5);
SET ivorysql.compatible_mode = pg;
SELECT f_pg(2.5);
SELECT f_pg(x) FROM t;
SELECT upper(x) FROM t;
SET ivorysql.compatible_mode = oracle;

RESET nls_date_format;
RESET search_path;
SET client_min_messages = warning;
DROP SCHEMA ora_args CASCADE;
DROP SCHEMA ora_args2 CASCADE;
RESET client_min_messages;
