--
-- Triggers ON SCHEMA and ON DATABASE for DDL
--

-- Names that don't depend on the user who runs the tests
CREATE ROLE regress_ddl_admin SUPERUSER;
CREATE ROLE regress_ddl_user;
CREATE ROLE regress_ddl_other;
CREATE SCHEMA ddl_user AUTHORIZATION regress_ddl_user;
CREATE SCHEMA ddl_admin AUTHORIZATION regress_ddl_admin;
CREATE SCHEMA ddl_other AUTHORIZATION regress_ddl_other;

SET ROLE regress_ddl_user;
SET search_path = ddl_user;
CREATE TABLE log (id int GENERATED ALWAYS AS IDENTITY, msg varchar2(4000));
CREATE PROCEDURE write_log(m varchar2) IS BEGIN INSERT INTO ddl_user.log (msg) VALUES (m); END;
/

--
-- Events and their attributes
--
CREATE TRIGGER before_ddl BEFORE DDL ON SCHEMA
BEGIN
  ddl_user.write_log('before ' || ora_sysevent || ', ' || ora_dict_obj_type || ', ' || ora_dict_obj_name);
END;
/
CREATE TRIGGER after_ddl AFTER DDL ON ddl_user.SCHEMA
DECLARE
  texts ora_name_list_t;
  n PLS_INTEGER := ora_sql_txt(texts);
  msg varchar2(4000);
BEGIN
  FOR i IN 1 .. n LOOP msg := msg || texts(i); END LOOP;
  ddl_user.write_log('after ' || ora_sysevent || ', ' || ora_dict_obj_type || ', '
    || ora_dict_obj_owner || '.' || ora_dict_obj_name || ': ' || msg);
END;
/
CREATE TABLE t1 (a number PRIMARY KEY, b varchar2(10));
CREATE TABLE "Mixed Case" (a int);
CREATE TABLE "UPPER" (a int);
CREATE GLOBAL TEMPORARY TABLE gtt (a int);
CREATE TABLE t2 AS SELECT 1 AS a;
ALTER TABLE t1 ADD (c date);
ALTER TABLE t1 RENAME TO t3;
RENAME t3 TO t1;
CREATE INDEX t1_b ON t1 (b);
ALTER INDEX t1_b REBUILD;
ALTER INDEX t1_b UNUSABLE;
DROP INDEX t1_b;
COMMENT ON TABLE t1 IS 'table';
COMMENT ON COLUMN t1.a IS 'column';
TRUNCATE TABLE t1;
ANALYZE TABLE t1 COMPUTE STATISTICS;
GRANT SELECT ON t1 TO regress_ddl_other;
REVOKE SELECT ON t1 FROM regress_ddl_other;
CREATE VIEW v1 AS SELECT a FROM t1;
CREATE MATERIALIZED VIEW mv1 AS SELECT a FROM t1;
CREATE SYNONYM s1 FOR t1;
CREATE SEQUENCE q1;
ALTER SEQUENCE q1 INCREMENT BY 2;
CREATE PROCEDURE p1 IS BEGIN NULL; END;
/
ALTER PROCEDURE p1 COMPILE;
CREATE FUNCTION f1 RETURN int IS BEGIN RETURN 1; END;
/
CREATE PACKAGE pk1 IS x int; END;
/
CREATE PACKAGE BODY pk1 IS y int; END;
/
CREATE TYPE ty1 AS OBJECT (a int, MEMBER FUNCTION f RETURN int);
/
CREATE TYPE BODY ty1 IS MEMBER FUNCTION f RETURN int IS BEGIN RETURN 1; END; END;
/
CREATE TYPE ty2 AS TABLE OF int;
/
CREATE TYPE ty3 AS ENUM ('a');
/
CREATE DOMAIN ty4 AS int;
CREATE STATISTICS stat1 ON a, b FROM t1;
ALTER STATISTICS stat1 SET STATISTICS 10;
DROP STATISTICS stat1;
CREATE OPERATOR === (FUNCTION = int4eq, LEFTARG = int4, RIGHTARG = int4);
DROP OPERATOR === (int4, int4);
CREATE TRIGGER tr1 BEFORE INSERT ON t1 BEGIN NULL; END;
/
ALTER TRIGGER tr1 DISABLE;
DROP TRIGGER tr1;
DROP TYPE ty1;
DROP TYPE ty2;
DROP TYPE ty3;
DROP DOMAIN ty4;
DROP PACKAGE BODY pk1;
DROP PACKAGE pk1;
DROP FUNCTION f1;
DROP PROCEDURE p1;
DROP SEQUENCE q1;
DROP SYNONYM s1;
DROP MATERIALIZED VIEW mv1;
DROP VIEW v1;
-- several objects at once
DROP TABLE t2, gtt, "UPPER";
-- two commands in one string
CREATE TABLE t4 (a int)\; DROP TABLE t4;
-- EXPLAIN ANALYZE executes the statement, a simple EXPLAIN doesn't
EXPLAIN (ANALYZE, COSTS OFF, TIMING OFF, SUMMARY OFF, BUFFERS OFF) CREATE TABLE t4 AS SELECT 1 AS a;
EXPLAIN (COSTS OFF) CREATE TABLE t5 AS SELECT 1 AS a;
DROP TABLE t4;
-- no DDL
SELECT count(*) FROM t1;
INSERT INTO t1 (a) VALUES (1);
SET nls_date_format = 'YYYY-MM-DD';
-- a failed command leaves nothing
CREATE TABLE t1 (a int);
-- commands on such triggers don't fire any, so nobody can lock himself out
ALTER TRIGGER before_ddl DISABLE;
DROP TABLE "Mixed Case";
ALTER TRIGGER before_ddl ENABLE;
ALTER TRIGGER before_ddl RENAME TO renamed_ddl;
SELECT msg FROM log ORDER BY id;
DELETE FROM log;
-- Outside of triggers there are no attributes
SELECT ora_sysevent, ora_dict_obj_type, ora_dict_obj_name, ora_dict_obj_owner FROM dual;
SELECT ora_login_user = upper(session_user) AS login_user, ora_instance_num, ora_database_name = upper(current_database()) AS database FROM dual;
DECLARE
  texts ora_name_list_t;
