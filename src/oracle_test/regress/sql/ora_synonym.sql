--
-- Synonyms (Oracle mode)
--
CREATE ROLE regress_syn_owner;
CREATE ROLE regress_syn_app;
CREATE ROLE regress_syn_other;
CREATE SCHEMA syn_hr;
CREATE SCHEMA syn_app;
GRANT ALL ON SCHEMA syn_hr TO regress_syn_owner;
GRANT ALL ON SCHEMA syn_app TO regress_syn_app;

CREATE TABLE syn_hr.emp (id number PRIMARY KEY, name varchar2(20));
INSERT INTO syn_hr.emp VALUES (1, 'Ann'), (2, 'Bob');
CREATE VIEW syn_hr.emp_v AS SELECT name FROM syn_hr.emp;
CREATE MATERIALIZED VIEW syn_hr.emp_mv AS SELECT id FROM syn_hr.emp;
CREATE SEQUENCE syn_hr.emp_seq;

-- not public, other tests leave tables there
SET search_path = syn_app;

--
-- Definition
--
CREATE SYNONYM emp FOR syn_hr.emp;
CREATE SYNONYM syn_app.emp_v FOR syn_hr.emp_v;
CREATE SYNONYM emp_mv FOR syn_hr.emp_mv;
CREATE SYNONYM emp_seq FOR syn_hr.emp_seq;
CREATE PUBLIC SYNONYM syn_pub FOR syn_hr.emp;
SELECT synname, synnamespace::regnamespace, synobjschema, synobjname
  FROM pg_synonym WHERE synobjschema <> 'sys' ORDER BY synname;
-- the name is taken
CREATE SYNONYM emp FOR syn_hr.emp_v;
CREATE PUBLIC SYNONYM syn_pub FOR syn_hr.emp_v;
CREATE TABLE syn_app.t1 (a number);
CREATE SYNONYM t1 FOR syn_hr.emp;
CREATE SYNONYM syn_hr.emp FOR syn_app.t1;
CREATE TABLE emp (a number);
CREATE VIEW emp AS SELECT 1 AS a FROM dual;
CREATE SEQUENCE emp;
CREATE TYPE emp AS OBJECT (a number);
/
CREATE DOMAIN emp AS int;
CREATE FUNCTION emp RETURN number IS BEGIN RETURN 1; END;
/
CREATE PACKAGE emp IS a number; END;
/
ALTER TABLE t1 RENAME TO emp;
ALTER TABLE syn_hr.emp SET SCHEMA syn_app;
-- a public synonym shares its name with anything
CREATE PUBLIC SYNONYM t1 FOR syn_hr.emp;
SELECT * FROM t1;
DROP PUBLIC SYNONYM t1;
-- not possible
CREATE SYNONYM self FOR self;
CREATE SYNONYM syn_app.self FOR syn_app.self;
CREATE PUBLIC SYNONYM syn_app.p FOR syn_hr.emp;
CREATE SYNONYM remote FOR syn_hr.emp@db2;
CREATE SYNONYM remote FOR emp@db2.example.com;
CREATE SYNONYM pg_temp.tt FOR syn_hr.emp;
CREATE TEMP TABLE syn_temp (a number);
CREATE SYNONYM tt FOR syn_temp;
CREATE SYNONYM syn_nowhere.x FOR syn_hr.emp;
DROP SYNONYM nosuch;
DROP PUBLIC SYNONYM nosuch;
DROP SYNONYM syn_pub;
DROP PUBLIC SYNONYM emp;
DROP SYNONYM IF EXISTS nosuch;
DROP SYNONYM IF EXISTS syn_nowhere.nosuch;
DROP PUBLIC SYNONYM IF EXISTS nosuch;

