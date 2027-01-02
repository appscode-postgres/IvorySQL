--
-- A pipelined function that raises NO_DATA_FOUND ends, as if it had no more rows
--
CREATE TYPE pe_num IS TABLE OF NUMBER;
/
CREATE TABLE pe_tab (a NUMBER, b VARCHAR2(20));
INSERT INTO pe_tab VALUES (1, 'one'), (2, 'two');
CREATE TABLE pe_log (line VARCHAR2(40));
CREATE PROCEDURE pe_find(n NUMBER) IS
  s VARCHAR2(20);
BEGIN
  SELECT b INTO s FROM pe_tab WHERE a = n;
END;
/
CREATE FUNCTION pe_rows(how VARCHAR2) RETURN pe_num PIPELINED IS
  TYPE names IS TABLE OF NUMBER INDEX BY VARCHAR2(10);
  own EXCEPTION;
  PRAGMA EXCEPTION_INIT(own, 100);
  other EXCEPTION;
  n NUMBER;
  m names;
BEGIN
  PIPE ROW(1);
  INSERT INTO pe_log VALUES (how);
  PIPE ROW(2);
  CASE how
    WHEN 'into' THEN SELECT a INTO n FROM pe_tab WHERE a < 0;
    WHEN 'dynamic' THEN EXECUTE IMMEDIATE 'SELECT a FROM pe_tab WHERE a < 0' INTO n;
    WHEN 'procedure' THEN pe_find(7);
    WHEN 'element' THEN n := m('x');
    WHEN 'raise' THEN RAISE NO_DATA_FOUND;
    WHEN 'own' THEN RAISE own;
    WHEN 'handler' THEN
      BEGIN n := 1 / 0; EXCEPTION WHEN ZERO_DIVIDE THEN pe_find(7); END;
    WHEN 'handled' THEN
      BEGIN pe_find(7); EXCEPTION WHEN NO_DATA_FOUND THEN PIPE ROW(SQLCODE); END;
    WHEN 'others' THEN
      BEGIN pe_find(7); EXCEPTION WHEN OTHERS THEN PIPE ROW(-SQLCODE); END;
    WHEN 'other' THEN RAISE other;
    WHEN 'zero' THEN n := 1 / 0;
    WHEN 'many' THEN SELECT a INTO n FROM pe_tab;
    ELSE NULL;
  END CASE;
  PIPE ROW(3);
END;
/
SELECT * FROM TABLE(pe_rows('no error'));
SELECT * FROM TABLE(pe_rows('into'));
SELECT * FROM TABLE(pe_rows('dynamic'));
SELECT * FROM TABLE(pe_rows('procedure'));
SELECT * FROM TABLE(pe_rows('element'));
SELECT * FROM TABLE(pe_rows('raise'));
SELECT * FROM TABLE(pe_rows('own'));
SELECT * FROM TABLE(pe_rows('handler'));
SELECT * FROM TABLE(pe_rows('handled'));
SELECT * FROM TABLE(pe_rows('others'));
-- what was done before the exception stays
SELECT line FROM pe_log ORDER BY line;
-- all other errors
SELECT * FROM TABLE(pe_rows('other'));
SELECT * FROM TABLE(pe_rows('zero'));
SELECT * FROM TABLE(pe_rows('many'));

-- as an expression, for several rows, and with fewer rows than there are
SELECT pe_rows('into') AS r FROM dual;
SELECT t.a, r.column_value AS r FROM pe_tab t, TABLE(pe_rows(CASE t.a WHEN 1 THEN 'into' ELSE '' END)) r ORDER BY 1, 2;
SELECT * FROM TABLE(pe_rows('into')) WHERE ROWNUM <= 1;