BEGIN
  RAISE INFO '% %', ora_sql_txt(texts), ora_grantee(texts);
END;
/
DROP TRIGGER renamed_ddl;
DROP TRIGGER after_ddl;
DROP TRIGGER after_ddl;
DROP TRIGGER IF EXISTS after_ddl;

-- Some of the events, and a condition
CREATE TRIGGER some_events AFTER CREATE OR DROP OR RENAME ON SCHEMA WHEN (ora_dict_obj_name LIKE 'T%')
BEGIN write_log(ora_sysevent || ' ' || ora_dict_obj_name); END;
/
CREATE TABLE t2 (a int);
ALTER TABLE t2 ADD b int;
RENAME t2 TO x2;
DROP TABLE x2;
SELECT msg FROM log ORDER BY id;
DELETE FROM log;
DROP TRIGGER some_events;

-- Privileges
CREATE TRIGGER rights BEFORE GRANT OR REVOKE ON SCHEMA
DECLARE
  names ora_name_list_t;
  privs ora_name_list_t;
  n PLS_INTEGER;
  msg varchar2(1000);
BEGIN
  n := ora_privilege_list(privs);
  FOR i IN 1 .. n LOOP msg := msg || ' ' || privs(i); END LOOP;
  IF ora_sysevent = 'GRANT' THEN
    n := ora_grantee(names);
    msg := msg || ' to';
  ELSE
    n := ora_revokee(names);
    msg := msg || ' from';
  END IF;
  FOR i IN 1 .. n LOOP msg := msg || ' ' || names(i); END LOOP;
  RAISE INFO '% on %:%, grant option %', ora_sysevent, ora_dict_obj_name, msg, ora_with_grant_option;
END;
/
GRANT SELECT, INSERT ON t1 TO regress_ddl_other, regress_ddl_admin;
GRANT UPDATE ON t1 TO regress_ddl_other WITH GRANT OPTION;
GRANT ALL ON t1 TO PUBLIC;
REVOKE INSERT ON t1 FROM regress_ddl_other;
REVOKE ALL ON t1 FROM PUBLIC;
DROP TRIGGER rights;

-- Columns
CREATE TRIGGER cols BEFORE ALTER ON SCHEMA
BEGIN
  IF ora_dict_obj_type = 'TABLE' THEN
    RAISE INFO 'alter A %, alter B %, drop A %, drop B %', ora_is_alter_column('A'), ora_is_alter_column('B'),
      ora_is_drop_column('A'), ora_is_drop_column('B');
  END IF;
END;
/
ALTER TABLE t1 MODIFY (b varchar2(20));
ALTER TABLE t1 DROP COLUMN b;
ALTER TABLE t1 ADD (d int);
DROP TRIGGER cols;

--
-- An error stops or undoes the command
--
CREATE TRIGGER no_drop BEFORE DROP ON SCHEMA
BEGIN
  RAISE_APPLICATION_ERROR(-20001, 'do not drop ' || ora_dict_obj_name);
END;
/
DROP TABLE t1;
SELECT count(*) FROM t1;
DROP TRIGGER no_drop;
CREATE TRIGGER no_create AFTER CREATE ON SCHEMA
CALL raise_application_error(-20002, 'do not create ' || ora_dict_obj_name)
/
CREATE TABLE t2 (a int);
SELECT * FROM t2;
DROP TRIGGER no_create;

--
-- The body can change or drop the object of the command
--
CREATE TABLE victim (a int);
CREATE TRIGGER meddle BEFORE ALTER OR DROP ON SCHEMA WHEN (ora_dict_obj_name = 'VICTIM')
BEGIN
  IF ora_sysevent = 'ALTER' THEN
    EXECUTE IMMEDIATE 'COMMENT ON TABLE ddl_user.victim IS ''x''';
    EXECUTE IMMEDIATE 'CREATE TABLE ddl_user.other AS SELECT 1 AS x';
  ELSE
    EXECUTE IMMEDIATE 'ALTER TABLE ddl_user.victim RENAME TO victim2';
    EXECUTE IMMEDIATE 'CREATE TABLE ddl_user.victim (new_one int)';
    EXECUTE IMMEDIATE 'ALTER TABLE ddl_user.victim2 ADD c int';
  END IF;
