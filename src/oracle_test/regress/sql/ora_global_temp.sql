--
-- GLOBAL TEMPORARY tables: the definition is permanent and shared, the rows
-- belong to the session.
--
SET client_min_messages = warning;
DROP TABLE IF EXISTS gt_del, gt_keep;
RESET client_min_messages;

-- DELETE ROWS is the default
CREATE GLOBAL TEMPORARY TABLE gt_del (id int PRIMARY KEY, v varchar2(4000), c clob);
CREATE GLOBAL TEMPORARY TABLE gt_keep (id int, v varchar2(20)) ON COMMIT PRESERVE ROWS;
CREATE INDEX gt_keep_id ON gt_keep (id);
CREATE GLOBAL TEMPORARY TABLE gt_opt (id int) ON COMMIT DELETE ROWS;
SELECT relname, relkind, relpersistence, relnamespace = 'public'::regnamespace AS public, reloptions
  FROM pg_class WHERE relname LIKE 'gt\_%' ESCAPE '\' ORDER BY relname COLLATE "C";
\d gt_del
\d gt_keep_id
-- the definition exists already, in every session
CREATE GLOBAL TEMPORARY TABLE IF NOT EXISTS gt_keep (id int);
CREATE GLOBAL TEMPORARY TABLE gt_keep (id int);
DROP TABLE gt_opt;

-- rows until the end of the transaction
START TRANSACTION;
INSERT INTO gt_del (id, v) SELECT i, 'v' || i FROM generate_series(1, 5) i;
SELECT v FROM gt_del WHERE id = 3;
SAVEPOINT a;
INSERT INTO gt_del VALUES (6, 'six', NULL);
TRUNCATE TABLE gt_del;
SELECT count(*) FROM gt_del;
INSERT INTO gt_del (id, v) VALUES (1, 'again');
SELECT id, v FROM gt_del;
ROLLBACK TO a;
SELECT count(*), max(id) FROM gt_del;
SET LOCAL enable_seqscan = off;
SELECT v FROM gt_del WHERE id = 5;
COMMIT;
SELECT count(*) FROM gt_del;
START TRANSACTION;
INSERT INTO gt_del (id) VALUES (1);
INSERT INTO gt_del (id) VALUES (1);
ROLLBACK;
INSERT INTO gt_del (id) VALUES (1);
SELECT count(*) FROM gt_del;

-- rows until the end of the session
INSERT INTO gt_keep VALUES (1, 'one'), (2, 'two');
SELECT * FROM gt_keep ORDER BY id;
START TRANSACTION;
INSERT INTO gt_keep VALUES (3, 'three');
ROLLBACK;
START TRANSACTION;
TRUNCATE TABLE gt_keep;
INSERT INTO gt_keep VALUES (9, 'nine');
SELECT * FROM gt_keep;
ROLLBACK;
SELECT * FROM gt_keep ORDER BY id;

-- Changes of the definition while the table is in use, also by this session
CREATE INDEX gt_keep_v ON gt_keep (v);
DROP INDEX gt_keep_id;
ALTER TABLE gt_keep ADD x int;
DROP TABLE gt_keep;
COMMENT ON TABLE gt_keep IS 'rows of the session';
TRUNCATE TABLE gt_keep;
CREATE INDEX gt_keep_v ON gt_keep (v);
ALTER TABLE gt_keep ADD x int DEFAULT 5;
ALTER TABLE gt_keep MODIFY v varchar2(30);
INSERT INTO gt_keep (id, v) VALUES (1, 'one');
SELECT * FROM gt_keep;

-- Maintenance
VACUUM gt_keep;
VACUUM FULL gt_keep;
ANALYZE gt_keep;
-- the number of rows is not for the others
SELECT relpages, reltuples, relfrozenxid, relminmxid FROM pg_class WHERE relname = 'gt_keep';
REINDEX TABLE gt_keep;
REINDEX TABLE CONCURRENTLY gt_keep;
REINDEX INDEX CONCURRENTLY gt_keep_id;
ALTER INDEX gt_keep_id REBUILD;
REPACK gt_keep;
CLUSTER gt_keep USING gt_keep_id;

