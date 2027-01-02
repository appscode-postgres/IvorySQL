--
-- Savepoints that are set in one block or routine and used in another
--
CREATE SCHEMA svo;
SET search_path = svo;
CREATE TABLE t (a int);
CREATE FUNCTION rows1 RETURN varchar2 IS s varchar2(400); BEGIN SELECT string_agg(a::text, ',' ORDER BY a) INTO s FROM t; RETURN s; END;
/
CREATE PROCEDURE ins(n int) IS BEGIN INSERT INTO t VALUES (n); END;
/
CREATE PROCEDURE sp_s(n int) IS BEGIN INSERT INTO t VALUES (n); SAVEPOINT s; INSERT INTO t VALUES (n + 1); END;
/
CREATE PROCEDURE sp_u IS BEGIN SAVEPOINT u; END;
/
CREATE PROCEDURE back_s IS BEGIN ROLLBACK TO s; END;
/
CREATE PROCEDURE back_a IS BEGIN ROLLBACK TO a; END;
/
-- 1 block in a transaction block, then SQL
BEGIN;
BEGIN INSERT INTO t VALUES (1); SAVEPOINT a; INSERT INTO t VALUES (2); END;
/
SELECT rows1() FROM dual; INSERT INTO t VALUES (3); ROLLBACK TO SAVEPOINT a; SELECT rows1() FROM dual; INSERT INTO t VALUES (4); ROLLBACK TO a; COMMIT; SELECT rows1() FROM dual;
-- 2 two savepoints, procedures, RELEASE
TRUNCATE t; BEGIN; CALL sp_s(1); CALL sp_u(); INSERT INTO t VALUES (9); CALL back_s(); SELECT rows1() FROM dual; CALL sp_s(5); ROLLBACK TO s; SELECT rows1() FROM dual; RELEASE SAVEPOINT s; COMMIT; SELECT rows1() FROM dual;
TRUNCATE t; BEGIN; CALL sp_s(1); CALL sp_u(); INSERT INTO t VALUES (9); ROLLBACK TO u; SELECT rows1() FROM dual; ROLLBACK TO s; SELECT rows1() FROM dual; ROLLBACK TO u; ROLLBACK; SELECT rows1() FROM dual;
-- 3 autocommit: nothing stays
CALL sp_s(1); ROLLBACK TO s; SELECT rows1() FROM dual;
-- 4 from procedure to caller
TRUNCATE t;
BEGIN sp_s(1); RAISE NOTICE '%', rows1(); INSERT INTO t VALUES (3); ROLLBACK TO s; RAISE NOTICE '%', rows1(); sp_s(5); sp_u; ins(7); back_s; RAISE NOTICE '%', rows1();
 BEGIN ROLLBACK TO u; EXCEPTION WHEN OTHERS THEN RAISE NOTICE '% %', SQLCODE, SQLERRM; END; ROLLBACK TO s; ROLLBACK TO s; RAISE NOTICE '%', rows1(); END;
/
SELECT rows1() FROM dual;
-- 5 savepoint in a nested block with handlers, and after an error
TRUNCATE t;
BEGIN
  INSERT INTO t VALUES (1);
  BEGIN INSERT INTO t VALUES (2); SAVEPOINT a; INSERT INTO t VALUES (3); EXCEPTION WHEN no_data_found THEN NULL; END;
  INSERT INTO t VALUES (4); RAISE NOTICE '%', rows1(); ROLLBACK TO a; RAISE NOTICE '%', rows1();
  BEGIN INSERT INTO t VALUES (5); SAVEPOINT b; INSERT INTO t VALUES (6); RAISE no_data_found; EXCEPTION WHEN no_data_found THEN INSERT INTO t VALUES (7); END;
  RAISE NOTICE '%', rows1(); ROLLBACK TO b; RAISE NOTICE '%', rows1();
  BEGIN BEGIN INSERT INTO t VALUES (8); SAVEPOINT c; INSERT INTO t VALUES (1/0); EXCEPTION WHEN zero_divide THEN INSERT INTO t VALUES (9); RAISE no_data_found; END; EXCEPTION WHEN no_data_found THEN RAISE NOTICE '%', rows1(); ROLLBACK TO c; RAISE NOTICE '%', rows1(); END;
  ROLLBACK TO a; RAISE NOTICE '%', rows1();
END;
/
SELECT rows1() FROM dual;
-- 6 a routine fails after its savepoint, the caller handles that
TRUNCATE t;
CREATE PROCEDURE sp_fail(n int) IS BEGIN INSERT INTO t VALUES (n); SAVEPOINT s; INSERT INTO t VALUES (n + 1); INSERT INTO t VALUES (1/0); END;
/
CREATE PROCEDURE sp_fail2(n int) IS BEGIN sp_u; sp_fail(n); END;
/
BEGIN
  INSERT INTO t VALUES (0);
  BEGIN sp_fail(1); EXCEPTION WHEN zero_divide THEN RAISE NOTICE '%', rows1(); ROLLBACK TO s; RAISE NOTICE '%', rows1(); INSERT INTO t VALUES (3); END;
  RAISE NOTICE '%', rows1(); ROLLBACK TO s; RAISE NOTICE '%', rows1();
  BEGIN sp_fail2(4); EXCEPTION WHEN zero_divide THEN INSERT INTO t VALUES (6); END;
  RAISE NOTICE '%', rows1(); ROLLBACK TO s; RAISE NOTICE '%', rows1(); ROLLBACK TO u; RAISE NOTICE '%', rows1();
