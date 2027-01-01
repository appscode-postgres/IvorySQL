--
-- ivorysql.statement_rollback: an error in a transaction block undoes only the
-- statement that failed
--
\set VERBOSITY terse
CREATE TABLE sr (a int PRIMARY KEY, b text);
CREATE PROCEDURE sr_ins(n int) AS BEGIN INSERT INTO sr VALUES (n); END;
/
-- show the rows, so that the output of the SELECTs is short
CREATE FUNCTION sr_rows RETURN text AS s text;
BEGIN SELECT string_agg(a::text, ',' ORDER BY a) INTO s FROM sr; RETURN s; END;
/

-- off by default
SHOW ivorysql.statement_rollback;
BEGIN;
INSERT INTO sr VALUES (1);
SELECT 1/0;
SELECT 1;
COMMIT;
SELECT sr_rows();

-- it applies to transactions that begin later
BEGIN;
SET ivorysql.statement_rollback = on;
SELECT 1/0;
SELECT 1;
ROLLBACK;
SET ivorysql.statement_rollback = on;
BEGIN;
SET ivorysql.statement_rollback = off;
SELECT 1/0;
SELECT 1;
COMMIT;
BEGIN;
SELECT 1/0;
SELECT 1;
ROLLBACK;
SET ivorysql.statement_rollback = on;

-- only for a session
ALTER ROLE current_user SET ivorysql.statement_rollback = on;

-- errors of all kinds
BEGIN;
INSERT INTO sr VALUES (1);
INSERT INTO sr VALUES (1);
INSERT INTO sr SELECT 3 - level FROM dual CONNECT BY level <= 3;
SELECT nothing FROM sr;
SELECT FROM WHERE;
UPDATE sr SET a = 1 / (a - 1);
INSERT INTO sr VALUES (2);
SELECT sr_rows();
COMMIT;
SELECT sr_rows();

-- several statements in one message: each is one
BEGIN;
INSERT INTO sr VALUES (3)\; INSERT INTO sr VALUES (3)\; INSERT INTO sr VALUES (4);
INSERT INTO sr VALUES (5)\; SAVEPOINT x\; INSERT INTO sr VALUES (6)\; ROLLBACK TO x\; SELECT 1/0;
COMMIT;
SELECT sr_rows();
-- without BEGIN, all of them are
INSERT INTO sr VALUES (6)\; SELECT 1/0;
SELECT sr_rows();
-- BEGIN in the middle
INSERT INTO sr VALUES (6)\; BEGIN\; INSERT INTO sr VALUES (7)\; SELECT 1/0;
COMMIT;
SELECT sr_rows();
DELETE FROM sr WHERE a > 2;

-- extended protocol
BEGIN;
INSERT INTO sr VALUES ($1) \bind 3 \g
INSERT INTO sr VALUES ($1) \bind 3 \g
INSERT INTO sr VALUES ($1) \bind x \g
SELECT nothing \bind \g
INSERT INTO sr VALUES ($1) \bind 4 \g
COMMIT \bind \g
SELECT sr_rows();
DELETE FROM sr WHERE a > 2;

-- the characteristics of the transaction
BEGIN;
SET TRANSACTION READ ONLY;
SHOW transaction_read_only;
INSERT INTO sr VALUES (3);
SHOW transaction_read_only;
SET TRANSACTION READ WRITE;
COMMIT;
BEGIN;
SET TRANSACTION ISOLATION LEVEL REPEATABLE READ;
SET TRANSACTION DEFERRABLE;
SHOW transaction_isolation;
SELECT 1/0;
SHOW transaction_isolation;
SELECT count(*) FROM sr;
SET TRANSACTION ISOLATION LEVEL READ COMMITTED;
SHOW transaction_isolation;
COMMIT;
BEGIN;
SET TRANSACTION READ ONLY;
COMMIT AND CHAIN;
SHOW transaction_read_only;
SELECT 1/0;
SHOW transaction_read_only;
ROLLBACK AND CHAIN;
SHOW transaction_read_only;
SELECT 1/0;
SHOW transaction_read_only;
ROLLBACK;
-- a snapshot can be exported, and the changes of earlier statements are not in it
BEGIN ISOLATION LEVEL REPEATABLE READ;
INSERT INTO sr VALUES (3);
SELECT pg_export_snapshot() IS NOT NULL AS exported;
CREATE FUNCTION sr_export RETURN text AS
BEGIN INSERT INTO sr VALUES (4); RETURN pg_export_snapshot(); END;
/
SELECT sr_export();
SELECT sr_rows();
ROLLBACK;

