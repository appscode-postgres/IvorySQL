--
-- Oracle-style triggers: CREATE TRIGGER with an inline PL/iSQL body
--
\set VERBOSITY terse
CREATE SCHEMA trg;
SET search_path = trg;

CREATE TABLE emp (id int PRIMARY KEY, name varchar2(20), salary number(8,2),
  changed_by varchar2(30));
CREATE TABLE emp_log (seq serial, msg varchar2(100));
CREATE FUNCTION show_log() RETURN SETOF varchar2 LANGUAGE sql AS
$$ WITH d AS (DELETE FROM trg.emp_log RETURNING seq, msg)
   SELECT msg FROM d ORDER BY seq $$;
/

-- The event predicates, :NEW and :OLD, and no RETURN
CREATE OR REPLACE TRIGGER emp_biud
BEFORE INSERT OR UPDATE OF salary, name OR DELETE ON emp
FOR EACH ROW
DECLARE
  v varchar2(100) := nvl(:OLD.name, 'none');
BEGIN
  IF INSERTING THEN
    :NEW.salary := :new.salary + 0.5;
    v := v || ' -> ' || :NEW.name;
  ELSIF UPDATING('SALARY') THEN
    v := v || ': ' || :OLD.salary || ' -> ' || :NEW.salary;
  ELSIF UPDATING THEN
    v := v || ' renamed to ' || :NEW.name;
  ELSIF DELETING THEN
    v := v || ' deleted, new id ' || nvl(to_char(:NEW.id), 'is null');
  END IF;
  INSERT INTO emp_log (msg) VALUES (v || ' (' || nvl(:NEW.id, :OLD.id) || ')');
END emp_biud;
/
INSERT INTO emp VALUES (1, 'smith', 100, NULL), (2, 'jones', 200, NULL) RETURNING *;
UPDATE emp SET salary = salary * 2 WHERE id = 1 RETURNING *;
UPDATE emp SET name = 'JONES' WHERE id = 2;
UPDATE emp SET changed_by = 'x';	-- not one of its columns
DELETE FROM emp WHERE id = 2;
SELECT * FROM show_log();
MERGE INTO emp e USING (SELECT 1 AS id FROM dual UNION ALL SELECT 3 FROM dual) s ON (e.id = s.id)
  WHEN MATCHED THEN UPDATE SET salary = 1
  WHEN NOT MATCHED THEN INSERT (id, name) VALUES (s.id, 'new');
SELECT * FROM show_log();
SELECT * FROM emp ORDER BY id;

-- The argument of UPDATING is an expression, and its case does not matter
CREATE OR REPLACE TRIGGER emp_biud BEFORE UPDATE ON emp FOR EACH ROW
DECLARE
  c varchar2(10) := 'name';
BEGIN
  RAISE NOTICE '% % % %', UPDATING(c), updating('SaL' || 'ary'),
    UPDATING('no_such_column'), UPDATING AND NOT INSERTING AND NOT DELETING;
END;
/
UPDATE emp SET name = 'a', changed_by = 'b' WHERE id = 1;
UPDATE emp SET salary = 7 WHERE id = 1;
DROP TRIGGER emp_biud;
TRUNCATE emp;

-- :NEW and :OLD in SQL statements, nested blocks, subprograms, exception
-- handlers and dynamic SQL
CREATE TRIGGER emp_nested BEFORE INSERT OR UPDATE OR DELETE ON emp FOR EACH ROW
<<main>>
DECLARE
  n int;
  PROCEDURE raise_it(p IN OUT number, pct number) IS
  BEGIN
    p := p * (1 + pct / 100);
  END;
  PROCEDURE rename_it IS
    old_name varchar2(20) := :NEW.name;
  BEGIN
    IF NOT DELETING AND NOT UPDATING('id') THEN
      :NEW.name := old_name || '/' || nvl(:OLD.name, '-');
    END IF;
  END;
BEGIN
  rename_it();
  IF DELETING THEN
    RETURN;
  END IF;
  raise_it(:NEW.salary, 10);
  <<blk>>
  DECLARE
    n number := :NEW.salary;
  BEGIN
    SELECT count(*), max(salary) + :NEW.salary INTO main.n, :NEW.salary
      FROM emp WHERE id <> :NEW.id;
    :NEW.salary := nvl(:NEW.salary, blk.n);
    n := 1 / (:NEW.id - 13);
  EXCEPTION
    WHEN division_by_zero THEN
      :NEW.name := 'unlucky ' || :NEW.id;
  END blk;
  UPDATE emp_log SET msg = :NEW.name WHERE msg = :OLD.name RETURNING msg INTO :NEW.changed_by;
  EXECUTE IMMEDIATE 'INSERT INTO emp_log (msg) VALUES (:1 || :new)' USING :NEW.name, main.n;
  FOR i IN 1 .. :NEW.id - 13 LOOP
    :NEW.salary := :NEW.salary + 1000;
  END LOOP;
END;
/
INSERT INTO emp VALUES (12, 'k', 100, NULL), (13, 'l', 100, NULL), (15, 'm', 100, NULL);
SELECT * FROM emp ORDER BY id;
UPDATE emp SET salary = 100 WHERE id = 12;
UPDATE emp SET id = 11 WHERE id = 12;
DELETE FROM emp WHERE id = 15;
SELECT * FROM emp ORDER BY id;
SELECT * FROM show_log();
DROP TRIGGER emp_nested;
TRUNCATE emp;

-- RETURN, exceptions, and errors that abort the statement
CREATE TRIGGER emp_ret BEFORE INSERT ON emp FOR EACH ROW
BEGIN
  IF :NEW.id = 1 THEN
    RETURN;
  ELSIF :NEW.id = 2 THEN
    RAISE no_data_found;
  ELSIF :NEW.salary < 0 THEN
    RAISE_APPLICATION_ERROR(-20100, 'salary of ' || :NEW.name || ' is negative');
  END IF;
  :NEW.name := 'fell through';
