--
-- Statements of Oracle's drivers and of programs that use them: columns of the
-- dictionary views, FOR UPDATE WAIT, and CURSOR(SELECT ...)
--

-- every column of the views has to be a name that needs no quotes
DO $$
DECLARE
  r record;
  query text;
BEGIN
  FOR r IN SELECT c.relname, a.attname
             FROM pg_attribute a JOIN pg_class c ON c.oid = a.attrelid
            WHERE c.relnamespace = 'sys'::regnamespace AND c.relkind = 'v'
              AND a.attnum > 0 AND NOT a.attisdropped
            ORDER BY c.relname, a.attnum
  LOOP
    FOREACH query IN ARRAY ARRAY[
      'SELECT %1$s FROM sys.%2$s WHERE 1 = 0',
      'SELECT 1, %1$s AS %1$s, x.%1$s y FROM sys.%2$s x WHERE 1 = 0 AND (%1$s IS NULL OR x.%1$s IS NULL)',
      'SELECT count(*), %1$s FROM sys.%2$s WHERE 1 = 0 GROUP BY %1$s ORDER BY %1$s']
    LOOP
      BEGIN
        EXECUTE format(query, r.attname, r.relname);
      EXCEPTION
        WHEN undefined_function THEN
          NULL;                 -- a type without equality or order
        WHEN OTHERS THEN
          RAISE NOTICE '%.%: %', r.relname, r.attname, sqlerrm;
      END;
    END LOOP;
  END LOOP;
END
$$ LANGUAGE plpgsql;
/

CREATE TABLE drv_dept (deptno NUMBER PRIMARY KEY, dname VARCHAR2(20), loc NUMBER);
CREATE TABLE drv_emp (empno NUMBER PRIMARY KEY, ename VARCHAR2(20), sal NUMBER,
  deptno NUMBER CONSTRAINT drv_emp_dept REFERENCES drv_dept DEFERRABLE INITIALLY DEFERRED);
INSERT INTO drv_dept VALUES (10, 'ACCOUNTING', 1);
INSERT INTO drv_dept VALUES (20, 'RESEARCH', 2);
INSERT INTO drv_dept VALUES (30, 'SALES', 3);
INSERT INTO drv_emp VALUES (1, 'KING', 5000, 10);
INSERT INTO drv_emp VALUES (2, 'FORD', 3000, 20);
INSERT INTO drv_emp VALUES (3, 'SMITH', 800, 20);
INSERT INTO drv_emp VALUES (4, 'CLARK', 2450, 10);

SELECT constraint_name, status, deferrable, deferred, validated
  FROM user_constraints
 WHERE constraint_name = 'DRV_EMP_DEPT' AND deferrable = 'DEFERRABLE'
 ORDER BY deferrable;
SELECT column_name, collation FROM user_tab_columns
 WHERE table_name = 'DRV_EMP' AND collation IS NULL ORDER BY column_id, collation;
SELECT COLLATION FOR ('a'::text COLLATE "C") IS NOT NULL AS has_collation FROM dual;
CREATE TABLE drv_names (deferrable NUMBER, collation VARCHAR2(5) DEFERRABLE);
CREATE TABLE drv_names (deferrable NUMBER UNIQUE DEFERRABLE, collation VARCHAR2(5));
INSERT INTO drv_names (deferrable, collation) VALUES (1, 'x');
UPDATE drv_names SET deferrable = 2, collation = 'y';
SELECT n.deferrable, collation FROM drv_names n;
DROP TABLE drv_names;

-- DatabaseMetaData.getSQLKeywords() of PostgreSQL's driver
SELECT word, catcode, barelabel, catdesc, baredesc FROM pg_get_keywords()
 WHERE word IN ('select', 'deferrable', 'collation') ORDER BY word COLLATE "C";