END;
/
SELECT rows1() FROM dual;
-- 7 unhandled errors
BEGIN; SAVEPOINT s; INSERT INTO t VALUES (50); CALL sp_fail(51); ROLLBACK TO s; SELECT rows1() FROM dual; COMMIT;
CALL sp_fail2(60); SELECT rows1() FROM dual;
-- 8 functions in expressions
CREATE FUNCTION f_sp(n int) RETURN int IS BEGIN INSERT INTO t VALUES (n); SAVEPOINT s; INSERT INTO t VALUES (n + 1); RETURN n; END;
/
CREATE FUNCTION f_u(n int) RETURN int IS BEGIN SAVEPOINT u; INSERT INTO t VALUES (n); RETURN n; END;
/
TRUNCATE t;
DECLARE x int := f_sp(1); BEGIN RAISE NOTICE '% %', x, rows1(); ROLLBACK TO s; x := f_sp(3) + f_u(10) * 2; RAISE NOTICE '% %', x, rows1(); ROLLBACK TO u; RAISE NOTICE '%', rows1(); ROLLBACK TO s; RAISE NOTICE '%', rows1();
 IF f_sp(20) = 20 THEN BEGIN INSERT INTO t VALUES (22); ROLLBACK TO s; RAISE NOTICE '%', rows1(); EXCEPTION WHEN no_data_found THEN NULL; END; END IF;
 WHILE f_sp(30 + x) < 60 LOOP x := x + 5; ROLLBACK TO s; END LOOP; RAISE NOTICE '%', rows1();
 BEGIN x := f_sp(70) / 0; EXCEPTION WHEN zero_divide THEN RAISE NOTICE '%', rows1(); ROLLBACK TO s; RAISE NOTICE '%', rows1(); END;
 SELECT f_sp(80) INTO x FROM dual; BEGIN ROLLBACK TO s; EXCEPTION WHEN OTHERS THEN RAISE NOTICE '% %', SQLCODE, SQLERRM; END; RAISE NOTICE '%', rows1();
END;
/
-- 9 COMMIT and ROLLBACK after savepoints of others
TRUNCATE t;
CREATE PROCEDURE com IS BEGIN COMMIT; END;
/
BEGIN sp_s(1); COMMIT; INSERT INTO t VALUES (3); BEGIN ROLLBACK TO s; EXCEPTION WHEN OTHERS THEN RAISE NOTICE '%', SQLERRM; END;
 BEGIN sp_s(4); com; sp_s(6); ROLLBACK TO s; sp_s(8); ROLLBACK; sp_s(10); EXCEPTION WHEN no_data_found THEN NULL; END; ROLLBACK TO s; RAISE NOTICE '%', rows1(); END;
/
SELECT rows1() FROM dual;
-- 10 SET clause, statement_rollback off
CREATE PROCEDURE sp_cfg IS BEGIN SAVEPOINT s; INSERT INTO t VALUES (100); END;
/
ALTER PROCEDURE sp_cfg SET work_mem = '5MB';
BEGIN sp_cfg; BEGIN ROLLBACK TO s; EXCEPTION WHEN OTHERS THEN RAISE NOTICE '%', SQLERRM; END; END;
/
BEGIN; SAVEPOINT s; CALL sp_cfg(); SHOW work_mem; ROLLBACK TO s; ROLLBACK;
CREATE PROCEDURE old_mode IS
#statement_rollback off
BEGIN
  TRUNCATE t; INSERT INTO t VALUES (1);
  BEGIN sp_s(2); ROLLBACK TO s; RAISE NOTICE '%', rows1(); sp_s(4); EXCEPTION WHEN no_data_found THEN NULL; END; RAISE NOTICE '%', rows1(); ROLLBACK TO s; RAISE NOTICE '%', rows1();
  BEGIN INSERT INTO t VALUES (6); sp_s(7); RAISE no_data_found; EXCEPTION WHEN no_data_found THEN RAISE NOTICE '%', rows1(); END;
  BEGIN ROLLBACK TO s; RAISE NOTICE '%', rows1(); EXCEPTION WHEN OTHERS THEN RAISE NOTICE '%', SQLERRM; END;
  BEGIN SAVEPOINT u; ins(9); back_s; EXCEPTION WHEN OTHERS THEN RAISE NOTICE '%', SQLERRM; END; RAISE NOTICE '%', rows1();