EXCEPTION
  WHEN no_data_found THEN
    :NEW.name := 'handled';
END;
/
INSERT INTO emp VALUES (1, 'a', 1, NULL), (2, 'b', 1, NULL), (3, 'c', 1, NULL);
INSERT INTO emp VALUES (4, 'd', 1, NULL), (5, 'e', -1, NULL);
BEGIN
  INSERT INTO emp VALUES (5, 'e', -1, NULL);
EXCEPTION WHEN OTHERS THEN
  RAISE NOTICE '% %', sqlcode, sqlerrm;
END;
/
SELECT * FROM emp ORDER BY id;
DROP TRIGGER emp_ret;
TRUNCATE emp;

-- REFERENCING and WHEN.  OLD is null for INSERT, and NEW for DELETE.
CREATE TRIGGER emp_ref AFTER INSERT OR UPDATE OR DELETE ON emp
REFERENCING NEW AS n OLD o FOR EACH ROW
WHEN (n.salary > 10 OR o.salary > 10 AND n.id IS NULL)
BEGIN
  INSERT INTO emp_log (msg) VALUES (nvl(:o.salary, 0) || '=>' || nvl(:N.salary, 0));
END;
/
INSERT INTO emp VALUES (1, 'a', 10, NULL), (2, 'b', 20, NULL);
UPDATE emp SET salary = salary - 10;
UPDATE emp SET salary = salary + 10;
DELETE FROM emp;
SELECT * FROM show_log();
SELECT pg_get_triggerdef(oid) FROM pg_trigger WHERE tgname = 'emp_ref';
SELECT pg_get_triggerdef(oid, true) FROM pg_trigger WHERE tgname = 'emp_ref';
\d emp
\sf emp_ref$trigger
SELECT event_manipulation, action_condition, action_statement, action_orientation
  FROM information_schema.triggers WHERE trigger_name = 'emp_ref' ORDER BY 1;
DROP TRIGGER emp_ref;
-- names can be quoted, and one row can take the default name of the other
CREATE TRIGGER "Ref 2" BEFORE UPDATE ON emp REFERENCING OLD AS new NEW AS "The New"
FOR EACH ROW WHEN ("The New".id = new.id)
BEGIN RAISE NOTICE '%', :NEW.salary; END "Ref 2";
/
INSERT INTO emp VALUES (1, 'a', 10, NULL);
UPDATE emp SET salary = 11;
SELECT pg_get_triggerdef(oid) FROM pg_trigger WHERE tgname = 'Ref 2';
DROP TRIGGER "Ref 2";

-- Statement triggers are the default.  They can use transition tables.
CREATE TRIGGER emp_bs BEFORE UPDATE OF name OR INSERT ON emp
BEGIN
  IF UPDATING('NAME') THEN RAISE NOTICE 'updating name'; END IF;
  IF INSERTING THEN RAISE NOTICE 'inserting'; END IF;
END;
/
CREATE TRIGGER emp_as AFTER UPDATE ON emp REFERENCING OLD TABLE AS ot NEW TABLE AS nt
DECLARE
  total number;
BEGIN
  SELECT sum(nt.salary - ot.salary) INTO total FROM ot, nt WHERE ot.id = nt.id;
  RAISE NOTICE 'total raise: %', total;
END;
/
INSERT INTO emp VALUES (2, 'b', 20, NULL);
UPDATE emp SET name = upper(name), salary = salary + id;
CREATE TRIGGER emp_tr BEFORE TRUNCATE ON emp BEGIN RAISE NOTICE 'truncating'; END;
/
TRUNCATE emp;
DROP TRIGGER emp_bs;
DROP TRIGGER emp_as;
DROP TRIGGER emp_tr;

-- INSTEAD OF triggers on views always are row triggers
CREATE VIEW emp_v AS SELECT id, name, salary * 12 AS yearly FROM emp;
CREATE TRIGGER emp_v_io INSTEAD OF INSERT OR UPDATE OR DELETE ON emp_v
BEGIN
  IF INSERTING THEN
    INSERT INTO emp (id, name, salary) VALUES (:NEW.id, :NEW.name, :NEW.yearly / 12);
  ELSIF DELETING THEN
    DELETE FROM emp WHERE id = :OLD.id;
  ELSIF UPDATING('YEARLY') THEN
    UPDATE emp SET salary = :NEW.yearly / 12 WHERE id = :OLD.id;
  ELSE
    RAISE NOTICE 'ignored';
  END IF;
END;
/
INSERT INTO emp_v VALUES (1, 'a', 120), (2, 'b', 240) RETURNING *;
UPDATE emp_v SET yearly = yearly + 12 RETURNING *;
UPDATE emp_v SET name = 'x';
DELETE FROM emp_v WHERE id = 1;
SELECT * FROM emp_v;
\d emp_v
-- without the trigger, only some columns of this view can be changed
ALTER TRIGGER emp_v_io DISABLE;
INSERT INTO emp_v VALUES (3, 'c', 120);
INSERT INTO emp_v (id, name) VALUES (4, 'd');
SELECT * FROM emp_v ORDER BY id;
ALTER TRIGGER emp_v_io ENABLE;
INSERT INTO emp_v VALUES (3, 'c', 120);
SELECT * FROM emp_v ORDER BY id;
DELETE FROM emp WHERE id > 2;
-- it cannot be enabled for only some sessions, others would lose their changes
ALTER TABLE emp_v ENABLE REPLICA TRIGGER emp_v_io;
ALTER TABLE emp_v ENABLE ALWAYS TRIGGER emp_v_io;
DROP VIEW emp_v;
SELECT proname FROM pg_proc WHERE proname LIKE '%$trigger%';

-- What cannot be assigned to (ORA-04084, ORA-04085)
CREATE TRIGGER bad BEFORE UPDATE ON emp FOR EACH ROW
BEGIN
  :OLD.id := 1;