END;
/
-- drops the new one
DROP TABLE victim;
SELECT * FROM victim;
SELECT * FROM victim2;
DROP TABLE victim2;
CREATE TABLE victim (a int);
CREATE OR REPLACE TRIGGER meddle BEFORE ALTER OR DROP ON SCHEMA WHEN (ora_dict_obj_name = 'VICTIM')
BEGIN
  IF ora_sysevent = 'ALTER' THEN
    EXECUTE IMMEDIATE 'DROP TABLE ddl_user.victim';
  ELSE
    EXECUTE IMMEDIATE 'CREATE TABLE ddl_user.was_dropped (a int)';
  END IF;
END;
/
ALTER TABLE victim ADD b int;
SELECT * FROM victim;
SELECT * FROM was_dropped;
CREATE OR REPLACE TRIGGER meddle BEFORE ALTER ON SCHEMA WHEN (ora_dict_obj_name = 'VICTIM')
BEGIN
  EXECUTE IMMEDIATE 'DROP TABLE ddl_user.victim';
  EXECUTE IMMEDIATE 'CREATE TABLE ddl_user.victim (b varchar2(10), c int)';
END;
/
ALTER TABLE victim ADD d int;
SELECT * FROM victim;
DROP TRIGGER meddle;
-- a trigger that drops another one, and itself
CREATE TRIGGER a_drops BEFORE CREATE ON SCHEMA
BEGIN
  EXECUTE IMMEDIATE 'DROP TRIGGER ddl_user.b_dropped';
  EXECUTE IMMEDIATE 'DROP TRIGGER ddl_user.a_drops';
  RAISE INFO 'dropped';
END;
/
CREATE TRIGGER b_dropped BEFORE CREATE ON SCHEMA BEGIN RAISE INFO 'still here'; END;
/
CREATE TABLE t2 (a int);
SELECT stgname FROM pg_system_trigger ORDER BY 1;
DROP TABLE t2, victim;

--
-- Routines and dynamic SQL, also with a plan that is used again
--
CREATE TRIGGER logger AFTER CREATE ON SCHEMA
BEGIN write_log(ora_sysevent || ' ' || ora_dict_obj_name); END;
/
CREATE PROCEDURE make_tables(n int) IS
BEGIN
  FOR i IN 1 .. n LOOP
    EXECUTE IMMEDIATE 'CREATE TABLE dyn' || i || ' (a int)';
  END LOOP;
END;
/
CALL make_tables(2);
SET ivorysql.compatible_mode = pg;
CREATE FUNCTION cached() RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  CREATE TABLE again (a int);
  DROP TABLE again;
END $$;
/
SET ivorysql.compatible_mode = oracle;
SELECT cached();
SELECT cached();
SELECT msg FROM log ORDER BY id;
DELETE FROM log;
DROP TABLE dyn1, dyn2;
DROP FUNCTION cached;
DROP PROCEDURE make_tables;
-- a rollback also takes back what the trigger did
BEGIN;
CREATE TABLE undone (a int);
ROLLBACK;
SELECT msg FROM log ORDER BY id;
-- unless it has an autonomous transaction
CREATE OR REPLACE TRIGGER logger AFTER CREATE ON SCHEMA
DECLARE
  PRAGMA AUTONOMOUS_TRANSACTION;
BEGIN
  write_log('autonomous ' || ora_dict_obj_name);
  COMMIT;
END;
/
BEGIN;
CREATE TABLE undone (a int);
ROLLBACK;
SELECT msg FROM log ORDER BY id;
DELETE FROM log;

--
-- A trigger that calls itself ends with an error
--
CREATE OR REPLACE TRIGGER logger AFTER COMMENT ON SCHEMA
BEGIN EXECUTE IMMEDIATE 'COMMENT ON TABLE ddl_user.log IS ''x'''; END;
/
\set VERBOSITY terse
COMMENT ON TABLE log IS 'y';
\set VERBOSITY default
DROP TRIGGER logger;

--
-- The body runs as the owner, and can't get out of that
--
RESET ROLE;
SET ROLE regress_ddl_user;
CREATE FUNCTION own_f RETURN varchar2 IS BEGIN RETURN 'own function'; END;
/
CREATE TRIGGER rights BEFORE CREATE ON SCHEMA
BEGIN
  RAISE INFO 'user %, search_path %, %', current_user, current_setting('search_path'), own_f();
  EXECUTE IMMEDIATE 'SET search_path = ddl_other';
  EXECUTE IMMEDIATE 'SET work_mem = ''123kB''';
  EXECUTE IMMEDIATE 'ALTER SESSION SET nls_date_format = ''YYYY''';