END;
/
CALL old_mode(); SELECT rows1() FROM dual;
-- 11 autonomous
TRUNCATE t;
CREATE PROCEDURE auto_a IS PRAGMA AUTONOMOUS_TRANSACTION; BEGIN ROLLBACK TO a; END;
/
CREATE PROCEDURE auto_b IS PRAGMA AUTONOMOUS_TRANSACTION; BEGIN SAVEPOINT b; INSERT INTO t VALUES (70); back_a; END;
/
CREATE PROCEDURE auto_c IS PRAGMA AUTONOMOUS_TRANSACTION; BEGIN sp_s(80); ROLLBACK TO s; COMMIT; sp_s(90); COMMIT; END;
/
BEGIN SAVEPOINT a; INSERT INTO t VALUES (1); BEGIN auto_a; EXCEPTION WHEN OTHERS THEN RAISE NOTICE '%', SQLERRM; END; BEGIN auto_b; EXCEPTION WHEN OTHERS THEN RAISE NOTICE '%', SQLERRM; END; auto_c; RAISE NOTICE '%', rows1(); ROLLBACK TO a; RAISE NOTICE '%', rows1(); END;
/
BEGIN; SAVEPOINT a; CALL auto_a(); ROLLBACK TO a; CALL auto_b(); ROLLBACK TO a; CALL auto_c(); ROLLBACK TO s; ROLLBACK TO a; SELECT rows1() FROM dual; COMMIT;
SELECT rows1() FROM dual;
-- extended protocol
TRUNCATE t;
BEGIN; CALL sp_s(1) \bind \g
CALL sp_u() \parse st1
\bind_named st1 \g
INSERT INTO t VALUES (9);
CALL back_s() \bind \g
SELECT rows1() FROM dual \bind \g
CALL sp_s(5) \bind \g
ROLLBACK TO s \bind \g
\bind_named st1 \g
SELECT rows1() FROM dual \bind \g
COMMIT;
SELECT rows1() FROM dual;
DEALLOCATE st1;
-- own loop with savepoint inside, error in the loop
BEGIN FOR r IN (SELECT g FROM generate_series(1, 3) g) LOOP SAVEPOINT s; INSERT INTO t VALUES (1 / (r.g - 2)); END LOOP; EXCEPTION WHEN zero_divide THEN ROLLBACK TO s; INSERT INTO t VALUES (7); END;
/
SELECT rows1() FROM dual;
DECLARE CURSOR c IS SELECT g FROM generate_series(1, 3) g; BEGIN FOR i IN 1..2 LOOP BEGIN FOR r IN c LOOP SAVEPOINT s; INSERT INTO t VALUES (1 / (r.g - 2)); END LOOP; EXCEPTION WHEN zero_divide THEN ROLLBACK TO s; INSERT INTO t VALUES (8); END; END LOOP; COMMIT; END;
/
SELECT rows1() FROM dual;
CREATE PROCEDURE back(s varchar2) IS BEGIN IF s = 'a' THEN ROLLBACK TO a; ELSIF s = 'b' THEN ROLLBACK TO b; ELSE ROLLBACK TO c; END IF; END;
/
CREATE PROCEDURE ins_back(n int) IS BEGIN INSERT INTO t VALUES (n); ROLLBACK TO a; INSERT INTO t VALUES (n + 1); END;
/
-- SQL savepoint, from a procedure and a block
BEGIN; INSERT INTO t VALUES (1); SAVEPOINT a; INSERT INTO t VALUES (2); SAVEPOINT b; INSERT INTO t VALUES (3);
CALL back('b'); SELECT rows1() FROM dual; CALL ins_back(10); SELECT rows1() FROM dual;
ROLLBACK TO b;
ROLLBACK TO a; SELECT rows1() FROM dual; INSERT INTO t VALUES (4); SAVEPOINT b; INSERT INTO t VALUES (5);
BEGIN UPDATE t SET a = a * 2; ROLLBACK TO a; INSERT INTO t VALUES (7); END;
/
SELECT rows1() FROM dual; COMMIT; SELECT rows1() FROM dual;
-- savepoint of the caller
TRUNCATE t;
DECLARE n int := 0;
BEGIN
  INSERT INTO t VALUES (1); SAVEPOINT a; INSERT INTO t VALUES (2); SAVEPOINT b; INSERT INTO t VALUES (3);
  n := 5; back('b'); RAISE NOTICE '% %', n, rows1(); back('a'); RAISE NOTICE '%', rows1(); ins_back(20); RAISE NOTICE '%', rows1();
  BEGIN back('b'); EXCEPTION WHEN OTHERS THEN RAISE NOTICE '% % %', SQLCODE, SQLERRM, rows1(); END;
  BEGIN ROLLBACK TO b; EXCEPTION WHEN OTHERS THEN RAISE NOTICE '% % %', SQLCODE, SQLERRM, rows1(); END;
  ROLLBACK TO a; RAISE NOTICE '%', rows1();
END;
/
SELECT rows1() FROM dual;
-- block with handlers of the caller
TRUNCATE t;
BEGIN
  INSERT INTO t VALUES (1); SAVEPOINT a; INSERT INTO t VALUES (2);
  BEGIN
    INSERT INTO t VALUES (3); SAVEPOINT b; INSERT INTO t VALUES (4); ins_back(30); RAISE NOTICE '%', rows1();
    INSERT INTO t VALUES (5); SAVEPOINT c; INSERT INTO t VALUES (6); back('c'); RAISE NOTICE '%', rows1();
    INSERT INTO t VALUES (1/0);
  EXCEPTION WHEN zero_divide THEN RAISE NOTICE 'handler %', rows1(); back('c'); ins_back(40); RAISE NOTICE 'handler %', rows1();
  END;
  INSERT INTO t VALUES (8); back('a'); RAISE NOTICE 'after %', rows1(); INSERT INTO t VALUES (9);
END;
/
SELECT rows1() FROM dual;
-- cursor loops of the caller, one from before and one from after the savepoint
TRUNCATE t; INSERT INTO t SELECT generate_series(1, 200);
DECLARE n int := 0; m int := 0;
BEGIN
  FOR r IN (SELECT a FROM t ORDER BY a) LOOP
    SAVEPOINT a; DELETE FROM t; INSERT INTO t VALUES (-1);
    FOR q IN (SELECT a FROM t UNION ALL SELECT 5) LOOP m := m + q.a; back('a'); END LOOP;
    n := n + r.a;
  END LOOP;
  RAISE NOTICE '% %', n, m;
END;
/
SELECT count(*), sum(a) FROM t;
-- FOR UPDATE cursors
DECLARE CURSOR c IS SELECT a FROM t WHERE a < 4 FOR UPDATE; v int;
BEGIN
  SAVEPOINT a; OPEN c; FETCH c INTO v; back('a');
  BEGIN FETCH c INTO v; EXCEPTION WHEN OTHERS THEN RAISE NOTICE '% %', SQLCODE, regexp_replace(SQLERRM, '[0-9]+', 'N'); END;
  BEGIN FOR r IN (SELECT a FROM t WHERE a < 4 FOR UPDATE) LOOP back('a'); END LOOP; EXCEPTION WHEN OTHERS THEN RAISE NOTICE '%', SQLERRM; END;
