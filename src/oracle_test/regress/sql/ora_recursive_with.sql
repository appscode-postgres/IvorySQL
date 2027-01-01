--
-- Recursive queries of WITH as in Oracle: without the word RECURSIVE, with
-- Oracle's SEARCH and CYCLE clauses and its error for a cycle
--
CREATE SCHEMA rwith;
SET search_path = rwith, public;
CREATE TABLE staff (id number, mgr number, name varchar2(10));
INSERT INTO staff VALUES (1, NULL, 'king'), (2, 1, 'blake'), (3, 1, 'clark'), (4, 2, 'zoe'), (5, 3, 'adam'), (6, 2, 'bob');
CREATE TABLE ring (a number, b number);
INSERT INTO ring VALUES (1, 2), (2, 3), (3, 1);

-- a query that reads itself is recursive
WITH r (n) AS (SELECT 1 FROM dual UNION ALL SELECT n + 1 FROM r WHERE n < 5) SELECT * FROM r;
WITH r (n) AS ((SELECT 1 FROM dual UNION ALL SELECT 10 FROM dual) UNION ALL SELECT n + 1 FROM r WHERE n < 3) SELECT * FROM r;
WITH r (n) AS ((SELECT 1 FROM dual UNION SELECT 2 FROM dual MINUS SELECT 1 FROM dual) UNION ALL SELECT n + 1 FROM r WHERE n < 4) SELECT * FROM r;
WITH r (n) AS (SELECT * FROM (SELECT 1 FROM dual UNION ALL SELECT 10 FROM dual) UNION ALL SELECT n + 1 FROM r WHERE n < 3) SELECT * FROM r;
-- several of them, one reads the other
WITH r (n) AS (SELECT 1 FROM dual UNION ALL SELECT n + 1 FROM r WHERE n < 3),
  q (n, m) AS (SELECT n, 1 FROM r UNION ALL SELECT n, m + 1 FROM q WHERE m < 2)
SELECT * FROM q ORDER BY n, m;
-- an inner query hides an outer one with the same name
WITH r (n) AS (SELECT 1 FROM dual UNION ALL SELECT n + 1 FROM r WHERE n < 3)
SELECT * FROM (WITH r (n) AS (SELECT 10 FROM dual UNION ALL SELECT n + 1 FROM r WHERE n < 12) SELECT * FROM r);
WITH a (n) AS (WITH b AS (SELECT 5 m FROM dual) SELECT m FROM b UNION ALL SELECT n + 1 FROM a, b WHERE n < m + 2) SELECT * FROM a;
-- joins, and the query read twice
WITH r (id, name, l) AS (SELECT id, name, 1 FROM staff WHERE mgr IS NULL
  UNION ALL SELECT e.id, e.name, r.l + 1 FROM r JOIN staff e ON e.mgr = r.id)
SELECT * FROM r ORDER BY id;
WITH r (n) AS (SELECT 1 FROM dual UNION ALL SELECT n + 1 FROM r WHERE n < 3)
SELECT a.n, b.n FROM r a, r b WHERE a.n = b.n + 1 ORDER BY a.n;
-- one that doesn't read itself is as before
WITH r AS (SELECT 1 n FROM dual) SELECT * FROM r;
WITH s AS (SELECT id FROM rwith.staff WHERE id < 3) SELECT * FROM s ORDER BY id;

-- a name that is also a table means the query itself
WITH staff AS (SELECT * FROM staff WHERE id < 3) SELECT * FROM staff;
WITH staff (i) AS (SELECT id FROM staff WHERE id < 3) SELECT * FROM staff;
WITH staff AS (SELECT * FROM (SELECT * FROM staff) WHERE id < 3) SELECT * FROM staff;
WITH staff AS (SELECT id FROM rwith.staff WHERE id < 3) SELECT * FROM staff ORDER BY id;
-- a query can't read a later one
WITH x AS (SELECT * FROM y), y AS (SELECT 1 n FROM dual) SELECT * FROM x;
WITH x AS (SELECT * FROM ring), ring AS (SELECT 1 n FROM dual) SELECT * FROM x;