-- Not supported, as in Oracle
TRUNCATE TABLE gt_keep;
ALTER TABLE gt_keep MOVE TABLESPACE pg_default;
ALTER TABLE gt_keep SET (global_temporary = delete);
ALTER TABLE gt_keep SET LOGGED;
CREATE GLOBAL TEMPORARY TABLE gt_part (i int) PARTITION BY LIST (i);
CREATE TABLE gt_perm (id int PRIMARY KEY);
CREATE GLOBAL TEMPORARY TABLE gt_fk (id int REFERENCES gt_perm);
CREATE TABLE gt_fk (id int REFERENCES gt_del);
CREATE TABLE gt_child () INHERITS (gt_keep);

-- Statistics come from the rows of some session: only the owner sees values
INSERT INTO gt_keep (id, v) SELECT i, CASE WHEN i < 90 THEN 'often' ELSE 'rare' || i END FROM generate_series(1, 100) i;
ANALYZE gt_keep;
SELECT attname, most_common_vals FROM pg_stats WHERE tablename = 'gt_keep' AND attname = 'v';
CREATE ROLE regress_gt_user;
GRANT SELECT, INSERT ON gt_keep TO regress_gt_user;
CREATE FUNCTION gt_leak(a text, b text) RETURN boolean IS
BEGIN RAISE NOTICE 'seen: %', a; RETURN true; END;
/
CREATE OPERATOR === (LEFTARG = text, RIGHTARG = text, FUNCTION = gt_leak, RESTRICT = eqsel);
EXPLAIN (COSTS OFF) SELECT * FROM gt_keep WHERE v::text === 'x';
SET ROLE regress_gt_user;
SELECT count(*) FROM pg_stats WHERE tablename = 'gt_keep';
EXPLAIN (COSTS OFF) SELECT * FROM gt_keep WHERE v::text === 'x';
-- somebody else learns nothing about the use of the table
CREATE INDEX gt_keep_other ON gt_keep (id);
DROP TABLE gt_keep;
ALTER TABLE gt_keep ADD (x number);
RESET ROLE;
DROP OPERATOR === (text, text);
DROP FUNCTION gt_leak;

-- Objects that refer to them
CREATE VIEW gt_view AS SELECT count(*) AS n FROM gt_keep;
SELECT * FROM gt_view;
CREATE MATERIALIZED VIEW gt_mat AS SELECT max(id) AS m FROM gt_keep;
CREATE TABLE gt_copy AS SELECT id FROM gt_keep WHERE id > 98;
CREATE GLOBAL TEMPORARY TABLE gt_ctas ON COMMIT PRESERVE ROWS AS SELECT id FROM gt_keep WHERE id > 98;
SELECT (SELECT m FROM gt_mat) AS m, (SELECT count(*) FROM gt_copy) AS copy, (SELECT count(*) FROM gt_ctas) AS ctas FROM dual;
CREATE PACKAGE gt_pkg IS
  PROCEDURE fill(n int);
  FUNCTION total RETURN int;
END;
/
CREATE PACKAGE BODY gt_pkg IS
  PROCEDURE fill(n int) IS r gt_del%ROWTYPE;
  BEGIN
    FOR i IN 1 .. n LOOP r.id := i; r.v := 'row ' || i; INSERT INTO gt_del VALUES r; END LOOP;
  END;
  FUNCTION total RETURN int IS n int;
  BEGIN SELECT count(*) INTO n FROM gt_del; RETURN n; END;
END;
/
-- COMMIT and ROLLBACK inside a block, with plans that are kept
SET plan_cache_mode = force_generic_plan;
DECLARE
  n int;
BEGIN
  FOR i IN 1 .. 4 LOOP
    gt_pkg.fill(i);
    n := gt_pkg.total();
    IF i = 3 THEN ROLLBACK; ELSE COMMIT; END IF;
    RAISE NOTICE '% rows, then %', n, gt_pkg.total();
  END LOOP;
  -- a statement that fails takes only its own rows back
  INSERT INTO gt_del (id) VALUES (1);
  BEGIN
    INSERT INTO gt_del (id) SELECT 2 - i FROM generate_series(0, 1) i;
  EXCEPTION WHEN DUP_VAL_ON_INDEX THEN NULL;
  END;
  RAISE NOTICE 'after the failed statement: %', gt_pkg.total();
  EXECUTE IMMEDIATE 'TRUNCATE TABLE gt_del';
  RAISE NOTICE 'after TRUNCATE: %', gt_pkg.total();
END;
/
RESET plan_cache_mode;