--
-- Relations
--
SELECT * FROM emp ORDER BY id;
SELECT emp.name, syn_app.emp.id FROM syn_app.emp ORDER BY 2;
SELECT emp.* FROM emp ORDER BY emp.id;
SELECT e.name, syn_pub.id FROM emp e JOIN syn_pub ON e.id = syn_pub.id ORDER BY 2;
SELECT emp.id, syn_hr.emp.id FROM emp, syn_hr.emp WHERE emp.id < syn_hr.emp.id;
SELECT * FROM emp_v ORDER BY 1;
SELECT * FROM emp_mv ORDER BY 1;
SELECT * FROM emp, emp;
CREATE TABLE syn_hr.rid (a number) WITH ROWID;
INSERT INTO syn_hr.rid VALUES (1);
CREATE SYNONYM rid FOR syn_hr.rid;
SELECT count(rid.rowid) FROM rid WHERE rowid IS NOT NULL;
SELECT syn_hr.emp.id FROM emp;
INSERT INTO emp VALUES (3, 'Cid');
INSERT INTO emp (id, name) VALUES (4, 'Dan') RETURNING id, emp.name;
UPDATE emp SET name = 'Eve' WHERE emp.id = 3;
UPDATE syn_app.emp SET emp.name = 'Fay' WHERE syn_app.emp.id = 4;
DELETE FROM syn_pub WHERE syn_pub.id = 1;
MERGE INTO emp USING (SELECT 2 AS id FROM dual UNION ALL SELECT 5 FROM dual) s
  ON (emp.id = s.id)
  WHEN MATCHED THEN UPDATE SET emp.name = 'Gus'
  WHEN NOT MATCHED THEN INSERT VALUES (s.id, 'Hal');
SELECT * FROM emp ORDER BY id FOR UPDATE OF emp;
COPY emp (id) TO stdout;
SELECT emp_seq.NEXTVAL FROM dual;
SELECT syn_app.emp_seq.NEXTVAL, emp_seq.CURRVAL FROM dual;
SELECT syn_hr.emp_seq.CURRVAL FROM dual;
BEGIN;
LOCK TABLE emp IN EXCLUSIVE MODE;
SELECT relation::regclass, mode FROM pg_locks
  WHERE relation = 'syn_hr.emp'::regclass AND pid = pg_backend_pid();
ROLLBACK;
-- a view stands on the target, and survives the synonym
CREATE VIEW v_emp AS SELECT emp.id, name FROM emp;
SELECT pg_get_viewdef('v_emp'::regclass);
CREATE SYNONYM tmp_emp FOR syn_hr.emp;
CREATE VIEW v_tmp AS SELECT id FROM tmp_emp;
DROP SYNONYM tmp_emp FORCE;
SELECT count(*) FROM v_tmp;
DROP VIEW v_tmp;
BEGIN;
TRUNCATE TABLE emp;
SELECT count(*) FROM syn_hr.emp;
ROLLBACK;
-- DDL does not follow a synonym
DROP TABLE emp;
DROP TABLE IF EXISTS emp;
DROP TABLE syn_pub;
DROP VIEW emp_v;
DROP SEQUENCE emp_seq;
ALTER TABLE emp ADD x number;
ALTER TABLE emp RENAME TO emp2;
ALTER SEQUENCE emp_seq RESTART;
CREATE INDEX ON emp (name);
CREATE TABLE emp_ref (id number REFERENCES emp);
COMMENT ON TABLE emp IS 'x';
SELECT count(*) FROM syn_hr.emp;

--
-- Chains and missing targets
--
CREATE SYNONYM c1 FOR c2;
SELECT * FROM c1;
CREATE SYNONYM c2 FOR syn_pub;
SELECT * FROM c1;
CREATE OR REPLACE SYNONYM c2 FOR emp;
SELECT count(*) FROM c1;
CREATE OR REPLACE SYNONYM c2 FOR c1;
SELECT * FROM c1;
INSERT INTO c2 VALUES (1);
SELECT c1.NEXTVAL FROM dual;
SELECT c1(1) FROM dual;
DECLARE
  x c1%ROWTYPE;
BEGIN
  NULL;
END;
/
BEGIN
  EXECUTE IMMEDIATE 'SELECT 1 FROM c1';
EXCEPTION WHEN others THEN
  RAISE NOTICE '%: %', SQLCODE, SQLERRM;
END;
/
CREATE OR REPLACE SYNONYM c2 FOR syn_nowhere.x;
BEGIN
  EXECUTE IMMEDIATE 'SELECT 1 FROM c1';
