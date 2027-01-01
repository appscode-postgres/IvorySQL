--
-- NLS_SORT = GERMAN and FRENCH, see ora_sort.c and nls_sort.c
--
SET client_min_messages = error;	-- not every database has a binary locale
CREATE TABLE regress_sort (id int PRIMARY KEY, name varchar2(20), code char(8), grp int);
INSERT INTO regress_sort VALUES (1, 'Zebra', 'Zebra', 1), (2, 'äpfel', 'äpfel', 1), (3, 'Apfel', 'Apfel', 2), (4, 'apfel', 'apfel', 2),
  (5, 'Übung', 'Übung', 1), (6, 'uhr', 'uhr', 2), (7, 'straße', 'straße', 1), (8, 'strasse', 'strasse', 2), (9, NULL, NULL, 1),
  (10, 'a-b', 'a-b', 1), (11, '1', '1', 2), (12, 'Uhr', 'Uhr', 2);

-- the setting
SHOW nls_sort;
ALTER SESSION SET NLS_LANGUAGE = 'GERMAN';
SHOW nls_sort;
ALTER SESSION SET NLS_SORT = french;
SELECT value, SYS_CONTEXT('USERENV', 'NLS_SORT') AS context FROM nls_session_parameters WHERE parameter = 'NLS_SORT';
SELECT value = 'FRENCH' AS changed FROM nls_database_parameters WHERE parameter = 'NLS_SORT';
ALTER SESSION SET NLS_SORT = BINARY;
SHOW nls_sort;
ALTER SESSION SET NLS_LANGUAGE = 'FRENCH';
SHOW nls_sort;
ALTER SESSION SET NLS_LANGUAGE = 'AMERICAN';
SHOW nls_sort;
SET nls_sort = martian;
ALTER SESSION SET NLS_SORT = VENUSIAN;

-- the order: letters, digits, accents, case, other characters
CREATE TABLE regress_sort_chars AS SELECT level AS code, CHR(level USING nchar_cs) AS c FROM dual CONNECT BY level < 256;
INSERT INTO regress_sort_chars SELECT 1000 + level, SUBSTR('ŁœžẞΩ中😀', level, 1) FROM dual CONNECT BY level <= 7;
SET nls_sort = german;
SELECT LISTAGG(c, ' ') WITHIN GROUP (ORDER BY c) AS letters FROM regress_sort_chars WHERE code BETWEEN 32 AND 126 OR code > 160;
SET nls_sort = french;
SELECT LISTAGG(c, ' ') WITHIN GROUP (ORDER BY c) AS letters FROM regress_sort_chars WHERE code BETWEEN 32 AND 126 OR code > 160;
SELECT COUNT(*) AS n, COUNT(DISTINCT NLSSORT(c, 'NLS_SORT=GERMAN')) AS g, COUNT(DISTINCT NLSSORT(c, 'NLS_SORT=FRENCH')) AS f FROM regress_sort_chars;
CREATE TABLE regress_sort_words AS SELECT column_value AS w FROM unnest(ARRAY['cote', 'coté', 'côte', 'côté', 'Cote', 'COTE', 'co-te', 'co te', 'cot', 'coté1',
  'cote 1', 'co1', 'co''te', 'cöte', 'çote', 'coœte', 'ß', 's', 'ss', 'S', 'st', 'æ', 'ae', 'a', 'ä', 'Ä', 'az', 'ø', 'o', 'oz', 'ð', 'd', 'e', 'þ', 't', 'u', '-', '', '--']) column_value;
SELECT LISTAGG(w, '|') WITHIN GROUP (ORDER BY w) AS words FROM regress_sort_words;
SET nls_sort = german;
SELECT LISTAGG(w, '|') WITHIN GROUP (ORDER BY w) AS words FROM regress_sort_words;

-- ORDER BY
SELECT name FROM regress_sort ORDER BY name;
SELECT name AS n FROM regress_sort ORDER BY n DESC;
SELECT '<' || code || '>' AS c, id FROM regress_sort ORDER BY code NULLS FIRST, 2;
SELECT id FROM regress_sort ORDER BY UPPER(name) FETCH FIRST 3 ROWS ONLY;
SELECT ROWNUM AS n, name FROM (SELECT name FROM regress_sort ORDER BY name) WHERE ROWNUM <= 3;
EXPLAIN (VERBOSE, COSTS OFF) SELECT id FROM regress_sort ORDER BY name;
SELECT name FROM regress_sort ORDER BY name COLLATE "C" FETCH FIRST 2 ROWS ONLY;