-- what isn't allowed
WITH r AS (SELECT 1 n FROM dual UNION ALL SELECT n + 1 FROM r WHERE n < 5) SELECT * FROM r;
WITH r (n) AS (SELECT 1 FROM dual UNION SELECT n + 1 FROM r WHERE n < 5) SELECT * FROM r;
WITH r (n) AS (SELECT n + 1 FROM r WHERE n < 5 UNION ALL SELECT 1 FROM dual) SELECT * FROM r;
WITH r (n) AS (SELECT n + 1 FROM r) SELECT * FROM r;
WITH r (n) AS (SELECT 1 FROM dual UNION ALL SELECT a.n + 1 FROM r a, r b WHERE a.n < 3) SELECT * FROM r;
WITH r (n) AS (SELECT 1 FROM dual UNION ALL SELECT 2 FROM dual WHERE EXISTS (SELECT 1 FROM r WHERE n < 3)) SELECT * FROM r;
WITH r (n) AS (SELECT 1 FROM dual UNION ALL SELECT MAX(n) + 1 FROM r WHERE n < 3) SELECT * FROM r;
WITH r (n) AS (SELECT 1 FROM dual UNION ALL SELECT DISTINCT n + 1 FROM r WHERE n < 3) SELECT * FROM r;
WITH r (a) AS (SELECT 1 FROM dual UNION ALL SELECT c.b FROM ring c LEFT JOIN r ON c.a = r.a WHERE c.a < 3) SELECT * FROM r;
WITH r (n, m) AS (SELECT 1 FROM dual UNION ALL SELECT n + 1 FROM r WHERE n < 3) SELECT * FROM r;

-- SEARCH
WITH r (id, name, l) AS (SELECT id, name, 1 FROM staff WHERE mgr IS NULL
  UNION ALL SELECT e.id, e.name, r.l + 1 FROM r JOIN staff e ON e.mgr = r.id)
  SEARCH DEPTH FIRST BY name SET ord
SELECT * FROM r ORDER BY ord;
WITH r (id, name, l) AS (SELECT id, name, 1 FROM staff WHERE mgr IS NULL
  UNION ALL SELECT e.id, e.name, r.l + 1 FROM r JOIN staff e ON e.mgr = r.id)
  SEARCH BREADTH FIRST BY name SET ord
SELECT * FROM r ORDER BY ord;
WITH r (id, name, l) AS (SELECT id, name, 1 FROM staff WHERE mgr IS NULL
  UNION ALL SELECT e.id, e.name, r.l + 1 FROM r JOIN staff e ON e.mgr = r.id)
  SEARCH DEPTH FIRST BY l, name DESC NULLS LAST SET ord
SELECT LPAD(' ', 2 * (l - 1)) || name AS tree, ord FROM r ORDER BY ord;
WITH r (id, k, l) AS (SELECT 1, 0, 1 FROM dual
  UNION ALL SELECT e.id, NULLIF(e.id, 3), r.l + 1 FROM r JOIN staff e ON e.mgr = r.id)
  SEARCH BREADTH FIRST BY k NULLS FIRST SET ord
SELECT id, k, ord FROM r ORDER BY ord;
WITH r (id, k, l) AS (SELECT 1, 0, 1 FROM dual
  UNION ALL SELECT e.id, NULLIF(e.id, 3), r.l + 1 FROM r JOIN staff e ON e.mgr = r.id)
  SEARCH BREADTH FIRST BY k SET ord
SELECT id, k, ord FROM r ORDER BY ord;

-- a cycle without the clause is an error, not an endless loop
WITH r (a) AS (SELECT 1 FROM dual UNION ALL SELECT c.b FROM r, ring c WHERE c.a = r.a) SELECT * FROM r;
WITH r (a, l) AS (SELECT 1, 1 FROM dual UNION ALL SELECT c.b, r.l + 1 FROM r JOIN ring c ON c.a = r.a) SELECT * FROM r;
WITH r (n) AS (SELECT 1 FROM dual UNION ALL SELECT n FROM r) SELECT * FROM r;
-- a level in the condition makes the rows differ
WITH r (a, l) AS (SELECT 1, 1 FROM dual UNION ALL SELECT c.b, r.l + 1 FROM r JOIN ring c ON c.a = r.a WHERE r.l < 5) SELECT * FROM r;
-- CYCLE
WITH r (a, l) AS (SELECT 1, 1 FROM dual UNION ALL SELECT c.b, r.l + 1 FROM r JOIN ring c ON c.a = r.a)
  CYCLE a SET is_c TO 'Y' DEFAULT 'N' SELECT * FROM r;
