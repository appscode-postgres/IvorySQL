--
-- CREATE USER creates a schema with the name of the user, DROP USER drops it
--
CREATE USER regress_us_a;
CREATE USER regress_us_b PASSWORD NULL;
CREATE USER "Regress_us_Mixed";
CREATE ROLE regress_us_role LOGIN;
SELECT nspname, nspowner::regrole AS owner FROM pg_namespace WHERE nspname ILIKE 'regress\_us\_%' ORDER BY 1;

-- a name that is in use
CREATE USER sys;
CREATE USER public;
CREATE USER pg_regress_us;
CREATE SCHEMA regress_us_c;
CREATE USER regress_us_c;
SELECT count(*) FROM pg_roles WHERE rolname = 'regress_us_c';
DROP SCHEMA regress_us_c;

-- it is one transaction
BEGIN;
CREATE USER regress_us_c;
SELECT count(*) FROM pg_namespace WHERE nspname = 'regress_us_c';
ROLLBACK;
SELECT count(*) FROM pg_namespace WHERE nspname = 'regress_us_c';

-- names without a schema are in the user's schema
SHOW search_path;
SET SESSION AUTHORIZATION "Regress_us_Mixed";
CREATE TABLE t (id number);
SELECT 't'::regclass;
SELECT count(*) FROM "Regress_us_Mixed".t;
SET SESSION AUTHORIZATION regress_us_a;
CREATE TABLE t (id number PRIMARY KEY, name varchar2(10), doc clob, no number GENERATED ALWAYS AS IDENTITY);
CREATE INDEX t_name ON t (name);
ALTER TABLE t ADD CHECK (id > 0);
CREATE SEQUENCE s;
CREATE VIEW v AS SELECT * FROM t;
CREATE SYNONYM syn FOR t;
CREATE PACKAGE p IS TYPE r IS TABLE OF t%ROWTYPE; PROCEDURE q; END;
/
CREATE PACKAGE BODY p IS PROCEDURE q IS BEGIN NULL; END; END;
/
CREATE FUNCTION f(a number) RETURN number IS BEGIN RETURN a; END;
/
CREATE TYPE obj AS OBJECT (a number);
/
CREATE TYPE tab AS TABLE OF number;
/
CREATE TRIGGER trg BEFORE INSERT ON t FOR EACH ROW BEGIN :new.name := 'trg'; END;
/
ALTER DEFAULT PRIVILEGES IN SCHEMA regress_us_a GRANT SELECT ON TABLES TO regress_us_role;
CREATE TABLE part (a number) PARTITION BY RANGE (a);
CREATE TABLE part1 PARTITION OF part FOR VALUES FROM (0) TO (10);
INSERT INTO t (id) VALUES (1);
SELECT id, name FROM regress_us_a.t;
SELECT relname, relnamespace::regnamespace FROM pg_class WHERE relowner = 'regress_us_a'::regrole AND relkind IN ('r', 'p', 'v', 'S') ORDER BY 1;
GRANT USAGE ON SCHEMA regress_us_a TO regress_us_b;
GRANT SELECT, REFERENCES ON t TO regress_us_b;

-- CREATE SCHEMA AUTHORIZATION creates objects in the schema of the user
CREATE SCHEMA AUTHORIZATION regress_us_a CREATE TABLE cs (a number) CREATE VIEW csv AS SELECT a FROM cs GRANT SELECT ON csv TO regress_us_b;
SELECT count(*) FROM regress_us_a.csv;
CREATE SCHEMA AUTHORIZATION regress_us_a;
CREATE SCHEMA AUTHORIZATION regress_us_b CREATE TABLE cs (a number);
CREATE SCHEMA regress_us_a AUTHORIZATION regress_us_a;
RESET SESSION AUTHORIZATION;

-- objects of others that depend on the schema
SET SESSION AUTHORIZATION regress_us_b;
CREATE TABLE t (id number REFERENCES regress_us_a.t, n number DEFAULT regress_us_a.f(1));
CREATE TABLE k (id number PRIMARY KEY);
CREATE VIEW v AS SELECT id FROM regress_us_a.t;
CREATE PROCEDURE rowtype_proc(a regress_us_a.t%ROWTYPE) IS BEGIN NULL; END;
/
GRANT USAGE ON SCHEMA regress_us_b TO regress_us_a;
GRANT SELECT, REFERENCES ON k TO regress_us_a WITH GRANT OPTION;
SET SESSION AUTHORIZATION regress_us_a;
CREATE TABLE fk (id number REFERENCES regress_us_b.k);
GRANT SELECT ON regress_us_b.k TO regress_us_role;
RESET SESSION AUTHORIZATION;

-- these can stay without the table
CREATE PUBLIC SYNONYM regress_us_public_syn FOR regress_us_a.t;
SET client_min_messages = error;
CREATE PUBLICATION regress_us_pub FOR TABLE regress_us_a.t;
RESET client_min_messages;