-- equal is what was equal before
SELECT DISTINCT name FROM regress_sort ORDER BY name;
SELECT name, COUNT(*) AS n FROM regress_sort GROUP BY name ORDER BY name;
SELECT grp, name, COUNT(*) AS n FROM regress_sort WHERE id < 6 GROUP BY ROLLUP (grp, name) ORDER BY grp, name;
SELECT MIN(name) < MAX(name) AS m, COUNT(DISTINCT name) AS d FROM regress_sort;
SELECT name FROM regress_sort UNION SELECT 'ähm' FROM dual ORDER BY 1;
SELECT name FROM regress_sort UNION ALL SELECT 'ähm' FROM dual ORDER BY name OFFSET 1 ROWS FETCH NEXT 3 ROWS ONLY;
EXPLAIN (COSTS OFF) SELECT a.name FROM regress_sort a JOIN regress_sort b ON a.name = b.name ORDER BY a.name;
SET enable_hashjoin = off;
SET enable_nestloop = off;
EXPLAIN (COSTS OFF) SELECT a.name FROM regress_sort a JOIN regress_sort b ON a.name = b.name ORDER BY a.name;
SELECT a.name FROM regress_sort a JOIN regress_sort b ON a.name = b.name ORDER BY a.name;
RESET enable_hashjoin;
RESET enable_nestloop;

-- window functions and aggregates
SELECT name, RANK() OVER (ORDER BY name) AS r, ROW_NUMBER() OVER (PARTITION BY grp ORDER BY name) AS rn, COUNT(*) OVER (PARTITION BY name) AS p,
  LAST_VALUE(name) OVER (ORDER BY name) AS l, LISTAGG(name, ',') WITHIN GROUP (ORDER BY name) OVER (PARTITION BY grp) AS list FROM regress_sort ORDER BY name;
SELECT grp, LISTAGG(name, ',') WITHIN GROUP (ORDER BY name DESC) AS list, LISTAGG(DISTINCT name, ',') WITHIN GROUP (ORDER BY name) AS dist,
  MAX(id) KEEP (DENSE_RANK FIRST ORDER BY name) AS first, MAX(id) KEEP (DENSE_RANK LAST ORDER BY name NULLS FIRST) AS last FROM regress_sort GROUP BY grp ORDER BY grp;
SELECT DISTINCT MAX(id) KEEP (DENSE_RANK FIRST ORDER BY name) OVER () AS first FROM regress_sort;
SELECT LISTAGG(DISTINCT LOWER(name), ',') WITHIN GROUP (ORDER BY LOWER(name)) AS list FROM regress_sort WHERE id <> 5;
SELECT grp, RANK() OVER (ORDER BY MAX(name)) AS r FROM regress_sort WHERE id IN (4, 7, 8) GROUP BY grp ORDER BY r;
SELECT LPAD(' ', level) || name AS tree FROM regress_sort START WITH id <= 3 CONNECT BY PRIOR id + 3 = id ORDER SIBLINGS BY name;
-- SEARCH sorts, too
WITH r (id, name) AS (SELECT 0, 'all' FROM dual UNION ALL SELECT s.id, s.name FROM r, regress_sort s WHERE r.id = 0 AND s.id < 9)
  SEARCH DEPTH FIRST BY name SET ord SELECT LISTAGG(name, '|') WITHIN GROUP (ORDER BY ord) AS names FROM r;
WITH r (id, name) AS (SELECT 0, 'all' FROM dual UNION ALL SELECT s.id, s.name FROM r, regress_sort s WHERE r.id = 0 AND s.id < 9)
  SEARCH BREADTH FIRST BY name DESC, id SET ord SELECT LISTAGG(name, '|') WITHIN GROUP (ORDER BY ord) AS names FROM r;