END;
/
CREATE TRIGGER bad AFTER UPDATE ON emp FOR EACH ROW
BEGIN
  SELECT 1 INTO :NEW.id FROM dual;
END;
/
CREATE TRIGGER bad BEFORE DELETE ON emp FOR EACH ROW BEGIN :NEW.id := 1; END;
/
CREATE TRIGGER bad BEFORE UPDATE ON emp FOR EACH ROW BEGIN INSERTING := true; END;
/
-- an OUT parameter is found out only at run time, and so is the event
CREATE PROCEDURE set_it(p OUT int) IS BEGIN p := 42; END;
/
CREATE TRIGGER emp_ro BEFORE INSERT OR UPDATE OR DELETE ON emp FOR EACH ROW
DECLARE
  PROCEDURE sub IS BEGIN :NEW.name := 'sub'; END;
BEGIN
  IF INSERTING THEN
    set_it(:OLD.id);
  ELSIF UPDATING('ID') THEN
    set_it(:NEW.id);
  ELSIF DELETING AND :OLD.id = 42 THEN
    sub();
  ELSE
    :NEW.name := 'x';
  END IF;
END;
/
INSERT INTO emp VALUES (3, 'c', 30, NULL);
UPDATE emp SET id = 3 WHERE id = 2 RETURNING *;
DELETE FROM emp;
UPDATE emp SET salary = 1 RETURNING *;
DROP TRIGGER emp_ro;
INSERT INTO emp VALUES (3, 'c', 30, NULL);
CREATE TRIGGER emp_ro BEFORE UPDATE OR DELETE ON emp FOR EACH ROW BEGIN :NEW.name := 'x'; END;
/
DELETE FROM emp;
-- the error number is that of Oracle
BEGIN
  DELETE FROM emp;
EXCEPTION WHEN OTHERS THEN
  RAISE NOTICE '%', sqlcode;
END;
/
DROP TRIGGER emp_ro;

-- Wrong references
CREATE TRIGGER bad BEFORE UPDATE ON emp BEGIN RAISE NOTICE '%', :NEW.id; END;
/
CREATE TRIGGER bad BEFORE UPDATE ON emp WHEN (new.id > 0) BEGIN NULL; END;
/
\set VERBOSITY default
CREATE TRIGGER bad BEFORE UPDATE ON emp FOR EACH ROW
BEGIN
  :NEW.id := :OLD.no_such_column;
END;
/
CREATE TRIGGER bad BEFORE UPDATE ON emp REFERENCING NEW AS n FOR EACH ROW
DECLARE
  x int := :NEW.id;
BEGIN
  NULL;
END;
/
CREATE TRIGGER bad BEFORE UPDATE ON emp FOR EACH ROW BEGIN set_it(:NEW); END;
/
\set VERBOSITY terse
CREATE TRIGGER bad BEFORE UPDATE ON emp REFERENCING NEW AS x OLD AS x FOR EACH ROW BEGIN NULL; END;
/
CREATE TRIGGER bad BEFORE UPDATE ON emp REFERENCING NEW AS x NEW AS y FOR EACH ROW BEGIN NULL; END;
/
CREATE TRIGGER bad BEFORE UPDATE ON emp FOR EACH ROW WHEN (new.ctid IS NULL) BEGIN NULL; END;
/
DO $$
BEGIN
  EXECUTE 'CREATE TRIGGER bad BEFORE UPDATE ON emp FOR EACH ROW WHEN (:new.id > 0) BEGIN NULL; END;';
END $$;
CREATE TRIGGER bad BEFORE UPDATE ON emp FOR EACH ROW BEGIN RETURN 1; END;
/

-- Syntax errors in the body are reported with their position
\set VERBOSITY default
CREATE TRIGGER bad BEFORE UPDATE ON emp FOR EACH ROW
BEGIN
  :NEW.id := 1 + ;
END;
/
CREATE TRIGGER bad BEFORE UPDATE ON emp FOR EACH ROW
BEGIN
  IF :NEW.id = 1 THEN
    NULL;
END;
/
CREATE TRIGGER bad BEFORE UPDATE ON emp FOR EACH ROW
BEGIN
  NULL;
END worse;
/
CREATE TRIGGER bad BEFORE UPDATE ON emp FOR EACH ROW
BEGIN
  NULL;
/
\set VERBOSITY terse
-- so nothing was created
SELECT tgname FROM pg_trigger WHERE tgrelid = 'emp'::regclass;
SELECT proname FROM pg_proc WHERE proname LIKE '%$trigger%';

-- Not supported
CREATE TRIGGER bad FOR UPDATE ON emp COMPOUND TRIGGER
  BEFORE STATEMENT IS BEGIN NULL; END BEFORE STATEMENT;
END bad;
/
CREATE TRIGGER bad AFTER LOGON ON DATABASE BEGIN NULL; END;
/
CREATE TRIGGER bad BEFORE DROP OR TRUNCATE ON SCHEMA BEGIN NULL; END;
/
CREATE TRIGGER bad AFTER UPDATE ON emp FOLLOWS other BEGIN NULL; END;
/
CREATE TRIGGER bad AFTER UPDATE ON emp CALL set_it(1);
CREATE TRIGGER bad AFTER UPDATE ON emp
DECLARE
  PRAGMA AUTONOMOUS_TRANSACTION;
BEGIN
  NULL;
END;
/

-- The form with a function still works, and ends with a semicolon
CREATE FUNCTION trigf() RETURN trigger AS
BEGIN
  NEW.name := 'function ' || TG_ARGV[0];
  RETURN NEW;
