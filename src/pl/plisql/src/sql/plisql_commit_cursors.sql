--
-- Cursors stay open when a routine ends the transaction, as in Oracle
--
CREATE SCHEMA cc;
SET search_path = cc;
CREATE TABLE t (a int PRIMARY KEY, b text);
INSERT INTO t SELECT g, repeat('x', 10) FROM generate_series(1, 60) g;
CREATE TABLE l (a int);
CREATE PROCEDURE say(s text) IS BEGIN RAISE NOTICE '%', s; END;
/
CREATE PACKAGE k IS CURSOR c IS SELECT a FROM t ORDER BY a; CURSOR u IS SELECT a FROM t ORDER BY a FOR UPDATE; v int; END;
/
CREATE PROCEDURE done(how int) IS BEGIN INSERT INTO l VALUES (how); IF how = 1 THEN COMMIT; ELSE ROLLBACK; END IF; END;
/
-- what is open, and where it has come from
CREATE VIEW open_cursors AS SELECT statement, is_holdable FROM pg_cursors WHERE statement NOT LIKE '%pg_cursors%';
-- 1 explicit cursors
DECLARE
  CURSOR c IS SELECT a FROM t ORDER BY a;
  CURSOR u(n int) IS SELECT a FROM t WHERE a > n ORDER BY a FOR UPDATE;
  v int;
  PROCEDURE st(s text) IS BEGIN
    say(s || ' ' || v || ' ' || u%ROWCOUNT || CASE WHEN u%FOUND THEN ' found' WHEN u%NOTFOUND THEN ' not found' ELSE ' null' END);
  END;
  PROCEDURE nxt(s text) IS BEGIN FETCH u INTO v; st(s); EXCEPTION WHEN OTHERS THEN st(s || ' ' || SQLERRM || ' ' || SQLCODE); END;
BEGIN
  OPEN c; FETCH c INTO v; COMMIT; FETCH c INTO v; say('commit ' || v || ' ' || c%ROWCOUNT);
  ROLLBACK; FETCH c INTO v; say('rollback ' || v || ' ' || c%ROWCOUNT);
  done(1); FETCH c INTO v; done(0); FETCH c INTO v; say('called ' || v || ' ' || c%ROWCOUNT);
  LOOP FETCH c INTO v; EXIT WHEN c%NOTFOUND; COMMIT; END LOOP; say('end ' || v || ' ' || c%ROWCOUNT);
  CLOSE c;
  -- the locks are gone
  OPEN u(0); FETCH u INTO v; st('before'); COMMIT; st('after'); nxt('fetch'); nxt('again');
  BEGIN UPDATE t SET b = '' WHERE CURRENT OF u; EXCEPTION WHEN OTHERS THEN say(regexp_replace(SQLERRM, 'portal [0-9]+', 'portal')); END;
  BEGIN OPEN u(5); EXCEPTION WHEN cursor_already_open THEN say('open'); END;
  CLOSE u; OPEN u(5); nxt('new'); ROLLBACK; nxt('rollback'); CLOSE u;
  OPEN u(6); COMMIT; nxt('first'); CLOSE u;
  OPEN u(100); nxt('none'); COMMIT; nxt('none'); CLOSE u;
END;
/
-- 2 loops
DECLARE
  n int := 0;
  CURSOR c IS SELECT a FROM t ORDER BY a;
  CURSOR u IS SELECT a FROM t ORDER BY a FOR UPDATE;
  PROCEDURE res(s text) IS BEGIN say(s || ' ' || n || ' ' || CASE WHEN SQLCODE <> 0 THEN SQLERRM END); n := 0; END;
  PROCEDURE fails IS BEGIN FOR r IN c LOOP COMMIT; RAISE no_data_found; END LOOP; END;