-- no rows, and an exception in a declaration
CREATE FUNCTION pe_none RETURN pe_num PIPELINED IS BEGIN pe_find(7); PIPE ROW(1); END;
/
SELECT COUNT(*) FROM TABLE(pe_none());
SELECT pe_none() AS r FROM dual;
CREATE FUNCTION pe_fail RETURN NUMBER IS BEGIN pe_find(7); RETURN 1; END;
/
CREATE FUNCTION pe_declare RETURN pe_num PIPELINED IS n NUMBER := pe_fail(); BEGIN PIPE ROW(n); END;
/
SELECT COUNT(*) FROM TABLE(pe_declare());

-- in packages and routines
CREATE PACKAGE pe_pkg IS
  TYPE r IS RECORD (a NUMBER, b VARCHAR2(20));
  TYPE t IS TABLE OF r;
  FUNCTION f(n NUMBER) RETURN t PIPELINED;
END;
/
CREATE PACKAGE BODY pe_pkg IS
  FUNCTION f(n NUMBER) RETURN t PIPELINED IS
    x r;
  BEGIN
    LOOP
      SELECT a, b INTO x FROM pe_tab WHERE a = n + NVL(x.a, 0);
      PIPE ROW(x);
    END LOOP;
  END;
END;
/
SELECT * FROM TABLE(pe_pkg.f(1));
DECLARE
  n NUMBER;
  v pe_num;
  s VARCHAR2(20);
  cur SYS_REFCURSOR;
BEGIN
  SELECT SUM(column_value) INTO n FROM TABLE(pe_rows('into'));
  RAISE NOTICE 'sum %, code %', n, SQLCODE;
  SELECT pe_rows('into') INTO v FROM dual;
  RAISE NOTICE 'count %', v.COUNT;
  EXECUTE IMMEDIATE 'SELECT pe_rows(:1) FROM dual' INTO v USING 'raise';
  RAISE NOTICE 'dynamic count %', v.COUNT;
  n := 0;
  FOR r IN (SELECT column_value AS c FROM TABLE(pe_rows('into'))) LOOP n := n + r.c; END LOOP;
  OPEN cur FOR SELECT column_value FROM TABLE(pe_rows('procedure'));
  LOOP FETCH cur INTO s; EXIT WHEN cur%NOTFOUND; n := n * 10 + s; END LOOP;
  CLOSE cur;
  RAISE NOTICE 'loops %', n;
  -- the exception of this block is its own
  SELECT b INTO s FROM pe_tab WHERE a = 9;
EXCEPTION
  WHEN NO_DATA_FOUND THEN RAISE NOTICE 'not found';
END;
/

-- without a query, PL/iSQL gets the exception
CREATE FUNCTION pe_count(c pe_num) RETURN NUMBER IS BEGIN RETURN c.COUNT; END;
/
CREATE PROCEDURE pe_put(c pe_num) IS BEGIN RAISE NOTICE 'count %', c.COUNT; END;
/
DECLARE
  v pe_num := pe_num(7);
BEGIN
  BEGIN v := pe_rows('into'); EXCEPTION WHEN NO_DATA_FOUND THEN RAISE NOTICE 'assignment, count %', v.COUNT; END;
  BEGIN
    IF pe_count(pe_rows('into')) > 0 THEN NULL; END IF;
  EXCEPTION WHEN NO_DATA_FOUND THEN RAISE NOTICE 'argument of a function';
  END;
  BEGIN pe_put(pe_rows('into')); EXCEPTION WHEN NO_DATA_FOUND THEN RAISE NOTICE 'argument of a procedure'; END;
  v := pe_rows('handled');
  RAISE NOTICE 'count %', v.COUNT;
  v := pe_rows('into');
END;
/
-- the same with an autonomous transaction
CREATE FUNCTION pe_auto RETURN pe_num PIPELINED IS
  PRAGMA AUTONOMOUS_TRANSACTION;
  v pe_num;
BEGIN
  PIPE ROW(1);
  SELECT pe_rows('into') INTO v FROM dual;
  PIPE ROW(v.COUNT);
  v := pe_rows('into');
  PIPE ROW(3);