--
-- UNIQUE is another word for DISTINCT
--
SELECT UNIQUE deptno FROM drv_emp ORDER BY deptno;
SELECT COUNT(UNIQUE deptno) AS n, SUM(UNIQUE deptno) AS total,
       COUNT(DISTINCT deptno) AS n2, COUNT(ALL deptno) AS n3,
       LISTAGG(UNIQUE deptno, ',') WITHIN GROUP (ORDER BY deptno) AS list
  FROM drv_emp;
SELECT UNIQUE deptno, COUNT(UNIQUE ename) OVER (PARTITION BY deptno) AS n
  FROM drv_emp ORDER BY deptno;
SELECT deptno FROM drv_dept WHERE deptno IN (SELECT UNIQUE deptno FROM drv_emp)
 ORDER BY deptno;
CREATE VIEW drv_unique AS SELECT UNIQUE deptno, (SELECT COUNT(UNIQUE sal) FROM drv_emp) AS n
  FROM drv_emp;
SELECT definition FROM pg_views WHERE viewname = 'drv_unique';
DROP VIEW drv_unique;
DECLARE
  n NUMBER;
BEGIN
  SELECT UNIQUE deptno INTO n FROM drv_emp WHERE deptno = 20;
  RAISE NOTICE '%', n;
  FOR r IN (SELECT UNIQUE deptno FROM drv_emp ORDER BY 1) LOOP
    RAISE NOTICE '%', r.deptno;
  END LOOP;
END;
/

--
-- SELECT ... FOR UPDATE [OF column] [NOWAIT | WAIT n | SKIP LOCKED]
--
SELECT ename FROM drv_emp WHERE empno = 1 FOR UPDATE WAIT 5;
SELECT ename FROM drv_emp WHERE empno = 1 FOR UPDATE WAIT 0;
SELECT ename FROM drv_emp WHERE empno = 1 FOR UPDATE WAIT;
SELECT ename FROM drv_emp WHERE empno = 1 FOR UPDATE WAIT 1.5;
-- WAIT is no reserved word
SELECT 1 wait FROM dual wait;
-- names after OF are columns; a view shows which table is locked
CREATE VIEW drv_lock1 AS SELECT ename, dname FROM drv_emp e, drv_dept d
 WHERE e.deptno = d.deptno FOR UPDATE OF sal WAIT 10;
CREATE VIEW drv_lock2 AS SELECT ename, dname FROM drv_emp e, drv_dept d
 WHERE e.deptno = d.deptno FOR UPDATE OF d.loc, e.ename NOWAIT;
CREATE VIEW drv_lock3 AS SELECT ename FROM drv_emp
 FOR UPDATE OF public.drv_emp.ename SKIP LOCKED;
CREATE VIEW drv_lock4 AS SELECT ename FROM drv_emp e, drv_dept d
 WHERE e.deptno = d.deptno FOR UPDATE OF e;
CREATE VIEW drv_lock5 AS SELECT ename FROM drv_emp JOIN drv_dept USING (deptno)
 FOR UPDATE OF deptno WAIT 3;
-- here, the name of a table is that of a column of the other one
CREATE VIEW drv_lock6 AS SELECT loc.ename FROM drv_emp loc, drv_dept d
 WHERE loc.deptno = d.deptno FOR UPDATE OF loc;
CREATE VIEW drv_lock7 AS SELECT loc.ename FROM drv_emp loc, drv_dept d
 WHERE loc.deptno = d.deptno FOR UPDATE OF loc.ename;
SELECT viewname, definition FROM pg_views WHERE viewname LIKE 'drv_lock%'
 ORDER BY viewname COLLATE "C";