-- the same value isn't computed twice
CREATE SEQUENCE regress_sort_calls;
CREATE FUNCTION regress_sort_f(s varchar2) RETURN varchar2 IS n number; BEGIN n := regress_sort_calls.NEXTVAL; RETURN s; END;
/
SELECT regress_sort_f(name) AS f FROM regress_sort ORDER BY f FETCH FIRST 2 ROWS ONLY;
SELECT regress_sort_calls.CURRVAL AS calls FROM dual;
SELECT id FROM regress_sort ORDER BY regress_sort_f(name) FETCH FIRST 2 ROWS ONLY;
SELECT regress_sort_calls.CURRVAL AS calls FROM dual;
SELECT id, (SELECT b.name FROM regress_sort b WHERE b.id = a.id) AS n FROM regress_sort a ORDER BY n FETCH FIRST 2 ROWS ONLY;

-- nor in a window, or with several clauses, and the rows are in the order of
-- the values that they show
CREATE TABLE regress_sort_once (id int, v varchar2(10), c char(6));
INSERT INTO regress_sort_once SELECT level, CHR(103 - level), CHR(103 - level) FROM dual CONNECT BY level <= 6;
CREATE SEQUENCE regress_sort_s NOCACHE;
CREATE FUNCTION regress_sort_n(s varchar2) RETURN varchar2 IS n number; BEGIN n := regress_sort_s.NEXTVAL; RETURN s || n; END;
/
CREATE FUNCTION regress_sort_c(s varchar2) RETURN char IS n number; BEGIN n := regress_sort_s.NEXTVAL; RETURN s || n || ' '; END;
/
SELECT regress_sort_n(v) AS f, ROW_NUMBER() OVER (ORDER BY regress_sort_n(v)) AS n FROM regress_sort_once;
SELECT last_value AS calls FROM regress_sort_s;
ALTER SEQUENCE regress_sort_s RESTART;
SELECT regress_sort_n(v) AS f, RANK() OVER (ORDER BY regress_sort_n(v)) AS a, RANK() OVER (ORDER BY regress_sort_n(v) DESC) AS d,
  COUNT(*) OVER (PARTITION BY regress_sort_n(v) ORDER BY id) AS p FROM regress_sort_once ORDER BY regress_sort_n(v) DESC;
SELECT last_value AS calls FROM regress_sort_s;
ALTER SEQUENCE regress_sort_s RESTART;
SELECT DISTINCT regress_sort_n(v) AS f, RANK() OVER (ORDER BY regress_sort_n(v)) AS a FROM regress_sort_once ORDER BY regress_sort_n(v);
SELECT last_value AS calls FROM regress_sort_s;
ALTER SEQUENCE regress_sort_s RESTART;
SELECT '<' || f || '>' AS f, n FROM (SELECT regress_sort_c(v) AS f, ROW_NUMBER() OVER (ORDER BY regress_sort_c(v)) AS n FROM regress_sort_once);
SELECT last_value AS calls FROM regress_sort_s;
ALTER SEQUENCE regress_sort_s RESTART;
SELECT LISTAGG(regress_sort_n(v), ',') WITHIN GROUP (ORDER BY regress_sort_n(v)) AS l,
  LISTAGG(DISTINCT regress_sort_n(v), ',') WITHIN GROUP (ORDER BY regress_sort_n(v)) AS d FROM regress_sort_once;
SELECT last_value AS calls FROM regress_sort_s;
-- the order is the same as with a key, also for what is equal
SELECT COUNT(*) AS differences FROM (SELECT RANK() OVER (ORDER BY s) AS a, RANK() OVER (ORDER BY regress_sort_f(s)) AS b, RANK() OVER (ORDER BY s DESC) AS c,
  RANK() OVER (ORDER BY regress_sort_f(s) DESC) AS d, regress_sort_f(s) AS f
  FROM (SELECT c AS s FROM regress_sort_chars UNION ALL SELECT w FROM regress_sort_words UNION ALL SELECT LPAD('a', 998, 'a') || c FROM regress_sort_chars))
  WHERE a <> b OR c <> d;
EXPLAIN (VERBOSE, COSTS OFF) SELECT regress_sort_n(v) AS f, RANK() OVER (ORDER BY regress_sort_n(v)) AS n FROM regress_sort_once;
-- a table gets no other collation from that
CREATE TABLE regress_sort_ctas AS SELECT regress_sort_f(v) AS f, RANK() OVER (ORDER BY regress_sort_f(v)) AS n FROM regress_sort_once;
SELECT attname, attcollation = 'pg_catalog."default"'::regcollation AS "default" FROM pg_attribute WHERE attrelid = 'regress_sort_ctas'::regclass AND attnum = 1;
-- the operators need to know the sort
SELECT 'a'::text OPERATOR(sys.|<|) 'b'::text AS lt FROM dual;

