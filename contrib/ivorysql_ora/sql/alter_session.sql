--
-- ALTER SESSION SET with the settings of Oracle
--
-- time zones: an offset is east of Greenwich
ALTER SESSION SET TIME_ZONE = '+02:00';
SELECT sessiontimezone FROM dual;
SELECT '2020-01-01 12:00:00+00'::pg_catalog.timestamptz AS at_14;
ALTER SESSION SET TIME_ZONE = '-5:30';
SELECT sessiontimezone FROM dual;
SELECT '2020-01-01 12:00:00+00'::pg_catalog.timestamptz AS at_6_30;
ALTER SESSION SET TIME_ZONE = 'Europe/Berlin';
SELECT sessiontimezone FROM dual;
ALTER SESSION SET TIME_ZONE = DBTIMEZONE;
SELECT sessiontimezone FROM dual;
ALTER SESSION SET TIME_ZONE = LOCAL;
SELECT current_setting('timezone') = reset_val AS is_local FROM pg_settings WHERE name = 'TimeZone';
-- errors leave it as it was
ALTER SESSION SET TIME_ZONE = '+03:00';
ALTER SESSION SET TIME_ZONE = 'foo5';
ALTER SESSION SET TIME_ZONE = '+15:00';
ALTER SESSION SET TIME_ZONE = '-12:01';
ALTER SESSION SET TIME_ZONE = '+02:60';
ALTER SESSION SET TIME_ZONE = '2';
ALTER SESSION SET TIME_ZONE = '';
ALTER SESSION SET TIME_ZONE = 'Mars/Base';
SELECT sessiontimezone FROM dual;

-- what a client sends when it connects
ALTER SESSION SET NLS_LANGUAGE= 'AMERICAN' NLS_TERRITORY= 'AMERICA' NLS_CURRENCY= '$'
  NLS_ISO_CURRENCY= 'AMERICA' NLS_NUMERIC_CHARACTERS= '.,' NLS_CALENDAR= 'GREGORIAN'
  NLS_DATE_FORMAT= 'DD-MON-RR' NLS_DATE_LANGUAGE= 'AMERICAN' TIME_ZONE= '+01:00'
  NLS_DUAL_CURRENCY= '$' NLS_TIME_FORMAT= 'HH.MI.SSXFF AM'
  NLS_TIMESTAMP_FORMAT= 'DD-MON-RR HH.MI.SSXFF AM' NLS_TIME_TZ_FORMAT= 'HH.MI.SSXFF AM TZR'
  NLS_TIMESTAMP_TZ_FORMAT= 'DD-MON-RR HH.MI.SSXFF AM TZR';
SELECT sessiontimezone FROM dual;
SELECT parameter, value FROM nls_session_parameters WHERE parameter NOT IN ('NLS_SORT', 'NLS_COMP') ORDER BY parameter;
-- settings in the same command win over those of the territory, in any order
ALTER SESSION SET NLS_DATE_FORMAT = 'DD.MM.YYYY' NLS_TERRITORY = CHINA;
SELECT parameter, value FROM nls_session_parameters
  WHERE parameter IN ('NLS_TERRITORY', 'NLS_ISO_CURRENCY', 'NLS_DATE_FORMAT', 'NLS_TIMESTAMP_FORMAT') ORDER BY parameter;
SELECT to_char(to_date('31.12.2020')) AS d FROM dual;
-- all or nothing
ALTER SESSION SET NLS_DATE_FORMAT = 'YYYY' TIME_ZONE = '+07:00' NLS_LANGUAGE = GERMAN;
SELECT value, sessiontimezone FROM nls_session_parameters WHERE parameter = 'NLS_DATE_FORMAT';
-- what has no effect here is an error
ALTER SESSION SET NLS_TERRITORY = GERMANY;
ALTER SESSION SET NLS_NUMERIC_CHARACTERS = ',.';
ALTER SESSION SET NLS_SORT = BINARY_CI;
ALTER SESSION SET NLS_COMP = LINGUISTIC;
ALTER SESSION SET NLS_DATE_LANGUAGE = FRENCH;
ALTER SESSION SET NLS_LANGUAGE = 'ENGLISH';
-- clients send this when they connect: accepted, with a warning if the database
-- has another order, and the view shows what really applies
SET client_min_messages = error;
SELECT value AS nls_sort FROM nls_session_parameters WHERE parameter = 'NLS_SORT' \gset
ALTER SESSION SET NLS_SORT = BINARY NLS_COMP = 'BINARY';
SELECT value = :'nls_sort' AS unchanged FROM nls_session_parameters WHERE parameter = 'NLS_SORT';
RESET client_min_messages;
SELECT current_database() AS olddb \gset
CREATE DATABASE regress_as_binary TEMPLATE template0 ENCODING 'UTF8' LOCALE_PROVIDER builtin BUILTIN_LOCALE 'C.UTF-8';
\c regress_as_binary
ALTER SESSION SET NLS_SORT = BINARY;
\c :olddb
DROP DATABASE regress_as_binary;
-- parameters of the server
ALTER SESSION SET work_mem = '8MB' TIME_ZONE = '+04:00';
SHOW work_mem;
ALTER SESSION SET work_mem = DEFAULT;
ALTER SESSION SET no_such_setting = 1;
RESET ALL;

