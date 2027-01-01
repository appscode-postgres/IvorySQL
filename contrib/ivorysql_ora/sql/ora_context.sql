--
-- CREATE CONTEXT, DBMS_SESSION and SYS_CONTEXT
--
CREATE ROLE regress_ctx_app;
CREATE ROLE regress_ctx_user;
CREATE ROLE regress_ctx_role;
CREATE SCHEMA regress_ctx AUTHORIZATION regress_ctx_app;
GRANT USAGE ON SCHEMA regress_ctx TO PUBLIC;
GRANT EXECUTE ON PACKAGE dbms_session TO regress_ctx_app, regress_ctx_user;

-- who may create one
SET ROLE regress_ctx_app;
-- without the name of the database, which depends on how the tests are run
DO $$ BEGIN
  EXECUTE 'CREATE CONTEXT Regress_Ctx_Hr USING regress_ctx.hr_pkg';
EXCEPTION WHEN insufficient_privilege THEN
  RAISE NOTICE '%', replace(SQLERRM, current_database(), 'this one');
END $$;
/
RESET ROLE;
DO $$ BEGIN EXECUTE 'GRANT CREATE ON DATABASE ' || quote_ident(current_database()) || ' TO regress_ctx_app'; END $$;
/
SET ROLE regress_ctx_app;
CREATE CONTEXT Regress_Ctx_Hr USING regress_ctx.hr_pkg;
CREATE CONTEXT regress_ctx_hr USING regress_ctx.hr_pkg;
CREATE OR REPLACE CONTEXT regress_ctx_hr USING regress_ctx.hr_pkg ACCESSED LOCALLY;
CREATE CONTEXT regress_ctx_g USING regress_ctx.hr_pkg ACCESSED GLOBALLY;
CREATE CONTEXT regress_ctx_g USING regress_ctx.hr_pkg INITIALIZED EXTERNALLY;
CREATE CONTEXT regress_ctx_g USING regress_ctx.hr_pkg SOMETHING ELSE;
CREATE CONTEXT userenv USING regress_ctx.hr_pkg;
CREATE CONTEXT ClientContext USING regress_ctx.hr_pkg;
CREATE CONTEXT regress_ctx_proc USING regress_ctx.set_it;

CREATE PACKAGE regress_ctx.hr_pkg IS
  PROCEDURE login(who varchar2);
  PROCEDURE login_by_helper(who varchar2);
  PROCEDURE logout;
  FUNCTION f(who varchar2) RETURN varchar2;
END;
/
CREATE PROCEDURE regress_ctx.helper(who varchar2) IS
BEGIN
  DBMS_SESSION.SET_CONTEXT('regress_ctx_hr', 'helper', who);
END;
/
CREATE PACKAGE BODY regress_ctx.hr_pkg IS
  PROCEDURE login(who varchar2) IS
  BEGIN
    DBMS_SESSION.SET_CONTEXT('REGRESS_CTX_HR', 'who', who);
  END;
  PROCEDURE login_by_helper(who varchar2) IS
  BEGIN
    helper(who);
  END;
  PROCEDURE logout IS
  BEGIN
    DBMS_SESSION.CLEAR_ALL_CONTEXT('regress_ctx_hr');
  END;
  FUNCTION f(who varchar2) RETURN varchar2 IS
    PROCEDURE nested IS
    BEGIN
      DBMS_SESSION.SET_CONTEXT('regress_ctx_hr', 'nested', who);
    END;
  BEGIN
    nested;
    RETURN SYS_CONTEXT('regress_ctx_hr', 'nested');
  END;
END;
/
CREATE PROCEDURE regress_ctx.set_it(v varchar2) IS
BEGIN
  DBMS_SESSION.SET_CONTEXT('regress_ctx_proc', 'v', v);
END;
/
GRANT EXECUTE ON PACKAGE regress_ctx.hr_pkg TO regress_ctx_user;
CREATE TABLE regress_ctx.emp (name varchar2(20), owner varchar2(20));
INSERT INTO regress_ctx.emp VALUES ('a', 'ann'), ('b', 'bob');
ALTER TABLE regress_ctx.emp ENABLE ROW LEVEL SECURITY;
CREATE POLICY p ON regress_ctx.emp USING (owner = SYS_CONTEXT('regress_ctx_hr', 'who'));
GRANT SELECT ON regress_ctx.emp TO regress_ctx_user;
SELECT namespace, schema, package, type FROM dba_context WHERE namespace LIKE 'REGRESS%' ORDER BY 1;

-- only the package can set it, directly or through what it calls
SET ROLE regress_ctx_user;
SELECT * FROM regress_ctx.emp;
CALL regress_ctx.hr_pkg.login('ann');
SELECT * FROM regress_ctx.emp;
CALL DBMS_SESSION.SET_CONTEXT('regress_ctx_hr', 'who', 'bob');
CALL DBMS_SESSION.CLEAR_CONTEXT('regress_ctx_hr');
CALL DBMS_SESSION.CLEAR_ALL_CONTEXT('regress_ctx_hr');
SELECT sys.ora_dbms_session_set_context('regress_ctx_hr', 'who', 'bob');
BEGIN
  DBMS_SESSION.SET_CONTEXT('regress_ctx_hr', 'who', 'bob');