-- TOAST
START TRANSACTION;
INSERT INTO gt_del (id, c) SELECT 1, string_agg(md5(i::text), '') FROM generate_series(1, 1000) i;
SAVEPOINT a;
UPDATE gt_del SET c = c || 'x';
SELECT length(c) FROM gt_del;
ROLLBACK TO a;
SELECT length(c) FROM gt_del;
COMMIT;

-- Cursors and DISCARD
START TRANSACTION;
INSERT INTO gt_del (id) VALUES (1), (2);
DECLARE gt_cur CURSOR WITH HOLD FOR SELECT id FROM gt_del ORDER BY id;
COMMIT;
FETCH ALL FROM gt_cur;
CLOSE gt_cur;
SELECT count(*) FROM gt_keep;
DISCARD TEMP;
SELECT count(*) FROM gt_keep;

-- Parallel query leaves them to the leader
INSERT INTO gt_keep (id) SELECT i FROM generate_series(1, 1000) i;
SET parallel_setup_cost = 0; SET parallel_tuple_cost = 0; SET min_parallel_table_scan_size = 0;
EXPLAIN (COSTS OFF) SELECT count(*) FROM gt_keep;
RESET parallel_setup_cost; RESET parallel_tuple_cost; RESET min_parallel_table_scan_size;

-- Another session, in PostgreSQL mode: the option stands for the Oracle clause
\c -
SET ivorysql.compatible_mode TO pg;
SELECT count(*) FROM gt_keep;
INSERT INTO gt_keep (id) VALUES (1);
SELECT count(*) FROM gt_keep;
CREATE TABLE gt_pg (i int) WITH (global_temporary = preserve);
CREATE TEMP TABLE gt_wrong (i int) WITH (global_temporary = preserve);
CREATE TABLE gt_wrong (i int) WITH (global_temporary = maybe);
-- and here GLOBAL still means nothing
CREATE GLOBAL TEMPORARY TABLE gt_local (i int);
SELECT relname, relpersistence FROM pg_class WHERE relname IN ('gt_pg', 'gt_local') ORDER BY relname COLLATE "C";
SELECT table_name, table_type, commit_action FROM information_schema.tables
  WHERE table_name IN ('gt_pg', 'gt_del', 'gt_perm') ORDER BY table_name COLLATE "C";
RESET ivorysql.compatible_mode;

-- Dictionary views
SELECT table_name, temporary, duration, logging, tablespace_name, num_rows FROM user_tables
  WHERE table_name IN ('GT_DEL', 'GT_KEEP') ORDER BY table_name COLLATE "C";
SELECT index_name, temporary, duration, logging, tablespace_name FROM user_indexes
  WHERE table_name IN ('GT_DEL', 'GT_KEEP') ORDER BY index_name COLLATE "C";
SELECT object_name, object_type, temporary, data_object_id IS NULL AS no_file FROM user_objects
  WHERE object_name LIKE 'GT\_%' ESCAPE '\' AND object_type IN ('TABLE', 'INDEX') ORDER BY object_name COLLATE "C";

-- Clean up
DROP TABLE gt_pg, gt_ctas, gt_copy, gt_perm;
DROP MATERIALIZED VIEW gt_mat;
DROP VIEW gt_view;
DROP PACKAGE gt_pkg;
TRUNCATE TABLE gt_keep;
DROP TABLE gt_del, gt_keep;
DROP ROLE regress_gt_user;

-- An autonomous transaction has rows of its own in a table with ON COMMIT
-- DELETE ROWS
CREATE GLOBAL TEMPORARY TABLE gt_ad (id int PRIMARY KEY, c clob) ON COMMIT DELETE ROWS;
CREATE GLOBAL TEMPORARY TABLE gt_ap (id int PRIMARY KEY, c clob) ON COMMIT PRESERVE ROWS;
CREATE PROCEDURE gt_auto_d(x int) IS
  PRAGMA AUTONOMOUS_TRANSACTION;
  n1 int; n2 int; l int; n3 int;
BEGIN
  SELECT count(*) INTO n1 FROM gt_ad;
  INSERT INTO gt_ad VALUES (x, rpad('i', 9000, 'n'));
  SELECT count(*), max(length(c)) INTO n2, l FROM gt_ad;
  COMMIT;
  SELECT count(*) INTO n3 FROM gt_ad;
  RAISE NOTICE 'inner: % rows, then % with length %, after COMMIT %', n1, n2, l, n3;