-- CURRENT_SCHEMA changes where names are looked up, but no rights
CREATE USER regress_as_own;
CREATE USER regress_as_joe;
CREATE SCHEMA IF NOT EXISTS regress_as_own AUTHORIZATION regress_as_own;
CREATE SCHEMA IF NOT EXISTS regress_as_joe AUTHORIZATION regress_as_joe;
CREATE SCHEMA regress_as_secret;
GRANT USAGE ON SCHEMA regress_as_joe, regress_as_own TO public;
CREATE TABLE regress_as_own.t AS SELECT 'own' AS x FROM dual;
CREATE TABLE regress_as_joe.t AS SELECT 'joe' AS x FROM dual;
ALTER TABLE regress_as_own.t OWNER TO regress_as_own;
GRANT SELECT ON regress_as_joe.t TO public;
SET ROLE regress_as_own;
CREATE PROCEDURE regress_as_own.p(s varchar2, undo boolean DEFAULT false) IS
  v varchar2(10);
BEGIN
  SELECT x INTO v FROM t;
  RAISE NOTICE 'before: %', v;
  EXECUTE IMMEDIATE 'ALTER SESSION SET CURRENT_SCHEMA = ' || s;
  EXECUTE IMMEDIATE 'SELECT x FROM t' INTO v;
  RAISE NOTICE 'after: %', v;
  IF undo THEN ROLLBACK; ELSE COMMIT; END IF;
  EXECUTE IMMEDIATE 'SELECT x FROM t' INTO v;
  RAISE NOTICE 'after the transaction: %', v;
  BEGIN
    EXECUTE IMMEDIATE 'ALTER SESSION SET CURRENT_SCHEMA = regress_as_own';
    RAISE EXCEPTION 'x';
  EXCEPTION WHEN OTHERS THEN NULL;
  END;
  EXECUTE IMMEDIATE 'SELECT x FROM t' INTO v;
  RAISE NOTICE 'after the subtransaction: %', v;
END;
/
GRANT EXECUTE ON PROCEDURE regress_as_own.p TO public;
SET ROLE regress_as_joe;
ALTER SESSION SET CURRENT_SCHEMA = regress_as_own;
SHOW search_path;
SELECT * FROM t;
ALTER SESSION SET CURRENT_SCHEMA = regress_as_joe TIME_ZONE = '+01:00';
SELECT * FROM t;
ALTER SESSION SET CURRENT_SCHEMA = regress_as_secret;
ALTER SESSION SET CURRENT_SCHEMA = no_such_schema;
ALTER SESSION SET CURRENT_SCHEMA = pg_temp;
SHOW search_path;
-- a routine with its owner's rights still finds the owner's table
CALL regress_as_own.p('regress_as_joe');
SHOW search_path;
SELECT * FROM t;
RESET search_path;
CALL regress_as_own.p('regress_as_joe', true);
SHOW search_path;
RESET ROLE;
RESET ALL;
DROP PROCEDURE regress_as_own.p;
DROP TABLE regress_as_own.t;
DROP TABLE regress_as_joe.t;
DROP SCHEMA regress_as_secret;
DROP USER regress_as_own CASCADE;
DROP USER regress_as_joe CASCADE;

-- settings that can't change a result have no effect
ALTER SESSION SET OPTIMIZER_MODE = ALL_ROWS;
ALTER SESSION SET optimizer_index_cost_adj = 20 "_b_tree_bitmap_plans" = FALSE SQL_TRACE = TRUE TIME_ZONE = '+05:00'
  TRACEFILE_IDENTIFIER = 'batch' PLSQL_WARNINGS = 'ENABLE:SEVERE', 'DISABLE:PERFORMANCE';