END;
/
SET search_path = public, ddl_user;
SHOW search_path;
CREATE TABLE ddl_user.t3 (a int);
SHOW search_path;
SHOW nls_date_format;
SELECT current_setting('work_mem') = '123kB' AS changed;
DROP TABLE ddl_user.t3;
SET search_path = ddl_user;
CREATE OR REPLACE TRIGGER rights BEFORE CREATE ON SCHEMA BEGIN EXECUTE IMMEDIATE 'RESET ROLE'; END;
/
CREATE TABLE t2 (a int);
CREATE OR REPLACE TRIGGER rights BEFORE CREATE ON SCHEMA BEGIN EXECUTE IMMEDIATE 'SET ROLE NONE'; END;
/
CREATE TABLE t2 (a int);
CREATE OR REPLACE TRIGGER rights BEFORE CREATE ON SCHEMA
BEGIN EXECUTE IMMEDIATE 'SET SESSION AUTHORIZATION DEFAULT'; END;
/
CREATE TABLE t2 (a int);
CREATE OR REPLACE TRIGGER rights BEFORE CREATE ON SCHEMA BEGIN PERFORM set_config('role', 'none', false); END;
/
CREATE TABLE t2 (a int);
CREATE OR REPLACE TRIGGER rights BEFORE CREATE ON SCHEMA WHEN (set_config('role', 'none', false) IS NOT NULL) BEGIN NULL; END;
/
CREATE TABLE t2 (a int);
CREATE OR REPLACE TRIGGER rights BEFORE CREATE ON SCHEMA BEGIN COMMIT; END;
/
CREATE TABLE t2 (a int);
SELECT current_user;
CREATE OR REPLACE TRIGGER rights BEFORE CREATE ON SCHEMA BEGIN RAISE INFO '% creates %', current_user, ora_dict_obj_name; END;
/
CREATE TABLE t2 (a int);
-- It doesn't fire for somebody else in this schema, whatever his rights are
GRANT CREATE, USAGE ON SCHEMA ddl_user TO regress_ddl_other;
SET ROLE regress_ddl_other;
CREATE TABLE ddl_user.t5 (a int);
SET ROLE regress_ddl_admin;
CREATE TABLE ddl_user.t6 (a int);
DROP TABLE ddl_user.t5, ddl_user.t6;

--
-- A schema that gets another owner does not take the trigger with it
--
ALTER SCHEMA ddl_user OWNER TO regress_ddl_admin;
CREATE TABLE t7 (a int);
SELECT trigger_name, status FROM dba_triggers WHERE base_object_type = 'SCHEMA' ORDER BY 1;
SELECT pg_get_system_triggerdef(oid) FROM pg_system_trigger ORDER BY stgname;
SET ROLE regress_ddl_user;
CREATE TEMPORARY TABLE t8 (a int);
DROP TABLE t8;
SET ROLE regress_ddl_admin;
ALTER SCHEMA ddl_user OWNER TO regress_ddl_user;
SELECT trigger_name, status FROM dba_triggers WHERE base_object_type = 'SCHEMA' ORDER BY 1;
SET ROLE regress_ddl_user;
CREATE TABLE t9 (a int);
SET ROLE regress_ddl_admin;
REASSIGN OWNED BY regress_ddl_user TO regress_ddl_admin;
CREATE TABLE t10 (a int);
SELECT stgowner::regrole, proowner::regrole
  FROM pg_system_trigger t JOIN pg_proc p ON p.oid = t.stgfoid ORDER BY stgname;
ALTER TRIGGER rights OWNER TO regress_ddl_other;
SELECT stgowner::regrole, proowner::regrole
  FROM pg_system_trigger t JOIN pg_proc p ON p.oid = t.stgfoid ORDER BY stgname;
-- the new owner of the schema writes it again
CREATE OR REPLACE TRIGGER rights BEFORE CREATE ON SCHEMA BEGIN RAISE INFO '% creates %', current_user, ora_dict_obj_name; END;
/
CREATE TABLE t11 (a int);
SELECT stgowner::regrole, proowner::regrole
  FROM pg_system_trigger t JOIN pg_proc p ON p.oid = t.stgfoid ORDER BY stgname;
-- nobody can change the body behind its back
ALTER FUNCTION "rights$trigger" OWNER TO regress_ddl_other;
ALTER FUNCTION "rights$trigger" RENAME TO x;
ALTER FUNCTION "rights$trigger" SECURITY INVOKER;
CREATE OR REPLACE FUNCTION "rights$trigger" RETURN int IS BEGIN RETURN 1; END;
/
DROP FUNCTION "rights$trigger";
SELECT "rights$trigger"();
CREATE EVENT TRIGGER regress_steal ON ddl_command_start EXECUTE FUNCTION "rights$trigger"();
SET ROLE regress_ddl_other;
ALTER TRIGGER ddl_user.rights DISABLE;
ALTER TRIGGER ddl_user.rights OWNER TO regress_ddl_other;
DROP TRIGGER ddl_user.rights;
CREATE OR REPLACE TRIGGER ddl_user.rights BEFORE CREATE ON ddl_user.SCHEMA BEGIN NULL; END;
/
CREATE OR REPLACE TRIGGER ddl_user.rights BEFORE CREATE ON ddl_other.SCHEMA BEGIN NULL; END;
/
CREATE TRIGGER ddl_other.foreign_schema BEFORE CREATE ON ddl_admin.SCHEMA BEGIN NULL; END;
/
CREATE TRIGGER ddl_other.whole_database BEFORE CREATE ON DATABASE BEGIN NULL; END;
/
SET ROLE regress_ddl_admin;
DROP TRIGGER rights;

