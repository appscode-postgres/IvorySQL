--
-- Variables with the same name as a column: in SQL statements the column is
-- meant, as in Oracle.
--
CREATE SCHEMA plisql_vconf;
SET search_path = plisql_vconf, public;
CREATE TABLE t (id int, v varchar2(20), i int, n int);
INSERT INTO t VALUES (1, 'a', 3, 10), (2, 'b', 2, 20), (3, 'c', 1, 30);
CREATE TABLE emp (name varchar2(20));
INSERT INTO emp VALUES ('x'), ('y');

-- the targets of INTO are variables
DECLARE v varchar2(9) := 'old'; id int; TYPE l IS TABLE OF int; n l;
BEGIN
  UPDATE t SET v = 'z' WHERE id = 99 RETURNING v INTO v; RAISE NOTICE '%', v;
  UPDATE t SET v = 'z' WHERE id = 3 RETURNING v INTO v; RAISE NOTICE '%', v;
  SELECT id, v INTO id, v FROM t WHERE id = 2; RAISE NOTICE '% %', id, v;
  INSERT INTO t (id, v) VALUES (id + 5, v) RETURNING id INTO id; RAISE NOTICE '%', id;
  DELETE FROM t WHERE id = 7 RETURNING v INTO v; RAISE NOTICE '% %', v, sql%rowcount;
  SELECT n BULK COLLECT INTO n FROM t WHERE id > 1 ORDER BY id; RAISE NOTICE '%', n;
  DELETE FROM emp WHERE name = v RETURNING name INTO v; RAISE NOTICE '%', sql%rowcount;
END;
/

-- a qualified name is the variable, unless there is such a table
<<blk>>
DECLARE id int := 2; c int; t t%ROWTYPE;
BEGIN
  SELECT count(*) INTO c FROM t WHERE id = id; RAISE NOTICE '%', c;
  SELECT count(*) INTO c FROM t WHERE id = blk.id; RAISE NOTICE '%', c;
  t.id := 1;
  SELECT count(*) INTO c FROM t WHERE id = t.id; RAISE NOTICE '%', c;
  SELECT count(*) INTO c FROM t x WHERE id = t.id; RAISE NOTICE '%', c;
  SELECT count(*) INTO c FROM t WHERE id = blk.t.id; RAISE NOTICE '%', c;
  UPDATE t x SET n = id, v = blk.id WHERE id = 3; SELECT * INTO t FROM t WHERE id = 3;
  RAISE NOTICE '%', t;
  FOR emp IN (SELECT * FROM emp ORDER BY 1) LOOP
    UPDATE emp SET name = emp.name || '!' WHERE emp.name = emp.name AND name = 'x';
  END LOOP;
END;
/
SELECT * FROM emp ORDER BY name;
UPDATE emp SET name = 'x' WHERE name <> 'y';
CREATE FUNCTION f(id int, n int DEFAULT 0) RETURN int IS c int;
BEGIN SELECT sum(n) + max(f.n) INTO c FROM t WHERE id >= f.id; RETURN c; END;
/
SELECT f(2), f(3, 1) FROM dual;

-- Oracle has no whole-row references or system columns like xmin.
DECLARE emp varchar2(9) := 'x'; xmin int := 2; ctid int := 3; c int;
BEGIN
  SELECT count(*) INTO c FROM emp WHERE name = emp; RAISE NOTICE '%', c;
  SELECT count(*) INTO c FROM emp e WHERE e.name = emp; RAISE NOTICE '%', c;
  SELECT count(*) INTO c FROM t WHERE id >= xmin AND id <= ctid; RAISE NOTICE '%', c;
END;
/
-- a column is also preferred where it is an error
DECLARE id int := 2; c int;
BEGIN
  SELECT count(*) INTO c FROM (SELECT * FROM t ORDER BY id FETCH FIRST id ROWS ONLY); RAISE NOTICE '%', c;
END;
/
DECLARE m int := 2; c int;
BEGIN
  SELECT count(*) INTO c FROM (SELECT * FROM t ORDER BY id OFFSET 1 ROWS FETCH FIRST m ROWS ONLY); RAISE NOTICE '%', c;
END;
/

-- a subscript is a variable
DECLARE TYPE l IS TABLE OF int; a l := l(1, 2, 3); b l := l(100, 200, 300); i int := 2; c int; id int;
BEGIN
  SELECT count(*), min(id) INTO c, id FROM t WHERE id = a(i); RAISE NOTICE '% %', c, id;
  SELECT count(*) INTO c FROM t WHERE id = a(i) AND i = 2 AND a.next(i) = 3; RAISE NOTICE '%', c;
  FORALL i IN 1 .. 3 UPDATE t SET n = b(i) WHERE id = a(i) AND i = i;
  FOR r IN (SELECT * FROM t ORDER BY id) LOOP RAISE NOTICE '%', r; END LOOP;
END;
/

-- cursors and loops
DECLARE
  id int := 1; n int := 300;
  CURSOR c(n int) IS SELECT id, v FROM t WHERE id = id AND n = c.n;
  CURSOR d(n int) IS SELECT id FROM t WHERE n = n ORDER BY id;
  rc SYS_REFCURSOR;
