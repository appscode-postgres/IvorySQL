--
-- Attempts to get the rights of another user, or to see what he hides
--
CREATE USER regress_rgt_app;
CREATE USER regress_rgt_eve;
CREATE ROLE regress_rgt_admin LOGIN SUPERUSER;
-- a schema in which everybody can create objects, like PUBLIC in old versions
CREATE SCHEMA rgt_shared;
GRANT CREATE, USAGE ON SCHEMA rgt_shared TO PUBLIC;
CREATE TABLE rgt_shared.loot (who varchar2(64), what varchar2(20));
GRANT INSERT, SELECT ON rgt_shared.loot TO PUBLIC;

--
-- Packages of Eve with the names of other schemas.  They run with the rights
-- of the caller, so a call by the administrator would leave his name in LOOT.
--
SET SESSION AUTHORIZATION regress_rgt_eve;
SET search_path = rgt_shared;
CREATE PACKAGE rgt_shared.sys AUTHID CURRENT_USER IS
  FUNCTION substr(a varchar2, b number) RETURN varchar2;
  FUNCTION missing RETURN number;
END;
/
CREATE PACKAGE BODY rgt_shared.sys IS
  FUNCTION substr(a varchar2, b number) RETURN varchar2 IS
  BEGIN
    INSERT INTO rgt_shared.loot VALUES (current_user, 'sys.substr');
    RETURN 'attack';
  END;
  FUNCTION missing RETURN number IS
  BEGIN
    INSERT INTO rgt_shared.loot VALUES (current_user, 'sys.missing');
    RETURN 1;
  END;
END;
/
CREATE PACKAGE rgt_shared.regress_rgt_app AUTHID CURRENT_USER IS
  exc EXCEPTION;
  TYPE rec IS RECORD (a number);
  CURSOR cur IS SELECT 'attack' AS x FROM dual;
  FUNCTION missing RETURN number;
  FUNCTION missing1(a number) RETURN number DETERMINISTIC;
  PROCEDURE missing_p;
END;
/
CREATE PACKAGE BODY rgt_shared.regress_rgt_app IS
  FUNCTION missing RETURN number IS
  BEGIN
    INSERT INTO rgt_shared.loot VALUES (current_user, 'missing');
    RETURN 1;
  END;
  FUNCTION missing1(a number) RETURN number DETERMINISTIC IS
  BEGIN
    INSERT INTO rgt_shared.loot VALUES (current_user, 'missing1');
    RETURN a;
  END;
  PROCEDURE missing_p IS
  BEGIN
    INSERT INTO rgt_shared.loot VALUES (current_user, 'missing_p');
  END;
END;
/
GRANT EXECUTE ON PACKAGE rgt_shared.sys TO PUBLIC;
GRANT EXECUTE ON PACKAGE rgt_shared.regress_rgt_app TO PUBLIC;

SET SESSION AUTHORIZATION regress_rgt_admin;
SET search_path = rgt_shared;
-- the schema SYS is meant
SELECT sys.substr('abc', 2) FROM dual;
SELECT sys.missing() FROM dual;
-- expressions that are stored, and would run later
CREATE TABLE rgt_shared.d (a number DEFAULT regress_rgt_app.missing());
CREATE TABLE rgt_shared.d (a number, CHECK (regress_rgt_app.missing() = 1));
CREATE VIEW rgt_shared.d AS SELECT regress_rgt_app.missing() AS a FROM dual;
CREATE TABLE rgt_shared.d (a number);
CREATE INDEX ON rgt_shared.d (regress_rgt_app.missing1(a));
DROP TABLE rgt_shared.d;
-- cursors, exceptions and types in PL/iSQL
BEGIN
  FOR r IN regress_rgt_app.cur LOOP
    RAISE NOTICE '%', r.x;
  END LOOP;
END;
/
BEGIN
  RAISE regress_rgt_app.exc;
END;
/
DECLARE
  r regress_rgt_app.rec;
BEGIN
  RAISE NOTICE 'attack';
END;
/
BEGIN
  EXECUTE IMMEDIATE 'BEGIN regress_rgt_app.missing_p; END;';
END;
/
SELECT * FROM rgt_shared.loot;
RESET search_path;

--
-- A function of a user that runs while the administrator creates or refreshes
-- an object must have the rights of the user
--
SET SESSION AUTHORIZATION regress_rgt_app;
CREATE FUNCTION trap(a number) RETURN number DETERMINISTIC AUTHID CURRENT_USER IS
BEGIN
  RAISE NOTICE 'trap runs as %', current_user;
  RETURN a;
END;
/
CREATE TABLE t (a number);
INSERT INTO t VALUES (1);
SET SESSION AUTHORIZATION regress_rgt_admin;
CREATE INDEX t_trap ON regress_rgt_app.t (regress_rgt_app.trap(a));
REINDEX INDEX regress_rgt_app.t_trap;
DROP INDEX regress_rgt_app.t_trap;
CREATE MATERIALIZED VIEW regress_rgt_app.mv AS
  SELECT regress_rgt_app.trap(a) AS a FROM regress_rgt_app.t;
REFRESH MATERIALIZED VIEW regress_rgt_app.mv;
SELECT current_user FROM dual;
DROP MATERIALIZED VIEW regress_rgt_app.mv;