END;
/
BEGIN
  INSERT INTO gt_ad VALUES (1, rpad('o', 8000, 'u')), (2, 'two');
  FOR r IN (SELECT id, length(c) AS l, substr(c, 1, 2) AS s FROM gt_ad ORDER BY id) LOOP
    gt_auto_d(r.id);
    RAISE NOTICE 'outer: % % %', r.id, r.l, r.s;
  END LOOP;
  INSERT INTO gt_ad VALUES (3, 'three');
  RAISE NOTICE 'outer: % rows', (SELECT count(*) FROM gt_ad);
  COMMIT;
  RAISE NOTICE 'outer: % rows after COMMIT', (SELECT count(*) FROM gt_ad);
END;
/
START TRANSACTION;
CALL gt_auto_d(1);
INSERT INTO gt_ad VALUES (1, 'a');
SAVEPOINT s;
TRUNCATE TABLE gt_ad;
CALL gt_auto_d(1);
INSERT INTO gt_ad VALUES (9, 'nine');
CALL gt_auto_d(2);
SELECT id FROM gt_ad;
ROLLBACK TO s;
SELECT id FROM gt_ad;
COMMIT;

-- With ON COMMIT PRESERVE ROWS, each of them sees what the other one has
-- committed
CREATE PROCEDURE gt_auto_p(x int, undo boolean DEFAULT false) IS
  PRAGMA AUTONOMOUS_TRANSACTION;
  n int;
BEGIN
  SELECT count(*) INTO n FROM gt_ap;
  RAISE NOTICE 'inner: % rows', n;
  INSERT INTO gt_ap VALUES (x, rpad('i', 9000, 'n'));
  IF undo THEN ROLLBACK; ELSE COMMIT; END IF;
END;
/
START TRANSACTION;
INSERT INTO gt_ap VALUES (1, rpad('o', 8000, 'u'));
CALL gt_auto_p(2);
SELECT id, length(c) FROM gt_ap ORDER BY id;
ROLLBACK;
SELECT id, length(c) FROM gt_ap ORDER BY id;
START TRANSACTION;
INSERT INTO gt_ap VALUES (1, 'a');
CALL gt_auto_p(3, true);
CALL gt_auto_p(4);
ROLLBACK;
SELECT id FROM gt_ap ORDER BY id;
TRUNCATE TABLE gt_ap;
START TRANSACTION;
CALL gt_auto_p(1);
ROLLBACK;
SELECT id FROM gt_ap ORDER BY id;
-- rows would get lost here
START TRANSACTION;
TRUNCATE TABLE gt_ap;
CALL gt_auto_p(2);
ROLLBACK;
SELECT id FROM gt_ap ORDER BY id;

-- DDL there while the caller uses the tables
CREATE PROCEDURE gt_auto_ddl(s varchar2) IS
  PRAGMA AUTONOMOUS_TRANSACTION;
BEGIN
  EXECUTE IMMEDIATE s;
  COMMIT;
  RAISE NOTICE 'done: %', s;
EXCEPTION WHEN OTHERS THEN
  ROLLBACK;
  RAISE NOTICE '%: %', s, SQLERRM;
END;
/
START TRANSACTION;
INSERT INTO gt_ad VALUES (1, 'a');
INSERT INTO gt_ap VALUES (8, 'a');
CALL gt_auto_ddl('TRUNCATE TABLE gt_ad');
CALL gt_auto_ddl('TRUNCATE TABLE gt_ap');
CALL gt_auto_ddl('CREATE INDEX gt_ad_c ON gt_ad (substr(c, 1, 10))');
CALL gt_auto_ddl('DROP TABLE gt_ap');
CALL gt_auto_ddl('ALTER TABLE gt_ad ADD x int');
SELECT id FROM gt_ad;
SELECT id FROM gt_ap ORDER BY id;
COMMIT;
CALL gt_auto_ddl('TRUNCATE TABLE gt_ap');
CALL gt_auto_ddl('ALTER TABLE gt_ap ADD x int');

-- Nested ones
CREATE PROCEDURE gt_nest(d int) IS
  PRAGMA AUTONOMOUS_TRANSACTION;