-- they are never used for what compares strings with =
SELECT DISTINCT f.opfname, e.oprname FROM pg_amop o JOIN pg_opfamily f ON f.oid = o.amopfamily JOIN pg_operator e ON e.oid = o.amopopr
  WHERE f.oid IN (SELECT amopfamily FROM pg_amop WHERE amopopr IN (SELECT oid FROM pg_operator WHERE oprname = '|=|')) AND e.oprname NOT LIKE '|%';
SELECT COUNT(*) AS defaults FROM pg_opclass WHERE opcname LIKE '\_ora\_sort%' ESCAPE '\' AND opcdefault;
-- FOR UPDATE only locks the rows of the result, and CURRENT OF is the row that
-- was fetched
CREATE EXTENSION pgrowlocks;
CREATE VIEW regress_sort_dv AS SELECT DISTINCT v FROM regress_sort_once ORDER BY v FETCH FIRST 2 ROWS ONLY;
CREATE FUNCTION regress_sort_locked RETURN varchar2 IS
  l varchar2(100);
BEGIN
  SELECT LISTAGG(t.id, ',') WITHIN GROUP (ORDER BY t.id) INTO l FROM pgrowlocks('regress_sort_once') p JOIN regress_sort_once t ON t.ctid = p.locked_row;
  RETURN l;
END;
/
BEGIN;
SELECT id, regress_sort_f(v) AS f FROM regress_sort_once ORDER BY regress_sort_f(v) LIMIT 2 FOR UPDATE;
SELECT regress_sort_locked() AS locked FROM dual;
ROLLBACK;
BEGIN;
SELECT id, regress_sort_f(v) AS f FROM regress_sort_once ORDER BY regress_sort_f(v) LIMIT 2 FOR UPDATE SKIP LOCKED;
SELECT regress_sort_locked() AS locked FROM dual;
ROLLBACK;
BEGIN;
SELECT id, (SELECT MAX(b.v) FROM regress_sort_once b WHERE b.id = a.id) AS f FROM regress_sort_once a ORDER BY 2 LIMIT 2 FOR UPDATE;
SELECT regress_sort_locked() AS locked FROM dual;
ROLLBACK;
BEGIN;
SELECT id FROM regress_sort_once a ORDER BY (SELECT MAX(b.v) FROM regress_sort_once b WHERE b.id = a.id) LIMIT 2 FOR UPDATE;
SELECT regress_sort_locked() AS locked FROM dual;
ROLLBACK;
SELECT v FROM regress_sort_dv FOR UPDATE;
BEGIN;
DECLARE regress_sort_cur CURSOR FOR SELECT id, regress_sort_f(v) AS f FROM regress_sort_once ORDER BY regress_sort_f(v) FOR UPDATE;
FETCH 2 FROM regress_sort_cur;
UPDATE regress_sort_once SET c = 'sql' WHERE CURRENT OF regress_sort_cur;
SELECT id, v, c FROM regress_sort_once WHERE c = 'sql';
ROLLBACK;
DECLARE
  CURSOR cur IS SELECT id, regress_sort_f(v) AS f FROM regress_sort_once ORDER BY regress_sort_f(v) FOR UPDATE;
BEGIN
  FOR r IN cur LOOP
    UPDATE regress_sort_once SET c = r.id WHERE CURRENT OF cur;
  END LOOP;
END;
/
SELECT COUNT(*) AS n, SUM(CASE WHEN c = id THEN 1 ELSE 0 END) AS right FROM regress_sort_once;
DROP VIEW regress_sort_dv;
DROP EXTENSION pgrowlocks;

-- WITH, and queries in queries
WITH a AS (SELECT name FROM regress_sort), b AS (SELECT DISTINCT name FROM a ORDER BY name FETCH FIRST 3 ROWS ONLY)
  SELECT name FROM b UNION SELECT name FROM (WITH c AS (SELECT * FROM a) SELECT name FROM c WHERE name IN (SELECT name FROM a WHERE name LIKE 'Ü%')) ORDER BY 1;
WITH a AS (SELECT name FROM regress_sort) SELECT name FROM a UNION SELECT 'b' FROM dual ORDER BY 1
  FETCH FIRST (SELECT COUNT(*) FROM a WHERE name IN ('uhr', 'Uhr')) ROWS ONLY;