EXCEPTION WHEN others THEN
  RAISE NOTICE '%: %', SQLCODE, SQLERRM;
END;
/
-- if the object is gone, a public synonym can lead back to itself
CREATE TABLE gone (a number);
CREATE PUBLIC SYNONYM gone FOR gone;
DROP TABLE gone;
SELECT * FROM gone;
DROP PUBLIC SYNONYM gone;
DROP SYNONYM c1;
DROP SYNONYM c2;

--
-- Routines, packages and types
--
CREATE FUNCTION syn_hr.inc(a number) RETURN number IS BEGIN RETURN a + 1; END;
/
CREATE FUNCTION syn_hr.one RETURN number IS BEGIN RETURN 1; END;
/
CREATE PROCEDURE syn_hr.hello(who varchar2 DEFAULT 'you') IS
BEGIN
  RAISE NOTICE 'hello %', who;
END;
/
CREATE PACKAGE syn_hr.pkg IS
  counter number := 10;
  TYPE rec IS RECORD (a number, b varchar2(10));
  r rec;
  PROCEDURE bump(n number);
  FUNCTION cur RETURN number;
  FUNCTION mk RETURN rec;
END;
/
CREATE PACKAGE BODY syn_hr.pkg IS
  PROCEDURE bump(n number) IS BEGIN counter := counter + n; END;
  FUNCTION cur RETURN number IS BEGIN RETURN counter; END;
  FUNCTION mk RETURN rec IS x rec; BEGIN x.a := 1; x.b := 'mk'; RETURN x; END;
END;
/
CREATE TYPE syn_hr.pair AS OBJECT (a number, b number, MEMBER FUNCTION total RETURN number);
/
CREATE TYPE BODY syn_hr.pair AS
  MEMBER FUNCTION total RETURN number IS BEGIN RETURN SELF.a + SELF.b; END;
END;
/
CREATE DOMAIN syn_hr.posint AS int CHECK (VALUE > 0);
CREATE SYNONYM inc FOR syn_hr.inc;
CREATE SYNONYM one FOR syn_hr.one;
CREATE SYNONYM hello FOR syn_hr.hello;
CREATE SYNONYM pkg FOR syn_hr.pkg;
CREATE PUBLIC SYNONYM syn_pkg FOR syn_hr.pkg;
CREATE SYNONYM pair FOR syn_hr.pair;
CREATE SYNONYM posint FOR syn_hr.posint;

SELECT inc(1), syn_app.inc(a => 2), one, one() FROM dual;
SELECT inc('a', 'b') FROM dual;
CALL hello('Ann');
EXEC hello;
EXEC hello('Bob');
SELECT pkg.cur, pkg.cur(), syn_app.pkg.cur(), syn_pkg.cur() FROM dual;
CALL pkg.bump(1);
EXEC syn_pkg.bump(2);
SELECT pkg.nosuch() FROM dual;
DECLARE
  n pkg.counter%TYPE;
  r pkg.rec;
  r2 syn_app.pkg.rec;
  e emp%ROWTYPE;
  e2 syn_app.emp%ROWTYPE;
  nam emp.name%TYPE;
  p pair := pair(3, 4);
BEGIN
  hello;
  hello('PL/iSQL');
  pkg.bump(3);
  n := pkg.counter;
  syn_pkg.counter := inc(syn_app.pkg.counter);
  pkg.r.a := 7;
  r := pkg.mk();
  r2.b := 'r2';
  RAISE NOTICE '% % % % %', n, pkg.cur(), pkg.r.a, r, r2;
  SELECT * INTO e FROM emp WHERE id = 5;
  nam := e.name;
  e2.id := 6;
  e2.name := nam || '2';
  INSERT INTO emp VALUES (e2.id, e2.name);
  UPDATE emp SET name = name || pkg.counter WHERE id = e2.id;
  SELECT emp.name INTO nam FROM emp WHERE emp.id = 6;
  RAISE NOTICE '% %', nam, p.total();