WITH r (a, l) AS (SELECT 1, 1 FROM dual UNION ALL SELECT c.b, r.l + 1 FROM r JOIN ring c ON c.a = r.a)
  CYCLE a SET is_c TO 1 DEFAULT 0 SELECT * FROM r;
WITH r (a, l) AS (SELECT 1, 1 FROM dual UNION ALL SELECT c.b, r.l + 1 FROM r JOIN ring c ON c.a = r.a)
  CYCLE a SET is_c TO TRUE DEFAULT FALSE SELECT * FROM r;
WITH r (a, l) AS (SELECT 1, 1 FROM dual UNION ALL SELECT c.b, r.l + 1 FROM r JOIN ring c ON c.a <= r.a WHERE r.l < 4)
  SEARCH DEPTH FIRST BY a SET ord CYCLE a SET is_c TO 'Y' DEFAULT 'N' SELECT * FROM r ORDER BY ord;
-- null is equal to null here
WITH r (a, l) AS (SELECT CAST(NULL AS number), 1 FROM dual UNION ALL SELECT r.a, r.l + 1 FROM r WHERE NVL(r.a, 0) = 0 AND r.l < 4)
  CYCLE a SET is_c TO 'Y' DEFAULT 'N' SELECT * FROM r;
-- errors in the clauses
WITH r (a, l) AS (SELECT 1, 1 FROM dual UNION ALL SELECT c.b, r.l + 1 FROM r JOIN ring c ON c.a = r.a)
  CYCLE a SET is_c TO 'yes' DEFAULT 'no' SELECT * FROM r;
WITH r (a, l) AS (SELECT 1, 1 FROM dual UNION ALL SELECT c.b, r.l + 1 FROM r JOIN ring c ON c.a = r.a)
  CYCLE a SET is_c TO 'Y' DEFAULT 'Y' SELECT * FROM r;
WITH r (n) AS (SELECT 1 FROM dual UNION ALL SELECT n + 1 FROM r WHERE n < 3) SEARCH DEPTH FIRST BY z SET ord SELECT * FROM r;
WITH r (n) AS (SELECT 1 FROM dual UNION ALL SELECT n + 1 FROM r WHERE n < 3) SEARCH DEPTH FIRST BY n SET n SELECT * FROM r;
WITH r (n) AS (SELECT 1 FROM dual UNION ALL SELECT n + 1 FROM r WHERE n < 3) SEARCH DEPTH FIRST BY n, n SET ord SELECT * FROM r;
WITH r (n) AS (SELECT 1 FROM dual UNION ALL SELECT n + 1 FROM r WHERE n < 3) CYCLE z SET c TO 'Y' DEFAULT 'N' SELECT * FROM r;
WITH r (n) AS (SELECT 1 FROM dual UNION ALL SELECT n + 1 FROM r WHERE n < 3)
  SEARCH DEPTH FIRST BY n SET x CYCLE n SET x TO 'Y' DEFAULT 'N' SELECT * FROM r;
WITH r (a) AS (SELECT 1 FROM dual) SEARCH DEPTH FIRST BY a SET ord SELECT * FROM r;

-- the types of the columns: NUMBER doesn't overflow, a string can grow
WITH r (n) AS (SELECT 1 FROM dual UNION ALL SELECT n * 1000 FROM r WHERE n < 1e15) SELECT * FROM r;
WITH r (n) AS (SELECT CAST(98 AS number(2)) FROM dual UNION ALL SELECT n + 1 FROM r WHERE n < 101) SELECT * FROM r;
WITH r (n) AS (SELECT CAST(1 AS number(5,0)) FROM dual UNION ALL SELECT n / 4 FROM r WHERE n > 0.1) SELECT * FROM r;
WITH r (n, s) AS (SELECT 1, 'a' FROM dual UNION ALL SELECT n + 1, s || 'b' FROM r WHERE n < 4) SELECT * FROM r;
WITH r (n, s) AS (SELECT 1, CAST('a' AS varchar2(3)) FROM dual UNION ALL SELECT n + 1, s || 'b' FROM r WHERE n < 5) SELECT * FROM r;
WITH r (id, p) AS (SELECT id, name FROM staff WHERE mgr IS NULL
  UNION ALL SELECT e.id, r.p || '/' || e.name FROM r JOIN staff e ON e.mgr = r.id) SELECT * FROM r ORDER BY id;