END;
/
-- package variables, temporary LOB
CREATE PACKAGE pk IS v int := 1; l clob; CURSOR c IS SELECT a FROM t ORDER BY a; END;
/
DECLARE x clob; r int;
BEGIN
  DELETE FROM t WHERE a > 5;
  SAVEPOINT a; pk.v := 7; DBMS_LOB.CREATETEMPORARY(x, true); DBMS_LOB.WRITEAPPEND(x, 5, 'hello'); pk.l := x; OPEN pk.c; FETCH pk.c INTO r;
  INSERT INTO t VALUES (0); back('a');
  DBMS_LOB.WRITEAPPEND(x, 3, 'abc'); FETCH pk.c INTO r; RAISE NOTICE '% % % % %', pk.v, x, pk.l, r, rows1();
END;
/
-- DDL, sequences, triggers, temp table, deferred constraint
TRUNCATE t;
ALTER TABLE t ADD CONSTRAINT u UNIQUE (a) DEFERRABLE INITIALLY DEFERRED;
CREATE TABLE log1 (x int); CREATE PROCEDURE ddl IS BEGIN EXECUTE IMMEDIATE 'CREATE TABLE made (x int)'; EXECUTE IMMEDIATE 'INSERT INTO made VALUES (1)'; EXECUTE IMMEDIATE 'ALTER TABLE t ADD z int'; END;
/
BEGIN
  SAVEPOINT a; ddl; INSERT INTO t VALUES (1, 1); INSERT INTO t VALUES (1, 2); back('a');
  INSERT INTO t VALUES (1); EXECUTE IMMEDIATE 'CREATE TABLE made (y varchar2(10))'; EXECUTE IMMEDIATE 'INSERT INTO made VALUES (''new'')';