DROP USER regress_us_a;
DROP USER regress_us_a CASCADE;
DROP ROLE regress_us_a CASCADE;
ALTER TABLE regress_us_b.t DROP CONSTRAINT t_id_fkey;
ALTER TABLE regress_us_b.t ALTER n DROP DEFAULT;
DROP VIEW regress_us_b.v;
-- objects of others in the schema
CREATE TABLE regress_us_a.other (a number PRIMARY KEY, b clob);
ALTER TABLE regress_us_a.other OWNER TO regress_us_role;
DROP USER regress_us_a CASCADE;
DROP TABLE regress_us_a.other;
-- a cast has no owner
CREATE CAST (regress_us_a.obj AS text) WITH INOUT;
DROP USER regress_us_a CASCADE;
DROP CAST (regress_us_a.obj AS text);
-- objects of the user in another schema
CREATE SCHEMA regress_us_other;
CREATE TABLE regress_us_other.t (a number);
ALTER TABLE regress_us_other.t OWNER TO regress_us_a;
\set VERBOSITY terse
DROP USER regress_us_a CASCADE;
\set VERBOSITY default
DROP SCHEMA regress_us_other CASCADE;
-- nothing was lost
SELECT count(*) FROM regress_us_a.t;

DROP USER regress_us_a CASCADE;
SELECT count(*) FROM pg_namespace WHERE nspname = 'regress_us_a';
SELECT count(*) FROM regress_us_b.k;
SELECT count(*) FROM regress_us_public_syn;
DROP PUBLIC SYNONYM regress_us_public_syn;
DROP PUBLICATION regress_us_pub;
SELECT relacl FROM pg_class WHERE oid = 'regress_us_b.k'::regclass;
SELECT proname FROM pg_proc WHERE pronamespace = 'regress_us_b'::regnamespace;

-- without CASCADE the schema must be empty, also of views
CREATE USER regress_us_a;
SET SESSION AUTHORIZATION regress_us_a;
CREATE VIEW v AS SELECT 1 AS one FROM dual;
RESET SESSION AUTHORIZATION;
DROP USER regress_us_a;
DROP VIEW regress_us_a.v;
DROP USER regress_us_a;
DROP USER regress_us_a;
DROP USER IF EXISTS regress_us_a CASCADE;
SELECT count(*) FROM pg_namespace WHERE nspname = 'regress_us_a';

-- a schema with the name of the user that belongs to somebody else
CREATE ROLE regress_us_a LOGIN;
CREATE SCHEMA regress_us_a;
DROP USER regress_us_a CASCADE;
SELECT nspname FROM pg_namespace WHERE nspname = 'regress_us_a';
DROP SCHEMA regress_us_a;

-- privileges: CREATEROLE, and CREATE on the database
CREATE ROLE regress_us_admin LOGIN CREATEROLE;
SET SESSION AUTHORIZATION regress_us_admin;
\set VERBOSITY terse
CREATE USER regress_us_a;
DROP USER regress_us_b CASCADE;
\set VERBOSITY default
RESET SESSION AUTHORIZATION;
SELECT count(*) FROM regress_us_b.k;
DO $$ BEGIN EXECUTE IMMEDIATE 'GRANT CREATE ON DATABASE ' || quote_ident(current_database()) || ' TO regress_us_admin'; END $$;
/
SET SESSION AUTHORIZATION regress_us_admin;
CREATE USER regress_us_a;
CREATE TABLE regress_us_a.t (a number);
SET SESSION AUTHORIZATION regress_us_a;
CREATE TABLE t (a number);
SET SESSION AUTHORIZATION regress_us_admin;
DROP USER regress_us_a CASCADE;
RESET SESSION AUTHORIZATION;

-- event triggers see the commands on the schema
CREATE FUNCTION regress_us_event() RETURNS event_trigger LANGUAGE plpgsql AS $$
BEGIN RAISE NOTICE '% %', tg_event, tg_tag; END $$;
/
CREATE EVENT TRIGGER regress_us_end ON ddl_command_end EXECUTE FUNCTION regress_us_event();
CREATE EVENT TRIGGER regress_us_drop ON sql_drop EXECUTE FUNCTION regress_us_event();
CREATE USER regress_us_a;
DROP USER regress_us_a;
DROP EVENT TRIGGER regress_us_end;
DROP EVENT TRIGGER regress_us_drop;
DROP FUNCTION regress_us_event();

-- PostgreSQL mode: no schema, and no CASCADE
SET ivorysql.compatible_mode = pg;
CREATE USER regress_us_a;
SELECT count(*) FROM pg_namespace WHERE nspname = 'regress_us_a';
DROP USER regress_us_a CASCADE;
DROP USER regress_us_a;
SET ivorysql.compatible_mode = oracle;

\set VERBOSITY terse
DROP USER regress_us_b, "Regress_us_Mixed" CASCADE;
DROP OWNED BY regress_us_admin;
DROP USER regress_us_admin;
DROP USER regress_us_role;
SELECT nspname FROM pg_namespace WHERE nspname ILIKE 'regress\_us\_%';