WITH r (n, v) AS (SELECT 1, NULL FROM dual UNION ALL SELECT n + 1, 'x' || n FROM r WHERE n < 3) SELECT * FROM r;
WITH r (n, v) AS (SELECT 1, NULL FROM dual UNION ALL SELECT n + 1, n FROM r WHERE n < 3) SELECT * FROM r;
WITH r (n, c) AS (SELECT 1, TO_CLOB('a') FROM dual UNION ALL SELECT n + 1, c || 'b' FROM r WHERE n < 3) SELECT * FROM r;
WITH r (a) AS (SELECT 1 FROM dual UNION ALL SELECT a + 1.5d FROM r WHERE a < 4) SELECT a, pg_typeof(a) FROM r;
WITH r (d) AS (SELECT DATE '2024-01-30' FROM dual UNION ALL SELECT d + 1 FROM r WHERE d < DATE '2024-02-02')
  SELECT TO_CHAR(d, 'YYYY-MM-DD') FROM r;
WITH r (d) AS (SELECT CAST(TIMESTAMP '2024-01-01 00:00:00' AS timestamp(3)) FROM dual
  UNION ALL SELECT d + INTERVAL '1.5' SECOND FROM r WHERE d < TIMESTAMP '2024-01-01 00:00:03')
  SELECT TO_CHAR(d, 'YYYY-MM-DD HH24:MI:SS.FF3') FROM r;
-- a TIMESTAMP gets the larger number of digits
CREATE TABLE made_ts AS WITH r (d, e, n) AS (
  SELECT CAST(TIMESTAMP '2024-01-01 00:00:00' AS timestamp(3)), CAST(TIMESTAMP '2024-01-01 00:00:00' AS timestamp(3)), 1 FROM dual
  UNION ALL SELECT d + INTERVAL '1' DAY, e, n + 1 FROM r WHERE n < 3) SELECT * FROM r;
\d made_ts
WITH r (n) AS (SELECT 1 FROM dual UNION ALL SELECT 'x' FROM r WHERE n < 3) SELECT * FROM r;
CREATE TABLE made AS WITH r (n, s, t, u, v) AS (
  SELECT CAST(1 AS number(5)), 'a', CAST('a' AS varchar2(3)), CAST('a' AS char(3)), CAST(1.25 AS number(5,2)) FROM dual
  UNION ALL SELECT n + 1, s || 'b', t, u, v FROM r WHERE n < 3)
  SEARCH BREADTH FIRST BY n SET ord CYCLE n SET is_c TO 'Y' DEFAULT 'N' SELECT * FROM r;
\d made

-- in INSERT, UPDATE, DELETE, MERGE and subqueries
CREATE TABLE target (a number, b varchar2(20), o number);
INSERT INTO target WITH r (n, s) AS (SELECT 1, 'a' FROM dual UNION ALL SELECT n + 1, s || n FROM r WHERE n < 4)
  SEARCH DEPTH FIRST BY n SET o SELECT * FROM r;
DELETE FROM target WHERE a IN (WITH r (n) AS (SELECT 1 FROM dual UNION ALL SELECT n + 1 FROM r WHERE n < 2) SELECT n FROM r);
UPDATE target t SET b = (WITH r (n) AS (SELECT 1 FROM dual UNION ALL SELECT n + 1 FROM r WHERE n < t.a) SELECT SUM(n) FROM r);
MERGE INTO target USING (WITH r (n) AS (SELECT 4 FROM dual UNION ALL SELECT n + 1 FROM r WHERE n < 5) SELECT n FROM r) x
  ON (target.a = x.n) WHEN MATCHED THEN UPDATE SET o = 99 WHEN NOT MATCHED THEN INSERT VALUES (x.n, 'new', 0);
SELECT * FROM target ORDER BY a;
-- run again for each row
SELECT e.id, (WITH r (n) AS (SELECT e.id FROM dual UNION ALL SELECT n + 1 FROM r WHERE n < e.id + 2)
  SEARCH DEPTH FIRST BY n SET o SELECT MAX(o) || ':' || SUM(n) FROM r) AS x FROM staff e ORDER BY id;
SELECT e.id, x.* FROM staff e, LATERAL (WITH r (n) AS (SELECT e.id FROM dual UNION ALL SELECT n + 1 FROM r WHERE n < 3)
  SEARCH BREADTH FIRST BY n DESC SET o CYCLE n SET c TO 'Y' DEFAULT 'N' SELECT * FROM r) x ORDER BY 1, 3;
