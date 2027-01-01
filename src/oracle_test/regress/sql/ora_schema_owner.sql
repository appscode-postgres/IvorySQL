--
-- ivorysql.schema_object_owner: who owns an object that is created in the
-- schema of another user
--
SELECT current_user AS me \gset
CREATE ROLE regress_so_admin LOGIN SUPERUSER;
CREATE USER regress_so_user;
CREATE USER regress_so_other;
CREATE USER regress_so_member;
CREATE USER regress_so_noinherit;
CREATE USER regress_so_noset;
GRANT regress_so_user TO regress_so_member;
GRANT regress_so_user TO regress_so_noinherit WITH INHERIT FALSE;
GRANT regress_so_user TO regress_so_noset WITH SET FALSE;
GRANT USAGE, CREATE ON SCHEMA regress_so_user TO regress_so_other, regress_so_noinherit, regress_so_noset;
CREATE SCHEMA regress_so_schema AUTHORIZATION regress_so_user;

SET SESSION AUTHORIZATION regress_so_admin;

-- the owners of all objects in the schemas of this test
CREATE VIEW regress_so_admin_owners AS
SELECT nspname, kind, name, owner::regrole AS owner FROM pg_namespace n JOIN (
  SELECT 'relation ' || relkind::text AS kind, relname::text AS name, relowner AS owner, relnamespace AS nsp FROM pg_class
  UNION ALL SELECT 'type', typname::text, typowner, typnamespace FROM pg_type WHERE typrelid = 0 AND typelem = 0 AND typname !~ '^__ivorysql'
  UNION ALL SELECT 'routine', proname::text, proowner, pronamespace FROM pg_proc
  UNION ALL SELECT 'package', pkgname::text, pkgowner, pkgnamespace FROM pg_package
  UNION ALL SELECT 'synonym', synname::text, synowner, synnamespace FROM pg_synonym
  UNION ALL SELECT 'statistics', stxname::text, stxowner, stxnamespace FROM pg_statistic_ext
  UNION ALL SELECT 'collation', collname::text, collowner, collnamespace FROM pg_collation
  UNION ALL SELECT 'conversion', conname::text, conowner, connamespace FROM pg_conversion
  UNION ALL SELECT 'operator', oprname::text, oprowner, oprnamespace FROM pg_operator
  UNION ALL SELECT 'opclass', opcname::text, opcowner, opcnamespace FROM pg_opclass
  UNION ALL SELECT 'opfamily', opfname::text, opfowner, opfnamespace FROM pg_opfamily
  UNION ALL SELECT 'ts config', cfgname::text, cfgowner, cfgnamespace FROM pg_ts_config
  UNION ALL SELECT 'ts dict', dictname::text, dictowner, dictnamespace FROM pg_ts_dict
) o ON o.nsp = n.oid WHERE nspname ~ '^regress_so_';
GRANT SELECT ON regress_so_admin_owners TO PUBLIC;

SHOW ivorysql.schema_object_owner;
CREATE TABLE regress_so_user.t (id number GENERATED ALWAYS AS IDENTITY PRIMARY KEY, name varchar2(64) UNIQUE, c clob);
CREATE INDEX t_i ON regress_so_user.t (upper(name));
CREATE TABLE regress_so_user.ctas AS SELECT current_user AS u FROM dual;
CREATE TABLE regress_so_user.part (a number) PARTITION BY RANGE (a)
  (PARTITION p1 VALUES LESS THAN (10), PARTITION p2 VALUES LESS THAN (20));