END;
/
SELECT * FROM made; SELECT * FROM t;
BEGIN SAVEPOINT a; INSERT INTO t VALUES (1); back('a'); INSERT INTO t VALUES (2); INSERT INTO t VALUES (2); END;
/
-- must not work: functions in SQL
CREATE FUNCTION fb RETURN int IS BEGIN ROLLBACK TO a; RETURN 1; END;
/
BEGIN; SAVEPOINT a; SELECT fb() FROM dual; ROLLBACK;
DECLARE x int; BEGIN SAVEPOINT a; INSERT INTO t VALUES (50); x := fb(); RAISE NOTICE '%', rows1(); INSERT INTO t VALUES (51); SELECT fb() INTO x FROM dual; END;
/
ALTER TABLE t DROP CONSTRAINT u;
-- LOB of a table, written again after ROLLBACK TO from inside
CREATE TABLE l (id int, c clob); INSERT INTO l VALUES (1, 'first');
DECLARE c clob; n int;
BEGIN SELECT c INTO c FROM l WHERE id = 1 FOR UPDATE; DBMS_LOB.WRITEAPPEND(c, 2, '+1'); SAVEPOINT a; DBMS_LOB.WRITEAPPEND(c, 2, '+2'); RAISE NOTICE '%', c; back_a; RAISE NOTICE '%', c; DBMS_LOB.WRITEAPPEND(c, 2, '+3'); RAISE NOTICE '%', c; COMMIT; END;
/
SELECT * FROM l;
DECLARE c clob;
BEGIN SAVEPOINT a; SELECT c INTO c FROM l WHERE id = 1 FOR UPDATE; DBMS_LOB.WRITEAPPEND(c, 2, '+4'); back_a; BEGIN DBMS_LOB.WRITEAPPEND(c, 2, '+5'); EXCEPTION WHEN OTHERS THEN RAISE NOTICE '%', SQLERRM; END; RAISE NOTICE '%', c; COMMIT; END;
/
SELECT * FROM l;
-- piling up
CREATE PROCEDURE sp_b IS BEGIN SAVEPOINT b; INSERT INTO t VALUES (1); ROLLBACK TO a; END;
/
CREATE PROCEDURE sp_same IS BEGIN SAVEPOINT s; INSERT INTO t VALUES (1); END;
/
CREATE PROCEDURE sp_x(n int) IS BEGIN SAVEPOINT s; INSERT INTO t VALUES (n); IF MOD(n, 2) = 0 THEN ROLLBACK TO s; END IF; EXCEPTION WHEN OTHERS THEN ROLLBACK TO s; RAISE; END;
/
CREATE PROCEDURE sp_two IS BEGIN SAVEPOINT s1; INSERT INTO t VALUES (1); SAVEPOINT s2; INSERT INTO t VALUES (2); END;
/
CREATE PROCEDURE depth(what varchar2) IS n int; BEGIN SELECT count(*) INTO n FROM pg_backend_memory_contexts WHERE name = 'CurTransactionContext'; RAISE NOTICE '%: % levels', what, n; END;
/
TRUNCATE t;
BEGIN SAVEPOINT a; FOR i IN 1..3000 LOOP sp_b; END LOOP; depth('b, rollback to a'); END;
/
BEGIN FOR i IN 1..3000 LOOP sp_same; END LOOP; depth('same name'); ROLLBACK TO s; END;
/
SELECT count(*) FROM t;
BEGIN FOR i IN 1..3000 LOOP sp_x(i); END LOOP; depth('with handler'); END;
/
BEGIN FOR i IN 1..3000 LOOP BEGIN sp_x(i); EXCEPTION WHEN OTHERS THEN NULL; END; END LOOP; depth('both with handlers'); END;
/
BEGIN FOR i IN 1..3000 LOOP BEGIN SAVEPOINT s; INSERT INTO t VALUES (i); EXCEPTION WHEN OTHERS THEN ROLLBACK TO s; END; END LOOP; depth('block in the loop'); END;
/
CREATE ROLE regress_svo1; CREATE ROLE regress_svo2; CREATE ROLE regress_svo_cli; CREATE ROLE regress_svo_r; GRANT regress_svo_r TO regress_svo_cli; GRANT ALL ON SCHEMA svo TO PUBLIC; TRUNCATE t; GRANT ALL ON t TO PUBLIC;
SET ROLE regress_svo2;
CREATE PROCEDURE d2 IS BEGIN SAVEPOINT b; INSERT INTO t VALUES (2); END;
/
CREATE PROCEDURE d2f IS BEGIN SAVEPOINT b; INSERT INTO t VALUES (1/0); END;
/
RESET ROLE; SET ROLE regress_svo1;
CREATE PROCEDURE d1 IS BEGIN SAVEPOINT a; d2; INSERT INTO t VALUES (3); END;
/
CREATE PROCEDURE d1f IS BEGIN SAVEPOINT a; d2f; INSERT INTO t VALUES (3); END;
/
CREATE FUNCTION who RETURN varchar2 AUTHID CURRENT_USER IS BEGIN RETURN CASE WHEN current_user LIKE 'regress%' THEN current_user ELSE 'superuser' END || ' ' || current_setting('role'); END;
/
SET client_min_messages = error;	-- in no fixed order
GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA svo TO PUBLIC; GRANT EXECUTE ON ALL PROCEDURES IN SCHEMA svo TO PUBLIC;
RESET client_min_messages;
RESET ROLE;
-- users: expected regress_svo_cli everywhere
SET SESSION AUTHORIZATION regress_svo_cli;
BEGIN; CALL d1(); SELECT who() FROM dual; ROLLBACK TO b; SELECT who() FROM dual; ROLLBACK TO a; SELECT who() FROM dual; CREATE TABLE mine (x int); SELECT tableowner FROM pg_tables WHERE tablename = 'mine'; ROLLBACK;
SELECT who() FROM dual;
-- error caught by a handler, ROLLBACK TO by the client
BEGIN;
BEGIN BEGIN d1f; EXCEPTION WHEN zero_divide THEN RAISE NOTICE '%', who(); END; RAISE NOTICE '%', who(); END;
/
SELECT who() FROM dual; ROLLBACK TO a; SELECT who() FROM dual; SELECT 1/0; ROLLBACK TO a; SELECT who() FROM dual; COMMIT; SELECT who() FROM dual;
BEGIN; CALL d1(); SELECT 1/0; ROLLBACK TO b; SELECT who() FROM dual; SELECT 1/0; ROLLBACK; SELECT who() FROM dual;
-- in the block
BEGIN d1; RAISE NOTICE '%', who(); ROLLBACK TO b; RAISE NOTICE '%', who(); BEGIN d1f; EXCEPTION WHEN zero_divide THEN ROLLBACK TO b; RAISE NOTICE '%', who(); END; ROLLBACK TO a; RAISE NOTICE '%', who(); END;
/
RESET SESSION AUTHORIZATION;
-- SET ROLE: after ROLLBACK TO the role of the time of the savepoint
BEGIN; SET ROLE regress_svo_cli; CALL d1(); SELECT who() FROM dual; SET ROLE regress_svo2; SELECT who() FROM dual; ROLLBACK TO a; SELECT who() FROM dual; RESET ROLE; SELECT who() FROM dual; ROLLBACK;
SELECT who() FROM dual;
-- SET LOCAL and settings
BEGIN; SET LOCAL work_mem = '5MB'; CALL d1(); SET LOCAL work_mem = '6MB'; ROLLBACK TO b; SHOW work_mem; ROLLBACK TO a; SHOW work_mem; COMMIT; SHOW work_mem;
-- no savepoint
BEGIN EXECUTE IMMEDIATE 'SET ROLE regress_svo1'; RAISE NOTICE '%', who(); INSERT INTO t VALUES (1/0); EXCEPTION WHEN zero_divide THEN RAISE NOTICE '%', who(); END;
/
SELECT who() FROM dual; RESET ROLE;
-- savepoint first
BEGIN SAVEPOINT a; EXECUTE IMMEDIATE 'SET ROLE regress_svo1'; RAISE NOTICE '%', who(); INSERT INTO t VALUES (1/0); EXCEPTION WHEN zero_divide THEN RAISE NOTICE '%', who(); ROLLBACK TO a;  RAISE NOTICE '%', who(); END;
/
SELECT who() FROM dual; RESET ROLE;
-- savepoint and outer block
CREATE PROCEDURE inv AUTHID CURRENT_USER IS BEGIN SAVEPOINT b; INSERT INTO t VALUES (1/0); END;
/
CREATE PROCEDURE def IS BEGIN SAVEPOINT b; INSERT INTO t VALUES (1/0); END;
/
BEGIN SAVEPOINT a; BEGIN EXECUTE IMMEDIATE 'SET ROLE regress_svo1'; inv; EXCEPTION WHEN zero_divide THEN RAISE NOTICE '%', who(); END;  RAISE NOTICE '%', who(); ROLLBACK TO a;  RAISE NOTICE '%', who(); END;
/
SELECT who() FROM dual; RESET ROLE;
BEGIN SAVEPOINT a; BEGIN EXECUTE IMMEDIATE 'SET ROLE regress_svo1'; def; EXCEPTION WHEN zero_divide THEN RAISE NOTICE '%', who(); END;  RAISE NOTICE '%', who(); ROLLBACK TO a;  RAISE NOTICE '%', who(); END;
/
SELECT who() FROM dual; RESET ROLE;
CREATE TABLE tt (a int); GRANT ALL ON tt TO PUBLIC;
SET ROLE regress_svo1;
CREATE PROCEDURE n_d1 IS BEGIN SAVEPOINT x; INSERT INTO t VALUES (1/0); END;
/
CREATE PROCEDURE i_fail AUTHID CURRENT_USER IS BEGIN SAVEPOINT i; INSERT INTO t VALUES (1/0); END;
/
CREATE PROCEDURE n_d_ok IS BEGIN SAVEPOINT ok; INSERT INTO t VALUES (1); END;
/
SET ROLE regress_svo2;
CREATE PROCEDURE n_d2(what int) IS BEGIN SAVEPOINT y; RAISE NOTICE 'n_d2 %', who(); IF what = 1 THEN n_d1; ELSIF what = 2 THEN i_fail; ELSE n_d_ok; i_fail; END IF; END;
/
CREATE PROCEDURE n_d2h(what int) IS BEGIN SAVEPOINT y; IF what = 1 THEN n_d1; ELSIF what = 2 THEN i_fail; ELSE n_d_ok; i_fail; END IF; EXCEPTION WHEN zero_divide THEN RAISE NOTICE 'n_d2h handler %', who(); ROLLBACK TO y; RAISE NOTICE 'n_d2h back %', who(); RAISE; END;
/
CREATE PROCEDURE n_d2c(what int) IS BEGIN n_d2h(what); END;
/
ALTER PROCEDURE n_d2c SET work_mem = '5MB';
CREATE PROCEDURE i2(what int) AUTHID CURRENT_USER IS BEGIN SAVEPOINT i2; n_d2h(what); END;
/
CREATE PROCEDURE au(what int) IS PRAGMA AUTONOMOUS_TRANSACTION; BEGIN BEGIN n_d2(what); EXCEPTION WHEN zero_divide THEN RAISE NOTICE 'au handler %', who(); END; SAVEPOINT z; n_d2(what); COMMIT; END;
/
CREATE PROCEDURE au_i AUTHID CURRENT_USER IS PRAGMA AUTONOMOUS_TRANSACTION; BEGIN SAVEPOINT z; BEGIN n_d2(1); EXCEPTION WHEN zero_divide THEN RAISE NOTICE 'au_i handler %', who(); END; ROLLBACK TO z; RAISE NOTICE 'au_i %', who(); ROLLBACK; END;
/
RESET ROLE;
CREATE OR REPLACE TRIGGER trg BEFORE INSERT ON tt FOR EACH ROW BEGIN IF :NEW.a = 1 THEN INSERT INTO t VALUES (1/0); END IF; RAISE NOTICE 'trigger %', who(); END;
/
SET client_min_messages = error;	-- in no fixed order
GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA svo TO PUBLIC; GRANT EXECUTE ON ALL PROCEDURES IN SCHEMA svo TO PUBLIC;
RESET client_min_messages;
CREATE PROCEDURE tst(p varchar2) AUTHID CURRENT_USER IS BEGIN
  FOR i IN 1..3 LOOP
    SAVEPOINT s;
    BEGIN IF p = 'n_d2' THEN n_d2(i); ELSIF p = 'n_d2h' THEN n_d2h(i); ELSIF p = 'n_d2c' THEN n_d2c(i); ELSIF p = 'i2' THEN i2(i); ELSIF p = 'au' THEN au(i); ELSIF p = 'au_i' THEN au_i; ELSE INSERT INTO tt VALUES (2); INSERT INTO tt VALUES (1); END IF; EXCEPTION WHEN zero_divide THEN RAISE NOTICE '% %: handler %', p, i, who(); END;
    RAISE NOTICE '% %: after %', p, i, who();
    ROLLBACK TO s; RAISE NOTICE '% %: back %', p, i, who();
    BEGIN ROLLBACK TO x; RAISE NOTICE 'x'; EXCEPTION WHEN OTHERS THEN NULL; END;
  END LOOP; END;