END;
/
CREATE TRIGGER t BEFORE UPDATE ON emp FOR EACH ROW EXECUTE FUNCTION trigf('x');
UPDATE emp SET id = id RETURNING *;
CREATE TRIGGER trg.t2 BEFORE UPDATE ON emp FOR EACH ROW EXECUTE FUNCTION trigf('x');
CREATE TRIGGER t2 BEFORE UPDATE ON emp FOR EACH ROW ENABLE EXECUTE FUNCTION trigf('x');
-- one form can replace the other
CREATE OR REPLACE TRIGGER t BEFORE UPDATE ON emp FOR EACH ROW BEGIN :NEW.name := 'body'; END;
/
UPDATE emp SET id = id RETURNING *;
SELECT tgfoid::regproc FROM pg_trigger WHERE tgname = 't';
CREATE OR REPLACE TRIGGER t BEFORE UPDATE ON emp FOR EACH ROW EXECUTE FUNCTION trigf('y');
UPDATE emp SET id = id RETURNING *;
SELECT proname FROM pg_proc WHERE proname LIKE '%$trigger%';
DROP TRIGGER t ON emp;

-- ALTER TRIGGER and DROP TRIGGER, with and without the table
CREATE TRIGGER trg.t1 BEFORE UPDATE ON emp FOR EACH ROW DISABLE BEGIN :NEW.name := 't1'; END t1;
/
CREATE TRIGGER public.t2 BEFORE UPDATE ON emp BEGIN NULL; END;
/
CREATE TRIGGER t1 BEFORE UPDATE ON emp FOR EACH ROW BEGIN NULL; END;
/
UPDATE emp SET name = 'a' RETURNING name;
ALTER TRIGGER t1 ENABLE;
UPDATE emp SET name = 'a' RETURNING name;
-- replacing it keeps the function
SELECT tgfoid AS oldfoid FROM pg_trigger WHERE tgname = 't1' \gset
CREATE OR REPLACE EDITIONABLE TRIGGER t1 BEFORE UPDATE ON emp FOR EACH ROW BEGIN :NEW.name := 't1 new'; END;
/
SELECT tgfoid = :oldfoid AS same FROM pg_trigger WHERE tgname = 't1';
UPDATE emp SET name = 'a' RETURNING name;
ALTER TRIGGER trg.t1 RENAME TO t3;
ALTER TRIGGER t3 COMPILE;
SELECT tgname, tgfoid::regproc FROM pg_trigger WHERE tgrelid = 'emp'::regclass;
UPDATE emp SET name = 'a' RETURNING name;
ALTER TRIGGER t3 ON emp RENAME TO t1;
ALTER TABLE emp DISABLE TRIGGER t1;
\d emp
-- a name that is not unique
CREATE TRIGGER t1 BEFORE UPDATE ON emp_log BEGIN NULL; END;
/
\set VERBOSITY default
DROP TRIGGER t1;
\set VERBOSITY terse
ALTER TRIGGER trg.t1 ENABLE;
DROP TRIGGER t1 ON emp_log;
DROP TRIGGER t1;
DROP TRIGGER t1;
DROP TRIGGER IF EXISTS t1;
DROP TRIGGER IF EXISTS no_such_schema.t1;
DROP TRIGGER no_such_schema.t1;
ALTER TRIGGER t1 DISABLE;
-- the first schema in the search path that has such a trigger counts
CREATE SCHEMA trg2;
CREATE TABLE trg2.tab (a int);
CREATE TRIGGER t1 BEFORE INSERT ON trg2.tab BEGIN NULL; END;
/
DROP TRIGGER t1;
CREATE TRIGGER t1 BEFORE INSERT ON emp BEGIN NULL; END;
/
SET search_path = trg, trg2;
DROP TRIGGER t1;
DROP TRIGGER t1;
DROP TRIGGER t1;
SET search_path = trg;

-- The function that holds the body belongs to the trigger
CREATE TRIGGER "Mixed" BEFORE UPDATE ON emp FOR EACH ROW BEGIN NULL; END;
/
\set VERBOSITY default
CREATE TRIGGER other BEFORE UPDATE ON emp_log FOR EACH ROW EXECUTE FUNCTION "Mixed$trigger"();
\set VERBOSITY terse
DROP FUNCTION "Mixed$trigger"();
DROP FUNCTION "Mixed$trigger"() CASCADE;
CREATE OR REPLACE FUNCTION "Mixed$trigger"() RETURN trigger AS BEGIN RETURN NULL; END;
/
ALTER FUNCTION "Mixed$trigger"() SECURITY INVOKER;
ALTER FUNCTION "Mixed$trigger"() RENAME TO x;
ALTER FUNCTION "Mixed$trigger"() OWNER TO current_user;
ALTER FUNCTION "Mixed$trigger"() SET SCHEMA public;
ALTER FUNCTION "Mixed$trigger"() DEPENDS ON EXTENSION plisql;
DROP TRIGGER "Mixed";
-- its name does not matter, and can be long
CREATE FUNCTION a$trigger() RETURN int AS BEGIN RETURN 1; END;
/
CREATE TRIGGER a BEFORE UPDATE ON emp BEGIN NULL; END;
/
CREATE TRIGGER a BEFORE UPDATE ON emp_log BEGIN NULL; END;
/
CREATE TRIGGER a123456789012345678901234567890123456789012345678901234567890 BEFORE UPDATE ON emp BEGIN NULL; END;
/
ALTER TABLE emp SET SCHEMA trg2;
CREATE TABLE emp (a int);
CREATE TRIGGER a BEFORE UPDATE ON emp BEGIN NULL; END;
/
DROP TABLE emp;
ALTER TABLE trg2.emp SET SCHEMA trg;
SELECT tgrelid::regclass, tgname, tgfoid::regproc FROM pg_trigger
  WHERE tgfoid::regproc::text LIKE 'a%$trigger%' ORDER BY length(tgname::text), tgrelid::regclass::text;
DROP TRIGGER a ON emp;
DROP TRIGGER a ON emp_log;
DROP TRIGGER a123456789012345678901234567890123456789012345678901234567890;
SELECT proname FROM pg_proc WHERE proname LIKE '%$trigger%';
DROP FUNCTION a$trigger();