CREATE VIEW regress_so_user.v AS SELECT * FROM regress_so_user.t;
CREATE FORCE VIEW regress_so_user.fv AS SELECT * FROM regress_so_user.missing;
CREATE MATERIALIZED VIEW regress_so_user.mv AS SELECT current_user AS u FROM dual;
CREATE SEQUENCE regress_so_user.s;
CREATE SYNONYM regress_so_user.syn FOR regress_so_user.t;
CREATE FUNCTION regress_so_user.f RETURN varchar2 IS BEGIN RETURN current_user; END;
/
CREATE PROCEDURE regress_so_user.p IS BEGIN NULL; END;
/
CREATE PACKAGE regress_so_user.pkg IS FUNCTION f RETURN varchar2; END;
/
CREATE PACKAGE BODY regress_so_user.pkg IS FUNCTION f RETURN varchar2 IS BEGIN RETURN current_user; END; END;
/
CREATE TRIGGER trg BEFORE INSERT ON regress_so_user.t FOR EACH ROW BEGIN :new.name := current_user; END;
/
CREATE TYPE regress_so_user.obj AS OBJECT (a number, MEMBER FUNCTION f RETURN number);
/
CREATE TYPE BODY regress_so_user.obj AS MEMBER FUNCTION f RETURN number IS BEGIN RETURN a; END; END;
/
CREATE TYPE regress_so_user.tab AS TABLE OF number;
/
CREATE TYPE regress_so_user.va AS VARRAY(3) OF number;
/
CREATE TYPE regress_so_user.e AS ENUM ('a');
CREATE DOMAIN regress_so_user.d AS int;
CREATE TYPE regress_so_user.r AS RANGE (subtype = float8);
CREATE TYPE regress_so_user.shell;
CREATE STATISTICS regress_so_user.st ON id, name FROM regress_so_user.t;
CREATE COLLATION regress_so_user.coll (LOCALE = 'C');
CREATE OPERATOR regress_so_user.=== (LEFTARG = int, RIGHTARG = int, FUNCTION = pg_catalog.int4eq, COMMUTATOR = OPERATOR(regress_so_user.===));
CREATE OPERATOR CLASS regress_so_user.oc FOR TYPE int USING hash AS OPERATOR 1 pg_catalog.=;
CREATE TEXT SEARCH CONFIGURATION regress_so_user.cfg (COPY = pg_catalog.simple);
CREATE TEXT SEARCH DICTIONARY regress_so_user.dict (TEMPLATE = pg_catalog.simple);
SELECT kind, name, owner FROM regress_so_admin_owners WHERE nspname = 'regress_so_user' AND owner::text LIKE 'regress%' ORDER BY kind COLLATE "C", name COLLATE "C";

-- the routines and the trigger have the rights of the user, and the query of
-- a materialized view, too; that of CREATE TABLE AS has those of the creator
INSERT INTO regress_so_user.t (c) VALUES ('x');
SELECT regress_so_user.f(), regress_so_user.pkg.f(), name FROM regress_so_user.t;
SELECT u FROM regress_so_user.ctas UNION ALL SELECT u FROM regress_so_user.mv;

-- a schema that has not the name of the user, a temporary table
CREATE TABLE regress_so_schema.t (a int);
CREATE TEMP TABLE regress_so_temp (a int);
SELECT owner FROM regress_so_admin_owners WHERE nspname = 'regress_so_schema' AND name = 't';
SELECT relowner::regrole FROM pg_class WHERE relname = 'regress_so_temp';
DROP TABLE regress_so_schema.t, regress_so_temp;

-- default privileges are those of the owner
ALTER DEFAULT PRIVILEGES FOR ROLE regress_so_user GRANT SELECT ON TABLES TO regress_so_other;
ALTER DEFAULT PRIVILEGES FOR ROLE regress_so_admin GRANT INSERT ON TABLES TO regress_so_other;
CREATE TABLE regress_so_user.acl (a int);
SELECT has_table_privilege('regress_so_other', 'regress_so_user.acl', 'SELECT') AS s,
  has_table_privilege('regress_so_other', 'regress_so_user.acl', 'INSERT') AS i FROM dual;
DROP TABLE regress_so_user.acl;
ALTER DEFAULT PRIVILEGES FOR ROLE regress_so_user REVOKE SELECT ON TABLES FROM regress_so_other;
ALTER DEFAULT PRIVILEGES FOR ROLE regress_so_admin REVOKE INSERT ON TABLES FROM regress_so_other;

-- an expression that runs during the creation has the rights of the owner
CREATE FUNCTION regress_so_user.whoami(a int) RETURNS text LANGUAGE plpgsql IMMUTABLE AS
  $$ BEGIN RAISE NOTICE 'run by %', current_user; RETURN 'x'; END $$;
/
CREATE TABLE regress_so_user.expr AS SELECT 1 AS a FROM dual;
CREATE INDEX ON regress_so_user.expr (regress_so_user.whoami(a));
DROP TABLE regress_so_user.expr;