SELECT id, (WITH a AS (SELECT name FROM regress_sort b WHERE b.id > x.id) SELECT name FROM a UNION SELECT 'aa' || x.id FROM dual ORDER BY 1
  FETCH FIRST (SELECT 1 FROM a WHERE ROWNUM = 1) ROWS ONLY) AS m FROM regress_sort x ORDER BY id;
SELECT x.id, l.name FROM regress_sort x, LATERAL (SELECT DISTINCT y.name FROM regress_sort y WHERE y.id > x.id + 8 ORDER BY y.name FETCH FIRST 1 ROWS ONLY) l ORDER BY x.id;

-- a key has up to 2000 bytes, and then strings are ties
CREATE TABLE regress_sort_long AS SELECT level AS id, LPAD('a', 998, 'a') || CHR(100 - level) AS s FROM dual CONNECT BY level < 3;
INSERT INTO regress_sort_long SELECT 10 + level, LPAD('a', 999, 'a') || CHR(100 - level) || 'x' FROM dual CONNECT BY level < 4;
SELECT id FROM regress_sort_long ORDER BY s, id;
SELECT id FROM (SELECT id, s FROM regress_sort_long ORDER BY s FETCH FIRST 1 ROWS WITH TIES) ORDER BY id;
SELECT COUNT(*) AS n FROM (SELECT DISTINCT s FROM regress_sort_long ORDER BY s);
SELECT COUNT(DISTINCT s) AS n, MAX(LENGTHB(NLSSORT(s, 'NLS_SORT=GERMAN'))) / 2 AS bytes FROM regress_sort_long;
SELECT id, RANK() OVER (ORDER BY s) AS r FROM regress_sort_long ORDER BY id;

-- cursors, and a change of the setting
DECLARE
  CURSOR c IS SELECT id, name FROM regress_sort ORDER BY name FOR UPDATE;
  CURSOR v IS SELECT regress_sort_f(name) AS name, id FROM regress_sort ORDER BY 1 FOR UPDATE;
  TYPE names IS TABLE OF varchar2(20);
  i int;
  s varchar2(20);
  n names;
BEGIN
  OPEN c; FETCH c INTO i, s; UPDATE regress_sort SET grp = 3 WHERE CURRENT OF c; CLOSE c; RAISE INFO '% %', i, s;
  OPEN v; FETCH v INTO s, i; UPDATE regress_sort SET grp = grp + 1 WHERE CURRENT OF v; CLOSE v; RAISE INFO '% %', i, s;
  FOR r IN 1 .. 3 LOOP
    SELECT name BULK COLLECT INTO n FROM regress_sort ORDER BY name FETCH FIRST 3 ROWS ONLY;
    RAISE INFO '% % %, key %', n(1), n(2), n(3), NLSSORT('aB');
    EXECUTE IMMEDIATE 'ALTER SESSION SET NLS_SORT = ' || CASE r WHEN 1 THEN 'FRENCH' ELSE 'GERMAN' END;
  END LOOP;
END;
/
SELECT id, grp FROM regress_sort WHERE grp > 2;
SELECT name FROM regress_sort ORDER BY name FETCH FIRST 3 ROWS ONLY \parse regress_sort_p
\bind_named regress_sort_p \g
SET nls_sort = french;
\bind_named regress_sort_p \g
SET nls_sort = binary;
SELECT name FROM regress_sort ORDER BY name COLLATE "C" FETCH FIRST 3 ROWS ONLY;
BEGIN;
SET LOCAL nls_sort = german;
\bind_named regress_sort_p \g
DECLARE regress_sort_c SCROLL CURSOR FOR SELECT DISTINCT name FROM regress_sort ORDER BY name;
FETCH 2 FROM regress_sort_c;
FETCH ABSOLUTE 11 FROM regress_sort_c;
FETCH PRIOR FROM regress_sort_c;
ROLLBACK;
SHOW nls_sort;

-- nothing of the setting is stored
SET nls_sort = german;
CREATE VIEW regress_sort_v AS SELECT DISTINCT name FROM regress_sort ORDER BY name;
SELECT pg_get_viewdef('regress_sort_v'::regclass) AS view FROM dual;
SET nls_sort = french;
SELECT * FROM regress_sort_v FETCH FIRST 3 ROWS ONLY;