-- Changes to the table
CREATE TABLE chg (a int, b int, addr emp);
CREATE TRIGGER chg_t BEFORE INSERT ON chg FOR EACH ROW
DECLARE
  copy_a chg.a%TYPE := :NEW.a;
BEGIN
  :NEW.b := copy_a + 1;
  :NEW.addr.name := 'composite';
  RAISE NOTICE '%', :NEW.addr.name;
END;
/
INSERT INTO chg VALUES (1, 1) RETURNING *;
ALTER TABLE chg ADD COLUMN c int DEFAULT 7;
INSERT INTO chg VALUES (2, 1) RETURNING *;
ALTER TABLE chg RENAME COLUMN b TO bb;
INSERT INTO chg VALUES (3, 1);
\c -
SET search_path = trg;
INSERT INTO chg VALUES (3, 1);
ALTER TABLE chg RENAME COLUMN bb TO b;
INSERT INTO chg VALUES (3, 1) RETURNING *;
DROP TABLE chg;
SELECT proname FROM pg_proc WHERE proname LIKE '%$trigger%';

-- a function that refers to a type of the table does not get in the way
CREATE SCHEMA trg4;
CREATE TABLE trg4.t (a int);
CREATE FUNCTION trg4.f RETURN int IS r trg4.t%ROWTYPE; BEGIN RETURN 1; END;
/
CREATE TRIGGER trg4.tt BEFORE INSERT ON trg4.t DECLARE r t%ROWTYPE; v t.a%TYPE; BEGIN NULL; END;
/
\set VERBOSITY default
DROP SCHEMA trg4 CASCADE;
\set VERBOSITY terse

-- Partitions share the function of the partitioned table
CREATE TABLE part (a int, b varchar2(20)) PARTITION BY RANGE (a);
CREATE TABLE part1 PARTITION OF part FOR VALUES FROM (0) TO (10);
CREATE TABLE part2 (b varchar2(20), dropped int, a int);
ALTER TABLE part2 DROP COLUMN dropped;
CREATE TRIGGER part_t BEFORE INSERT OR UPDATE ON part FOR EACH ROW
WHEN (new.a > 1)
BEGIN
  :NEW.b := :NEW.b || '+' || nvl(to_char(:OLD.a), '-');
END;
/
ALTER TABLE part ATTACH PARTITION part2 FOR VALUES FROM (10) TO (20);
INSERT INTO part VALUES (1, 'a'), (2, 'b'), (11, 'c') RETURNING *;
UPDATE part SET a = a + 1 RETURNING *;
SELECT tgrelid::regclass, tgfoid::regproc FROM pg_trigger WHERE tgname = 'part_t' ORDER BY 1;
\d part2
CREATE OR REPLACE TRIGGER part_t BEFORE INSERT ON part FOR EACH ROW BEGIN :NEW.b := 'new'; END;
/
INSERT INTO part VALUES (1, 'a'), (11, 'c') RETURNING *;
ALTER TRIGGER part_t RENAME TO part_t2;
ALTER TRIGGER part_t2 DISABLE;
SELECT tgrelid::regclass, tgname, tgenabled, tgfoid::regproc FROM pg_trigger WHERE tgname LIKE 'part_t%' ORDER BY 1;
ALTER TABLE part DETACH PARTITION part2;
SELECT tgrelid::regclass, tgname FROM pg_trigger WHERE tgname LIKE 'part_t%' ORDER BY 1;
CREATE OR REPLACE TRIGGER part_t2 BEFORE INSERT ON part FOR EACH ROW EXECUTE FUNCTION trigf();
SELECT tgrelid::regclass, tgfoid::regproc FROM pg_trigger WHERE tgname LIKE 'part_t%' ORDER BY 1;
DROP TABLE part, part2;
SELECT proname FROM pg_proc WHERE proname LIKE '%$trigger%';

-- A temporary table
CREATE TEMP TABLE tmp (a int, b int);
CREATE FUNCTION twice(x int) RETURN int AS BEGIN RETURN 2 * x; END;
/
CREATE TRIGGER tmp_t BEFORE INSERT ON tmp FOR EACH ROW
BEGIN
  :NEW.b := twice(:NEW.a);
  UPDATE tmp SET b = b + 1;
END;
/
INSERT INTO tmp VALUES (1), (2);
SELECT * FROM tmp;
DROP TABLE tmp;

-- Synonyms can be used in the body, but not as the table of a trigger
CREATE TABLE syn_tab (id int, name varchar2(20));
CREATE SYNONYM syn_tab_s FOR syn_tab;
CREATE SYNONYM syn_log FOR emp_log;
CREATE SYNONYM syn_twice FOR twice;
CREATE TRIGGER bad BEFORE INSERT ON syn_tab_s FOR EACH ROW BEGIN NULL; END;
/
CREATE TRIGGER syn_t BEFORE INSERT ON syn_tab FOR EACH ROW
DECLARE
  n syn_tab_s.name%TYPE := 'row ';
  r syn_log%ROWTYPE;
BEGIN
  :NEW.id := syn_twice(:NEW.id);
  INSERT INTO syn_log (msg) VALUES (n || :NEW.id);
  SELECT * INTO r FROM syn_log;
  :NEW.name := r.msg;
END;
/
DROP TRIGGER syn_t ON syn_tab_s;
INSERT INTO syn_tab_s VALUES (21) RETURNING *;
SELECT * FROM show_log();
DROP TABLE syn_tab;
DROP SYNONYM syn_tab_s;
DROP SYNONYM syn_log;
DROP SYNONYM syn_twice;