END;
/
CREATE TABLE typed (p pair, n posint);
INSERT INTO typed VALUES (pair(1, 2), 1);
INSERT INTO typed VALUES (pair(1, 2), -1);
SELECT t.p.total(), n FROM typed t;
DROP TABLE typed;
-- a function does not depend on a synonym in its signature
CREATE FUNCTION sig(r pkg.rec, i emp.id%TYPE, e emp%ROWTYPE) RETURN pkg.rec IS
BEGIN
  RETURN r;
END;
/
SELECT pg_get_function_arguments(oid), pg_get_function_result(oid)
  FROM pg_proc WHERE proname = 'sig';
DROP FUNCTION sig;
-- DDL and other uses that need the name of the object itself
DROP FUNCTION inc;
DROP PROCEDURE hello;
DROP PACKAGE pkg;
ALTER PACKAGE pkg RENAME TO pkg2;
DROP TYPE pair;
DROP TYPE IF EXISTS pair;
ALTER TYPE pair RENAME TO pair2;
DROP DOMAIN posint;
ALTER DOMAIN posint DROP NOT NULL;
SELECT * FROM inc;
SELECT emp(1) FROM dual;
DECLARE
  x inc;
BEGIN
  NULL;
END;
/

--
-- An existing object always comes first
--
-- also if it is in a later schema of the search path
CREATE TABLE syn_app.both_t (a varchar2(10));
CREATE TABLE syn_hr.prec (a varchar2(10));
INSERT INTO both_t VALUES ('synonym');
INSERT INTO syn_hr.prec VALUES ('table');
CREATE SYNONYM syn_app.prec FOR syn_app.both_t;
SELECT * FROM prec;
SET search_path = syn_app, syn_hr;
SELECT * FROM prec;
SELECT * FROM syn_app.prec;
SET search_path = syn_app;
DROP SYNONYM prec;
DROP TABLE both_t;
DROP TABLE syn_hr.prec;
CREATE SYNONYM syn_hr.loc FOR syn_hr.pkg;
CREATE PUBLIC SYNONYM loc FOR syn_hr.pkg;
CREATE TABLE cols (counter number, cur number);
INSERT INTO cols VALUES (100, 200);
DECLARE
  n number;
BEGIN
  -- the alias, not the package
  SELECT loc.counter INTO n FROM cols loc;
  RAISE NOTICE 'column %', n;
  SELECT loc.counter INTO n FROM dual;
  RAISE NOTICE 'variable %', n;
END;
/
CREATE TABLE loc (counter varchar2(5));
DECLARE
  x loc.counter%TYPE := 'abc';
BEGIN
  RAISE NOTICE '%', x;
END;
/
DROP TABLE loc;
DROP PUBLIC SYNONYM loc;
DROP SYNONYM syn_hr.loc;
DROP TABLE cols;

--
-- Cached plans and compiled code follow a change
--
CREATE TABLE d1 (a number);
CREATE TABLE d2 (a number, b varchar2(5));
INSERT INTO d1 VALUES (1);
INSERT INTO d2 VALUES (2, 'two');
CREATE SYNONYM syn_d FOR d1;
CREATE FUNCTION get_a RETURN number IS
  n number;
BEGIN
  SELECT a INTO n FROM syn_d;
  RETURN n;
END;
/
CREATE FUNCTION get_row RETURN varchar2 IS
  r syn_d%ROWTYPE;
BEGIN
  SELECT * INTO r FROM syn_d;
  RETURN r;
END;
/
CREATE PACKAGE uses_d IS
  r syn_d%ROWTYPE;
  hits number := 0;
  FUNCTION f RETURN varchar2;
END;
/
CREATE PACKAGE BODY uses_d IS
  FUNCTION f RETURN varchar2 IS
  BEGIN
    hits := hits + 1;
    SELECT * INTO r FROM syn_d;
    RETURN r || ' ' || hits;
  END;