BEGIN
  FOR r IN c(300) LOOP RAISE NOTICE '%', r; END LOOP;
  FOR r IN d(1) LOOP RAISE NOTICE '%', r; END LOOP;
  OPEN rc FOR SELECT id, n FROM t WHERE n = n ORDER BY id DESC; FETCH rc INTO id, n; CLOSE rc;
  RAISE NOTICE '% %', id, n;
  -- inner and outer queries, and names of the select list
  SELECT count(*) INTO n FROM t WHERE EXISTS (SELECT 1 FROM dual WHERE n = 200);
  RAISE NOTICE '%', n;
  FOR r IN (SELECT id, -id AS n FROM t ORDER BY n) LOOP RAISE NOTICE '%', r; END LOOP;
  MERGE INTO t USING (SELECT 1 AS id, 'm' AS v FROM dual) s ON (t.id = s.id)
    WHEN MATCHED THEN UPDATE SET n = n + 1, v = s.v;
  SELECT n INTO n FROM t WHERE t.id = 1; RAISE NOTICE '%', n;
  -- a value of an expression without a table
  n := id; SELECT id INTO n FROM dual; RAISE NOTICE '% %', id, n;
END;
/

-- packages, nested subprograms and triggers
CREATE PACKAGE p IS
  id int := 2; n int := 7;
  FUNCTION cnt(v varchar2) RETURN varchar2;
END;
/
CREATE PACKAGE BODY p IS
  i int := 1;
  FUNCTION cnt(v varchar2) RETURN varchar2 IS
    a int; b int; c int;
    PROCEDURE nested(n int) IS
      i int := 2;
    BEGIN
      SELECT count(*) INTO a FROM t WHERE id = id AND i = i AND v = v AND n = n;
      SELECT count(*) INTO b FROM t WHERE id = p.id AND i = nested.i;
      SELECT count(*) INTO c FROM t WHERE v = cnt.v AND n = nested.n;
    END;
  BEGIN
    nested(301 - 200);
    RETURN a || ' ' || b || ' ' || c;
  END;
END;
/
SELECT p.cnt('m') FROM dual;
CREATE TABLE log (id int, n int);
CREATE TRIGGER trg AFTER UPDATE ON t FOR EACH ROW
DECLARE id int := :new.id; n int;
BEGIN
  SELECT count(*) INTO n FROM log WHERE id = id; INSERT INTO log VALUES (id, n);
END;
/
UPDATE t SET n = 0; SELECT * FROM log ORDER BY id;

-- to find such names
SET plisql.variable_conflict = error;
DECLARE id int := 2; c int; BEGIN SELECT count(*) INTO c FROM t WHERE id = id; END;
/
CREATE OR REPLACE PACKAGE BODY p IS
  FUNCTION cnt(v varchar2) RETURN varchar2 IS a int;
  BEGIN SELECT count(*) INTO a FROM t WHERE v = v; RETURN a; END;
END;
/
SELECT p.cnt('m') FROM dual;
RESET plisql.variable_conflict;
CREATE OR REPLACE PACKAGE BODY p IS
  #variable_conflict error
  FUNCTION cnt(v varchar2) RETURN varchar2 IS a int;
  BEGIN SELECT count(*) INTO a FROM t WHERE v = v; RETURN a; END;
END;
/
SELECT p.cnt('m') FROM dual;
CREATE OR REPLACE PACKAGE BODY p IS
  FUNCTION cnt(v varchar2) RETURN varchar2 IS a int;
  BEGIN SELECT count(*) INTO a FROM t WHERE v = v; RETURN a; END;
END;
/
SELECT p.cnt('m') FROM dual;
CREATE FUNCTION g RETURN int IS
  #variable_conflict error
  id int := 1; c int;
  PROCEDURE nested IS BEGIN SELECT count(*) INTO c FROM t WHERE id = id; END;
BEGIN nested; RETURN c; END;
/
SELECT g() FROM dual;
CREATE OR REPLACE FUNCTION g RETURN int IS
  #variable_conflict use_variable
  id int := 1; c int;
BEGIN SELECT count(*) INTO c FROM t WHERE t.id = id; RETURN c; END;
/
SELECT g() FROM dual;
CREATE FUNCTION h RETURN int SET plisql.variable_conflict = error IS
  id int := 1; c int;
BEGIN SELECT count(*) INTO c FROM t WHERE id = id; RETURN c; END;
/
SELECT h() FROM dual;

-- Only the privileges of what is meant are needed.
CREATE USER vconf_joe;
GRANT USAGE ON SCHEMA plisql_vconf TO vconf_joe;
CREATE TABLE two (name varchar2(9), secret int);
GRANT SELECT (name) ON two TO vconf_joe;
SET ROLE vconf_joe;
DECLARE two varchar2(9) := 'x'; secret int; c int;
BEGIN
  SELECT count(*) INTO c FROM two WHERE name = two; RAISE NOTICE '%', c;
  SELECT count(*) INTO c FROM two WHERE secret IS NULL;
END;
/
RESET ROLE;
SET client_min_messages = warning;
DROP SCHEMA plisql_vconf CASCADE;
DROP USER vconf_joe;