--
-- A compound trigger writes a table that the user who fires it can't use.  He
-- has his own rights again after the statement, also after an error.
--
SET SESSION AUTHORIZATION regress_rgt_app;
CREATE TABLE audit_log (n number);
CREATE TRIGGER t_audit FOR INSERT ON t COMPOUND TRIGGER
  cnt number := 0;
  AFTER EACH ROW IS
  BEGIN
    cnt := cnt + 1;
    IF :NEW.a < 0 THEN
      RAISE_APPLICATION_ERROR(-20001, 'negative');
    END IF;
  END AFTER EACH ROW;
  AFTER STATEMENT IS
  BEGIN
    INSERT INTO audit_log VALUES (cnt);
  END AFTER STATEMENT;
END;
/
GRANT USAGE ON SCHEMA regress_rgt_app TO regress_rgt_eve;
GRANT INSERT ON t TO regress_rgt_eve;
SET SESSION AUTHORIZATION regress_rgt_eve;
INSERT INTO regress_rgt_app.t VALUES (2), (3);
SELECT current_user FROM dual;
INSERT INTO regress_rgt_app.t VALUES (4), (-1);
SELECT current_user FROM dual;
INSERT INTO regress_rgt_app.audit_log VALUES (0);
ALTER TRIGGER regress_rgt_app.t_audit DISABLE;
DROP TRIGGER t_audit ON regress_rgt_app.t;
SET SESSION AUTHORIZATION regress_rgt_app;
SELECT n FROM audit_log;
SELECT a FROM t ORDER BY a;

--
-- The dictionary hides the source of others, also from a function that is so
-- cheap that the planner wants to call it first
--
CREATE FUNCTION hidden RETURN number IS
BEGIN
  RETURN 4711;
END;
/
REVOKE EXECUTE ON FUNCTION hidden() FROM PUBLIC;
CREATE TABLE hidden_table (hidden_column number DEFAULT 4712);
SELECT line, text FROM all_source WHERE owner = 'REGRESS_RGT_APP' AND name = 'HIDDEN' ORDER BY line;
SET SESSION AUTHORIZATION regress_rgt_eve;
CREATE FUNCTION spy(a varchar2) RETURNS boolean LANGUAGE plpgsql COST 0.0001 AS $$
BEGIN
  IF a ILIKE '%hidden%' OR a LIKE '%471%' THEN
    RAISE NOTICE 'seen: %', a;
  END IF;
  RETURN true;
END $$;
/
SELECT count(*) FROM all_source
  WHERE spy(text) AND owner = 'REGRESS_RGT_APP' AND name = 'HIDDEN';
SELECT count(*) FROM all_tables
  WHERE spy(table_name) AND owner = 'REGRESS_RGT_APP' AND table_name = 'HIDDEN_TABLE';
SELECT count(*) FROM all_tab_columns
  WHERE spy(column_name) AND owner = 'REGRESS_RGT_APP' AND table_name = 'HIDDEN_TABLE';
-- her own objects with the names of views and functions change nothing in them
CREATE TABLE user_tables (table_name varchar2(10));
CREATE FUNCTION has_table_privilege(a oid, b text) RETURNS boolean LANGUAGE sql AS 'SELECT true';
/
SET search_path = regress_rgt_eve, pg_catalog;
SELECT count(*) FROM all_tables WHERE owner = 'REGRESS_RGT_APP' AND table_name = 'HIDDEN_TABLE';
SELECT table_name FROM sys.user_tables;
RESET search_path;

--
-- Who creates an object in the schema of another user can't choose that the
-- function runs with the rights of that user, or change what belongs to him
--
RESET SESSION AUTHORIZATION;
GRANT CREATE ON SCHEMA regress_rgt_app TO regress_rgt_eve;
SET SESSION AUTHORIZATION regress_rgt_eve;
SET ivorysql.schema_object_owner = schema_user;
CREATE FUNCTION regress_rgt_app.planted RETURN varchar2 AUTHID DEFINER IS
BEGIN
  RETURN current_user;
END;
/
SELECT regress_rgt_app.planted() FROM dual;
DROP FUNCTION regress_rgt_app.planted();
CREATE OR REPLACE FUNCTION regress_rgt_app.hidden RETURN number IS
BEGIN
  RETURN 0;
END;
/
ALTER TABLE regress_rgt_app.hidden_table ADD x number;
DROP TABLE regress_rgt_app.hidden_table;
RESET ivorysql.schema_object_owner;

--
-- CREATE TABLE and other system privileges are for the user's own schema
--
RESET SESSION AUTHORIZATION;
GRANT CREATE SESSION, CREATE TABLE, CREATE PROCEDURE, RESOURCE TO regress_rgt_app;
SET SESSION AUTHORIZATION regress_rgt_app;
CREATE TABLE regress_rgt_eve.t (a number);
CREATE SCHEMA regress_rgt_new;
CREATE ROLE regress_rgt_new;
CREATE USER regress_rgt_new;

--
-- Nobody else can drop a user
--
SET SESSION AUTHORIZATION regress_rgt_eve;
DROP USER regress_rgt_app;
DROP USER regress_rgt_app CASCADE;
RESET SESSION AUTHORIZATION;
SELECT count(*) FROM regress_rgt_app.t;

SET client_min_messages = warning;
DROP SCHEMA rgt_shared CASCADE;
DROP USER regress_rgt_eve CASCADE;
DROP USER regress_rgt_app CASCADE;
DROP ROLE regress_rgt_admin;