-- CREATE OR REPLACE doesn't change the owner
SET ivorysql.schema_object_owner = creator;
CREATE FUNCTION regress_so_user.rf RETURN number IS BEGIN RETURN 1; END;
/
CREATE PACKAGE regress_so_user.rp IS x number; END;
/
CREATE VIEW regress_so_user.rv AS SELECT 1 AS a FROM dual;
CREATE SYNONYM regress_so_user.rs FOR regress_so_user.t;
CREATE TYPE regress_so_user.rt AS TABLE OF number;
/
RESET ivorysql.schema_object_owner;
CREATE OR REPLACE FUNCTION regress_so_user.rf RETURN number IS BEGIN RETURN 2; END;
/
CREATE OR REPLACE PACKAGE regress_so_user.rp IS y number; END;
/
CREATE OR REPLACE VIEW regress_so_user.rv AS SELECT 2 AS a FROM dual;
CREATE OR REPLACE SYNONYM regress_so_user.rs FOR regress_so_user.v;
CREATE OR REPLACE TYPE regress_so_user.rt AS TABLE OF varchar2(10);
/
SELECT kind, name, owner FROM regress_so_admin_owners WHERE nspname = 'regress_so_user' AND name ~ '^r.$' ORDER BY 1, 2;
SET ivorysql.schema_object_owner = creator;
CREATE OR REPLACE FUNCTION regress_so_user.f RETURN varchar2 IS BEGIN RETURN current_user; END;
/
RESET ivorysql.schema_object_owner;
SELECT regress_so_user.f() FROM dual;
DROP FUNCTION regress_so_user.rf;
DROP PACKAGE regress_so_user.rp;
DROP VIEW regress_so_user.rv;
DROP SYNONYM regress_so_user.rs;
DROP TYPE regress_so_user.rt;

-- SET, SET LOCAL, ALTER SESSION, ROLLBACK
SET ivorysql.schema_object_owner = nobody;
BEGIN;
CREATE TABLE regress_so_user.s1 (a int);
SET LOCAL ivorysql.schema_object_owner = creator;
CREATE TABLE regress_so_user.s2 (a int);
SAVEPOINT a;
SET ivorysql.schema_object_owner = schema_user;
CREATE TABLE regress_so_user.s3 (a int);
ROLLBACK TO a;
CREATE TABLE regress_so_user.s4 (a int);
COMMIT;
CREATE TABLE regress_so_user.s5 (a int);
ALTER SESSION SET ivorysql.schema_object_owner = creator;
CREATE TABLE regress_so_user.s6 (a int);
-- PostgreSQL's rule in PostgreSQL mode, whatever the value is
RESET ivorysql.schema_object_owner;
SET ivorysql.compatible_mode = pg;
CREATE TABLE regress_so_user.s7 (a int);
RESET ivorysql.compatible_mode;
SELECT name, owner FROM regress_so_admin_owners WHERE nspname = 'regress_so_user' AND name ~ '^s\d$' ORDER BY 1;
DROP TABLE regress_so_user.s1, regress_so_user.s2, regress_so_user.s4, regress_so_user.s5, regress_so_user.s6, regress_so_user.s7;

-- the default of a role
ALTER ROLE regress_so_admin SET ivorysql.schema_object_owner = creator;
\c - regress_so_admin
SHOW ivorysql.schema_object_owner;
CREATE TABLE regress_so_user.s1 (a int);
SET ivorysql.schema_object_owner = schema_user;
CREATE TABLE regress_so_user.s2 (a int);
SELECT name, owner FROM regress_so_admin_owners WHERE nspname = 'regress_so_user' AND name ~ '^s\d$' ORDER BY 1;
DROP TABLE regress_so_user.s1, regress_so_user.s2;
ALTER ROLE regress_so_admin RESET ivorysql.schema_object_owner;
\c - regress_so_admin

-- ordinary users: only who can act as the user anyway gives him an object
SET SESSION AUTHORIZATION regress_so_other;
CREATE TABLE regress_so_user.o1 (a int);
CREATE FUNCTION regress_so_user.o2 RETURN varchar2 IS BEGIN RETURN current_user; END;
/
SELECT regress_so_user.o2() FROM dual;
SET SESSION AUTHORIZATION regress_so_noinherit;
CREATE TABLE regress_so_user.o3 (a int PRIMARY KEY);
SET SESSION AUTHORIZATION regress_so_noset;
CREATE TABLE regress_so_user.o4 (a int);
SET SESSION AUTHORIZATION regress_so_member;
CREATE TABLE regress_so_user.o5 (a int PRIMARY KEY);
SELECT name, owner FROM regress_so_admin_owners WHERE nspname = 'regress_so_user' AND name ~ '^o\d$' ORDER BY 1;
SET SESSION AUTHORIZATION regress_so_admin;
DROP TABLE regress_so_user.o1, regress_so_user.o3, regress_so_user.o4, regress_so_user.o5;
DROP FUNCTION regress_so_user.o2;