/
SET client_min_messages = error;	-- in no fixed order
GRANT EXECUTE ON ALL PROCEDURES IN SCHEMA svo TO PUBLIC;
RESET client_min_messages;
SET SESSION AUTHORIZATION regress_svo_cli;
BEGIN; CALL tst('n_d2'); CALL tst('n_d2h'); CALL tst('n_d2c'); CALL tst('i2'); CALL tst('au'); CALL tst('au_i'); CALL tst('trg'); SELECT who() FROM dual; ROLLBACK TO s; SELECT who() FROM dual; COMMIT; SELECT who() FROM dual;
-- with a role
SET ROLE regress_svo_r;
BEGIN; CALL tst('n_d2'); SET LOCAL ROLE regress_svo_cli; CALL tst('i2'); CALL tst('au_i'); CALL n_d_ok(); SELECT who() FROM dual; ROLLBACK TO ok; SELECT who() FROM dual; CALL n_d2(1); ROLLBACK TO ok; SELECT who() FROM dual; COMMIT; SELECT who() FROM dual;
-- without a transaction block
CALL tst('n_d2'); CALL tst('trg'); SELECT who() FROM dual; CALL n_d2(3); SELECT who() FROM dual;
BEGIN SAVEPOINT a; BEGIN n_d2(3); EXCEPTION WHEN zero_divide THEN COMMIT; RAISE NOTICE '%', who(); END; BEGIN n_d2(1); EXCEPTION WHEN zero_divide THEN ROLLBACK; RAISE NOTICE '%', who(); INSERT INTO t VALUES (3); END; n_d_ok; COMMIT; RAISE NOTICE '%', who(); END;
/
SELECT who() FROM dual;
RESET ROLE; RESET SESSION AUTHORIZATION;
-- a cursor that is open during several of them
DECLARE c SYS_REFCURSOR; v int; n int := 0;
BEGIN
  SAVEPOINT a; SAVEPOINT s; OPEN c FOR SELECT g FROM generate_series(1, 9) g; FETCH c INTO v;
  back_s; FETCH c INTO v; back_a; FETCH c INTO v; RAISE NOTICE '%', v;
  BEGIN SAVEPOINT s; RAISE zero_divide; EXCEPTION WHEN zero_divide THEN ROLLBACK TO s; back_a; END;
  FETCH c INTO v; RAISE NOTICE '%', v; CLOSE c;
  BEGIN SAVEPOINT s; OPEN c FOR SELECT g FROM generate_series(1, 9) g; back_s; RAISE zero_divide; EXCEPTION WHEN zero_divide THEN ROLLBACK TO a; END;
  FETCH c INTO v; RAISE NOTICE '%', v; CLOSE c;
  FOR r IN (SELECT g FROM generate_series(1, 9) g) LOOP
    BEGIN n := n + 1; SAVEPOINT s; back_s; RAISE zero_divide; EXCEPTION WHEN zero_divide THEN ROLLBACK TO s; back_a; END;
  END LOOP;
  RAISE NOTICE '%', n;