SELECT * FROM drv_lock1 ORDER BY ename FOR UPDATE OF dname WAIT 1;
SELECT ename FROM drv_emp e, drv_dept d WHERE e.deptno = d.deptno FOR UPDATE OF deptno;
SELECT ename FROM drv_emp e FOR UPDATE OF e.nothing;
SELECT ename FROM drv_emp e FOR UPDATE OF x.ename;
SELECT ename FROM drv_emp e FOR UPDATE OF nothing;
SELECT n FROM (SELECT level n FROM dual CONNECT BY level < 3) FOR UPDATE OF n;
SELECT n FROM generate_series(1, 2) n FOR UPDATE OF n;
DROP VIEW drv_lock1;
DROP VIEW drv_lock2;
DROP VIEW drv_lock3;
DROP VIEW drv_lock4;
DROP VIEW drv_lock5;
DROP VIEW drv_lock6;
DROP VIEW drv_lock7;
-- a column that a join has merged belongs to the table that can't be null, or to
-- the second one
CREATE TABLE drv_text (deptno INTEGER, t NUMBER);
CREATE VIEW drv_lock1 AS SELECT ename FROM drv_emp JOIN drv_text USING (deptno)
 FOR UPDATE OF deptno;
CREATE VIEW drv_lock2 AS SELECT ename FROM drv_emp LEFT JOIN drv_text USING (deptno)
 FOR UPDATE OF deptno;
CREATE VIEW drv_lock3 AS SELECT ename FROM drv_emp RIGHT JOIN drv_text USING (deptno)
 FOR UPDATE OF deptno;
CREATE VIEW drv_lock4 AS SELECT j.ename FROM (drv_emp JOIN drv_dept USING (deptno)) j
 LEFT JOIN drv_text USING (deptno) FOR UPDATE OF deptno;
CREATE VIEW drv_lock5 AS SELECT ename FROM drv_emp JOIN drv_text USING (deptno)
 NATURAL JOIN drv_dept FOR UPDATE OF t, ename;
CREATE VIEW drv_lock6 AS SELECT ename FROM drv_emp FULL JOIN drv_text USING (deptno)
 FOR UPDATE OF deptno;
SELECT viewname, definition FROM pg_views WHERE viewname LIKE 'drv_lock%'
 ORDER BY viewname COLLATE "C";
DROP VIEW drv_lock1;
DROP VIEW drv_lock2;
DROP VIEW drv_lock3;
DROP VIEW drv_lock4;
DROP VIEW drv_lock5;
DROP TABLE drv_text;
-- the table gets the same lock as without OF
BEGIN;
SELECT ename FROM drv_emp WHERE empno = 1 FOR UPDATE OF sal;
SELECT mode FROM pg_locks
 WHERE relation = 'drv_emp'::regclass AND pid = pg_backend_pid() ORDER BY mode COLLATE "C";
COMMIT;
BEGIN;
SELECT ename FROM (SELECT * FROM drv_emp) WHERE empno = 1 FOR UPDATE OF sal;
SELECT mode FROM pg_locks
 WHERE relation = 'drv_emp'::regclass AND pid = pg_backend_pid() ORDER BY mode COLLATE "C";
COMMIT;
-- a cursor in PL/iSQL
DECLARE
  CURSOR c (d NUMBER) IS SELECT * FROM drv_emp WHERE deptno = d
    ORDER BY empno FOR UPDATE OF sal WAIT 2;
BEGIN
  FOR r IN c(20) LOOP
    UPDATE drv_emp SET sal = sal + 1 WHERE CURRENT OF c;
    RAISE NOTICE '% %', r.ename, r.sal;
  END LOOP;
END;
/
SELECT empno, sal FROM drv_emp ORDER BY empno;
BEGIN;
LOCK TABLE drv_emp, drv_dept IN EXCLUSIVE MODE WAIT 3;
LOCK TABLE drv_emp IN SHARE MODE WAIT 0;
COMMIT;

--
-- CURSOR(SELECT ...)
--
DECLARE
  CURSOR c IS SELECT dname, CURSOR(SELECT ename, sal FROM drv_emp e
                                    WHERE e.deptno = d.deptno ORDER BY empno) AS emps
                FROM drv_dept d ORDER BY deptno;
  dept VARCHAR2(20);
  name VARCHAR2(20);
  pay NUMBER;
  emps SYS_REFCURSOR;