-- settings, also those with SET LOCAL, and the user
CREATE ROLE regress_sr;
GRANT ALL ON sr TO regress_sr;
SET work_mem = '1MB';
BEGIN;
SET LOCAL work_mem = '2MB';
SELECT 1/0;
SHOW work_mem;
SELECT set_config('work_mem', '3MB', false), 1 / (a - 1) FROM sr;
SHOW work_mem;
SET ROLE regress_sr;
SELECT current_user, 1/0;
SELECT current_user;
SELECT set_config('role', 'none', false), 1 / (a - 1) FROM sr;
SELECT current_user, current_setting('role');
RESET ROLE;
COMMIT;
SHOW work_mem;
SELECT current_user = session_user AS same;
BEGIN;
SET SESSION AUTHORIZATION regress_sr;
SELECT 1/0;
SELECT current_user, session_user;
RESET SESSION AUTHORIZATION;
SELECT current_user = session_user AS same, current_user <> 'regress_sr' AS reset;
SAVEPOINT s;
SET ROLE regress_sr;
SELECT 1/0;
ROLLBACK TO s;
SELECT current_user = session_user AS same, current_user <> 'regress_sr' AS reset;
COMMIT;
RESET work_mem;
DROP OWNED BY regress_sr;
DROP ROLE regress_sr;

-- cursors: those that were opened before the error go on
BEGIN;
DECLARE c CURSOR FOR SELECT a FROM sr ORDER BY a;
DECLARE h CURSOR WITH HOLD FOR SELECT a FROM sr ORDER BY a;
FETCH c;
SELECT 1/0;
FETCH c;
DECLARE c CURSOR FOR SELECT 1;
DECLARE d CURSOR FOR SELECT a, 1 / (a - 2) AS d FROM sr ORDER BY a;
FETCH d;
FETCH d;
-- this one can't
FETCH d;
CLOSE d;
-- a cursor that the failed statement has opened is gone
DO $$ BEGIN EXECUTE IMMEDIATE 'DECLARE e CURSOR FOR SELECT 1'; RAISE no_data_found; END $$;
FETCH e;
COMMIT;
FETCH h;
CLOSE h;
BEGIN;
DECLARE h CURSOR WITH HOLD FOR SELECT a, 1 / (a - 2) AS d FROM sr ORDER BY a;
INSERT INTO sr VALUES (3);
SELECT 1/0;
-- an error at COMMIT undoes everything
COMMIT;
SELECT sr_rows();

-- DDL
BEGIN;
CREATE TABLE sr_ddl (a int);
CREATE TABLE sr_ddl (a int);
INSERT INTO sr_ddl VALUES (1);
ALTER TABLE sr_ddl ADD COLUMN b int, ADD COLUMN a int;
SELECT * FROM sr_ddl;
CREATE INDEX sr_i ON sr_ddl ((1 / (a - 1)));
CREATE INDEX sr_i ON sr_ddl (a);
TRUNCATE sr_ddl, nothing;
TRUNCATE sr_ddl;
DROP TABLE sr_ddl, nothing;
VACUUM sr_ddl;
COMMIT;
SELECT count(*) FROM sr_ddl;
SELECT relname FROM pg_class WHERE relname IN ('sr_ddl', 'sr_i') ORDER BY 1;
DROP TABLE sr_ddl;

-- COPY
BEGIN;
COPY sr FROM STDIN;
3	x
4	x
3	x
\.
COPY sr FROM STDIN;
3	x
y	x
\.
COPY sr FROM STDIN;
3	x
\.
COPY (SELECT 1 / (a - 2) FROM sr ORDER BY a) TO STDOUT;
COPY sr TO STDOUT;
CREATE TABLE sr_freeze (a int);
COPY sr_freeze FROM STDIN (FREEZE);
\.
ROLLBACK;