END;
/
-- a package with the same name somewhere else doesn't count, and neither does
-- a setting of the server
CREATE PACKAGE pg_temp.hr_pkg IS PROCEDURE login(who varchar2); END;
/
CREATE PACKAGE BODY pg_temp.hr_pkg IS
  PROCEDURE login(who varchar2) IS
  BEGIN
    DBMS_SESSION.SET_CONTEXT('regress_ctx_hr', 'who', who);
  END;
END;
/
-- the context of the message has the number of the temporary schema
\set VERBOSITY terse
CALL pg_temp.hr_pkg.login('bob');
\set VERBOSITY default
SET regress_ctx_hr.who = 'bob';
SET regress_ctx_hr.other = 'set';
SELECT SYS_CONTEXT('regress_ctx_hr', 'who') AS who, SYS_CONTEXT('regress_ctx_hr', 'other') AS other FROM dual;
SELECT * FROM regress_ctx.emp;
CALL regress_ctx.hr_pkg.login_by_helper('x');
SELECT regress_ctx.hr_pkg.f('y') FROM dual;
SELECT * FROM session_context ORDER BY 1, 2;
SELECT * FROM all_context;
-- without the name of the database, which depends on how the tests are run
DO $$ BEGIN
  EXECUTE 'CREATE OR REPLACE CONTEXT regress_ctx_hr USING regress_ctx_user.mine';
EXCEPTION WHEN insufficient_privilege THEN
  RAISE NOTICE '%', replace(SQLERRM, current_database(), 'this one');
END $$;
/
DROP CONTEXT regress_ctx_hr;
RESET ROLE;
-- superusers are no exception
CALL DBMS_SESSION.SET_CONTEXT('regress_ctx_hr', 'who', 'bob');
CALL regress_ctx.helper('z');
CALL regress_ctx.set_it('procedure');
SELECT SYS_CONTEXT('regress_ctx_proc', 'v') FROM dual;
CALL regress_ctx.hr_pkg.logout();
SELECT * FROM session_context ORDER BY 1, 2;

-- there must be a context, but CLIENTCONTEXT is for everybody
CALL DBMS_SESSION.SET_CONTEXT('regress_ctx_none', 'a', 'b');
CALL DBMS_SESSION.SET_CONTEXT('clientcontext', 'a', 'b');
CALL DBMS_SESSION.SET_CONTEXT('clientcontext', 'c', 'd');
SELECT SYS_CONTEXT('CLIENTCONTEXT', 'A') FROM dual;
CALL DBMS_SESSION.SET_CONTEXT('clientcontext', 'a', 'b', 'somebody');
CALL DBMS_SESSION.CLEAR_CONTEXT('clientcontext', 'a');
CALL DBMS_SESSION.CLEAR_CONTEXT('clientcontext', attribute => 'a');
CALL DBMS_SESSION.CLEAR_CONTEXT('clientcontext', NULL, 'x');
DECLARE
  l DBMS_SESSION.AppCtxTabTyp;
  n number;
BEGIN
  DBMS_SESSION.LIST_CONTEXT(l, n);
  FOR i IN 1..n LOOP
    RAISE NOTICE '% % %', l(i).namespace, l(i).attribute, l(i).value;
  END LOOP;
END;
/

-- results have at most 256 bytes, unless the call says something else
CALL DBMS_SESSION.SET_CONTEXT('clientcontext', 'long', RPAD('x', 3000, 'x'));
SELECT LENGTH(SYS_CONTEXT('clientcontext', 'long')) AS l1, LENGTH(SYS_CONTEXT('clientcontext', 'long', 1000)) AS l2,
  LENGTH(SYS_CONTEXT('clientcontext', 'long', 4000)) AS l3, LENGTH(SYS_CONTEXT('clientcontext', 'long', 4001)) AS l4,
  LENGTH(SYS_CONTEXT('clientcontext', 'long', 0)) AS l5 FROM dual;
-- a namespace that doesn't exist, also if there is a setting of that name
SET regress_ctx_guc.a = 'from a setting';
SELECT SYS_CONTEXT('regress_ctx_guc', 'a') IS NULL AS is_null FROM dual;

-- USERENV
SELECT SYS_CONTEXT('USERENV', 'CURRENT_USER') = USER AS cu, SYS_CONTEXT('userenv', 'session_user') = USER AS su,
  SYS_CONTEXT('USERENV', 'PROXY_USER') IS NULL AS pu, SYS_CONTEXT('USERENV', 'SID') = pg_backend_pid() AS sid,
  SYS_CONTEXT('USERENV', 'DB_NAME') = (SELECT name FROM v$database) AS db,
  SYS_CONTEXT('USERENV', 'INSTANCE_NAME') = (SELECT instance_name FROM v$instance) AS inst,
  SYS_CONTEXT('USERENV', 'SESSIONID') = (SELECT audsid FROM v$session WHERE sid = pg_backend_pid()) AS sessionid,
  SYS_CONTEXT('USERENV', 'NLS_SORT') = (SELECT value FROM nls_session_parameters WHERE parameter = 'NLS_SORT') AS sort
