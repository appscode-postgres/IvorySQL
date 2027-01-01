--
-- System privileges of Oracle in GRANT and REVOKE, CREATE ROLE ... IDENTIFIED,
-- ALTER USER ... DEFAULT ROLE, and default privileges in DROP USER CASCADE
--
CREATE VIEW sp_db AS SELECT CASE WHEN a.grantee = 0 THEN 'public' ELSE a.grantee::regrole::text END AS grantee, a.privilege_type, a.is_grantable
  FROM pg_database d, aclexplode(d.datacl) a WHERE d.datname = current_database() AND (a.grantee = 0 OR a.grantee::regrole::text LIKE 'regress_sp%') AND a.privilege_type = 'CONNECT';
GRANT SELECT ON sp_db TO PUBLIC;
CREATE USER regress_sp_u1 IDENTIFIED BY "x";
CREATE USER regress_sp_u2 IDENTIFIED BY "x";
CREATE ROLE regress_sp_r1 NOT IDENTIFIED;
CREATE ROLE regress_sp_r2 IDENTIFIED BY geheim;
CREATE ROLE regress_sp_r2 IDENTIFIED BY "geheim x";
CREATE ROLE regress_sp_r2 IDENTIFIED EXTERNALLY;
CREATE ROLE regress_sp_r2 IDENTIFIED USING sys.p;
SELECT count(*) FROM pg_roles WHERE rolname = 'regress_sp_r2';
CREATE ROLE regress_sp_r3 WITH CREATEDB NOT IDENTIFIED;
SELECT * FROM sp_db ORDER BY 1;
GRANT CREATE SESSION TO regress_sp_u1;
GRANT CREATE SESSION, CREATE TABLE, CREATE VIEW, ALTER SESSION, UNLIMITED TABLESPACE TO regress_sp_u1;
GRANT CONNECT, RESOURCE, regress_sp_r1 TO regress_sp_u1, regress_sp_u2;
GRANT "CONNECT", "RESOURCE" TO regress_sp_u1;
SELECT * FROM sp_db ORDER BY 1;
SELECT grantee, granted_role, admin_option FROM dba_role_privs WHERE grantee like 'REGRESS_SP_U_' ORDER BY 1,2;
SELECT nspname, nspacl FROM pg_namespace WHERE nspname in ('regress_sp_u1','regress_sp_u2') ORDER BY 1;
REVOKE CREATE SESSION FROM regress_sp_u1;
REVOKE CONNECT FROM regress_sp_u2;
REVOKE CREATE TABLE FROM regress_sp_u1;
REVOKE RESOURCE FROM regress_sp_u1;
REVOKE CONNECT, RESOURCE FROM regress_sp_u1;
REVOKE UNLIMITED TABLESPACE FROM regress_sp_u1;
REVOKE CREATE ANY TABLE FROM regress_sp_u1;
SELECT * FROM sp_db ORDER BY 1;
-- without PUBLIC
REVOKE CONNECT ON DATABASE regression FROM PUBLIC;
GRANT CREATE SESSION TO regress_sp_u1, regress_sp_r1 WITH ADMIN OPTION;
SELECT * FROM sp_db ORDER BY 1;
REVOKE ADMIN OPTION FOR CREATE SESSION FROM regress_sp_u1;
SELECT * FROM sp_db ORDER BY 1;
REVOKE CREATE SESSION FROM regress_sp_u1;
REVOKE CREATE SESSION FROM regress_sp_r1;
SELECT * FROM sp_db ORDER BY 1;
GRANT CONNECT TO regress_sp_u1;
REVOKE CONNECT FROM regress_sp_u1;
GRANT CREATE SESSION TO PUBLIC;
SELECT * FROM sp_db ORDER BY 1;
-- unsupported
GRANT DBA TO regress_sp_u1;
GRANT CREATE SESSION, DBA TO regress_sp_u1;
GRANT SYSDBA TO regress_sp_u1;
GRANT SELECT ANY TABLE TO regress_sp_u1;
GRANT CREATE ANY TABLE TO regress_sp_u1;
GRANT EXECUTE ANY PROCEDURE, CREATE TABLE TO regress_sp_u1;
GRANT GRANT ANY PRIVILEGE TO regress_sp_u1;
GRANT ALTER SYSTEM TO regress_sp_u1;
GRANT CREATE USER TO regress_sp_u1;
GRANT CREATE DATABASE LINK TO regress_sp_u1;
GRANT ADMINISTER DATABASE TRIGGER TO regress_sp_u1;
GRANT ANALYZE ANY TO regress_sp_u1;
GRANT ALL PRIVILEGES TO regress_sp_u1;
GRANT ALL TO regress_sp_u1;
GRANT CREATE SESSION, CREATE TABLE TO regress_sp_u1 IDENTIFIED BY pw;
GRANT CREATE SESSION, CREATE TABLE TO regress_sp_u1, regress_sp_u2 IDENTIFIED BY pw1, pw2;
GRANT CREATE TABLE TO regress_sp_u1 WITH ADMIN OPTION;
GRANT CREATE TABLE TO PUBLIC;
GRANT CREATE SESSION TO regress_sp_u1 WITH INHERIT FALSE;
GRANT CREATE TABLE ON SCHEMA regress_sp_u1 TO regress_sp_u1;
GRANT no_such_role TO regress_sp_u1;
GRANT "create session" TO regress_sp_u1;
SELECT * FROM sp_db ORDER BY 1;
-- the same user twice
REVOKE CREATE ON SCHEMA regress_sp_u1 FROM regress_sp_u1;
GRANT CREATE TABLE, CREATE SESSION TO regress_sp_u1, regress_sp_u1;
-- native ones
GRANT CREATE, CONNECT ON DATABASE regression TO regress_sp_u1;
GRANT CONNECT ON DATABASE regression TO regress_sp_u1;
REVOKE ALL ON DATABASE regression FROM regress_sp_u1 CASCADE;
GRANT ALTER SYSTEM, SET ON PARAMETER work_mem TO regress_sp_u1;
REVOKE ALTER SYSTEM, SET ON PARAMETER work_mem FROM regress_sp_u1;
GRANT CREATE ON SCHEMA regress_sp_u2 TO regress_sp_u1;
GRANT regress_sp_r1 TO regress_sp_u1 WITH ADMIN OPTION;
REVOKE ADMIN OPTION FOR regress_sp_r1 FROM regress_sp_u1;
GRANT regress_sp_r1 TO regress_sp_u1 WITH INHERIT TRUE, SET FALSE;
-- public synonym
GRANT CREATE PUBLIC SYNONYM TO regress_sp_u1;
SELECT granted_role FROM dba_role_privs WHERE grantee = 'REGRESS_SP_U1' ORDER BY 1;
ALTER USER regress_sp_u1 DEFAULT ROLE ALL;
ALTER USER regress_sp_u1 DEFAULT ROLE regress_sp_r1;
ALTER USER regress_sp_u1 DEFAULT ROLE "CONNECT", "RESOURCE", regress_sp_r1;
ALTER USER regress_sp_u1 DEFAULT ROLE CONNECT;
ALTER USER regress_sp_u1 DEFAULT ROLE NONE;
ALTER USER regress_sp_u1 DEFAULT ROLE ALL EXCEPT regress_sp_r1;
ALTER USER regress_sp_u1 DEFAULT ROLE regress_sp_r1, regress_sp_r3;
ALTER USER regress_sp_u1 DEFAULT ROLE nix;
GRANT regress_sp_r1 TO regress_sp_u1 WITH INHERIT FALSE;
ALTER USER regress_sp_u1 DEFAULT ROLE ALL;
ALTER USER regress_sp_u1 DEFAULT ROLE connect;
REVOKE CREATE PUBLIC SYNONYM FROM regress_sp_u1;
-- an owner can undo it
REVOKE CREATE ON SCHEMA regress_sp_u1 FROM regress_sp_u1;
SET ROLE regress_sp_u1;
CREATE TABLE regress_sp_u1.t1 (a number);
GRANT CREATE ON SCHEMA regress_sp_u1 TO regress_sp_u1;
CREATE TABLE regress_sp_u1.t1 (a number);
RESET ROLE;
REVOKE CREATE ON SCHEMA regress_sp_u1 FROM regress_sp_u1;
GRANT CREATE TABLE, CREATE VIEW TO regress_sp_u1, regress_sp_u2;
SELECT nspname, nspacl FROM pg_namespace WHERE nspname in ('regress_sp_u1','regress_sp_u2') ORDER BY 1;
-- logins without a schema
CREATE ROLE regress_sp_l1 LOGIN;
GRANT CREATE TABLE TO regress_sp_l1;
GRANT CREATE TABLE TO regress_sp_r1;
GRANT CREATE SESSION TO regress_sp_l1;
-- ordinary users
SET ROLE regress_sp_u1;
GRANT CREATE SESSION TO regress_sp_u1;
GRANT CREATE SESSION TO regress_sp_u2;
GRANT CREATE SESSION TO PUBLIC;
GRANT CONNECT TO regress_sp_u2;
GRANT CREATE TABLE TO regress_sp_u1;
GRANT CREATE TABLE TO regress_sp_u2;
GRANT ALTER SESSION TO regress_sp_u2;
GRANT RESOURCE TO regress_sp_u2;
GRANT CREATE PUBLIC SYNONYM TO regress_sp_u1;
REVOKE CREATE SESSION FROM regress_sp_u2;
REVOKE CREATE TABLE FROM regress_sp_u2;
SELECT username, admin_option FROM user_sys_privs WHERE privilege = 'CREATE SESSION';
ALTER USER regress_sp_u1 DEFAULT ROLE ALL;
RESET ROLE;
-- administrator that is no superuser
CREATE ROLE regress_sp_adm LOGIN CREATEROLE;
GRANT CREATE ON DATABASE regression TO regress_sp_adm;
SET ROLE regress_sp_adm;
CREATE USER regress_sp_u3 IDENTIFIED BY x;
GRANT CREATE SESSION TO regress_sp_u3;
GRANT CREATE TABLE, UNLIMITED TABLESPACE TO regress_sp_u3;
GRANT RESOURCE TO regress_sp_u2;
CREATE ROLE connect;
CREATE ROLE resource;
CREATE ROLE dba;
RESET ROLE;
SELECT rolname FROM pg_roles WHERE rolname IN ('connect','resource','dba') ORDER BY 1;
GRANT CONNECT, RESOURCE, DBA TO regress_sp_u2;
SELECT granted_role FROM dba_role_privs WHERE grantee = 'REGRESS_SP_U2' ORDER BY 1;
GRANT CREATE SESSION TO regress_sp_u2;
REVOKE CONNECT, RESOURCE, DBA FROM regress_sp_u2;
-- definer's rights
CREATE PROCEDURE gp(p varchar2) AUTHID DEFINER IS BEGIN EXECUTE IMMEDIATE p; END;
/
GRANT EXECUTE ON PROCEDURE gp TO regress_sp_u1;
CREATE PROCEDURE regress_sp_u1.gp(p varchar2) AUTHID DEFINER IS BEGIN EXECUTE IMMEDIATE p; END;
/
SELECT proowner::regrole FROM pg_proc WHERE proname = 'gp' AND pronamespace = 'regress_sp_u1'::regnamespace;
CALL regress_sp_u1.gp('GRANT CREATE SESSION TO regress_sp_u2');
CALL regress_sp_u1.gp('GRANT CREATE TABLE TO regress_sp_u2');
-- default privileges
ALTER DEFAULT PRIVILEGES FOR ROLE regress_sp_u3 GRANT SELECT ON TABLES TO regress_sp_u2;
ALTER DEFAULT PRIVILEGES FOR ROLE regress_sp_u3 IN SCHEMA regress_sp_u2 GRANT SELECT ON TABLES TO regress_sp_u1;
ALTER DEFAULT PRIVILEGES FOR ROLE regress_sp_u2 GRANT SELECT ON TABLES TO regress_sp_u3;
ALTER DEFAULT PRIVILEGES FOR ROLE regress_sp_u2 IN SCHEMA regress_sp_u2 GRANT SELECT ON TABLES TO regress_sp_u3, regress_sp_u1;
DROP USER regress_sp_u3;
DROP USER regress_sp_u3 CASCADE;
SELECT defaclrole::regrole, defaclnamespace::regnamespace, defaclacl FROM pg_default_acl WHERE defaclrole::regrole::text LIKE 'regress_sp%';
SELECT * FROM pg_shdepend WHERE classid = 'pg_default_acl'::regclass AND objid NOT IN (SELECT oid FROM pg_default_acl);
DROP USER regress_sp_u2 CASCADE;
DROP USER regress_sp_u1 CASCADE;
DROP PROCEDURE gp;
DROP OWNED BY regress_sp_adm, regress_sp_l1;
DROP ROLE connect, resource, dba, regress_sp_adm, regress_sp_l1, regress_sp_r1, regress_sp_r3;
REVOKE CONNECT ON DATABASE regression FROM PUBLIC;
GRANT CONNECT ON DATABASE regression TO PUBLIC;
SELECT * FROM sp_db ORDER BY 1;
DROP VIEW sp_db;