-- deferred constraints
CREATE TABLE sr_def (a int UNIQUE DEFERRABLE INITIALLY DEFERRED);
BEGIN;
INSERT INTO sr_def VALUES (1);
INSERT INTO sr_def VALUES (1);
SET CONSTRAINTS ALL IMMEDIATE;
DELETE FROM sr_def;
SET CONSTRAINTS ALL IMMEDIATE;
INSERT INTO sr_def VALUES (2);
INSERT INTO sr_def VALUES (2);
COMMIT;
SELECT * FROM sr_def;
BEGIN;
INSERT INTO sr_def VALUES (1);
INSERT INTO sr_def VALUES (1);
SELECT 1/0;
COMMIT;
SELECT * FROM sr_def;
DROP TABLE sr_def;

-- temporary tables, sequences, LOBs, large objects
CREATE SEQUENCE sr_seq;
CREATE TABLE sr_lob (a int, c clob);
INSERT INTO sr_lob VALUES (1, 'first');
BEGIN;
CREATE TEMP TABLE sr_tmp (a int) ON COMMIT DROP;
INSERT INTO sr_tmp VALUES (1);
DO $$ BEGIN INSERT INTO sr_tmp VALUES (2); RAISE no_data_found; END $$;
SELECT * FROM sr_tmp;
DO $$ DECLARE l clob;
BEGIN
  SELECT c INTO l FROM sr_lob FOR UPDATE;
  dbms_lob.writeappend(l, 2, '+1');
END $$;
DO $$ DECLARE l clob;
BEGIN
  SELECT c INTO l FROM sr_lob FOR UPDATE;
  dbms_lob.writeappend(l, 2, '+2');
  RAISE no_data_found;
END $$;
SELECT c FROM sr_lob;
SELECT nextval('sr_seq');
SELECT nextval('sr_seq') / 0;
SELECT nextval('sr_seq');
SELECT lo_create(424242);
SELECT lo_create(424243), 1/0;
COMMIT;
SELECT c FROM sr_lob;
SELECT oid FROM pg_largeobject_metadata WHERE oid IN (424242, 424243);
SELECT lo_unlink(424242);
DROP TABLE sr_lob;
DROP SEQUENCE sr_seq;

-- NOTIFY and LISTEN
BEGIN;
LISTEN sr_chan;
DO $$ BEGIN PERFORM pg_notify('sr_chan', 'undone'); RAISE no_data_found; END $$;
DO $$ BEGIN EXECUTE IMMEDIATE 'LISTEN sr_other'; RAISE no_data_found; END $$;
COMMIT;
SELECT pg_listening_channels();
UNLISTEN *;

-- locks of the statement that failed are released
BEGIN;
DO $$ BEGIN EXECUTE IMMEDIATE 'LOCK TABLE sr IN EXCLUSIVE MODE'; RAISE no_data_found; END $$;
SELECT mode FROM pg_locks WHERE relation = 'sr'::regclass AND pid = pg_backend_pid();
LOCK TABLE sr IN SHARE MODE;
SELECT 1/0;
SELECT mode FROM pg_locks WHERE relation = 'sr'::regclass AND pid = pg_backend_pid();
COMMIT;

-- savepoints of the client
BEGIN;
RELEASE SAVEPOINT s;
ROLLBACK TO SAVEPOINT s;
SAVEPOINT s;
INSERT INTO sr VALUES (3);
SELECT 1/0;
RELEASE SAVEPOINT s;
SELECT 1/0;
ROLLBACK TO SAVEPOINT s;
SAVEPOINT s;
INSERT INTO sr VALUES (4);
SELECT 1/0;
ROLLBACK TO SAVEPOINT s;
SELECT 1/0;
INSERT INTO sr VALUES (5);
SELECT sr_rows();
-- the name moves, and a ROLLBACK to a savepoint before that doesn't bring it back
SAVEPOINT s;
SAVEPOINT x;
INSERT INTO sr VALUES (6);
SAVEPOINT s;
INSERT INTO sr VALUES (7);
ROLLBACK TO s;
SELECT sr_rows();
ROLLBACK TO x;
SELECT sr_rows();
ROLLBACK TO s;
SELECT sr_rows();
ROLLBACK;
-- set again and again, it doesn't get slower
BEGIN;
SELECT 'SAVEPOINT s' FROM dual CONNECT BY level <= 3 \gexec
INSERT INTO sr VALUES (3);
SAVEPOINT s;
SAVEPOINT s;
ROLLBACK TO s;
SELECT sr_rows();
RELEASE s;
ROLLBACK TO s;
ROLLBACK;