BEGIN
  INSERT INTO gt_ad (id) VALUES (d), (100 + d);
  INSERT INTO gt_ap (id) VALUES (d);
  IF d < 4 THEN gt_nest(d + 1); END IF;
  RAISE NOTICE 'level %: %, %', d,
    (SELECT string_agg(id::text, ' ' ORDER BY id) FROM gt_ad),
    (SELECT string_agg(id::text, ' ' ORDER BY id) FROM gt_ap);
  IF mod(d, 2) = 0 THEN COMMIT; ELSE ROLLBACK; END IF;
END;
/
START TRANSACTION;
INSERT INTO gt_ad (id) VALUES (0);
INSERT INTO gt_ap (id) VALUES (0);
CALL gt_nest(1);
SELECT id FROM gt_ad;
SELECT id FROM gt_ap ORDER BY id;
ROLLBACK;
SELECT id FROM gt_ap ORDER BY id;
TRUNCATE TABLE gt_ap;
DROP PROCEDURE gt_nest;
DROP PROCEDURE gt_auto_ddl;
DROP PROCEDURE gt_auto_p;
DROP PROCEDURE gt_auto_d;
DROP TABLE gt_ad, gt_ap;

-- ROWID: the rows have no stored number, but programs can use it in the session
CREATE GLOBAL TEMPORARY TABLE gt_rk (id int, v varchar2(20)) ON COMMIT PRESERVE ROWS;
CREATE GLOBAL TEMPORARY TABLE gt_rd (id int, v varchar2(20));
CREATE TABLE gt_rctas WITH (global_temporary = preserve) AS SELECT 1 AS id;
CREATE TABLE gt_rsrc (id int) WITH ROWID;
CREATE TABLE gt_rlike (LIKE gt_rsrc) WITH (global_temporary = preserve);
CREATE TABLE gt_rlike2 (LIKE gt_rsrc) WITH (global_temporary = preserve, rowid = true);
CREATE TABLE gt_rsaved (r varchar2(40));
SELECT relname, relhasrowid FROM pg_class WHERE relname LIKE 'gt\_r%' ESCAPE '\' AND relkind = 'r' ORDER BY relname COLLATE "C";
DECLARE
  r rowid;
  r2 rowid;
  n int;
BEGIN
  INSERT INTO gt_rk VALUES (1, 'a') RETURNING rowid INTO r;
  INSERT INTO gt_rk VALUES (2, 'b'), (3, 'c'), (3, 'c');
  SELECT id INTO n FROM gt_rk WHERE rowid = r;
  RAISE NOTICE 'found %', n;
  -- the old ROWID still leads to the row
  UPDATE gt_rk SET v = 'new' WHERE rowid = r RETURNING rowid INTO r2;
  UPDATE gt_rk SET v = v || '!' WHERE rowid = r;
  RAISE NOTICE 'updated %, %', SQL%ROWCOUNT, (SELECT v FROM gt_rk WHERE id = 1);
  DELETE FROM gt_rk WHERE rowid = r2;
  RAISE NOTICE 'deleted %', SQL%ROWCOUNT;
  DELETE FROM gt_rk a WHERE rowid > (SELECT min(rowid) FROM gt_rk b WHERE a.id = b.id);
  RAISE NOTICE 'duplicates %', SQL%ROWCOUNT;
  INSERT INTO gt_rd VALUES (1, 'a') RETURNING rowid INTO r;
  UPDATE gt_rd SET v = 'b' WHERE rowid = r;
  RAISE NOTICE 'updated %', SQL%ROWCOUNT;
END;
/
EXPLAIN (COSTS OFF) SELECT * FROM gt_rk WHERE rowid = (SELECT r FROM gt_rsaved);
MERGE INTO gt_rk t USING (SELECT rowid AS r, id FROM gt_rk) s ON (t.rowid = s.r) WHEN MATCHED THEN UPDATE SET v = 'm' || s.id;
SELECT id, v FROM gt_rk ORDER BY id;
-- one from before TRUNCATE, or of another session, never finds another row
INSERT INTO gt_rsaved SELECT rowid FROM gt_rk WHERE id = 2;
CREATE PROCEDURE gt_rfind IS
  r rowid;
  n int;
BEGIN
  SELECT r INTO r FROM gt_rsaved;
  SELECT id INTO n FROM gt_rk WHERE rowid = r;
  RAISE NOTICE 'found %', n;
EXCEPTION WHEN OTHERS THEN
  RAISE NOTICE '%', SQLERRM;
