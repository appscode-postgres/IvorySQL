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