-- savepoints that routines set
CREATE PROCEDURE sr_set(n int) AS BEGIN SAVEPOINT s; sr_ins(n); END;
/
CREATE PROCEDURE sr_set2(n int) AS BEGIN sr_ins(n); SAVEPOINT s; sr_ins(n + 1); END;
/
CREATE PROCEDURE sr_handler(n int) AS
BEGIN SAVEPOINT s; sr_ins(n); sr_ins(n); EXCEPTION WHEN dup_val_on_index THEN NULL; END;
/
BEGIN;
CALL sr_set(3);
CALL sr_set(4);
CALL sr_handler(5);
CALL sr_set(6);
CALL sr_handler(7);
SELECT sr_rows();
ROLLBACK TO s;
SELECT sr_rows();
CALL sr_set2(8);
CALL sr_set2(10);
SELECT sr_rows();
ROLLBACK TO s;
SELECT sr_rows();
ROLLBACK TO s;
-- a statement that has opened a cursor before the savepoint
DO $$ BEGIN EXECUTE IMMEDIATE 'DECLARE k CURSOR FOR SELECT 1'; SAVEPOINT s; INSERT INTO sr VALUES (20); END $$;
ROLLBACK TO s;
FETCH k;
SELECT sr_rows();
COMMIT;
SELECT sr_rows();
DELETE FROM sr WHERE a > 2;

-- the savepoint is in blocks with handlers, which have done something before it
BEGIN;
SAVEPOINT s;
DO $$
BEGIN
  BEGIN
    BEGIN sr_ins(3); SAVEPOINT s; sr_ins(4); RAISE no_data_found;
    EXCEPTION WHEN no_data_found THEN NULL; END;
    sr_ins(5);
    sr_ins(1);
  EXCEPTION WHEN dup_val_on_index THEN NULL; END;
END $$;
SELECT 1/0;
SELECT sr_rows();
DO $$ BEGIN ROLLBACK TO s; RAISE no_data_found; END $$;
SELECT sr_rows();
COMMIT;
SELECT sr_rows();
DELETE FROM sr WHERE a > 2;
-- if the statement fails, they are where it began
CREATE PROCEDURE sr_fail(n int) AS
BEGIN sr_ins(n); SAVEPOINT s; sr_ins(n + 1); RAISE no_data_found; END;
/
CREATE PROCEDURE sr_fail2(n int) AS
BEGIN SAVEPOINT s; sr_ins(n); SAVEPOINT u; sr_ins(n + 1); RAISE no_data_found; END;
/
BEGIN;
INSERT INTO sr VALUES (3);
CALL sr_fail(10);
INSERT INTO sr VALUES (4);
ROLLBACK TO s;
SELECT sr_rows();
ROLLBACK;
-- but not if nothing was done before
BEGIN;
CALL sr_fail(10);
ROLLBACK TO s;
ROLLBACK;
-- a savepoint that was there has moved
BEGIN;
INSERT INTO sr VALUES (3);
SAVEPOINT s;
INSERT INTO sr VALUES (4);
CALL sr_fail(10);
INSERT INTO sr VALUES (5);
ROLLBACK TO s;
SELECT sr_rows();
CALL sr_fail2(10);
ROLLBACK TO s;
SELECT sr_rows();
ROLLBACK;
BEGIN;
INSERT INTO sr VALUES (3);
SAVEPOINT u;
INSERT INTO sr VALUES (4);
CALL sr_fail2(10);
INSERT INTO sr VALUES (5);
ROLLBACK TO u;
SELECT sr_rows();
ROLLBACK TO s;
SELECT sr_rows();
ROLLBACK TO u;
ROLLBACK;
-- a function that SQL calls
CREATE FUNCTION sr_f(n int) RETURN int AS
BEGIN SAVEPOINT s; sr_ins(n); RETURN n; END;
/
BEGIN;
INSERT INTO sr VALUES (3);
SAVEPOINT s;
INSERT INTO sr VALUES (4);
SELECT sr_f(5), 1 / (sr_f(6) - 6);
INSERT INTO sr SELECT sr_f(a + 10) - 10 FROM sr;
ROLLBACK TO s;
SELECT sr_rows();
ROLLBACK;
-- rolled back to an earlier one within the statement
BEGIN;
INSERT INTO sr VALUES (3);
DO $$ BEGIN SAVEPOINT s; SAVEPOINT u; ROLLBACK TO s; RAISE no_data_found; END $$;
ROLLBACK TO u;
ROLLBACK TO s;
SELECT sr_rows();
ROLLBACK;