END;
/
SELECT * FROM syn_d \parse syn_stmt
\bind_named syn_stmt \g
SELECT get_a(), get_row(), uses_d.f() FROM dual;
SELECT get_a(), get_row(), uses_d.f() FROM dual;
-- some other synonym does not matter to the state of the package
CREATE SYNONYM unrelated FOR d1;
DROP SYNONYM unrelated;
SELECT uses_d.f() FROM dual;
CREATE OR REPLACE SYNONYM syn_d FOR d2;
SELECT a FROM syn_d \parse syn_stmt2
\bind_named syn_stmt2 \g
SELECT get_a(), get_row() FROM dual;
SELECT uses_d.f() FROM dual;
SELECT uses_d.f() FROM dual;
-- the columns are other ones now
\bind_named syn_stmt \g
DROP SYNONYM syn_d;
\bind_named syn_stmt2 \g
SELECT get_a() FROM dual;
SELECT get_row() FROM dual;
CREATE PUBLIC SYNONYM syn_d FOR syn_app.d1;
\bind_named syn_stmt2 \g
SELECT get_a(), get_row() FROM dual;
-- a new object hides a public synonym
CREATE TABLE syn_d (a number, b number, c number);
INSERT INTO syn_d VALUES (3, 4, 5);
\bind_named syn_stmt2 \g
SELECT get_a(), get_row() FROM dual;
DROP TABLE syn_d;
SELECT get_a(), get_row() FROM dual;
CREATE SYNONYM syn_d FOR d2;
SELECT get_a(), get_row() FROM dual;
DROP SYNONYM syn_d;
DROP PUBLIC SYNONYM syn_d;
DROP PACKAGE uses_d;
DROP FUNCTION get_a;
DROP FUNCTION get_row;

--
-- A force view can wait for a synonym
--
CREATE FORCE VIEW v_later AS SELECT * FROM later;
CREATE SYNONYM later FOR d1;
SELECT * FROM v_later;
DROP VIEW v_later;
DROP SYNONYM later;

--
-- Dictionary, comments, object addresses, event triggers
--
COMMENT ON SYNONYM emp IS 'employees';
COMMENT ON PUBLIC SYNONYM syn_pub IS 'employees for all';
SELECT synname, obj_description(oid, 'pg_synonym') FROM pg_synonym
  WHERE obj_description(oid, 'pg_synonym') IS NOT NULL ORDER BY 1;
CREATE SYNONYM "Mixed Case" FOR syn_hr."No Such";
SELECT * FROM user_synonyms ORDER BY synonym_name;
SELECT synonym_name, table_owner, table_name, db_link FROM all_synonyms
  WHERE owner = 'PUBLIC' AND table_owner <> 'SYS' ORDER BY 1;
SELECT count(*) FROM dba_synonyms WHERE table_owner <> 'SYS';
SELECT * FROM "Mixed Case";
SELECT pg_describe_object(classid, objid, objsubid), i.*
  FROM (SELECT 'pg_synonym'::regclass::oid AS classid, oid AS objid, 0 AS objsubid
          FROM pg_synonym WHERE synname IN ('emp', 'syn_pub', 'Mixed Case')) s,
       LATERAL pg_identify_object(classid, objid, objsubid) i
  ORDER BY pg_describe_object(classid, objid, objsubid) COLLATE "C";
SELECT a.classid::regclass, s.synname
  FROM pg_get_object_address('synonym', '{syn_app,emp}', '{}') a
  JOIN pg_synonym s ON s.oid = a.objid;
SELECT a.classid::regclass, s.synname
  FROM pg_get_object_address('public synonym', '{syn_pub}', '{}') a
  JOIN pg_synonym s ON s.oid = a.objid;
CREATE FUNCTION syn_evt() RETURNS event_trigger LANGUAGE plpgsql AS $$
DECLARE
  r record;
BEGIN
  IF tg_event = 'sql_drop' THEN
    FOR r IN SELECT * FROM pg_event_trigger_dropped_objects() LOOP
      RAISE NOTICE '% %: % % %', tg_event, tg_tag, r.object_type, r.schema_name, r.object_identity;
    END LOOP;
  ELSE
    FOR r IN SELECT * FROM pg_event_trigger_ddl_commands() LOOP
      RAISE NOTICE '% %: % % %', tg_event, tg_tag, r.object_type, r.schema_name, r.object_identity;
    END LOOP;
  END IF;