--
-- What can't be done
--
CREATE TRIGGER wrong BEFORE STARTUP ON DATABASE BEGIN NULL; END;
/
CREATE TRIGGER wrong AFTER SERVERERROR ON DATABASE BEGIN NULL; END;
/
CREATE TRIGGER wrong BEFORE INSERT ON SCHEMA BEGIN NULL; END;
/
CREATE TRIGGER wrong BEFORE CREATE ON log BEGIN NULL; END;
/
CREATE TRIGGER wrong BEFORE LOGON ON DATABASE BEGIN NULL; END;
/
CREATE TRIGGER wrong AFTER LOGOFF ON SCHEMA BEGIN NULL; END;
/
CREATE TRIGGER wrong AFTER LOGON OR CREATE ON SCHEMA BEGIN NULL; END;
/
CREATE TRIGGER wrong AFTER LOGON OR INSERT ON SCHEMA BEGIN NULL; END;
/
CREATE TRIGGER wrong AFTER LOGON ON log BEGIN NULL; END;
/
CREATE TRIGGER wrong INSTEAD OF CREATE ON SCHEMA BEGIN NULL; END;
/
CREATE TRIGGER wrong BEFORE CREATE ON SCHEMA FOR EACH ROW BEGIN NULL; END;
/
CREATE TRIGGER wrong BEFORE CREATE ON SCHEMA BEGIN :NEW.a := 1; END;
/
CREATE TRIGGER wrong BEFORE CREATE ON SCHEMA WHEN (NEW.a = 1) BEGIN NULL; END;
/
CREATE TRIGGER wrong BEFORE CREATE ON pg_catalog.SCHEMA BEGIN NULL; END;
/
CREATE TRIGGER wrong BEFORE CREATE ON sys.SCHEMA BEGIN NULL; END;
/
CREATE TRIGGER wrong BEFORE CREATE ON ddl_nothing.SCHEMA BEGIN NULL; END;
/
CREATE TRIGGER wrong BEFORE CREATE ON SCHEMA BEGIN this is wrong; END;
/
SELECT count(*) FROM pg_system_trigger;
-- a table trigger and one on a schema can't have the same name
CREATE TRIGGER same BEFORE INSERT ON log BEGIN NULL; END;
/
CREATE TRIGGER same BEFORE CREATE ON SCHEMA BEGIN NULL; END;
/
DROP TRIGGER same;
CREATE TRIGGER same BEFORE CREATE ON SCHEMA BEGIN NULL; END;
/
CREATE TRIGGER same BEFORE INSERT ON log BEGIN NULL; END;
/
CREATE TRIGGER same BEFORE CREATE ON SCHEMA BEGIN NULL; END;
/
-- a table with such a name is no keyword
CREATE TABLE database (a int);
CREATE TRIGGER on_table BEFORE INSERT ON ddl_user.database BEGIN RAISE INFO 'table'; END;
/
INSERT INTO database VALUES (1);
DROP TABLE database;
DROP TRIGGER same;

--
-- The schema public belongs to the owner of the database
--
CREATE TRIGGER public.in_public BEFORE CREATE ON public.SCHEMA BEGIN NULL; END;
/
SET ROLE regress_ddl_user;
CREATE TRIGGER public.in_public BEFORE CREATE ON public.SCHEMA BEGIN NULL; END;
/
SET ROLE regress_ddl_admin;
SELECT stgowner = (SELECT datdba FROM pg_database WHERE datname = current_database()) AS owner_of_database
  FROM pg_system_trigger;
SELECT quote_ident(current_database()) AS db, datdba::regrole AS dba FROM pg_database WHERE datname = current_database() \gset
ALTER DATABASE :db OWNER TO regress_ddl_user;
SELECT trigger_name, status FROM dba_triggers WHERE base_object_type = 'SCHEMA' ORDER BY 1;
SET ROLE regress_ddl_user;
CREATE TRIGGER public.in_public2 BEFORE CREATE ON public.SCHEMA BEGIN RAISE INFO 'owner of the database'; END;
/
CREATE TABLE public.ddl_t1 (a int);
DROP TABLE public.ddl_t1;
DROP TRIGGER public.in_public2;
SET ROLE regress_ddl_admin;
ALTER DATABASE :db OWNER TO :dba;
SELECT trigger_name, status FROM dba_triggers WHERE base_object_type = 'SCHEMA' ORDER BY 1;
DROP TRIGGER public.in_public;