-- many rows
WITH r (n) AS (SELECT 1 FROM dual UNION ALL SELECT n + 1 FROM r WHERE n < 20000) SELECT COUNT(*), SUM(n) FROM r;
WITH r (n) AS (SELECT 1 FROM dual UNION ALL SELECT n + 1 FROM r WHERE n < 20000)
  SEARCH DEPTH FIRST BY n SET o CYCLE n SET c TO 'Y' DEFAULT 'N' SELECT COUNT(*), SUM(o), MAX(c) FROM r;
-- without a condition on a column of the query, each row counts as a loop
SELECT * FROM (WITH r (n) AS (SELECT 1 FROM dual UNION ALL SELECT n + 1 FROM r) SELECT * FROM r) WHERE ROWNUM <= 3;

-- plans
EXPLAIN (COSTS OFF) WITH r (n) AS (SELECT 1 FROM dual UNION ALL SELECT n + 1 FROM r WHERE n < 5) SELECT * FROM r;
EXPLAIN (COSTS OFF) WITH r (n, m) AS (SELECT 1, 2 FROM dual UNION ALL SELECT n + 1, m FROM r WHERE n < 5)
  SEARCH DEPTH FIRST BY m DESC, n NULLS FIRST SET o CYCLE n SET c TO 'Y' DEFAULT 'N' SELECT * FROM r ORDER BY o;

-- views, and the definitions that they show
SET ivorysql.expression_names TO oracle;
CREATE VIEW v_tree AS WITH r (id, name, l) AS (SELECT id, name, 1 FROM staff WHERE mgr IS NULL
  UNION ALL SELECT e.id, r.name || '/' || e.name, r.l + 1 FROM r JOIN staff e ON e.mgr = r.id)
  SEARCH DEPTH FIRST BY name DESC NULLS LAST, id SET ord CYCLE id SET c TO 'Y' DEFAULT 'N' SELECT * FROM r;
CREATE VIEW v_marks (x) AS WITH r (n) AS (SELECT NULL FROM dual UNION ALL SELECT n || 'x' FROM r WHERE NVL(LENGTH(n), 0) < 3)
  SEARCH BREADTH FIRST BY n ASC NULLS FIRST SET "Ord" CYCLE n SET m TO TRUE DEFAULT FALSE SELECT r.n FROM r WHERE r.m = FALSE;
CREATE VIEW v_ts AS WITH r (d, n) AS (SELECT CAST(TIMESTAMP '2024-01-01 00:00:00' AS timestamp(3)), 1 FROM dual
  UNION ALL SELECT d + INTERVAL '1' DAY, n + 1 FROM r WHERE n < 3) SELECT TO_CHAR(MAX(d), 'YYYY-MM-DD') AS d FROM r;
CREATE VIEW v_same_name AS WITH staff AS (SELECT * FROM rwith.staff) SELECT COUNT(*) c FROM staff;
\d+ v_tree
\d+ v_marks
\d+ v_same_name
SELECT * FROM v_tree ORDER BY ord;
SELECT COUNT(*), MAX(x) FROM v_marks;
SELECT * FROM v_same_name;
-- the definition makes the same view again
DECLARE
  before varchar2(4000);
  after varchar2(4000);
BEGIN
  FOR v IN SELECT viewname FROM pg_views WHERE schemaname = 'rwith' ORDER BY viewname LOOP
    before := pg_get_viewdef(('rwith.' || v.viewname)::regclass);
    EXECUTE 'CREATE OR REPLACE VIEW rwith.' || v.viewname || ' AS ' || before;
    after := pg_get_viewdef(('rwith.' || v.viewname)::regclass);
    RAISE NOTICE '%: %', v.viewname, CASE WHEN before = after THEN 'same' ELSE 'different' END;
  END LOOP;
END;
/

-- PL/iSQL
CREATE FUNCTION sum_to(k number) RETURN number IS
  s number;
BEGIN
  WITH r (n) AS (SELECT 1 FROM dual UNION ALL SELECT n + 1 FROM r WHERE n < k) SELECT SUM(n) INTO s FROM r;
  RETURN s;
END;
/
SELECT sum_to(3), sum_to(10) FROM dual;
DECLARE
  CURSOR c (k number) IS WITH r (n) AS (SELECT 1 FROM dual UNION ALL SELECT n + 1 FROM r WHERE n < k)
    SEARCH DEPTH FIRST BY n SET o SELECT n, o FROM r ORDER BY o DESC;
  rc sys_refcursor;
  n number;