END $$;
/
CREATE EVENT TRIGGER syn_end ON ddl_command_end WHEN tag IN ('CREATE SYNONYM', 'ALTER SYNONYM')
  EXECUTE FUNCTION syn_evt();
CREATE EVENT TRIGGER syn_drop ON sql_drop WHEN tag IN ('DROP SYNONYM')
  EXECUTE FUNCTION syn_evt();
CREATE SYNONYM evt FOR syn_hr.emp;
CREATE PUBLIC SYNONYM syn_evt_pub FOR syn_hr.emp;
ALTER PUBLIC SYNONYM syn_evt_pub OWNER TO CURRENT_USER;
DROP SYNONYM evt;
DROP PUBLIC SYNONYM syn_evt_pub;
DROP EVENT TRIGGER syn_end;
DROP EVENT TRIGGER syn_drop;
DROP FUNCTION syn_evt();
ALTER EXTENSION plisql ADD SYNONYM emp;
DROP SYNONYM emp;
ALTER EXTENSION plisql DROP SYNONYM emp;
DROP SYNONYM "Mixed Case";

--
-- Privileges: a synonym gives no right on its target
--
REVOKE EXECUTE ON FUNCTION syn_hr.inc(number) FROM PUBLIC;
REVOKE EXECUTE ON PACKAGE syn_hr.pkg FROM PUBLIC;
SET ROLE regress_syn_app;
CREATE SYNONYM syn_hr.x FOR syn_app.d1;
CREATE PUBLIC SYNONYM syn_mine FOR syn_app.d1;
CREATE OR REPLACE PUBLIC SYNONYM syn_pub FOR syn_app.d1;
CREATE OR REPLACE SYNONYM emp FOR syn_app.d1;
DROP SYNONYM emp;
DROP PUBLIC SYNONYM syn_pub;
COMMENT ON SYNONYM emp IS 'x';
ALTER SYNONYM emp OWNER TO regress_syn_app;
CREATE SYNONYM my_emp FOR syn_hr.emp;
CREATE SYNONYM my_seq FOR syn_hr.emp_seq;
SELECT synonym_name, table_owner, table_name FROM user_synonyms ORDER BY 1;
-- no USAGE on the schema
SELECT * FROM my_emp;
SELECT * FROM syn_pub;
SELECT inc(1) FROM dual;
SELECT pkg.cur() FROM dual;
SELECT my_seq.NEXTVAL FROM dual;
RESET ROLE;
GRANT USAGE ON SCHEMA syn_hr TO regress_syn_app;
SET ROLE regress_syn_app;
-- no rights on the objects
SELECT * FROM my_emp;
SELECT * FROM syn_pub;
INSERT INTO my_emp VALUES (9, 'x');
TRUNCATE TABLE my_emp;
BEGIN;
LOCK TABLE my_emp IN EXCLUSIVE MODE;
ROLLBACK;
COPY my_emp TO stdout;
GRANT SELECT ON my_emp TO regress_syn_other;
SELECT inc(1) FROM dual;
SELECT pkg.cur() FROM dual;
BEGIN
  pkg.bump(1);
END;
/
DECLARE
  n number;
BEGIN
  n := pkg.counter;
END;
/
SELECT my_seq.NEXTVAL FROM dual;
RESET ROLE;
-- GRANT and REVOKE act on the target
GRANT SELECT, INSERT ON emp TO regress_syn_app;
GRANT USAGE ON SEQUENCE emp_seq TO regress_syn_app;
GRANT EXECUTE ON FUNCTION inc TO regress_syn_app;
GRANT EXECUTE ON PACKAGE pkg TO regress_syn_app;
REVOKE USAGE ON TYPE posint FROM PUBLIC;
SELECT has_table_privilege('regress_syn_app', 'syn_hr.emp', 'SELECT') AS sel,
       has_table_privilege('regress_syn_app', 'syn_hr.emp', 'DELETE') AS del,
       has_sequence_privilege('regress_syn_app', 'syn_hr.emp_seq', 'USAGE') AS seq,
       has_function_privilege('regress_syn_app', 'syn_hr.inc(number)', 'EXECUTE') AS fun,
       has_type_privilege('regress_syn_app', 'syn_hr.posint', 'USAGE') AS typ;