END;
/
SELECT * FROM TABLE(pe_auto());
DECLARE v pe_num; BEGIN v := pe_auto(); END;
/
-- it can end its transaction between the rows, also if NO_DATA_FOUND follows
CREATE TABLE pe_writelog (id NUMBER, t VARCHAR2(20));
CREATE FUNCTION pe_writes (what VARCHAR2) RETURN pe_num PIPELINED IS
  PRAGMA AUTONOMOUS_TRANSACTION;
  n NUMBER;
BEGIN
  INSERT INTO pe_writelog VALUES (1, what);
  IF what = 'open' THEN
    RETURN;
  END IF;
  COMMIT;
  PIPE ROW (1);
  IF what = 'commit' THEN
    INSERT INTO pe_writelog VALUES (2, what);
    COMMIT;
  ELSIF what = 'rollback' THEN
    INSERT INTO pe_writelog VALUES (3, what);
    ROLLBACK;
  ELSIF what = 'savepoint' THEN
    INSERT INTO pe_writelog VALUES (4, what);
    SAVEPOINT s;
    INSERT INTO pe_writelog VALUES (5, what);
    ROLLBACK TO s;
    COMMIT;
  ELSIF what = 'no data' THEN
    SELECT 1 INTO n FROM dual WHERE 1 = 0;
  ELSIF what = 'no data, open' THEN
    INSERT INTO pe_writelog VALUES (6, what);
    SAVEPOINT s;
    INSERT INTO pe_writelog VALUES (7, what);
    SELECT 1 INTO n FROM dual WHERE 1 = 0;
  ELSIF what = 'error' THEN
    INSERT INTO pe_writelog VALUES (8, what);
    n := 1 / 0;
  END IF;
  PIPE ROW (2);
  RETURN;
END;
/
SELECT * FROM TABLE(pe_writes('commit'));
SELECT * FROM TABLE(pe_writes('rollback'));
SELECT * FROM TABLE(pe_writes('savepoint'));
SELECT * FROM TABLE(pe_writes('no data'));
-- an exception that leaves it rolls back what was not committed
SELECT * FROM TABLE(pe_writes('no data, open'));
SELECT * FROM TABLE(pe_writes('error'));
SELECT * FROM TABLE(pe_writes('open'));
SELECT * FROM pe_writelog ORDER BY t, id;
DELETE FROM pe_writelog;
-- what it has committed doesn't depend on the query
BEGIN;
INSERT INTO pe_writelog VALUES (9, 'caller');
SELECT a.COLUMN_VALUE AS a, b.COLUMN_VALUE AS b FROM TABLE(pe_writes('commit')) a, TABLE(pe_writes('no data')) b;
ROLLBACK;
SELECT * FROM pe_writelog ORDER BY t, id;
DROP FUNCTION pe_writes;
DROP TABLE pe_writelog;
-- a query calls a function, and that the pipelined one
CREATE FUNCTION pe_nested RETURN NUMBER IS v pe_num; BEGIN v := pe_rows('into'); RETURN v.COUNT; END;
/
SELECT pe_nested() FROM dual;

-- other functions, also with sets
SELECT pe_fail() FROM dual;
CREATE FUNCTION pe_set() RETURNS SETOF int LANGUAGE plisql AS $$
BEGIN RETURN NEXT 1; pe_find(7); END $$;
/
SELECT * FROM pe_set();

-- to find the place
SET client_min_messages = debug1;
SELECT * FROM TABLE(pe_rows('procedure'));
RESET client_min_messages;

DROP PACKAGE pe_pkg;
DROP FUNCTION pe_auto, pe_nested, pe_count, pe_rows, pe_none, pe_declare, pe_fail, pe_set;
DROP PROCEDURE pe_put, pe_find;
DROP TABLE pe_tab, pe_log;
DROP TYPE pe_num;