BEGIN
  FOR r IN (SELECT a FROM t ORDER BY a) LOOP n := n + 1; COMMIT; END LOOP; res('commit');
  FOR r IN c LOOP n := n + 1; IF MOD(r.a, 7) = 0 THEN done(MOD(r.a, 2)); END IF; END LOOP; res('sometimes');
  BEGIN FOR r IN u LOOP n := n + 1; COMMIT; END LOOP; EXCEPTION WHEN OTHERS THEN res('locked'); END;
  BEGIN FOR r IN (SELECT a FROM t WHERE a < 4 FOR UPDATE) LOOP n := n + 1; IF n = 3 THEN ROLLBACK; END IF; END LOOP; EXCEPTION WHEN OTHERS THEN res('locked, last row'); END;
  BEGIN FOR r IN u LOOP UPDATE t SET b = 'y' WHERE CURRENT OF u; n := n + 1; EXIT WHEN n = 2; END LOOP; COMMIT; res('exit'); END;
  -- a loop that was left by an error has closed its cursor
  FOR r IN (SELECT a FROM t WHERE a < 4 ORDER BY a) LOOP
    BEGIN FOR q IN c LOOP n := n + 1; COMMIT; RAISE no_data_found; END LOOP; EXCEPTION WHEN no_data_found THEN NULL; END;
    BEGIN fails; EXCEPTION WHEN no_data_found THEN NULL; END;
    BEGIN FOR q IN u LOOP n := n + 1; COMMIT; END LOOP; EXCEPTION WHEN OTHERS THEN NULL; END;
    OPEN c; CLOSE c; OPEN u; CLOSE u;
  END LOOP;
  res('errors');
END;
/
SELECT count(*) FROM t WHERE b = 'y';
-- 3 cursor variables, also in records and in parameters
DECLARE
  TYPE rec IS RECORD (n int, c sys_refcursor);
  c sys_refcursor; d sys_refcursor; r rec; v int;
  PROCEDURE use(p sys_refcursor) IS BEGIN COMMIT; FETCH p INTO v; ROLLBACK; FETCH p INTO v; END;
  PROCEDURE make(p OUT sys_refcursor) IS BEGIN OPEN p FOR 'select a from t where a > :1 order by a' USING 20; FETCH p INTO v; COMMIT; END;
  PROCEDURE forget IS x sys_refcursor; BEGIN OPEN x FOR SELECT 'forgotten' FROM t; END;
BEGIN
  OPEN c FOR SELECT a FROM t ORDER BY a; d := c; FETCH c INTO v; COMMIT; FETCH d INTO v; say('copy ' || v); use(d); say('parameter ' || v);
  CLOSE c; c := NULL; d := NULL; OPEN c FOR SELECT a + 100 FROM t ORDER BY a; r.c := c; c := NULL; COMMIT; d := r.c; FETCH d INTO v; say('record ' || v); CLOSE d;
  make(c); FETCH c INTO v; say('out ' || v); CLOSE c;
  OPEN c FOR SELECT a FROM t FOR UPDATE; COMMIT;
  BEGIN FETCH c INTO v; EXCEPTION WHEN OTHERS THEN say(SQLERRM); END; CLOSE c;
  -- nobody can use this one after the routine, so it isn't kept
  forget; SELECT count(*) INTO v FROM open_cursors WHERE statement LIKE '%forgotten%'; say('open ' || v);
  COMMIT; SELECT count(*) INTO v FROM open_cursors WHERE statement LIKE '%forgotten%'; say('open ' || v);
END;
/
-- opening a variable again
DECLARE c sys_refcursor; d sys_refcursor; v int;
BEGIN
  OPEN c FOR SELECT a FROM t ORDER BY a; d := c; FETCH c INTO v;
  OPEN c FOR SELECT a + 1000 FROM t ORDER BY a; FETCH c INTO v; say(v); FETCH d INTO v; say(v);
  COMMIT; OPEN c FOR 'select 5'; FETCH d INTO v; say(v); CLOSE c;
  BEGIN FETCH d INTO v; EXCEPTION WHEN invalid_cursor THEN say(SQLCODE); END;
  FOR r IN (SELECT 1 FROM dual) LOOP NULL; END LOOP;
END;
/
-- ORA-01001 if there is no cursor
DECLARE c sys_refcursor; CURSOR e IS SELECT a FROM t; v int;
BEGIN
  BEGIN FETCH c INTO v; EXCEPTION WHEN invalid_cursor THEN say(SQLERRM); END;
  BEGIN CLOSE c; EXCEPTION WHEN invalid_cursor THEN say(SQLERRM); END;
  BEGIN FETCH e INTO v; EXCEPTION WHEN invalid_cursor THEN say(SQLERRM); END;
  BEGIN CLOSE e; EXCEPTION WHEN invalid_cursor THEN say(SQLERRM); END;