SET ROLE regress_syn_app;
SELECT count(*) FROM my_emp;
DELETE FROM my_emp;
SELECT inc(1) FROM dual;
SELECT pkg.cur() FROM dual;
RESET ROLE;
-- a role for public synonyms
GRANT pg_create_public_synonym TO regress_syn_app;
SET ROLE regress_syn_app;
CREATE PUBLIC SYNONYM syn_mine FOR syn_app.d1;
CREATE OR REPLACE PUBLIC SYNONYM syn_mine FOR syn_app.d2;
CREATE OR REPLACE PUBLIC SYNONYM syn_pub FOR syn_app.d1;
DROP PUBLIC SYNONYM syn_pub;
RESET ROLE;
-- others see what they can use
SET ROLE regress_syn_other;
SELECT owner, synonym_name FROM all_synonyms WHERE owner = 'REGRESS_SYN_APP' ORDER BY 2;
SELECT owner, synonym_name FROM all_synonyms WHERE synonym_name = 'SYN_MINE';
SELECT * FROM syn_app.my_emp;
RESET ROLE;

--
-- Ownership and dependencies
--
DROP ROLE regress_syn_app;
ALTER SYNONYM my_seq OWNER TO regress_syn_other;
SELECT synowner::regrole FROM pg_synonym WHERE synname = 'my_seq';
REASSIGN OWNED BY regress_syn_other TO regress_syn_app;
SELECT synowner::regrole FROM pg_synonym WHERE synname = 'my_seq';
REVOKE EXECUTE ON PACKAGE pkg FROM regress_syn_app;
DROP OWNED BY regress_syn_app;
SELECT count(*) FROM pg_synonym WHERE synname LIKE 'my\_%' OR synname = 'syn_mine';
CREATE SCHEMA syn_tmp;
CREATE SYNONYM syn_tmp.s FOR syn_hr.emp;
DROP SCHEMA syn_tmp;
DROP SCHEMA syn_tmp CASCADE;

--
-- The user's objects win over system functions and types of the same name
--
SELECT count(*) > 0 AS log_is_a_function FROM pg_proc
  WHERE proname = 'log' AND pronamespace = 'pg_catalog'::regnamespace;
CREATE TABLE syn_app.log (msg varchar2(10));
CREATE FUNCTION syn_app.lower RETURN number IS BEGIN RETURN 1; END;
/
CREATE SYNONYM sys_1 FOR log;
CREATE SYNONYM sys_2 FOR lower;
CREATE PUBLIC SYNONYM sys_3 FOR log;
CREATE SYNONYM sys_4 FOR upper;		-- only exists in the system schemas
CREATE SYNONYM sys_5 FOR dual;
CREATE SYNONYM sys_6 FOR pg_catalog.log;
CREATE SYNONYM sys_7 FOR pg_class;
SELECT synname, synobjschema, synobjname FROM pg_synonym
  WHERE synname LIKE 'sys__' ORDER BY synname;
INSERT INTO sys_1 VALUES ('hello');
SELECT * FROM sys_3;
SELECT sys_2 FROM sys_5;
DROP PUBLIC SYNONYM sys_3;
DROP TABLE syn_app.log;

--
-- PostgreSQL mode knows no synonyms
--
SET ivorysql.compatible_mode TO pg;
SELECT * FROM emp;
SELECT * FROM syn_pub;
CREATE SYNONYM pg_syn FOR syn_hr.emp;
DROP SYNONYM emp;
CREATE TABLE emp (a int);
SET ivorysql.compatible_mode TO oracle;
SELECT count(*) FROM emp;

--
-- Clean up
--
SET client_min_messages TO warning;
RESET search_path;
DROP PUBLIC SYNONYM syn_pub;
DROP PUBLIC SYNONYM syn_pkg;
DROP SCHEMA syn_app CASCADE;
DROP SCHEMA syn_hr CASCADE;
SELECT count(*) FROM pg_synonym WHERE synobjschema <> 'sys';
DROP ROLE regress_syn_owner;
DROP ROLE regress_syn_app;
DROP ROLE regress_syn_other;