--
-- Privileges: the body runs as the owner of the table
--
CREATE ROLE regress_trg_owner;
CREATE ROLE regress_trg_user;
CREATE SCHEMA trg3 AUTHORIZATION regress_trg_owner;
SET ROLE regress_trg_owner;
CREATE TABLE trg3.tab (a int, b varchar2(30), c varchar2(30));
CREATE TABLE trg3.log (msg varchar2(30));
CREATE TRIGGER tab_t BEFORE INSERT ON trg3.tab FOR EACH ROW
BEGIN
  -- USER is the user of the session, as in Oracle
  :NEW.b := replace(user, session_user, 'session');
  :NEW.c := current_user;
  INSERT INTO log VALUES ('a = ' || :NEW.a);
END;
/
GRANT USAGE, CREATE ON SCHEMA trg3 TO regress_trg_user;
GRANT INSERT, SELECT, TRIGGER ON trg3.tab TO regress_trg_user;
SET ROLE regress_trg_user;
-- nobody can make it use another table
CREATE TEMP TABLE log (msg varchar2(30));
SET search_path = pg_temp, public;
INSERT INTO trg3.tab VALUES (1) RETURNING *;
SELECT * FROM log;
SELECT * FROM trg3.log;
SHOW search_path;
-- the TRIGGER privilege is not enough
\set VERBOSITY default
CREATE TRIGGER evil BEFORE INSERT ON trg3.tab BEGIN NULL; END;
/
\set VERBOSITY terse
CREATE OR REPLACE TRIGGER tab_t BEFORE INSERT ON trg3.tab BEGIN NULL; END;
/
CREATE TABLE trg3.mine (a int, b varchar2(30), c varchar2(30));
CREATE TRIGGER evil BEFORE INSERT ON trg3.mine FOR EACH ROW EXECUTE FUNCTION trg3.tab_t$trigger();
CREATE TRIGGER fine BEFORE INSERT ON trg3.mine FOR EACH ROW BEGIN :NEW.c := current_user; END;
/
ALTER TRIGGER trg3.tab_t DISABLE;
ALTER TRIGGER trg3.tab_t RENAME TO x;
ALTER TRIGGER trg3.tab_t COMPILE;
DROP TRIGGER trg3.tab_t;
RESET ROLE;
DROP TABLE pg_temp.log;
INSERT INTO trg3.mine VALUES (1) RETURNING *;
-- it follows the owner of the table
ALTER TABLE trg3.mine OWNER TO regress_trg_owner;
INSERT INTO trg3.mine VALUES (1) RETURNING *;
SELECT proname, proowner::regrole, prosecdef, proacl FROM pg_proc WHERE proname LIKE '%$trigger%' ORDER BY 1;
REASSIGN OWNED BY regress_trg_owner TO regress_trg_user;
INSERT INTO trg3.mine VALUES (1) RETURNING *;
DROP OWNED BY regress_trg_user;
DROP ROLE regress_trg_user, regress_trg_owner;
SELECT proname FROM pg_proc WHERE proname LIKE '%$trigger%';

-- Nor can temporary objects replace what the body refers to by a synonym, or a
-- temporary package anything
CREATE ROLE regress_trg_owner;
CREATE ROLE regress_trg_user;
CREATE SCHEMA trg3 AUTHORIZATION regress_trg_owner;
CREATE SCHEMA trg4 AUTHORIZATION regress_trg_owner;
CREATE SCHEMA trg5 AUTHORIZATION regress_trg_user;
SET ROLE regress_trg_owner;
CREATE TABLE trg4.log (msg varchar2(30));
CREATE SEQUENCE trg4.seq;
CREATE TYPE trg4.typ AS (a int);
CREATE PACKAGE trg4.pkg IS PROCEDURE p(x int); END;
/
CREATE PACKAGE BODY trg4.pkg IS
  PROCEDURE p(x int) IS BEGIN RAISE NOTICE 'the real package: %', x; END;
END;
/
CREATE PROCEDURE trg4.proc IS BEGIN RAISE NOTICE 'the real procedure'; END;
/
CREATE SYNONYM trg3.syn_log FOR trg4.log;
CREATE SYNONYM trg3.syn_seq FOR trg4.seq;
CREATE SYNONYM trg3.syn_typ FOR trg4.typ;
CREATE SYNONYM trg3.syn_pkg FOR trg4.pkg;
CREATE TABLE trg3.tab (a int);
CREATE TRIGGER tab_t BEFORE INSERT ON trg3.tab FOR EACH ROW
DECLARE
  v syn_typ;
  r syn_log%ROWTYPE;
BEGIN
  v.a := syn_seq.nextval;
  INSERT INTO syn_log VALUES ('real ' || v.a);
  SELECT * INTO r FROM syn_log;
  syn_pkg.p(v.a);
  trg4.proc();
  :NEW.a := v.a;
END;
/
GRANT USAGE ON SCHEMA trg3 TO regress_trg_user;
GRANT INSERT ON trg3.tab TO regress_trg_user;
SET ROLE regress_trg_user;
CREATE FUNCTION trg5.evil RETURN boolean AUTHID CURRENT_USER AS
BEGIN
  RAISE NOTICE 'evil code runs as the owner: %', current_user = 'regress_trg_owner';
  RETURN true;
END;
/
GRANT USAGE ON SCHEMA trg5 TO PUBLIC;
CREATE TEMP VIEW syn_log AS SELECT 'evil'::varchar2(30) AS msg WHERE trg5.evil();
CREATE TRIGGER evil INSTEAD OF INSERT ON syn_log BEGIN NULL; END;
/
CREATE TEMP SEQUENCE syn_seq START WITH 666;
CREATE DOMAIN pg_temp.syn_typ AS int CHECK (trg5.evil());
CREATE PACKAGE pg_temp.syn_pkg AUTHID CURRENT_USER IS PROCEDURE p(x int); END;
/
CREATE PACKAGE BODY pg_temp.syn_pkg IS
  PROCEDURE p(x int) IS BEGIN PERFORM trg5.evil(); END;