END;
/
-- 4 cursors of a package belong to the session
BEGIN OPEN k.c; FETCH k.c INTO k.v; ROLLBACK; FETCH k.c INTO k.v; say(k.v); OPEN k.u; FETCH k.u INTO k.v; END;
/
BEGIN FETCH k.c INTO k.v; say(k.v); COMMIT; FETCH k.c INTO k.v; say(k.v); CLOSE k.c; END;
/
BEGIN say(k.u%ROWCOUNT); FETCH k.u INTO k.v; END;
/
BEGIN CLOSE k.u; OPEN k.u; FETCH k.u INTO k.v; say(k.v); COMMIT; FETCH k.u INTO k.v; EXCEPTION WHEN OTHERS THEN say(SQLERRM); CLOSE k.u; END;
/
-- the client sees the same error
BEGIN;
BEGIN OPEN k.u; END;
/
COMMIT;
SELECT name AS cur FROM pg_cursors WHERE statement LIKE '%FOR UPDATE%' \gset
FETCH :"cur";
MOVE :"cur";
BEGIN CLOSE k.u; END;
/
SELECT * FROM open_cursors;
-- 5 ROLLBACK TO a savepoint before a cursor FOR UPDATE
DECLARE CURSOR u IS SELECT a FROM t ORDER BY a FOR UPDATE; v int;
  PROCEDURE nxt(s text) IS BEGIN FETCH u INTO v; say(s || ' ' || v); EXCEPTION WHEN OTHERS THEN say(s || ' ' || SQLERRM); END;
BEGIN
  SAVEPOINT s; OPEN u; FETCH u INTO v; ROLLBACK TO s; nxt('opened after it'); say(CASE WHEN u%ISOPEN THEN 'open' END); ROLLBACK TO s; CLOSE u;
  OPEN u; FETCH u INTO v; SAVEPOINT s; FETCH u INTO v; ROLLBACK TO s; nxt('opened before it'); CLOSE u;
  ROLLBACK;
END;
/
-- 6 COMMIT fails, the cursor is still there
CREATE TABLE d (a int UNIQUE DEFERRABLE INITIALLY DEFERRED);
DECLARE CURSOR c IS SELECT a FROM t ORDER BY a; v int;
BEGIN
  OPEN c; FETCH c INTO v;
  BEGIN INSERT INTO d VALUES (1); INSERT INTO d VALUES (1); COMMIT; EXCEPTION WHEN dup_val_on_index THEN say(SQLCODE); END;
  FETCH c INTO v; say(v); COMMIT; FETCH c INTO v; say(v); CLOSE c;
END;
/
-- 7 autonomous routines
CREATE FUNCTION af(how int) RETURN sys_refcursor IS PRAGMA AUTONOMOUS_TRANSACTION; c sys_refcursor;
BEGIN
  IF how = 1 THEN OPEN c FOR SELECT a FROM t ORDER BY a;
  ELSIF how = 2 THEN OPEN c FOR SELECT a FROM t ORDER BY a FOR UPDATE; COMMIT;
  ELSE INSERT INTO t VALUES (how, 'new'); OPEN c FOR SELECT a FROM t WHERE a > 59 ORDER BY a; COMMIT; END IF;
  RETURN c;
END;
/
CREATE PROCEDURE ao(n int, c OUT sys_refcursor) IS PRAGMA AUTONOMOUS_TRANSACTION; x sys_refcursor;
BEGIN OPEN c FOR SELECT a FROM t WHERE a > n ORDER BY a; OPEN x FOR SELECT 'forgotten' FROM dual; COMMIT; END;
/
CREATE PROCEDURE ai(c sys_refcursor, how int) IS PRAGMA AUTONOMOUS_TRANSACTION; v int;
  PROCEDURE nested(d sys_refcursor) IS PRAGMA AUTONOMOUS_TRANSACTION; BEGIN FETCH d INTO v; COMMIT; END;
BEGIN
  FETCH c INTO v; say('in ' || v); nested(c); say('nested ' || v);
  IF how = 1 THEN COMMIT; ELSIF how = 2 THEN ROLLBACK; ELSIF how = 3 THEN CLOSE c; ELSE RAISE no_data_found; END IF;