-- an index with the keys
CREATE INDEX regress_sort_i ON regress_sort (NLSSORT(name, 'NLS_SORT=GERMAN'));
CREATE INDEX regress_sort_i2 ON regress_sort (NLSSORT(code, 'NLS_SORT = french'));
SELECT indexdef FROM pg_indexes WHERE tablename = 'regress_sort' AND indexname LIKE 'regress_sort_i%' ORDER BY indexname COLLATE "C";
SET enable_seqscan = off;
SET enable_sort = off;
EXPLAIN (COSTS OFF) SELECT id FROM regress_sort ORDER BY code DESC FETCH FIRST 3 ROWS ONLY;
SELECT id FROM regress_sort WHERE code IS NOT NULL ORDER BY code DESC FETCH FIRST 3 ROWS ONLY;
SET nls_sort = german;
EXPLAIN (COSTS OFF) SELECT id FROM regress_sort ORDER BY name;
SELECT id FROM regress_sort ORDER BY name FETCH FIRST 3 ROWS ONLY;
EXPLAIN (COSTS OFF) SELECT id FROM regress_sort ORDER BY NLSSORT(name, 'nls_sort=german');
EXPLAIN (COSTS OFF) SELECT id FROM regress_sort WHERE NLSSORT(name) = NLSSORT('uhr');
SELECT id FROM regress_sort WHERE NLSSORT(name) = NLSSORT('uhr');
RESET enable_seqscan;
RESET enable_sort;

-- parallel workers
CREATE TABLE regress_sort_big AS SELECT MOD(level * 7919, 10007) || SUBSTR('aÄbßÖz', MOD(level, 6) + 1, 1) AS name FROM dual CONNECT BY level <= 5000;
CREATE TABLE regress_sort_r AS SELECT ROWNUM AS r, name FROM (SELECT name FROM regress_sort_big ORDER BY name);
SET debug_parallel_query = on;
SET parallel_setup_cost = 0;
SET parallel_tuple_cost = 0;
SET min_parallel_table_scan_size = 0;
SELECT COUNT(*) AS n, COUNT(CASE WHEN a.name = b.name THEN 1 END) AS same
  FROM (SELECT name, ROW_NUMBER() OVER (ORDER BY name) AS r FROM regress_sort_big) a JOIN regress_sort_r b ON a.r = b.r;
RESET debug_parallel_query;
RESET parallel_setup_cost;
RESET parallel_tuple_cost;
RESET min_parallel_table_scan_size;

-- another server doesn't have the keys
CREATE EXTENSION postgres_fdw;
CREATE SERVER regress_sort_s FOREIGN DATA WRAPPER postgres_fdw;
CREATE FOREIGN TABLE regress_sort_ft (id int, name varchar2(20)) SERVER regress_sort_s OPTIONS (table_name 'regress_sort');
EXPLAIN (VERBOSE, COSTS OFF) SELECT name FROM regress_sort_ft ORDER BY name;
DROP EXTENSION postgres_fdw CASCADE;

-- PostgreSQL mode doesn't change
SET ivorysql.compatible_mode = pg;
SELECT 'a-b' AS name ORDER BY name;
EXPLAIN (COSTS OFF) SELECT id FROM regress_sort ORDER BY name;
SET ivorysql.compatible_mode = oracle;

-- a database without an encoding
SELECT current_database() AS olddb \gset
CREATE DATABASE regress_sort_ascii TEMPLATE template0 ENCODING 'SQL_ASCII' LOCALE 'C';
\c regress_sort_ascii
ALTER SESSION SET NLS_LANGUAGE = 'GERMAN' NLS_TERRITORY = 'GERMANY';
SHOW nls_sort;
SET nls_sort = german;
SELECT NLSSORT('a', 'NLS_SORT=GERMAN') FROM dual;
\c :olddb
DROP DATABASE regress_sort_ascii;

SET client_min_messages = error;
DROP VIEW regress_sort_v;
DROP TABLE regress_sort, regress_sort_chars, regress_sort_words, regress_sort_long, regress_sort_big, regress_sort_r, regress_sort_once, regress_sort_ctas;
DROP FUNCTION regress_sort_f(varchar2), regress_sort_n(varchar2), regress_sort_c(varchar2), regress_sort_locked();
DROP SEQUENCE regress_sort_calls, regress_sort_s;