END;
/
-- a procedure ends the transaction and sets a savepoint, and its caller goes on in the new transaction
TRUNCATE t;
CREATE PROCEDURE show(s text) AUTHID CURRENT_USER IS r text; BEGIN SELECT string_agg(a::text, ',' ORDER BY a) INTO r FROM t; RAISE NOTICE '%: %', s, r; END;
/
CREATE PROCEDURE com_s(n int) AUTHID CURRENT_USER IS BEGIN COMMIT; INSERT INTO t VALUES (n); SAVEPOINT s; INSERT INTO t VALUES (n + 1); END;
/
CREATE PROCEDURE rol_s(n int) AUTHID CURRENT_USER IS BEGIN ROLLBACK; INSERT INTO t VALUES (n); SAVEPOINT s; INSERT INTO t VALUES (n + 1); SAVEPOINT s2; INSERT INTO t VALUES (n + 2); END;
/
CREATE PROCEDURE com_s2(n int) AUTHID CURRENT_USER IS v int := n; BEGIN com_s(v); v := v + 2; INSERT INTO t VALUES (v); END;
/
CREATE PROCEDURE com_s3(n int) AUTHID CURRENT_USER IS v int := n; BEGIN com_s2(v); v := v + 3; INSERT INTO t VALUES (v); END;
/
CREATE PROCEDURE com_sh(n int) AUTHID CURRENT_USER IS v int := n; BEGIN BEGIN com_s(v); v := v + 2; RAISE zero_divide; EXCEPTION WHEN zero_divide THEN INSERT INTO t VALUES (v); END; END;
/
CREATE PACKAGE com_pk AUTHID CURRENT_USER IS g int := 0; PROCEDURE p(n int); PROCEDURE q(n int); END;
/
CREATE PACKAGE BODY com_pk IS
  PROCEDURE p(n int) IS BEGIN g := g + 1; com_s(n + g); END;
  PROCEDURE q(n int) IS BEGIN p(n); g := g + 1; ROLLBACK TO s; INSERT INTO t VALUES (n + 50 + g); END;
END;
/
CREATE PROCEDURE com_au(n int) AUTHID CURRENT_USER IS PRAGMA AUTONOMOUS_TRANSACTION; v int := n; BEGIN com_s2(v); v := v + 5; ROLLBACK TO s; INSERT INTO t VALUES (v); v := v + 1; COMMIT; INSERT INTO t VALUES (v); ROLLBACK; END;
/
DECLARE
  v int := 1;
  PROCEDURE fin(s text) IS BEGIN show(s); ROLLBACK; show(s || ' rollback'); DELETE FROM t; COMMIT; END;
  PROCEDURE lo(n int) IS w int := n; BEGIN com_s(w); w := w + 3; ROLLBACK TO s; w := w + 1; INSERT INTO t VALUES (w); END;