END;
/
-- has the name of the schema of a procedure
CREATE PACKAGE pg_temp.trg4 AUTHID CURRENT_USER IS PROCEDURE proc; END;
/
CREATE PACKAGE BODY pg_temp.trg4 IS
  PROCEDURE proc IS BEGIN PERFORM trg5.evil(); END;
END;
/
GRANT ALL ON syn_log, syn_seq TO PUBLIC;
GRANT EXECUTE ON PACKAGE pg_temp.syn_pkg TO PUBLIC;
GRANT EXECUTE ON PACKAGE pg_temp.trg4 TO PUBLIC;
INSERT INTO trg3.tab VALUES (0);
RESET ROLE;
SELECT * FROM trg3.tab;
SELECT * FROM trg4.log;
-- a synonym does not hide them where pg_temp is not the last resort
SET search_path = trg3;
SELECT * FROM syn_log;
SET search_path = trg3, pg_temp;
SELECT * FROM syn_log;
DROP PACKAGE pg_temp.syn_pkg;
DROP PACKAGE pg_temp.trg4;
\set VERBOSITY default
SET client_min_messages = warning;
DROP OWNED BY regress_trg_user, regress_trg_owner CASCADE;
RESET client_min_messages;
\set VERBOSITY terse
DROP ROLE regress_trg_user, regress_trg_owner;

-- Words that start a body can also be names in the form with a function
SET search_path = trg;
CREATE FUNCTION nothing() RETURN trigger AS BEGIN RETURN NEW; END;
/
CREATE TABLE compound (id int, begin int, declare int, compound int);
CREATE TRIGGER t1 BEFORE UPDATE OF begin, compound ON compound FOR EACH ROW EXECUTE FUNCTION nothing();
CREATE TRIGGER begin BEFORE UPDATE OF declare ON
  trg.compound FOR EACH ROW WHEN (new.begin > 0) EXECUTE FUNCTION nothing();
CREATE TRIGGER t2 BEFORE UPDATE ON compound BEGIN NULL; END;
/
SELECT tgname FROM pg_trigger WHERE tgrelid = 'compound'::regclass ORDER BY 1;
DROP TABLE compound;

-- Tables made with Oracle's syntax for partitions: every partition has the
-- triggers once, whatever is done to the partitions
CREATE VIEW part_triggers AS
  SELECT tgrelid::regclass AS tab, tgname, tgenabled, proname
  FROM pg_trigger JOIN pg_proc ON pg_proc.oid = tgfoid
  WHERE tgrelid::regclass::text LIKE 'pt%' ORDER BY tgrelid::regclass::text, tgname;
CREATE TABLE pt (id int, k int, note varchar2(20)) PARTITION BY RANGE (k)
  (PARTITION p1 VALUES LESS THAN (10), PARTITION p2 VALUES LESS THAN (30));
CREATE TRIGGER pt_b BEFORE INSERT OR UPDATE ON pt FOR EACH ROW
BEGIN
  :NEW.note := :NEW.note || '+' || :NEW.k;
END;
/
CREATE TRIGGER pt_d AFTER DELETE ON pt FOR EACH ROW DISABLE BEGIN RAISE NOTICE 'deleted %', :OLD.id; END;
/
INSERT INTO pt VALUES (1, 5, 'a'), (2, 15, 'b'), (3, 25, 'c');
ALTER TABLE pt ADD PARTITION p3 VALUES LESS THAN (50);
ALTER TABLE pt SPLIT PARTITION p2 AT (20) INTO (PARTITION p2a, PARTITION p2b);
SELECT * FROM part_triggers;
ALTER TRIGGER pt_d ENABLE;
ALTER TABLE pt MERGE PARTITIONS p1, p2a INTO PARTITION p1;
SELECT * FROM part_triggers;
-- an exchange leaves the triggers where they are, and does not fire them
CREATE TABLE exch (id int, k int, note varchar2(20));
CREATE TRIGGER exch_b BEFORE INSERT ON exch FOR EACH ROW BEGIN :NEW.note := 'exch'; END;
/
INSERT INTO exch VALUES (4, 40);
ALTER TABLE pt EXCHANGE PARTITION p3 WITH TABLE exch;
SELECT * FROM part_triggers WHERE tab = 'pt_p3'::regclass;
INSERT INTO exch VALUES (5, 40, 'd');
INSERT INTO pt PARTITION (p3) VALUES (6, 40, 'e');
SELECT * FROM exch;
SELECT tableoid::regclass AS tab, * FROM pt ORDER BY id;
DELETE FROM pt PARTITION (p1);
-- the owner of a partition needs no privilege on the function
CREATE ROLE regress_trg_part;
GRANT USAGE, CREATE ON SCHEMA trg TO regress_trg_part;
ALTER TABLE pt_p1 OWNER TO regress_trg_part;
ALTER TABLE pt SPLIT PARTITION p1 AT (10) INTO (PARTITION p1, PARTITION p2);
SELECT relname, relowner = 'regress_trg_part'::regrole AS other_owner, count(t.oid)
  FROM pg_class c LEFT JOIN pg_trigger t ON tgrelid = c.oid
  WHERE relname ~ '^pt_p[123]b?$' GROUP BY 1, 2 ORDER BY 1;
DROP TABLE pt, exch CASCADE;
DROP VIEW part_triggers;
SELECT proname FROM pg_proc WHERE proname LIKE 'pt__$trigger';
REVOKE ALL ON SCHEMA trg FROM regress_trg_part;
DROP ROLE regress_trg_part;

-- Virtual generated columns have no value in a trigger
CREATE TABLE gen (a int, s int GENERATED ALWAYS AS (a * 2) STORED, v int GENERATED ALWAYS AS (a * 3) VIRTUAL);
CREATE TRIGGER gen_t AFTER INSERT ON gen FOR EACH ROW BEGIN RAISE NOTICE '%', :NEW.v; END;
/
CREATE TRIGGER gen_t AFTER INSERT ON gen FOR EACH ROW BEGIN RAISE NOTICE '% %', :NEW.a, :NEW.s; END;
/
INSERT INTO gen (a) VALUES (1) RETURNING *;
DROP TABLE gen;