-- The caller of a routine with owner's rights doesn't decide.  A PL/iSQL
-- routine follows the server, others have the rule of PostgreSQL, unless the
-- routine sets the parameter.
CREATE PROCEDURE regress_so_admin_ora(n varchar2) IS
BEGIN EXECUTE IMMEDIATE 'CREATE TABLE regress_so_user.' || n || ' AS SELECT 1 a FROM dual'; END;
/
CREATE PACKAGE regress_so_admin_pkg IS PROCEDURE p(n varchar2); END;
/
CREATE PACKAGE BODY regress_so_admin_pkg IS
PROCEDURE p(n varchar2) IS
BEGIN EXECUTE IMMEDIATE 'CREATE TABLE regress_so_user.' || n || ' AS SELECT 1 a FROM dual'; END;
END;
/
CREATE FUNCTION regress_so_admin_pg(n text) RETURNS void LANGUAGE plpgsql SECURITY DEFINER AS
$$ BEGIN EXECUTE 'CREATE TABLE regress_so_user.' || n || ' AS SELECT 1 a'; END $$;
/
CREATE FUNCTION regress_so_admin_pin_c(n text) RETURNS void LANGUAGE plpgsql SECURITY DEFINER
SET ivorysql.schema_object_owner = creator AS
$$ BEGIN EXECUTE 'CREATE TABLE regress_so_user.' || n || ' AS SELECT 1 a'; END $$;
/
CREATE FUNCTION regress_so_admin_pin_s(n text) RETURNS void LANGUAGE plpgsql SECURITY DEFINER
SET ivorysql.schema_object_owner = schema_user AS
$$ BEGIN EXECUTE 'CREATE TABLE regress_so_user.' || n || ' AS SELECT 1 a'; END $$;
/
CREATE FUNCTION regress_so_admin_body(n text) RETURNS void LANGUAGE plpgsql SECURITY DEFINER AS
$$ BEGIN
  SET LOCAL ivorysql.schema_object_owner = schema_user;
  EXECUTE 'CREATE TABLE regress_so_user.' || n || ' AS SELECT 1 a';
END $$;
/
GRANT EXECUTE ON PACKAGE regress_so_admin_pkg TO regress_so_user;
GRANT EXECUTE ON PROCEDURE regress_so_admin_ora TO regress_so_user;
ALTER ROLE regress_so_user SET ivorysql.schema_object_owner = creator;
\c - regress_so_user
SHOW ivorysql.schema_object_owner;
CALL regress_so_admin_ora('c1');
CALL regress_so_admin_pkg.p('c2');
SELECT regress_so_admin_pg('c3'), regress_so_admin_pin_c('c4'), regress_so_admin_pin_s('c5') FROM dual;
SET ivorysql.schema_object_owner = schema_user;
CALL regress_so_admin_ora('c6');
SELECT regress_so_admin_pg('c7'), regress_so_admin_pin_c('c8'), regress_so_admin_pin_s('c9') FROM dual;
SET ivorysql.compatible_mode = pg;
SELECT regress_so_admin_pg('ca'), regress_so_admin_pin_s('cb');
RESET ivorysql.compatible_mode;
SELECT regress_so_admin_body('cc') FROM dual;
SELECT name, owner FROM regress_so_admin_owners WHERE nspname = 'regress_so_user' AND name ~ '^c.$' ORDER BY 1;
\c - regress_so_admin
SET client_min_messages = warning;
DROP TABLE regress_so_user.c1, regress_so_user.c2, regress_so_user.c3, regress_so_user.c4, regress_so_user.c5, regress_so_user.c6,
  regress_so_user.c7, regress_so_user.c8, regress_so_user.c9, regress_so_user.ca, regress_so_user.cb, regress_so_user.cc;
RESET client_min_messages;

-- the settings of the database count if the caller has others
SELECT current_database() AS db \gset
ALTER DATABASE :db SET ivorysql.schema_object_owner = creator;
ALTER ROLE regress_so_user SET ivorysql.schema_object_owner = schema_user;
\c - regress_so_user
SHOW ivorysql.schema_object_owner;
CALL regress_so_admin_ora('c1');
\c - regress_so_admin
SELECT name, owner FROM regress_so_admin_owners WHERE nspname = 'regress_so_user' AND name ~ '^c.$' ORDER BY 1;
DROP TABLE regress_so_user.c1;
ALTER DATABASE :db RESET ivorysql.schema_object_owner;
\c - regress_so_admin

-- now all objects in the schema belong to the user
SET client_min_messages = warning;
DROP USER regress_so_user CASCADE;
DROP SCHEMA regress_so_schema;
DROP USER regress_so_user CASCADE;
SELECT count(*) FROM pg_namespace WHERE nspname = 'regress_so_user';

DROP FUNCTION regress_so_admin_pg, regress_so_admin_pin_c, regress_so_admin_pin_s, regress_so_admin_body;
DROP PROCEDURE regress_so_admin_ora;
DROP PACKAGE regress_so_admin_pkg;
DROP VIEW regress_so_admin_owners;
\c - :me
DROP USER regress_so_other;
DROP USER regress_so_member;
DROP USER regress_so_noinherit;
DROP USER regress_so_noset;
DROP ROLE regress_so_admin;