BEGIN
  OPEN c;
  LOOP
    FETCH c INTO dept, emps;
    EXIT WHEN c%NOTFOUND;
    RAISE NOTICE '%', dept;
    LOOP
      FETCH emps INTO name, pay;
      EXIT WHEN emps%NOTFOUND;
      RAISE NOTICE '  % %', name, pay;
    END LOOP;
    CLOSE emps;
  END LOOP;
  CLOSE c;
END;
/
-- nested, with variables and columns of both outer queries
DECLARE
  lim NUMBER := 1000;
  name VARCHAR2(20);
  outer_cursor SYS_REFCURSOR;
  inner_cursor SYS_REFCURSOR;
  result VARCHAR2(100);
BEGIN
  FOR i IN 1 .. 2 LOOP
    SELECT CURSOR(SELECT ename, CURSOR(SELECT d.dname || ' ' || e.ename || ' ' || count(*) || ' ' || lim
                                         FROM drv_emp x
                                        WHERE x.sal > lim AND x.deptno = d.deptno
                                          AND x.sal <= e.sal)
                    FROM drv_emp e WHERE e.deptno = d.deptno ORDER BY empno)
      INTO outer_cursor FROM drv_dept d WHERE deptno = 20;
    LOOP
      FETCH outer_cursor INTO name, inner_cursor;
      EXIT WHEN outer_cursor%NOTFOUND;
      FETCH inner_cursor INTO result;
      RAISE NOTICE '%: %', name, result;
      CLOSE inner_cursor;
    END LOOP;
    CLOSE outer_cursor;
    lim := 3000;
  END LOOP;
END;
/
-- a client gets the names of the cursors
BEGIN;
CREATE TEMPORARY TABLE drv_names (n NUMBER);
SELECT count(*) AS cursors FROM pg_cursors;
SELECT deptno, CURSOR(WITH q AS (SELECT * FROM drv_emp) SELECT count(*) FROM q
                       WHERE q.deptno = d.deptno) IS NOT NULL AS ok
  FROM drv_dept d ORDER BY deptno FETCH FIRST 2 ROWS ONLY;
-- only for the rows that are returned
SELECT count(*) AS cursors FROM pg_cursors;
ROLLBACK;
SELECT count(*) AS cursors FROM pg_cursors;
-- an argument of a function
CREATE FUNCTION drv_total (c SYS_REFCURSOR) RETURN NUMBER IS
  name VARCHAR2(20);
  pay NUMBER;
  total NUMBER := 0;
BEGIN
  LOOP
    FETCH c INTO name, pay;
    EXIT WHEN c%NOTFOUND;
    total := total + pay;
  END LOOP;
  CLOSE c;
  RETURN total;
END;
/
SELECT dname, drv_total(CURSOR(SELECT ename, sal FROM drv_emp e WHERE e.deptno = d.deptno)) AS total
  FROM drv_dept d ORDER BY deptno;
SELECT dname FROM drv_dept d
 WHERE drv_total(c => CURSOR(SELECT ename, sal FROM drv_emp e WHERE e.deptno = d.deptno)) > 5000;
CREATE TABLE drv_totals AS SELECT deptno, drv_total(CURSOR(SELECT ename, sal FROM drv_emp e
  WHERE e.deptno = d.deptno)) AS total FROM drv_dept d;
SELECT * FROM drv_totals ORDER BY deptno;
DROP TABLE drv_totals;
SELECT pg_typeof(CURSOR(SELECT 1 FROM dual)) AS type FROM dual;
-- parameters of the client
SELECT drv_total(CURSOR(SELECT ename, sal FROM drv_emp WHERE deptno = $1 AND ename <> $2)) AS total
  FROM dual WHERE $1 = 20 \bind 20 'SMITH' \g
DECLARE
  t NUMBER;