--
-- ON DATABASE
--
CREATE TRIGGER ddl_admin.everything AFTER DDL ON DATABASE
DECLARE
  texts ora_name_list_t;
  n PLS_INTEGER := ora_sql_txt(texts);
  msg varchar2(4000);
BEGIN
  FOR i IN 1 .. n LOOP msg := msg || texts(i); END LOOP;
  RAISE INFO '%: % % %: %', current_user, ora_sysevent, ora_dict_obj_type, ora_dict_obj_name, msg;
END;
/
SET search_path = ddl_admin;
SET ROLE regress_ddl_user;
CREATE TEMPORARY TABLE t1 (a int);
SELECT current_user;
SET ROLE regress_ddl_admin;
-- no secrets
CREATE USER regress_ddl_u1 IDENTIFIED BY secret1;
ALTER USER regress_ddl_u1 IDENTIFIED BY secret2;
CREATE ROLE regress_ddl_r1 PASSWORD 'secret3';
ALTER ROLE regress_ddl_r1 PASSWORD 'secret4';
GRANT regress_ddl_r1 TO regress_ddl_u1;
REVOKE regress_ddl_r1 FROM regress_ddl_u1;
CREATE FOREIGN DATA WRAPPER regress_ddl_fdw OPTIONS (a 'secret5');
CREATE SERVER regress_ddl_srv FOREIGN DATA WRAPPER regress_ddl_fdw OPTIONS (password 'secret6');
CREATE USER MAPPING FOR regress_ddl_r1 SERVER regress_ddl_srv OPTIONS (password 'secret7');
ALTER USER MAPPING FOR regress_ddl_r1 SERVER regress_ddl_srv OPTIONS (SET password 'secret8');
DROP USER MAPPING FOR regress_ddl_r1 SERVER regress_ddl_srv;
DROP SERVER regress_ddl_srv;
DROP FOREIGN DATA WRAPPER regress_ddl_fdw;
DROP ROLE regress_ddl_r1;
-- objects that don't exist
DROP USER IF EXISTS regress_ddl_nobody;
DROP TABLE IF EXISTS ddl_nowhere.nothing, nothing;
DROP FUNCTION IF EXISTS nothing(nothing);
DROP TYPE IF EXISTS ddl_nowhere.nothing;
DROP PACKAGE IF EXISTS nothing;
DROP TRIGGER IF EXISTS nothing;
DROP TRIGGER IF EXISTS nothing ON nothing;
ALTER TABLE IF EXISTS nothing ADD a int;
-- no secrets of another command in the same string
CREATE TABLE t2 (a int)\; ALTER ROLE regress_ddl_other PASSWORD 'secret9'\; DROP TABLE t2;
ALTER ROLE regress_ddl_other PASSWORD NULL;
-- commands that use several transactions, or can't be in one
CREATE TABLE t2 (a int, b int);
CREATE INDEX CONCURRENTLY t2_a ON t2 (a);
REINDEX INDEX CONCURRENTLY t2_a;
REINDEX TABLE CONCURRENTLY t2;
DROP INDEX CONCURRENTLY t2_a;
CREATE TABLE t3 (a int);
ANALYZE t2, t3;
VACUUM t2, t3;
VACUUM ANALYZE t2;
CREATE TABLE pt (a int) PARTITION BY RANGE (a) (PARTITION p1 VALUES LESS THAN (10), PARTITION p2 VALUES LESS THAN (20));
ALTER TABLE pt SPLIT PARTITION p2 AT (15) INTO (PARTITION p2, PARTITION p3);
ALTER TABLE ONLY pt DETACH PARTITION pt_p3 CONCURRENTLY;
-- one event for a command that has parts
CREATE SCHEMA ddl_parts CREATE TABLE in_schema (id int PRIMARY KEY);
DROP SCHEMA ddl_parts CASCADE;
CREATE MATERIALIZED VIEW mv AS SELECT a FROM t2;
CREATE UNIQUE INDEX mv_a ON mv (a);
REFRESH MATERIALIZED VIEW CONCURRENTLY mv;
CREATE TYPE obj AS OBJECT (a int);
/
-- and none for the commands of an extension
CREATE TABLE rp (a int PRIMARY KEY);
REPACK rp;
CLUSTER rp USING rp_pkey;
DROP TABLE rp;
CREATE EXTENSION amcheck;
DROP EXTENSION amcheck;
DROP TABLE t2, t3, pt, pt_p3 CASCADE;
DROP TYPE obj;
-- BEFORE
CREATE OR REPLACE TRIGGER ddl_admin.everything BEFORE DDL ON DATABASE
BEGIN RAISE INFO '% % %', ora_sysevent, ora_dict_obj_type, ora_dict_obj_name; END;
/
CREATE TABLE t2 (a int, b int);
CREATE INDEX CONCURRENTLY t2_a ON t2 (a);
REINDEX INDEX CONCURRENTLY t2_a;
ANALYZE t2, t2;
DROP INDEX CONCURRENTLY t2_a;
VACUUM t2;
-- an error there
CREATE OR REPLACE TRIGGER ddl_admin.everything BEFORE DDL ON DATABASE
CALL raise_application_error(-20003, 'no DDL today')
/
CREATE INDEX CONCURRENTLY t2_a ON t2 (a);
ALTER USER regress_ddl_u1 IDENTIFIED BY secret2;
DROP USER regress_ddl_u1;
-- the ways out
SET event_triggers = off;
DROP USER regress_ddl_u1;
RESET event_triggers;
ALTER TRIGGER ddl_admin.everything DISABLE;
DROP TABLE t2;
ALTER TRIGGER ddl_admin.everything ENABLE;
DROP TABLE t2;
-- an error after a command that uses several transactions
ALTER TRIGGER ddl_admin.everything DISABLE;
CREATE TABLE t2 (a int, b int);
CREATE TABLE pt (a int) PARTITION BY RANGE (a);
CREATE TABLE pt_1 PARTITION OF pt FOR VALUES FROM (1) TO (10);
CREATE INDEX t2_b ON t2 (b);
CREATE OR REPLACE TRIGGER ddl_admin.everything AFTER DDL ON DATABASE
CALL raise_application_error(-20004, 'not after this')
/
CREATE INDEX CONCURRENTLY t2_a ON t2 (a);
REINDEX INDEX CONCURRENTLY t2_b;
DROP INDEX CONCURRENTLY t2_b;
ALTER TABLE pt DETACH PARTITION pt_1 CONCURRENTLY;
SELECT indexrelid::regclass, indisvalid, indisready, indislive FROM pg_index WHERE indrelid = 't2'::regclass ORDER BY 1;
SELECT inhrelid::regclass, inhdetachpending FROM pg_inherits WHERE inhparent = 'pt'::regclass;
-- there are only BEFORE triggers for databases and the like
ALTER DATABASE ddl_nowhere SET TABLESPACE pg_default;
CREATE OR REPLACE TRIGGER ddl_admin.everything BEFORE DDL ON DATABASE
BEGIN RAISE INFO '% % %', ora_sysevent, ora_dict_obj_type, ora_dict_obj_name; END;
/
ALTER DATABASE ddl_nowhere SET TABLESPACE pg_default;
-- how to go on after the errors
REINDEX INDEX CONCURRENTLY t2_a;
DROP INDEX CONCURRENTLY t2_b;
ALTER TABLE pt DETACH PARTITION pt_1 FINALIZE;
SELECT indexrelid::regclass, indisvalid FROM pg_index WHERE indrelid = 't2'::regclass;
DROP TABLE t2, pt, pt_1;
-- WHEN finds names as the body does
ALTER TRIGGER ddl_admin.everything DISABLE;
CREATE TABLE ddl_admin.place AS SELECT 'schema of the trigger' AS name;
CREATE TABLE ddl_user.place AS SELECT 'schema of the session' AS name;
CREATE FUNCTION ddl_admin.place(caller varchar2) RETURN boolean AUTHID CURRENT_USER IS
  n varchar2(100);