FROM dual;
SELECT SYS_CONTEXT('USERENV', 'LANGUAGE') AS language, SYS_CONTEXT('USERENV', 'LANG') AS lang,
  SYS_CONTEXT('USERENV', 'NLS_TERRITORY') AS territory, SYS_CONTEXT('USERENV', 'CURRENT_EDITION_NAME') AS edition,
  SYS_CONTEXT('USERENV', 'INSTANCE') AS instance, SYS_CONTEXT('USERENV', 'ISDBA') AS isdba FROM dual;
SELECT SYS_CONTEXT('USERENV', 'NO_SUCH_THING') FROM dual;
SET ROLE regress_ctx_user;
SELECT SYS_CONTEXT('USERENV', 'CURRENT_USER') AS cu, SYS_CONTEXT('USERENV', 'ISDBA') AS isdba,
  SYS_CONTEXT('USERENV', 'ORACLE_HOME') AS home FROM dual;
RESET ROLE;
CALL DBMS_SESSION.SET_IDENTIFIER('Client 1');
SELECT SYS_CONTEXT('USERENV', 'CLIENT_IDENTIFIER') FROM dual;
CALL DBMS_SESSION.CLEAR_IDENTIFIER();
SELECT SYS_CONTEXT('USERENV', 'CLIENT_IDENTIFIER') IS NULL AS cleared FROM dual;

-- roles
GRANT regress_ctx_role TO regress_ctx_user;
GRANT EXECUTE ON PACKAGE dbms_session TO regress_ctx_role;
SET ROLE regress_ctx_user;
BEGIN
  RAISE NOTICE '% % %', DBMS_SESSION.IS_ROLE_ENABLED('regress_ctx_role'),
    DBMS_SESSION.IS_ROLE_ENABLED('regress_ctx_app'), DBMS_SESSION.IS_ROLE_ENABLED('regress_ctx_nobody');
END;
/
SELECT SYS_CONTEXT('SYS_SESSION_ROLES', 'regress_ctx_role') AS r1, SYS_CONTEXT('SYS_SESSION_ROLES', 'REGRESS_CTX_APP') AS r2,
  SYS_CONTEXT('SYS_SESSION_ROLES', 'DBA') AS dba FROM dual;
CALL DBMS_SESSION.SET_ROLE('regress_ctx_role');
SELECT current_user;
CALL DBMS_SESSION.SET_ROLE('none; DROP TABLE regress_ctx.emp');
RESET ROLE;

-- other procedures
CALL DBMS_SESSION.SET_NLS('nls_date_format', '''DD.MM.YYYY''');
SHOW nls_date_format;
CALL DBMS_SESSION.SET_NLS('NLS_TERRITORY', 'AMERICA');
SHOW nls_date_format;
CALL DBMS_SESSION.SET_NLS('nls_date_format', 'DD.MM.YYYY');
CALL DBMS_SESSION.SET_NLS('nls_date_format = ''x'' work_mem', '1');
CALL DBMS_SESSION.SET_NLS('work_mem', '100');
BEGIN
  RAISE NOTICE '% % %', LENGTH(DBMS_SESSION.UNIQUE_SESSION_ID),
    DBMS_SESSION.IS_SESSION_ALIVE(DBMS_SESSION.UNIQUE_SESSION_ID), DBMS_SESSION.IS_SESSION_ALIVE('00');
  DBMS_SESSION.FREE_UNUSED_USER_MEMORY;
  DBMS_SESSION.SLEEP(0.01);
  DBMS_SESSION.MODIFY_PACKAGE_STATE(DBMS_SESSION.REINITIALIZE);
END;
/

-- the objects
COMMENT ON CONTEXT regress_ctx_proc IS 'set by a procedure';
SELECT obj_description(oid, 'pg_context') FROM pg_context WHERE ctxname = 'regress_ctx_proc';
ALTER CONTEXT regress_ctx_proc OWNER TO regress_ctx_user;
SELECT pg_describe_object('pg_context'::regclass, oid, 0), pg_get_userbyid(ctxowner) FROM pg_context WHERE ctxname = 'regress_ctx_proc';
DROP CONTEXT regress_ctx_proc;
DROP CONTEXT regress_ctx_proc;
DROP CONTEXT IF EXISTS regress_ctx_proc;
DISCARD ALL;
SELECT COUNT(*) FROM session_context;

DO $$ BEGIN EXECUTE 'REVOKE CREATE ON DATABASE ' || quote_ident(current_database()) || ' FROM regress_ctx_app'; END $$;
/
SET client_min_messages = warning;
DROP ROLE regress_ctx_app;
DROP OWNED BY regress_ctx_app, regress_ctx_user CASCADE;
SELECT COUNT(*) FROM dba_context WHERE namespace LIKE 'REGRESS%';
REVOKE ALL ON PACKAGE dbms_session FROM regress_ctx_app, regress_ctx_user, regress_ctx_role;
DROP ROLE regress_ctx_app;
DROP ROLE regress_ctx_user;
DROP ROLE regress_ctx_role;