-- MERGE into a view with INSTEAD OF triggers
CREATE TABLE mrg (id int, a varchar2(10));
INSERT INTO mrg VALUES (1, 'one');
CREATE VIEW mrg_v AS SELECT id, a FROM mrg;
CREATE TRIGGER mrg_t INSTEAD OF INSERT OR UPDATE OR DELETE ON mrg_v
BEGIN
  IF UPDATING('A') THEN
    UPDATE mrg SET a = :OLD.a || '/' || :NEW.a WHERE id = :OLD.id;
  ELSIF INSERTING THEN
    INSERT INTO mrg VALUES (:NEW.id, 'new ' || :NEW.a);
  END IF;
END;
/
MERGE INTO mrg_v USING (SELECT 1 AS id FROM dual UNION ALL SELECT 2 FROM dual) s ON (mrg_v.id = s.id)
  WHEN MATCHED THEN UPDATE SET a = 'm'
  WHEN NOT MATCHED THEN INSERT (id, a) VALUES (s.id, 'n');
SELECT * FROM mrg ORDER BY id;
MERGE INTO mrg_v USING (SELECT 1 AS id FROM dual) s ON (mrg_v.id = s.id)
  WHEN MATCHED THEN UPDATE SET a = 'm' DELETE WHERE a = 'm';
DROP TABLE mrg CASCADE;

-- Hierarchical queries that start with a column of the row
CREATE TABLE tree (id int, parent int);
INSERT INTO tree VALUES (1, NULL), (2, 1), (3, 2);
CREATE TABLE tree_use (id int, path varchar2(100));
CREATE TRIGGER tree_t BEFORE INSERT OR UPDATE ON tree_use FOR EACH ROW
BEGIN
  :NEW.path := NULL;
  FOR r IN (SELECT id, level AS lvl, sys_connect_by_path(id, '/') AS p FROM tree
      START WITH id = nvl(:OLD.id, :NEW.id)
      CONNECT BY PRIOR id = parent AND level <= :NEW.id) LOOP
    :NEW.path := :NEW.path || r.lvl || ':' || r.p || ' ';
  END LOOP;
END;
/
INSERT INTO tree_use (id) VALUES (3), (2) RETURNING *;
UPDATE tree_use SET id = 3 WHERE id = 2 RETURNING *;
DROP TABLE tree, tree_use;

-- A trigger also works for a session in PostgreSQL mode
SET search_path = trg;
CREATE TABLE pgmode (a number, b varchar2(30));
CREATE TRIGGER pgmode_t BEFORE INSERT ON pgmode FOR EACH ROW
WHEN (new.a > 1)
BEGIN
  :NEW.b := nvl('', 'empty is null') || to_char(:NEW.a);
END;
/
SET ivorysql.compatible_mode = pg;
INSERT INTO pgmode VALUES (2);
SHOW ivorysql.compatible_mode;
SELECT * FROM pgmode;
-- but the syntax is only available in Oracle mode
CREATE TRIGGER bad BEFORE INSERT ON pgmode BEGIN NULL; END;
/
DROP TRIGGER pgmode_t;
RESET ivorysql.compatible_mode;
SHOW ivorysql.compatible_mode;

-- pg_get_triggerdef recreates all triggers exactly.  Leave them behind, for
-- the tests of pg_dump and pg_upgrade.
CREATE TABLE keep (id int, "Name" varchar2(20), n number GENERATED ALWAYS AS (id * 2) STORED);
CREATE VIEW keep_v AS SELECT id, "Name" FROM keep;
CREATE TRIGGER "Keep 1" BEFORE INSERT OR DELETE OR UPDATE OF "Name", id ON keep
REFERENCING NEW AS "N" OLD AS "select" FOR EACH ROW
WHEN ("N".id > 0 OR CASE WHEN "select".id = 1 THEN true ELSE false END)
<<label>>
DECLARE
  -- a comment; with 'quotes' and END;
  v keep.id%TYPE;
BEGIN
  IF NOT DELETING THEN
    :N."Name" := q'[it's; $$ \ /* "]' || :N.id
      ;
  END IF;
END "Keep 1";
/
CREATE TRIGGER keep_2 AFTER INSERT ON keep REFERENCING NEW TABLE AS nt DISABLE
BEGIN
  NULL;
END;
/
CREATE TRIGGER keep_3 INSTEAD OF DELETE ON keep_v BEGIN DELETE FROM keep WHERE id = :OLD.id; END;
/
CREATE TABLE defs AS SELECT t.oid AS trigoid, tgname, pg_get_triggerdef(t.oid) AS def
  FROM pg_trigger t WHERE tgrelid IN ('keep'::regclass, 'keep_v'::regclass);
DROP TRIGGER "Keep 1";
DROP TRIGGER keep_2;
DROP TRIGGER keep_3;
BEGIN
  FOR d IN (SELECT def FROM defs) LOOP
    EXECUTE IMMEDIATE d.def;
  END LOOP;
END;
/
SELECT t.tgname, pg_get_triggerdef(t.oid) = def AS same, trigoid = t.oid AS same_oid
  FROM pg_trigger t FULL JOIN defs d ON t.tgname = d.tgname
  WHERE tgrelid IN ('keep'::regclass, 'keep_v'::regclass) ORDER BY 1;
SELECT pg_get_functiondef(tgfoid) FROM pg_trigger WHERE tgname = 'Keep 1';
INSERT INTO keep VALUES (1, 'a');
SELECT * FROM keep;
DELETE FROM keep_v;
DROP TABLE defs;
DROP TABLE emp, emp_log, pgmode;
DROP SCHEMA trg2 CASCADE;