BEGIN
  EXECUTE IMMEDIATE 'SELECT name FROM place' INTO n;
  RAISE INFO '%: %, %, %', caller, n, current_setting('search_path'), current_setting('ivorysql.compatible_mode');
  PERFORM set_config('work_mem', '123kB', false);
  RETURN true;
END;
/
CREATE OR REPLACE TRIGGER ddl_admin.everything AFTER DDL ON DATABASE WHEN (ddl_admin.place('WHEN'))
DECLARE b boolean;
BEGIN
  RAISE INFO 'work_mem is changed: %', current_setting('work_mem') = '123kB';
  b := ddl_admin.place('body');
END;
/
SET search_path = ddl_user;
CREATE TABLE for_place (a int);
SELECT current_setting('work_mem') = '123kB' AS changed, current_setting('search_path') AS path;
SET ivorysql.compatible_mode = pg;
DROP TABLE for_place;
SHOW ivorysql.compatible_mode;
SET ivorysql.compatible_mode = oracle;
SET search_path = ddl_admin;
CREATE OR REPLACE TRIGGER ddl_admin.everything BEFORE DDL ON DATABASE DISABLE
CALL raise_application_error(-20003, 'no DDL today')
/
DROP FUNCTION ddl_admin.place(varchar2);
DROP TABLE ddl_user.place, ddl_admin.place;
ALTER TRIGGER ddl_admin.everything ENABLE;
-- its owner must be a superuser
ALTER TRIGGER ddl_admin.everything OWNER TO regress_ddl_other;
ALTER TRIGGER ddl_admin.everything DISABLE;
REASSIGN OWNED BY regress_ddl_admin TO regress_ddl_other;
ALTER TRIGGER ddl_admin.everything OWNER TO regress_ddl_admin;
SET ROLE regress_ddl_other;
ALTER TRIGGER ddl_admin.everything DISABLE;
DROP TRIGGER ddl_admin.everything;
RESET ROLE;
ALTER TRIGGER ddl_admin.everything DISABLE;
ALTER ROLE regress_ddl_admin NOSUPERUSER;
ALTER TRIGGER ddl_admin.everything ENABLE;
ALTER ROLE regress_ddl_other NOLOGIN;
SELECT trigger_name, status FROM dba_triggers WHERE base_object_type LIKE 'DATABASE%' ORDER BY 1;
ALTER TRIGGER ddl_admin.everything DISABLE;
ALTER ROLE regress_ddl_admin SUPERUSER;
SET ROLE regress_ddl_admin;