BEGIN
  t := drv_total(CURSOR(SELECT ename, sal FROM drv_emp));
  RAISE NOTICE '%', t;
END;
/
EXPLAIN (VERBOSE, COSTS OFF)
SELECT dname, CURSOR(SELECT ename FROM drv_emp e WHERE e.deptno = d.deptno) AS emps
  FROM drv_dept d ORDER BY deptno;
-- a plan that is kept follows changes of the tables in the cursor
CREATE FUNCTION drv_open RETURN SYS_REFCURSOR IS
  c SYS_REFCURSOR;
BEGIN
  SELECT CURSOR(SELECT * FROM drv_change) INTO c FROM dual;
  RETURN c;
END;
/
CREATE TABLE drv_change (a NUMBER);
INSERT INTO drv_change VALUES (1);
DECLARE
  c SYS_REFCURSOR := drv_open();
  a NUMBER;
BEGIN
  FETCH c INTO a;
  RAISE NOTICE '%', a;
  CLOSE c;
END;
/
DROP TABLE drv_change;
CREATE TABLE drv_change (b VARCHAR2(5), c NUMBER);
INSERT INTO drv_change VALUES ('x', 2);
DECLARE
  c SYS_REFCURSOR := drv_open();
  a VARCHAR2(5);
  b NUMBER;
BEGIN
  FETCH c INTO a, b;
  RAISE NOTICE '% %', a, b;
  CLOSE c;
END;
/
DROP FUNCTION drv_open;
DROP TABLE drv_change;
-- the query is locked and checked for each row, also after the locks are gone
CREATE TABLE drv_part (a NUMBER, b NUMBER) PARTITION BY LIST (b)
  (PARTITION p1 VALUES (1), PARTITION p2 VALUES (2));
INSERT INTO drv_part VALUES (1, 1);
INSERT INTO drv_part VALUES (2, 2);
CREATE VIEW drv_part_v AS SELECT a, b FROM drv_part;
CREATE FUNCTION drv_first (c SYS_REFCURSOR) RETURN NUMBER IS
  a NUMBER;
BEGIN
  FETCH c INTO a;
  CLOSE c;
  RETURN a;
END;
/
CREATE PROCEDURE drv_undo (fail NUMBER) IS
  r NUMBER;
BEGIN
  r := drv_first(CURSOR(SELECT sum(a) FROM drv_part_v));
  RAISE NOTICE '%', r;
  IF fail = 1 THEN
    RAISE EXCEPTION 'undo';
  END IF;
END;
/
BEGIN;
SAVEPOINT s;
CALL drv_undo(1);
ROLLBACK TO s;
CALL drv_undo(0);
COMMIT;
DECLARE
  r NUMBER;
BEGIN
  FOR i IN 0 .. 3 LOOP
    BEGIN
      r := drv_first(CURSOR(SELECT sum(a) + i FROM drv_part_v));
      RAISE NOTICE '%', r;
      IF MOD(i, 2) = 0 THEN
        RAISE EXCEPTION 'undo';
      END IF;
    EXCEPTION
      WHEN OTHERS THEN
        RAISE NOTICE 'undone';
    END;
  END LOOP;
END;
/
BEGIN;
DECLARE drv_c CURSOR FOR
  SELECT deptno, drv_first(CURSOR(SELECT a + d.deptno FROM drv_part_v WHERE b = d.loc)) AS a
    FROM drv_dept d ORDER BY deptno;
SAVEPOINT s;
FETCH drv_c;
ROLLBACK TO s;
FETCH drv_c;
ROLLBACK;
-- its tables can't be changed before all rows are read
BEGIN;
DECLARE drv_c CURSOR FOR
  SELECT deptno, drv_first(CURSOR(SELECT a FROM drv_part WHERE b = d.loc)) AS a
    FROM drv_dept d ORDER BY deptno;