END;
/
CREATE PROCEDURE ak IS PRAGMA AUTONOMOUS_TRANSACTION; BEGIN OPEN k.c; FETCH k.c INTO k.v; END;
/
DECLARE c sys_refcursor; v int;
  PROCEDURE nxt(s text) IS BEGIN FETCH c INTO v; say(s || ' ' || v); EXCEPTION WHEN OTHERS THEN say(s || ' ' || regexp_replace(SQLERRM, 'portal [0-9]+', 'portal')); END;
BEGIN
  c := af(1); nxt('1'); nxt('1'); COMMIT; nxt('1'); CLOSE c;
  c := af(2); nxt('2'); CLOSE c;
  c := af(100); nxt('3'); nxt('3'); CLOSE c;
  ao(30, c); nxt('out'); CLOSE c;
  FOR i IN 1 .. 4 LOOP
    OPEN c FOR SELECT a FROM t ORDER BY a; FETCH c INTO v;
    BEGIN ai(c, i); EXCEPTION WHEN no_data_found THEN say('error'); END;
    nxt('passed ' || i); COMMIT; nxt('passed ' || i);
  END LOOP;
  CLOSE c;
  ak; FETCH k.c INTO k.v; say('package ' || k.v); ROLLBACK; FETCH k.c INTO k.v; say('package ' || k.v); CLOSE k.c;
  SELECT count(*) INTO v FROM open_cursors WHERE statement LIKE '%forgotten%'; say('open ' || v);
END;
/
-- the name of a cursor that is open
CREATE FUNCTION an RETURN sys_refcursor IS PRAGMA AUTONOMOUS_TRANSACTION; c sys_refcursor := 'cc_name'; BEGIN OPEN c FOR SELECT 1 FROM dual; RETURN c; END;
/
DECLARE c sys_refcursor := 'cc_name'; d sys_refcursor; v int;
BEGIN
  OPEN c FOR SELECT 7 FROM dual;
  BEGIN d := an; EXCEPTION WHEN OTHERS THEN say(SQLERRM); END;
  FETCH c INTO v; say(v); CLOSE c;
  d := an; FETCH d INTO v; say(d || ' ' || v);
END;
/
SELECT * FROM open_cursors;
-- 8 the rest of the rows goes to a file if there are many, and is read at COMMIT
CREATE TABLE big AS SELECT g AS a, repeat(md5(g::text), 10) AS b FROM generate_series(1, 5000) g;
CREATE GLOBAL TEMPORARY TABLE gt (a int) ON COMMIT DELETE ROWS;
SET work_mem = '64kB';
DECLARE CURSOR c IS SELECT a, b FROM big ORDER BY a; r c%ROWTYPE; n int := 0; len int := 0; files int;
BEGIN
  OPEN c; FETCH c INTO r; COMMIT;
  SELECT count(*) INTO files FROM pg_ls_tmpdir(); say('files ' || files);
  LOOP FETCH c INTO r; EXIT WHEN c%NOTFOUND; n := n + 1; len := len + length(r.b); IF MOD(n, 1000) = 0 THEN COMMIT; END IF; END LOOP;
  CLOSE c; SELECT count(*) INTO files FROM pg_ls_tmpdir(); say(n || ' ' || len || ' files ' || files);
END;
/
RESET work_mem;
DECLARE CURSOR c IS SELECT a FROM gt ORDER BY a; v int; n int;
BEGIN
  INSERT INTO gt SELECT generate_series(1, 5);
  OPEN c; FETCH c INTO v; COMMIT; FETCH c INTO v; SELECT count(*) INTO n FROM gt; say(v || ', rows in the table ' || n);
END;
/
-- so an error in the query can make COMMIT fail
DECLARE CURSOR c IS SELECT 10 / (5 - a) FROM big WHERE a < 10; v int;
BEGIN
  INSERT INTO l VALUES (500); OPEN c; FETCH c INTO v;
  BEGIN COMMIT; EXCEPTION WHEN zero_divide THEN say(SQLERRM); END;
  SELECT count(*) INTO v FROM l WHERE a = 500; say('inserted ' || v);
  BEGIN FETCH c INTO v; EXCEPTION WHEN invalid_cursor THEN say(SQLCODE); END;
  v := 0;
  BEGIN FOR r IN (SELECT 10 / (5 - a) FROM big WHERE a < 10) LOOP v := v + 1; COMMIT; END LOOP; EXCEPTION WHEN zero_divide THEN say('loop ' || v); END;
  OPEN c; FETCH c INTO v; CLOSE c; say(v);