END;
/
CALL gt_rfind();
START TRANSACTION;
TRUNCATE TABLE gt_rk;
INSERT INTO gt_rk VALUES (7, 'x'), (8, 'x'), (9, 'x');
CALL gt_rfind();
ROLLBACK;
CALL gt_rfind();
\c -
INSERT INTO gt_rk VALUES (7, 'x'), (8, 'x'), (9, 'x');
CALL gt_rfind();
TRUNCATE TABLE gt_rk;
DROP PROCEDURE gt_rfind;
DROP TABLE gt_rk, gt_rd, gt_rctas, gt_rsrc, gt_rlike, gt_rlike2, gt_rsaved;

-- A procedure uses the tables first, and goes back to a savepoint of its caller
CREATE GLOBAL TEMPORARY TABLE gt_sd (id int PRIMARY KEY, c clob);
CREATE GLOBAL TEMPORARY TABLE gt_sk (id int PRIMARY KEY, c clob) ON COMMIT PRESERVE ROWS;
CREATE PROCEDURE gt_show(s varchar2) IS
BEGIN
  RAISE NOTICE '%: %, %', s,
    (SELECT string_agg(id || ' ' || length(c), ', ' ORDER BY id) FROM gt_sd),
    (SELECT string_agg(id || ' ' || length(c), ', ' ORDER BY id) FROM gt_sk);
END;
/
CREATE PROCEDURE gt_ins(n int) IS
BEGIN
  INSERT INTO gt_sd VALUES (n, rpad('x', 9000, 'y'));
  INSERT INTO gt_sk VALUES (n, rpad('x', 9000, 'y'));
END;
/
CREATE PROCEDURE gt_back(n int, trunc boolean DEFAULT false) IS
BEGIN
  IF trunc THEN EXECUTE IMMEDIATE 'TRUNCATE TABLE gt_sk'; END IF;
  gt_ins(n);
  ROLLBACK TO s;
  gt_ins(n + 1);
END;
/
BEGIN
  SAVEPOINT s;
  gt_back(1);
  gt_show('first use');
  COMMIT;
  gt_show('after commit');
  SAVEPOINT s;
  gt_back(3);
  gt_back(5);
  gt_show('again');
  ROLLBACK TO s;
  gt_show('undone');
  gt_back(7, true);
  gt_show('truncate is undone');
  COMMIT;
  gt_show('after commit');
  EXECUTE IMMEDIATE 'TRUNCATE TABLE gt_sk';
  SAVEPOINT s;
  gt_back(9, true);
  gt_show('truncated before and after');
  ROLLBACK;
  gt_show('after rollback');
END;
/
-- with savepoints of the client
START TRANSACTION;
SAVEPOINT s;
CALL gt_back(11);
SAVEPOINT s2;
CALL gt_back(13);
CALL gt_show('calls');
ROLLBACK TO s;
CALL gt_ins(15);
COMMIT;
CALL gt_show('after commit');
SET enable_seqscan = off;
SELECT id, length(c) FROM gt_sk WHERE id = 15;
RESET enable_seqscan;
TRUNCATE TABLE gt_sk;
-- nobody uses the table after the rollback, so its definition can change
CREATE PROCEDURE gt_ddl IS
BEGIN
  gt_ins(1);
  ROLLBACK TO s;
  EXECUTE IMMEDIATE 'ALTER TABLE gt_sk ADD x int';
  EXECUTE IMMEDIATE 'CREATE GLOBAL TEMPORARY TABLE gt_sn (id int) ON COMMIT PRESERVE ROWS';
  EXECUTE IMMEDIATE 'INSERT INTO gt_sn VALUES (1)';
  ROLLBACK TO s;
  EXECUTE IMMEDIATE 'CREATE GLOBAL TEMPORARY TABLE gt_sn (id int, x int) ON COMMIT PRESERVE ROWS';
  EXECUTE IMMEDIATE 'INSERT INTO gt_sn VALUES (2, 3)';
END;
/
BEGIN SAVEPOINT s; gt_ddl; COMMIT; END;
/
SELECT * FROM gt_sn;
SELECT * FROM gt_sk;
TRUNCATE TABLE gt_sn;
DROP PROCEDURE gt_ddl;
DROP PROCEDURE gt_back;
DROP PROCEDURE gt_ins;
DROP PROCEDURE gt_show;
DROP TABLE gt_sd, gt_sk, gt_sn;