ALTER TABLE drv_part DROP COLUMN a CASCADE;
ROLLBACK;
-- row-level security follows the role within a transaction
CREATE ROLE regress_drv1;
CREATE ROLE regress_drv2;
CREATE TABLE drv_rls (a NUMBER, owner NAME);
INSERT INTO drv_rls VALUES (1, 'regress_drv1');
INSERT INTO drv_rls VALUES (2, 'regress_drv2');
ALTER TABLE drv_rls ENABLE ROW LEVEL SECURITY;
CREATE POLICY drv_policy ON drv_rls USING (owner = current_user);
GRANT SELECT ON drv_rls TO regress_drv1, regress_drv2;
CREATE PROCEDURE drv_show AUTHID CURRENT_USER IS
  r NUMBER;
BEGIN
  r := drv_first(CURSOR(SELECT sum(a) FROM drv_rls));
  RAISE NOTICE '%', r;
END;
/
GRANT EXECUTE ON PROCEDURE drv_show TO regress_drv1, regress_drv2;
GRANT EXECUTE ON FUNCTION drv_first TO regress_drv1, regress_drv2;
GRANT SELECT ON drv_dept TO regress_drv1, regress_drv2;
BEGIN;
CALL drv_show();
SET LOCAL ROLE regress_drv1;
CALL drv_show();
DECLARE drv_c CURSOR FOR
  SELECT deptno, drv_first(CURSOR(SELECT sum(a) FROM drv_rls)) AS a FROM drv_dept ORDER BY deptno;
FETCH drv_c;
SET LOCAL ROLE regress_drv2;
CALL drv_show();
FETCH drv_c;
COMMIT;
DROP PROCEDURE drv_show;
DROP TABLE drv_rls;
REVOKE SELECT ON drv_dept FROM regress_drv1, regress_drv2;
REVOKE EXECUTE ON FUNCTION drv_first FROM regress_drv1, regress_drv2;
DROP ROLE regress_drv1;
DROP ROLE regress_drv2;
DROP PROCEDURE drv_undo;
DROP FUNCTION drv_first;
DROP VIEW drv_part_v;
DROP TABLE drv_part;
-- CURSOR is no reserved word
CREATE FUNCTION cursor (a NUMBER) RETURN NUMBER IS
BEGIN
  RETURN a + 1;
END;
/
SELECT cursor(1), cursor /* comment */ ((2)), 3 cursor FROM dual cursor;
DROP FUNCTION cursor;
-- where Oracle doesn't allow it
SELECT * FROM (SELECT CURSOR(SELECT 1 FROM dual) c FROM dual) x;
SELECT 1 FROM dual WHERE CURSOR(SELECT 1 FROM dual) IS NULL;
SELECT CURSOR(SELECT 1 FROM dual) FROM dual UNION ALL SELECT NULL FROM dual;
INSERT INTO drv_dept (dname) SELECT CURSOR(SELECT 1 FROM dual) FROM dual;
CREATE TABLE drv_x AS SELECT CURSOR(SELECT 1 FROM dual) c FROM dual;
CREATE VIEW drv_x AS SELECT CURSOR(SELECT 1 FROM dual) c FROM dual;
CREATE VIEW drv_x AS SELECT drv_total(CURSOR(SELECT ename, sal FROM drv_emp)) c FROM dual;
-- what the query can't use
SELECT deptno, CURSOR(SELECT sum(x.sal) FROM drv_dept d WHERE d.deptno = x.deptno)
  FROM drv_emp x GROUP BY deptno;
WITH w AS (SELECT * FROM drv_emp) SELECT CURSOR(SELECT * FROM w) FROM dual;
-- privileges are those of the user who opens the cursor
CREATE ROLE regress_drv;
SET ROLE regress_drv;
SELECT CURSOR(SELECT 1 FROM public.drv_emp) FROM dual;
RESET ROLE;
DROP ROLE regress_drv;

DROP FUNCTION drv_total;
DROP TABLE drv_emp;
DROP TABLE drv_dept;