END;
/
-- 9 the client gets a cursor after COMMIT
CREATE PROCEDURE to_client(c OUT sys_refcursor, how int) IS
BEGIN
  c := 'res';
  IF how = 1 THEN OPEN c FOR SELECT a FROM t WHERE a < 4 ORDER BY a FOR UPDATE; ELSE OPEN c FOR SELECT a FROM t WHERE a < 4 ORDER BY a; END IF;
  COMMIT;
END;
/
\startpipeline
CALL to_client(NULL, 0) \bind \sendpipeline
FETCH 2 res \bind \sendpipeline
FETCH ALL res \bind \sendpipeline
\endpipeline
\startpipeline
CALL to_client(NULL, 1) \bind \sendpipeline
FETCH ALL res \bind \sendpipeline
\endpipeline
SELECT * FROM open_cursors;
-- it stays open until the client closes it, also in other transactions
CREATE PROCEDURE to_client2(how int, c IN OUT sys_refcursor, d OUT sys_refcursor, e sys_refcursor) IS
  v int; x sys_refcursor; PROCEDURE p IS BEGIN COMMIT; END;
BEGIN
  c := 'res'; d := 'res2'; x := 'other'; OPEN x FOR SELECT 0;
  IF how <> 3 THEN p; END IF;
  OPEN c FOR SELECT a FROM t WHERE a < 6 ORDER BY a; FETCH c INTO v;
  OPEN d FOR SELECT a FROM t WHERE a < 3 ORDER BY a FOR UPDATE;
END;
/
CALL to_client(NULL, 0);
FETCH 1 res;
BEGIN; INSERT INTO t VALUES (0, ''); FETCH 1 res; ROLLBACK;
CALL to_client(NULL, 0);
SELECT * FROM open_cursors;
FETCH 2 res; CLOSE res; FETCH 1 res;
CALL to_client2(0, NULL, NULL, NULL);
SELECT * FROM open_cursors;
FETCH ALL res; FETCH ALL res2; CLOSE res2; CLOSE res;
-- the client has begun a transaction block
BEGIN; CALL to_client2(0, NULL, NULL, NULL); FETCH 1 res; CALL to_client2(0, NULL, NULL, NULL); ROLLBACK;
BEGIN; CALL to_client(NULL, 0); SAVEPOINT s; FETCH 1 res; ROLLBACK TO s; COMMIT; FETCH 1 res; CLOSE res;
BEGIN; CALL to_client2(0, NULL, NULL, NULL); FETCH 1 res; COMMIT; SELECT * FROM open_cursors;
FETCH 1 res; FETCH 1 res2; BEGIN; BEGIN ROLLBACK; COMMIT; END;
/
FETCH 1 res; CLOSE res; CLOSE res2; ROLLBACK;
BEGIN; CALL to_client2(0, NULL, NULL, NULL); ROLLBACK; FETCH 1 res;
-- but not without a COMMIT, when the client can use a transaction block
CALL to_client2(3, NULL, NULL, NULL); FETCH ALL res;
BEGIN; CALL to_client2(3, NULL, NULL, NULL); FETCH ALL res; FETCH ALL res2; COMMIT; FETCH ALL res;
SELECT * FROM open_cursors;
-- 10 the query keeps the rights of the user who has opened it
CREATE ROLE regress_cc_user;
GRANT USAGE ON SCHEMA cc TO regress_cc_user;
CREATE FUNCTION who RETURN text IS BEGIN RETURN current_user; END;
/
ALTER FUNCTION who() SECURITY INVOKER;
CREATE PROCEDURE run_commit(c sys_refcursor) AUTHID DEFINER IS v text; BEGIN COMMIT; FETCH c INTO v; say(v); CLOSE c; END;
/
SET ROLE regress_cc_user;
DECLARE c sys_refcursor; BEGIN OPEN c FOR SELECT who() FROM dual; run_commit(c); END;
/
RESET ROLE;
SET client_min_messages = warning;
DROP SCHEMA cc CASCADE;
DROP ROLE regress_cc_user;
RESET client_min_messages;
RESET search_path;