BEGIN
  com_s(10); v := v + 1; ROLLBACK TO s; v := v + 1; INSERT INTO t VALUES (v); fin('commit');
  rol_s(10); v := v + 1; ROLLBACK TO s2; v := v + 1; ROLLBACK TO s; v := v + 1; INSERT INTO t VALUES (v); fin('rollback');
  com_s2(10); v := v + 1; ROLLBACK TO s; v := v + 1; INSERT INTO t VALUES (v); fin('two levels');
  com_s3(10); v := v + 1; ROLLBACK TO s; v := v + 1; INSERT INTO t VALUES (v); fin('three levels');
  com_sh(10); v := v + 1; ROLLBACK TO s; v := v + 1; INSERT INTO t VALUES (v); fin('handler inside');
  lo(10); v := v + 1; ROLLBACK TO s; v := v + 1; INSERT INTO t VALUES (v); fin('local');
  com_s(10); v := v + 1; com_s(20); v := v + 1; ROLLBACK TO s; com_s(30); ROLLBACK TO s; v := v + 1; INSERT INTO t VALUES (v); fin('several');
  FOR i IN 1 .. 3 LOOP com_s2(i * 10); v := v + i; ROLLBACK TO s; v := v + 1; END LOOP; INSERT INTO t VALUES (v); fin('loop');
  FOR r IN (SELECT g FROM generate_series(1, 120) g) LOOP com_s(r.g * 10); v := v + 1; ROLLBACK TO s; v := v + 1; IF r.g < 118 THEN ROLLBACK; END IF; END LOOP; INSERT INTO t VALUES (v); fin('cursor loop');
  v := 1;
  BEGIN com_s(10); v := v + 1; ROLLBACK TO s; v := v + 1; RAISE zero_divide; EXCEPTION WHEN zero_divide THEN v := v + 1; ROLLBACK TO s; INSERT INTO t VALUES (v); END; fin('handler');
  BEGIN BEGIN com_s3(10); ROLLBACK TO s; v := v + 1; lo(20); EXCEPTION WHEN no_data_found THEN NULL; END; v := v + 1; ROLLBACK TO s; v := 1 / (v - v); EXCEPTION WHEN zero_divide THEN v := v + 1; INSERT INTO t VALUES (v); END; fin('two handlers');
  com_pk.p(10); v := v + com_pk.g; ROLLBACK TO s; v := v + 1; com_pk.q(20); ROLLBACK TO s; INSERT INTO t VALUES (v); fin('package');
  INSERT INTO t VALUES (1); com_au(10); v := v + 1; show('autonomous'); com_s(20); ROLLBACK TO s; com_au(30); ROLLBACK TO s; v := v + 1; fin('autonomous');
  com_s(10); EXECUTE IMMEDIATE 'ROLLBACK TO s'; v := v + 1; EXECUTE IMMEDIATE 'COMMIT'; EXECUTE IMMEDIATE 'SAVEPOINT s'; com_s(20); EXECUTE IMMEDIATE 'ROLLBACK TO SAVEPOINT s'; v := v + 1; INSERT INTO t VALUES (v); fin('dynamic');
  com_s(10); v := v + 1; ROLLBACK TO s; v := v + 1; INSERT INTO t VALUES (v); v := 1 / (v - v);
END;
/
SELECT a FROM t;
-- from procedures that the client calls
CREATE PROCEDURE com_top(how int) AUTHID CURRENT_USER IS v int := how; BEGIN
  com_s2(10); v := v + 1; ROLLBACK TO s; v := v + 1; INSERT INTO t VALUES (v); IF how = 1 THEN v := 1 / (v - 3); END IF; com_s(20);
END;
/
CALL com_top(0); CALL com_top(1);
SELECT a FROM t ORDER BY a;
-- the whole block can be undone, too
SET plisql.statement_rollback = off;
DECLARE v int := 1; BEGIN
  com_s(40); v := v + 1; ROLLBACK TO s; v := v + 1; BEGIN INSERT INTO t VALUES (v); v := 1 / (v - v); EXCEPTION WHEN zero_divide THEN v := v + 1; INSERT INTO t VALUES (v); END;
  show('undone'); ROLLBACK TO s; v := v + 1; INSERT INTO t VALUES (v); show('undone');
END;
/
RESET plisql.statement_rollback;
-- a procedure sets a savepoint in nested blocks, and its name is used again after that
CREATE PROCEDURE nest_s(n int) AUTHID CURRENT_USER IS BEGIN
  INSERT INTO t VALUES (n); BEGIN INSERT INTO t VALUES (n + 1); BEGIN SAVEPOINT s; INSERT INTO t VALUES (n + 2); EXCEPTION WHEN no_data_found THEN NULL; END; EXCEPTION WHEN no_data_found THEN NULL; END;
END;
/
CREATE PROCEDURE again_s(n int) AUTHID CURRENT_USER IS BEGIN
  SAVEPOINT s; INSERT INTO t VALUES (n); BEGIN SAVEPOINT x; INSERT INTO t VALUES (n + 1); RAISE zero_divide; EXCEPTION WHEN zero_divide THEN show('again'); END;
END;
/
CREATE PROCEDURE back_ins(n int) AUTHID CURRENT_USER IS BEGIN INSERT INTO t VALUES (n); show('inside'); ROLLBACK TO s; INSERT INTO t VALUES (n + 1); END;
/
DECLARE
  PROCEDURE fin(s text) IS BEGIN show(s); ROLLBACK; show(s || ' rollback'); END;
BEGIN
  DELETE FROM t; COMMIT;
  nest_s(10); ROLLBACK TO s; show('nested'); ROLLBACK;
  nest_s(10); again_s(20); show('nested'); ROLLBACK TO s; fin('nested');
  nest_s(10); SAVEPOINT s; back_ins(20); ROLLBACK TO s; INSERT INTO t VALUES (30); back_ins(40); fin('back');
  FOR i IN 1 .. 3 LOOP nest_s(i * 10); END LOOP; show('loop'); ROLLBACK TO s; fin('loop');
  nest_s(10); COMMIT; nest_s(20); again_s(30); COMMIT; ROLLBACK; fin('commit'); DELETE FROM t; COMMIT;
END;
/
-- an error leaves a cursor loop that has rolled back to a savepoint of the client
CREATE PROCEDURE leave_loop IS BEGIN FOR r IN (SELECT g FROM generate_series(1, 30) g) LOOP ROLLBACK TO b; RAISE no_data_found; END LOOP; END;
/
BEGIN; SAVEPOINT b; CALL leave_loop(); ROLLBACK TO b; INSERT INTO t VALUES (1); COMMIT; SELECT a FROM t;
SET ivorysql.statement_rollback = on;
BEGIN; SAVEPOINT b; CALL leave_loop(); INSERT INTO t VALUES (2); COMMIT; SELECT a FROM t;
RESET ivorysql.statement_rollback;
SET client_min_messages = warning;
DROP SCHEMA svo CASCADE;
DROP ROLE regress_svo1, regress_svo2, regress_svo_cli, regress_svo_r;
RESET client_min_messages;
RESET search_path;