--
-- Dictionary and definitions
--
CREATE TRIGGER ddl_admin.for_schema AFTER GRANT OR ALTER OR REVOKE OR CREATE ON ddl_admin.SCHEMA
WHEN (ora_dict_obj_name <> 'X')
DECLARE
  n int; -- comment
BEGIN
  n := 1;
END for_schema;
/
\x
SELECT * FROM dba_triggers WHERE owner = 'DDL_ADMIN' OR trigger_name IN ('EVERYTHING', 'FOR_SCHEMA') ORDER BY trigger_name;
\x
SELECT object_type, object_name, status FROM dba_objects WHERE object_name IN ('EVERYTHING', 'FOR_SCHEMA', 'FOR_SCHEMA$TRIGGER') ORDER BY 1, 2;
SELECT type, line, text FROM dba_source WHERE name = 'FOR_SCHEMA' ORDER BY line;
SELECT pg_get_system_triggerdef(oid) FROM pg_system_trigger ORDER BY stgname;
-- see contrib/ivorysql_ora/t/011_system_triggers.pl for these
CREATE TRIGGER for_logon AFTER LOGON ON SCHEMA DISABLE BEGIN NULL; END;
/
CREATE TRIGGER for_logoff BEFORE LOGOFF ON SCHEMA DISABLE BEGIN NULL; END;
/
SELECT trigger_name, trigger_type, triggering_event, description FROM user_triggers WHERE triggering_event LIKE 'LOG%' ORDER BY 1;
DROP TRIGGER for_logon;
DROP TRIGGER for_logoff;
SELECT pg_get_functiondef('ddl_admin."for_schema$trigger"'::regproc);
SELECT pg_describe_object('pg_system_trigger'::regclass, oid, 0), type, identity
  FROM pg_system_trigger, pg_identify_object('pg_system_trigger'::regclass, oid, 0) ORDER BY stgname;
SELECT pg_describe_object(classid, objid, objsubid) AS obj, pg_describe_object(refclassid, refobjid, refobjsubid) AS ref, deptype
  FROM pg_depend
 WHERE (classid = 'pg_system_trigger'::regclass OR refclassid = 'pg_system_trigger'::regclass)
   AND refclassid IN ('pg_system_trigger'::regclass, 'pg_namespace'::regclass)
 ORDER BY pg_describe_object(classid, objid, objsubid) COLLATE "C", refobjid;

-- Dropping the schema, or all of a role
CREATE SCHEMA ddl_dropped;
CREATE TRIGGER ddl_other.for_dropped BEFORE DDL ON ddl_dropped.SCHEMA BEGIN NULL; END;
/
CREATE TRIGGER ddl_dropped.in_dropped BEFORE DDL ON ddl_other.SCHEMA BEGIN NULL; END;
/
DROP SCHEMA ddl_dropped;
DROP SCHEMA ddl_dropped CASCADE;
SELECT stgname FROM pg_system_trigger ORDER BY 1;
SET ROLE regress_ddl_other;
CREATE TRIGGER ddl_other.to_drop BEFORE DDL ON ddl_other.SCHEMA BEGIN NULL; END;
/
RESET ROLE;
DROP ROLE regress_ddl_other;
DROP OWNED BY regress_ddl_other;
SELECT stgname FROM pg_system_trigger ORDER BY 1;

-- PostgreSQL mode: the trigger fires, and its body is still that of Oracle mode
SET ROLE regress_ddl_admin;
SET search_path = ddl_admin;
CREATE OR REPLACE TRIGGER ddl_admin.for_schema AFTER CREATE ON ddl_admin.SCHEMA WHEN ('' IS NULL)
DECLARE
  texts ora_name_list_t;
  n PLS_INTEGER := ora_sql_txt(texts);
BEGIN
  IF '' IS NULL THEN RAISE INFO '% % %: % %', ora_dict_obj_type, ora_dict_obj_name, 7 / 2, n, texts(1); END IF;
END for_schema;
/
SET ivorysql.compatible_mode = pg;
CREATE TABLE in_pg (a int, b text DEFAULT '');
CREATE TABLE "IN_PG" (a int);
SELECT '' IS NULL AS is_null, 7 / 2 AS quotient;
SET ivorysql.compatible_mode = oracle;

RESET ROLE;
RESET search_path;
SET client_min_messages = warning;
DROP SCHEMA ddl_user CASCADE;
DROP SCHEMA ddl_admin CASCADE;
DROP OWNED BY regress_ddl_user, regress_ddl_admin;
DROP ROLE regress_ddl_user, regress_ddl_other, regress_ddl_admin;
RESET client_min_messages;
SELECT count(*) FROM pg_system_trigger;