-- a routine that has rolled back to a savepoint of the client, and then failed:
-- that ROLLBACK is not undone
CREATE PROCEDURE sr_back(n int) AS BEGIN ROLLBACK TO s; sr_ins(n); RAISE no_data_found; END;
/
BEGIN;
INSERT INTO sr VALUES (3);
SAVEPOINT s;
INSERT INTO sr VALUES (4);
SAVEPOINT u;
INSERT INTO sr VALUES (5);
CALL sr_back(6);
SELECT sr_rows();
ROLLBACK TO u;
DO $$ BEGIN BEGIN sr_back(6); EXCEPTION WHEN no_data_found THEN NULL; END; sr_ins(7); RAISE too_many_rows; END $$;
SELECT sr_rows();
INSERT INTO sr VALUES (8);
COMMIT;
SELECT sr_rows();
DELETE FROM sr WHERE a > 2;

-- handlers and loops around the error
BEGIN;
DO $$
BEGIN
  FOR r IN (SELECT a FROM sr ORDER BY a) LOOP
    BEGIN
      sr_ins(r.a + 2);
      sr_ins(r.a);
    EXCEPTION
      WHEN no_data_found THEN NULL;
    END;
  END LOOP;
END $$;
SELECT sr_rows();
DO $$ BEGIN sr_ins(3); EXCEPTION WHEN no_data_found THEN NULL; END $$;
SELECT sr_rows();
COMMIT;
-- autonomous transactions don't change
CREATE PROCEDURE sr_auto(n int) AS PRAGMA AUTONOMOUS_TRANSACTION;
BEGIN sr_ins(n); SAVEPOINT s; COMMIT; END;
/
BEGIN;
SAVEPOINT s;
DO $$ BEGIN sr_auto(4); RAISE no_data_found; END $$;
INSERT INTO sr VALUES (5);
ROLLBACK TO s;
SELECT sr_rows();
COMMIT;
DELETE FROM sr WHERE a > 2;

-- COMMIT in a routine is not allowed in a transaction block, as before
CREATE PROCEDURE sr_commit AS BEGIN sr_ins(3); COMMIT; END;
/
BEGIN;
CALL sr_commit();
SELECT sr_rows();
COMMIT;
CALL sr_commit();
SELECT sr_rows();

-- statement_timeout
BEGIN;
INSERT INTO sr VALUES (4);
SET LOCAL statement_timeout = '50ms';
SELECT pg_sleep(10);
SET LOCAL statement_timeout = 0;
COMMIT;
SELECT sr_rows();

DELETE FROM sr WHERE a > 2;

-- a call that fails again and again must not fill the memory of the transaction
CREATE FUNCTION sr_contexts RETURN int AS n int;
BEGIN
  SELECT count(*) INTO n FROM pg_backend_memory_contexts WHERE name = 'CurTransactionContext';
  RETURN n;
END;
/
CREATE PROCEDURE sr_two(n int) AS BEGIN SAVEPOINT s1; sr_ins(n); SAVEPOINT s2; sr_ins(1); END;
/
BEGIN;
INSERT INTO sr VALUES (3);
CALL sr_two(4);
SELECT sr_contexts() AS contexts \gset
CALL sr_two(4);
CALL sr_two(4);
CALL sr_two(4);
SELECT sr_contexts() = :contexts AS same;
INSERT INTO sr VALUES (4);
ROLLBACK TO s2;
SELECT sr_rows();
ROLLBACK TO s1;
SELECT sr_rows();
ROLLBACK TO s2;
COMMIT;
SELECT sr_rows();
DELETE FROM sr WHERE a > 2;