BEGIN
  FOR x IN c (3) LOOP RAISE NOTICE 'cursor % %', x.n, x.o; END LOOP;
  FOR x IN (WITH r (n) AS (SELECT 1 FROM dual UNION ALL SELECT n + 1 FROM r WHERE n < 2) SELECT n FROM r) LOOP
    RAISE NOTICE 'loop %', x.n;
  END LOOP;
  OPEN rc FOR 'WITH r (n) AS (SELECT 1 FROM dual UNION ALL SELECT n * 2 FROM r WHERE n < :m) SELECT MAX(n) FROM r' USING 100;
  FETCH rc INTO n;
  CLOSE rc;
  RAISE NOTICE 'dynamic %', n;
  WITH r (a) AS (SELECT 1 FROM dual UNION ALL SELECT c.b FROM r, ring c WHERE c.a = r.a) SELECT COUNT(*) INTO n FROM r;
EXCEPTION WHEN OTHERS THEN
  RAISE NOTICE '% %', SQLCODE, SQLERRM;
END;
/

-- WITH RECURSIVE keeps its own rules, but a difference that is only in the
-- length or precision of a column is no error
WITH RECURSIVE r (n) AS (SELECT 1 FROM dual UNION SELECT n + 1 FROM r WHERE n < 3) SELECT * FROM r;
WITH RECURSIVE r (n) AS (SELECT 1 FROM dual UNION ALL SELECT n + 1 FROM r WHERE n < 3)
  SEARCH DEPTH FIRST BY n SET o CYCLE n SET c TO 1 DEFAULT 0 USING p SELECT n, c FROM r;
WITH RECURSIVE r (n) AS (SELECT 1 FROM dual UNION ALL SELECT n + 1 FROM r WHERE n < 3)
  SEARCH DEPTH FIRST BY n DESC SET o SELECT * FROM r;
WITH RECURSIVE r (n) AS (SELECT 1 FROM dual UNION ALL SELECT n + 1 FROM r WHERE n < 3)
  CYCLE n SET c TO 'Y' DEFAULT 'N' SELECT * FROM r;
WITH RECURSIVE r (d) AS (SELECT CAST(TIMESTAMP '2024-01-01 00:00:00' AS timestamp(3)) FROM dual
  UNION ALL SELECT d + INTERVAL '1' DAY FROM r WHERE d < TIMESTAMP '2024-01-03 00:00:00')
  SELECT TO_CHAR(d, 'YYYY-MM-DD') FROM r;
WITH RECURSIVE r (d, n) AS (SELECT CAST(1 AS number(3)), 1 FROM dual UNION ALL SELECT d * 1000, n + 1 FROM r WHERE n < 3) SELECT * FROM r;
WITH RECURSIVE r (d, n) AS (SELECT CAST('a' AS varchar2(3)), 1 FROM dual UNION ALL SELECT d || 'b', n + 1 FROM r WHERE n < 5) SELECT * FROM r;
WITH RECURSIVE r (d, n) AS (SELECT CAST('a' AS varchar2(3)), 1 FROM dual UNION ALL SELECT 'longer', n + 1 FROM r WHERE n < 2) SELECT * FROM r;
WITH RECURSIVE r (d, n) AS (SELECT CAST('a' AS char(3)), 1 FROM dual UNION ALL SELECT d || 'b', n + 1 FROM r WHERE n < 3) SELECT * FROM r;

-- PostgreSQL mode is as before
SET ivorysql.compatible_mode TO pg;
WITH staff AS (SELECT * FROM staff WHERE id < 3) SELECT count(*) FROM staff;
WITH r (n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM r WHERE n < 3) SELECT * FROM r;
WITH RECURSIVE r (d) AS (SELECT CAST(1 AS numeric(3)) UNION ALL SELECT d + 1 FROM r WHERE d < 3) SELECT * FROM r;
CREATE VIEW v_pg AS WITH staff AS (SELECT * FROM staff WHERE id < 3) SELECT count(*) AS c FROM staff;
-- a view of the other mode works, and is shown as it is stored
SELECT * FROM v_tree ORDER BY ord;
SET ivorysql.compatible_mode TO oracle;
SELECT * FROM v_pg;
SELECT pg_get_viewdef('v_pg'::regclass) FROM dual;

SET client_min_messages = warning;
DROP SCHEMA rwith CASCADE;
RESET client_min_messages;
RESET search_path;
RESET ivorysql.expression_names;