SELECT sessiontimezone FROM dual;
ALTER SESSION SET EVENTS '10046 trace name context forever, level 12';
ALTER SESSION SET EVENTS = 'immediate trace name systemstate level 10';
ALTER SESSION SET STATISTICS_LEVEL = ALL EVENTS '10053 trace name context off' DDL_LOCK_TIMEOUT = 30;
ALTER SESSION SET SOMETHING '10046 trace name context forever';
ALTER SESSION SET OPTIMIZER_MODE = '';
ALTER SESSION SET OPTIMIZER_MODE = ' ';
ALTER SESSION SET CURSOR_SHARING;
ALTER SESSION ENABLE PARALLEL DML;
ALTER SESSION DISABLE PARALLEL QUERY;
ALTER SESSION FORCE PARALLEL DDL PARALLEL 4;
ALTER SESSION ENABLE PARALLEL LIFE;
ALTER SESSION ENABLE RESUMABLE;
ALTER SESSION ENABLE RESUMABLE TIMEOUT 3600 NAME 'load';
ALTER SESSION DISABLE RESUMABLE;
ALTER SESSION FORCE RESUMABLE;
ALTER SESSION ENABLE SOMETHING;
-- the server has settings with similar names
ALTER SESSION SET parallel_setup_cost = 10;
SHOW parallel_setup_cost;
-- others that could change a result
ALTER SESSION SET RECYCLEBIN = OFF GLOBAL_NAMES = FALSE ERROR_ON_OVERLAP_TIME = FALSE;
ALTER SESSION SET RECYCLEBIN = ON;
ALTER SESSION SET APPROX_FOR_COUNT_DISTINCT = TRUE;
ALTER SESSION SET PLSQL_CCFLAGS = 'debug:TRUE';
RESET ALL;

-- ISOLATION_LEVEL
ALTER SESSION SET ISOLATION_LEVEL = SERIALIZABLE;
SHOW transaction_isolation;
ALTER SESSION SET ISOLATION_LEVEL = READ COMMITTED;
SHOW transaction_isolation;
ALTER SESSION SET SQL_TRACE = FALSE ISOLATION_LEVEL = READ COMMITTED TIME_ZONE = '+01:00';
SELECT current_setting('default_transaction_isolation') AS level, sessiontimezone FROM dual;
BEGIN;
ALTER SESSION SET ISOLATION_LEVEL = SERIALIZABLE;
SHOW transaction_isolation;
COMMIT;
BEGIN;
SELECT 1 AS one FROM dual;
ALTER SESSION SET ISOLATION_LEVEL = READ COMMITTED;
SHOW transaction_isolation;
COMMIT;
SHOW transaction_isolation;
ALTER SESSION SET ISOLATION_LEVEL = 'READ COMMITTED';
ALTER SESSION SET ISOLATION_LEVEL = READ;
ALTER SESSION SET ISOLATION_LEVEL = CHAOS;
ALTER SESSION SET ISOLATION_LEVEL = READ UNCOMMITTED;
ALTER SESSION SET SQL_TRACE = READ COMMITTED;
RESET ALL;

-- CONSTRAINTS
CREATE TABLE regress_as_p (id int PRIMARY KEY);
CREATE TABLE regress_as_c (id int REFERENCES regress_as_p DEFERRABLE INITIALLY IMMEDIATE,
  n int CONSTRAINT regress_as_u UNIQUE DEFERRABLE INITIALLY DEFERRED);
INSERT INTO regress_as_c VALUES (1, 1);
ALTER SESSION SET CONSTRAINTS = DEFERRED;
BEGIN;
INSERT INTO regress_as_c VALUES (1, 1);
INSERT INTO regress_as_p VALUES (1);
COMMIT;
BEGIN;
INSERT INTO regress_as_c VALUES (2, 2);
COMMIT;
ALTER SESSION SET CONSTRAINT = IMMEDIATE;
BEGIN;
INSERT INTO regress_as_c VALUES (1, 1);
ROLLBACK;
ALTER SESSION SET CONSTRAINTS = DEFAULT;
BEGIN;
INSERT INTO regress_as_c VALUES (1, 1);
SELECT 'not checked yet' AS n FROM dual;
-- this checks what is pending
ALTER SESSION SET CONSTRAINTS = IMMEDIATE;
ROLLBACK;
SHOW ivorysql.session_constraints;
-- SET CONSTRAINTS in a transaction wins
ALTER SESSION SET CONSTRAINTS = IMMEDIATE;
BEGIN;
SET CONSTRAINTS ALL DEFERRED;
INSERT INTO regress_as_c VALUES (3, 3);
SELECT 'not checked yet' AS n FROM dual;
ROLLBACK;
ALTER SESSION SET CONSTRAINTS = SOMETIMES;
ALTER SESSION SET CONSTRAINT = DEFAULT;
DROP TABLE regress_as_c;
DROP TABLE regress_as_p;
RESET ALL;