-- what needs a table from the same subtransaction names the reason
CREATE TABLE sr_part (a int) PARTITION BY RANGE (a) (PARTITION p1 VALUES LESS THAN (10));
BEGIN;
CREATE TABLE sr_new (a int);
\set VERBOSITY default
COPY sr_new FROM STDIN (FREEZE);
1
\.
ALTER TABLE sr_part EXCHANGE PARTITION p1 WITH TABLE sr_new;
\set VERBOSITY terse
INSERT INTO sr_new VALUES (2);
COMMIT;
ALTER TABLE sr_part EXCHANGE PARTITION p1 WITH TABLE sr_new;
SELECT * FROM sr_part;
DROP TABLE sr_part;
DROP TABLE sr_new;

-- triggers for DDL: an error in one undoes the statement, and what the triggers
-- have done for it
CREATE SCHEMA sr_ddl;
CREATE TABLE sr_log (id int GENERATED ALWAYS AS IDENTITY, msg varchar2(100));
CREATE TRIGGER sr_ddl.before_ddl BEFORE DDL ON sr_ddl.SCHEMA
BEGIN
  INSERT INTO public.sr_log (msg) VALUES ('before ' || ora_sysevent || ' ' || ora_dict_obj_name);
  IF ora_dict_obj_name LIKE 'BAD%' THEN
    raise_application_error(-20001, 'not ' || ora_dict_obj_name);
  END IF;
END;
/
CREATE TRIGGER sr_ddl.after_ddl AFTER DDL ON sr_ddl.SCHEMA
BEGIN
  INSERT INTO public.sr_log (msg) VALUES ('after ' || ora_sysevent || ' ' || ora_dict_obj_name);
  IF ora_dict_obj_name LIKE '%LATE' THEN
    raise_application_error(-20002, 'too late for ' || ora_dict_obj_name);
  END IF;
END;
/
BEGIN;
INSERT INTO sr VALUES (3);
CREATE TABLE sr_ddl.good (a int);
CREATE TABLE sr_ddl.bad (a int);
CREATE TABLE sr_ddl.late (a int);
SAVEPOINT s;
INSERT INTO sr VALUES (4);
ALTER TABLE sr_ddl.good RENAME TO bad;
CREATE TABLE sr_ddl.good2 (a int);
DROP TABLE sr_ddl.good2;
-- in a routine, with and without a handler
DO $$ BEGIN sr_ins(5); EXECUTE IMMEDIATE 'CREATE TABLE sr_ddl.bad (a int)'; END $$;
DO $$
BEGIN
  sr_ins(6);
  EXECUTE IMMEDIATE 'CREATE TABLE sr_ddl.late (a int)';
EXCEPTION WHEN OTHERS THEN
  RAISE NOTICE '%', SQLERRM;
END $$;
COMMIT;
SELECT sr_rows();
SELECT msg FROM sr_log ORDER BY id;
SELECT table_name FROM information_schema.tables WHERE table_schema = 'sr_ddl';
SET client_min_messages = warning;
DROP SCHEMA sr_ddl CASCADE;
RESET client_min_messages;
DROP TABLE sr_log;
DELETE FROM sr WHERE a > 2;

-- Cursors stay open after more than one ROLLBACK TO
BEGIN;
SAVEPOINT a;
SAVEPOINT b;
DECLARE c CURSOR FOR SELECT g FROM generate_series(1, 9) g;
FETCH c;
DO $$ DECLARE c refcursor; v int; BEGIN
  OPEN c FOR SELECT g FROM generate_series(1, 9) g; FETCH c INTO v;
  ROLLBACK TO b; ROLLBACK TO a; FETCH c INTO v; RAISE NOTICE '%', v;
END $$;
FETCH c;
COMMIT;

DROP PROCEDURE sr_set(int);
DROP PROCEDURE sr_set2(int);
DROP PROCEDURE sr_handler(int);
DROP PROCEDURE sr_fail(int);
DROP PROCEDURE sr_fail2(int);
DROP PROCEDURE sr_back(int);
DROP PROCEDURE sr_auto(int);
DROP PROCEDURE sr_commit();
DROP PROCEDURE sr_two(int);
DROP FUNCTION sr_contexts();
DROP FUNCTION sr_f(int);
DROP FUNCTION sr_rows();
DROP PROCEDURE sr_ins(int);
DROP TABLE sr;
RESET ivorysql.statement_rollback;
