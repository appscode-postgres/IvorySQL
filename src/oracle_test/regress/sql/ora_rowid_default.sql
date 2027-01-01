--
-- Tables of Oracle mode have a stored number for each row, and an index on it
--
CREATE SCHEMA rd;
SET search_path = rd, public;
SHOW ivorysql.default_with_rowids;	-- test_setup changes it for other tests
SET ivorysql.default_with_rowids = on;
SET client_min_messages = warning;
CREATE EXTENSION IF NOT EXISTS amcheck;
RESET client_min_messages;

-- what each table has
CREATE VIEW has AS
  SELECT c.relname::text AS tab, c.relkind AS k, c.relhasrowid AS numbers,
    (SELECT count(*) FROM pg_index i WHERE i.indrelid = c.oid AND i.indkey::text = '-7') AS indexes,
    (SELECT count(*) FROM pg_depend d JOIN pg_class s ON s.oid = d.objid WHERE d.refobjid = c.oid
       AND d.refclassid = 'pg_class'::regclass AND s.relkind = 'S' AND s.relhasrowid) AS seqs
  FROM pg_class c WHERE c.relkind IN ('r', 'p', 'm', 'f') 
    AND c.relnamespace IN ('rd'::regnamespace, pg_my_temp_schema());
CREATE FUNCTION tabs(pattern text) RETURNS SETOF has LANGUAGE sql BEGIN ATOMIC
  SELECT * FROM rd.has WHERE tab ~ pattern ORDER BY tab; END;
/

CREATE TABLE d_plain (id int, v varchar2(10));
CREATE TABLE d_without (id int) WITHOUT ROWID;
CREATE UNLOGGED TABLE d_unlogged (id int);
CREATE TABLE d_ctas AS SELECT i AS id FROM generate_series(1, 5) i;
CREATE TABLE d_ctas_without WITHOUT ROWID AS SELECT 1 AS id;
SELECT id INTO d_into FROM d_ctas;
CREATE MATERIALIZED VIEW d_matview AS SELECT * FROM d_ctas;
CREATE TEMPORARY TABLE d_temp (id int);
CREATE TEMP TABLE d_temp_with (id int) WITH ROWID;
CREATE TEMP TABLE d_temp_like (LIKE d_plain INCLUDING ALL);
CREATE TABLE pg_temp.d_temp_ctas AS SELECT 1 AS id;
CREATE TABLE d_like (LIKE d_plain INCLUDING ALL);
CREATE TABLE d_like_without (LIKE d_plain INCLUDING ALL) WITHOUT ROWID;
CREATE TABLE d_child () INHERITS (d_plain);
CREATE TABLE d_child_without () INHERITS (d_plain) WITHOUT ROWID;
CREATE TABLE d_part (id int) PARTITION BY RANGE (id)
  (PARTITION a VALUES LESS THAN (10), PARTITION b VALUES LESS THAN (20));
CREATE TABLE d_part_c PARTITION OF d_part FOR VALUES FROM (20) TO (30);
CREATE TABLE d_part_d PARTITION OF d_part FOR VALUES FROM (30) TO (40) WITHOUT ROWID;
CREATE TABLE d_partwo (id int) PARTITION BY RANGE (id) WITHOUT ROWID;
CREATE TABLE d_partwo_a PARTITION OF d_partwo FOR VALUES FROM (0) TO (10);
SELECT * FROM tabs('^d_');
-- a table of PostgreSQL mode is as always
SET ivorysql.compatible_mode = pg;
CREATE TABLE d_pg (id int);
RESET ivorysql.compatible_mode;
SELECT * FROM tabs('^d_pg$');

-- Programs see no difference
INSERT INTO d_plain VALUES (1, 'a');
INSERT INTO d_plain SELECT * FROM d_plain;
SELECT * FROM d_plain ORDER BY id;
COPY d_plain TO stdout;
COPY d_plain FROM stdin;
3	c
\.
DECLARE
  r d_plain%ROWTYPE;
BEGIN
  SELECT * INTO r FROM d_plain WHERE id = 3;
  r.id := 4;
  INSERT INTO d_plain VALUES r;
  RAISE NOTICE '%', r;
END;
/
SET search_path = rd;
\d d_plain
\di
\ds
SET search_path = rd, public;
SELECT index_name FROM user_indexes WHERE table_name = 'D_PLAIN';
SELECT index_name FROM user_ind_columns WHERE table_name = 'D_PLAIN';
SELECT object_name, object_type FROM user_objects WHERE object_name LIKE '%ROWID%';
SELECT sequence_name FROM user_sequences WHERE sequence_name LIKE '%ROWID%';
-- the query of a driver for the indexes of a table
CREATE INDEX d_plain_v ON d_plain (v, id);
SELECT ci.relname, (information_schema._pg_expandarray(i.indkey)).n
  FROM pg_index i JOIN pg_class ci ON ci.oid = i.indexrelid WHERE i.indrelid = 'd_plain'::regclass ORDER BY 1, 2;

-- The index belongs to the table
CREATE TABLE t (id int, v varchar2(10));
INSERT INTO t SELECT i, 'v' || i FROM generate_series(1, 200) i;
CREATE FUNCTION idx(tab regclass) RETURNS regclass LANGUAGE sql STABLE BEGIN ATOMIC
  SELECT indexrelid::regclass FROM pg_index i JOIN pg_depend d ON d.objid = indexrelid AND d.refobjid = indrelid
    AND d.classid = 'pg_class'::regclass AND d.refclassid = 'pg_class'::regclass AND d.deptype = 'i'
  WHERE indrelid = tab; END;
/
CREATE PROCEDURE ddl(cmd text) LANGUAGE plisql AS $$
BEGIN
  EXECUTE replace(cmd, '%', idx('t')::text);
  RAISE NOTICE 'done';
EXCEPTION WHEN OTHERS THEN
  RAISE NOTICE '%', regexp_replace(SQLERRM, '_[0-9]+_', '_N_');
END $$;
/
CALL ddl('DROP INDEX %');
CALL ddl('DROP INDEX % CASCADE');
CALL ddl('ALTER TABLE t ADD CONSTRAINT c UNIQUE USING INDEX %');
CALL ddl('ALTER TABLE t REPLICA IDENTITY USING INDEX %');
CALL ddl('ALTER INDEX % RENAME TO t_renamed');
CALL ddl('REINDEX INDEX %');
REINDEX TABLE CONCURRENTLY t;
SELECT idx('t');
CALL ddl('DROP INDEX %');
-- others are like any index
CREATE INDEX t_own ON t (rowid);
CREATE UNIQUE INDEX t_own2 ON t (rowid);
DROP INDEX t_own, t_own2;
SELECT * FROM tabs('^t$');
-- The numbers are unique, even if somebody loads others
\set VERBOSITY terse
COPY t (id, v) FROM stdin WITH (ROW_NUMBERS);
5	1000	a
\.
\set VERBOSITY default
SELECT count(*), count(DISTINCT rowid) FROM t;

-- The plans and the order
SET enable_seqscan = off;
EXPLAIN (COSTS OFF) SELECT * FROM t WHERE rowid = (SELECT rowid FROM t WHERE id = 7);
SELECT * FROM t WHERE rowid = 'AAAAAAAAAAAAAAAAAA';
SELECT id FROM t WHERE rowid = (SELECT rowid FROM t WHERE id = 7);
SELECT ROWIDTOCHAR(rowid) AS r FROM t WHERE id = 8 \gset
SELECT id, length(:'r') FROM t WHERE rowid = :'r';
SELECT id FROM t WHERE rowid = CHARTOROWID(:'r');
SELECT (SELECT id FROM t WHERE rowid = m), (SELECT id FROM t WHERE rowid = n) FROM (SELECT min(rowid) m, max(rowid) n FROM t);
RESET enable_seqscan;
-- a batch job in ranges
DECLARE
  n int := 0; total int := 0;
BEGIN
  FOR r IN (SELECT min(r) lo, max(r) hi FROM (SELECT rowid r, ntile(4) OVER (ORDER BY rowid) g FROM t) GROUP BY g ORDER BY 1) LOOP
    UPDATE t SET v = v || '!' WHERE rowid BETWEEN r.lo AND r.hi;
    total := total + SQL%ROWCOUNT; n := n + 1;
  END LOOP;
  RAISE NOTICE '% ranges, % rows', n, total;
END;
/
SELECT count(*) FROM t WHERE v LIKE '%!';
SELECT v, id, count(*) FROM t WHERE id < 3 GROUP BY v, id ORDER BY id;
SELECT rowid = rowid AS same, id, count(*) FROM t WHERE id < 3 GROUP BY rowid, id ORDER BY id;

-- Load first, build the index later
SET ivorysql.create_rowid_index = off;
CREATE TABLE b1 (id int, v varchar2(10));
CREATE TABLE b2 (id int);
CREATE TABLE b3 (id int);
CREATE TABLE b4 (id int) PARTITION BY RANGE (id) (PARTITION a VALUES LESS THAN (10), PARTITION b VALUES LESS THAN (20));
RESET ivorysql.create_rowid_index;
INSERT INTO b1 SELECT i, 'x' FROM generate_series(1, 300) i;
INSERT INTO b2 SELECT i FROM generate_series(1, 300) i;
INSERT INTO b4 SELECT i FROM generate_series(1, 19) i;
CREATE TABLE old AS SELECT id, rowid AS r FROM b1;
SELECT * FROM tabs('^b[1-4]');
SELECT b1.id FROM b1 WHERE rowid = (SELECT r FROM old WHERE id = 3);	-- also works without it
ALTER TABLE b1 SET WITH ROWID;
CREATE UNIQUE INDEX CONCURRENTLY b2_rowid ON b2 (rowid);	-- doesn't block others
-- all of a schema, also tables that had no numbers
DECLARE
  n int := 0;
BEGIN
  FOR t IN (SELECT c.oid::regclass::text AS name FROM pg_class c
            WHERE relnamespace = 'rd'::regnamespace AND relkind = 'r' AND relhasrowid
              AND NOT EXISTS (SELECT 1 FROM pg_index WHERE indrelid = c.oid AND indkey::text = '-7')) LOOP
    EXECUTE IMMEDIATE 'ALTER TABLE ' || t.name || ' SET WITH ROWID';
    n := n + 1;
  END LOOP;
  RAISE NOTICE '% tables', n;
END;
/
SELECT * FROM tabs('^b[1-4]');
DROP INDEX b2_rowid;
SELECT count(*) FROM b1 JOIN old ON old.id = b1.id AND old.r = b1.rowid;
SELECT tab, bt_index_check(idx(tab::regclass), true) FROM tabs('^b[1-4]') WHERE k = 'r';

-- SET WITH ROWID and SET WITHOUT ROWID reach all partitions
CREATE TABLE p (id int) PARTITION BY RANGE (id) WITHOUT ROWID;
CREATE TABLE p_1 PARTITION OF p FOR VALUES FROM (0) TO (10);
CREATE TABLE p_2 PARTITION OF p FOR VALUES FROM (10) TO (30) PARTITION BY RANGE (id);
CREATE TABLE p_2a PARTITION OF p_2 FOR VALUES FROM (10) TO (20);
CREATE TABLE p_2b PARTITION OF p_2 FOR VALUES FROM (20) TO (30);
INSERT INTO p SELECT i FROM generate_series(1, 29) i;
SELECT * FROM tabs('^p($|_)');
ALTER TABLE p SET WITH ROWID;
SELECT * FROM tabs('^p($|_)');
SELECT tableoid::regclass, count(*), count(DISTINCT rowid), min((rowid).rowno) FROM p GROUP BY 1 ORDER BY 1;
CREATE TABLE old2 AS SELECT id, rowid AS r FROM p;
ALTER TABLE p SET WITH ROWID;	-- changes nothing
SELECT count(*) FROM p JOIN old2 ON old2.id = p.id AND ROWIDTOCHAR(old2.r) = ROWIDTOCHAR(p.rowid);
SELECT id FROM p WHERE rowid = (SELECT r FROM old2 WHERE id = 21);
-- a row that moves to another partition gets another one
UPDATE p SET id = 9 WHERE id = 21;
SELECT tableoid::regclass, id FROM p WHERE rowid = (SELECT r FROM old2 WHERE id = 21);
ALTER TABLE ONLY p SET WITHOUT ROWID;
SELECT * FROM tabs('^p($|_)');
ALTER TABLE p SET WITHOUT ROWID;
SELECT * FROM tabs('^p($|_)');
SELECT count(*), count(DISTINCT rowid) FROM p;
-- each partition has what it had when it was attached, and a mixture works
ALTER TABLE p SET WITH ROWID;
CREATE TABLE p_3 (id int) WITHOUT ROWID;
INSERT INTO p_3 VALUES (30), (31);
ALTER TABLE p ATTACH PARTITION p_3 FOR VALUES FROM (30) TO (40);
INSERT INTO p VALUES (8), (32);
SELECT count(*), count(DISTINCT rowid) FROM p;
DECLARE
  n int := 0;
BEGIN
  FOR x IN (SELECT id, rowid AS r FROM p) LOOP
    UPDATE p SET id = id WHERE rowid = x.r AND id = x.id;
    n := n + SQL%ROWCOUNT;
  END LOOP;
  RAISE NOTICE '% rows', n;
END;
/
SELECT * FROM tabs('^p_3');
ALTER TABLE p SET WITH ROWID;	-- only p_3 has something to do
SELECT * FROM tabs('^p($|_)');
-- a foreign table among them has none
CREATE FOREIGN DATA WRAPPER rd_fdw;
CREATE SERVER rd_srv FOREIGN DATA WRAPPER rd_fdw;
CREATE FOREIGN TABLE p_f PARTITION OF p FOR VALUES FROM (40) TO (50) SERVER rd_srv;
ALTER TABLE p SET WITHOUT ROWID;
ALTER TABLE p SET WITH ROWID;
ALTER TABLE p_f SET WITH ROWID;
SELECT * FROM tabs('^p($|_)');
DROP FOREIGN TABLE p_f;
DROP SERVER rd_srv;
DROP FOREIGN DATA WRAPPER rd_fdw;
-- also children that aren't partitions
ALTER TABLE d_plain SET WITHOUT ROWID;
SELECT * FROM tabs('^d_') WHERE tab IN ('d_plain', 'd_child', 'd_child_without');
ALTER TABLE d_plain SET WITH ROWID, ADD x int, ALTER id TYPE bigint;
SELECT * FROM tabs('^d_') WHERE tab IN ('d_plain', 'd_child', 'd_child_without');

-- The row numbers
TRUNCATE t;
INSERT INTO t VALUES (1, 'a');
SELECT (rowid).rowno FROM t;	-- TRUNCATE does not reuse them
TRUNCATE t RESTART IDENTITY;
INSERT INTO t VALUES (1, 'a');
SELECT (rowid).rowno FROM t;	-- this neither
BEGIN;
CREATE TABLE fr (id int);
COPY fr FROM stdin WITH (FREEZE);
1
2
\.
COMMIT;
SELECT (rowid).rowno, id FROM fr WHERE rowid = (SELECT max(rowid) FROM fr);
-- the largest one still has 18 characters
SELECT setval((SELECT s.oid::regclass FROM pg_depend d JOIN pg_class s ON s.oid = d.objid
  WHERE d.refobjid = 'fr'::regclass AND s.relkind = 'S'), 9223372036854775806);
INSERT INTO fr VALUES (3);
SELECT id, (rowid).rowno, length(ROWIDTOCHAR(rowid)) FROM fr WHERE rowid = CHARTOROWID((SELECT ROWIDTOCHAR(max(rowid)) FROM fr));
SELECT id FROM fr ORDER BY rowid;
DO $$ BEGIN INSERT INTO fr VALUES (4); EXCEPTION WHEN OTHERS THEN RAISE NOTICE '%', SQLSTATE; END $$;
/

-- Commands that had trouble with the index or the numbers
CREATE SCHEMA rd2;
CREATE TABLE s1 (id int);
CREATE SEQUENCE rd2.s1_rowid_seq;
ALTER TABLE s1 SET SCHEMA rd2;
INSERT INTO rd2.s1 VALUES (1);
SELECT (rowid).rowno, id FROM rd2.s1;
CREATE TABLE red (id int, a varchar2(10), b varchar2(10));
CREATE TRIGGER z BEFORE UPDATE ON red FOR EACH ROW EXECUTE FUNCTION suppress_redundant_updates_trigger();
INSERT INTO red VALUES (1, 'a', NULL);
DO $$
DECLARE n int;
BEGIN
  UPDATE red SET a = a; GET DIAGNOSTICS n = ROW_COUNT; RAISE NOTICE 'same: %', n;
  UPDATE red SET a = NULL, b = 'a'; GET DIAGNOSTICS n = ROW_COUNT; RAISE NOTICE 'NULL elsewhere: %', n;
  UPDATE red SET b = 'b'; GET DIAGNOSTICS n = ROW_COUNT; RAISE NOTICE 'other: %', n;
END $$;
/
-- COPY into a new or truncated table builds the index when the rows are there
CREATE FUNCTION copy_postponed(t text, copy text) RETURNS boolean LANGUAGE plpgsql AS $$
DECLARE before oid := pg_relation_filenode(idx(t));
BEGIN
  EXECUTE copy;
  RETURN pg_relation_filenode(idx(t)) <> before;
END $$;
/
\set from '$$COPY late FROM PROGRAM \'seq 1000\'$$'
CREATE TABLE late (id int);
SELECT copy_postponed('late', :from);
SELECT bt_index_check(idx('late'), true), count(*) FROM late;
BEGIN;
TRUNCATE late;
SAVEPOINT s;
SELECT copy_postponed('late', :from);
ROLLBACK TO s;
-- the file still has the rows
SELECT copy_postponed('late', :from);
SELECT bt_index_check(idx('late'), true), count(*) FROM late;
SET LOCAL enable_seqscan = off;
SELECT id FROM late WHERE rowid = (SELECT max(rowid) FROM late);
-- only if the table is empty
SELECT copy_postponed('late', :from);
SELECT bt_index_check(idx('late'), true), count(*) FROM late;
COMMIT;
-- not if something could look for the rows, or uses the index
CREATE FUNCTION before_late() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN RETURN NEW; END $$;
/
CREATE TRIGGER before_late BEFORE INSERT ON late FOR EACH ROW EXECUTE FUNCTION before_late();
BEGIN;
TRUNCATE late;
SELECT copy_postponed('late', :from);
DROP TRIGGER before_late ON late;
TRUNCATE late;
SET LOCAL enable_seqscan = off;
DECLARE c CURSOR FOR SELECT id FROM late WHERE rowid > 'AAAEAAAAAAAAAAAAAB';
FETCH c;
SELECT copy_postponed('late', :from);
SELECT bt_index_check(idx('late'), true), count(*) FROM late;
COMMIT;
-- an error in the middle, and another COPY after it
BEGIN;
TRUNCATE late;
SAVEPOINT s;
COPY late FROM STDIN;
1
2
x
\.
ROLLBACK TO s;
SELECT bt_index_check(idx('late'), true), count(*) FROM late;
COPY late FROM STDIN;
1
2
\.
SELECT bt_index_check(idx('late'), true), count(*) FROM late;
COMMIT;
BEGIN;
TRUNCATE late;
COPY late FROM STDIN;
1
x
\.
ROLLBACK;
SELECT bt_index_check(idx('late'), true), count(*) FROM late;
-- defaults and triggers that look for rows by ROWID; the volatile function sees
-- the rows before its own, the stable one doesn't
CREATE FUNCTION seen_volatile() RETURNS int LANGUAGE plpgsql AS $$
BEGIN
  RETURN (SELECT count(*) FROM late3 WHERE rowid = (SELECT max(rowid) FROM late3) OR rowid = (SELECT min(rowid) FROM late3));
END $$;
/
CREATE FUNCTION seen_stable() RETURNS int STABLE LANGUAGE plpgsql AS $$
BEGIN
  RETURN (SELECT count(*) FROM late3 WHERE rowid = (SELECT max(rowid) FROM late3) OR rowid = (SELECT min(rowid) FROM late3));
END $$;
/
CREATE FUNCTION look_late3() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF TG_LEVEL = 'ROW' THEN
    RAISE NOTICE '% ROW: id % found by ROWID', TG_WHEN, (SELECT id FROM late3 WHERE id = NEW.id AND rowid IN (SELECT rowid FROM late3));
  ELSE
    RAISE NOTICE '% STATEMENT: % found by ROWID', TG_WHEN, seen_volatile();
  END IF;
  RETURN NULL;
END $$;
/
SET enable_seqscan = off;
BEGIN;
CREATE TABLE late3 (id int, seen int DEFAULT seen_volatile());
SELECT copy_postponed('late3', $$COPY late3 (id) FROM PROGRAM 'seq 4'$$);
SELECT * FROM late3 ORDER BY id;
TRUNCATE late3;
ALTER TABLE late3 ALTER seen SET DEFAULT seen_stable();
SELECT copy_postponed('late3', $$COPY late3 (id) FROM PROGRAM 'seq 4'$$);
SELECT * FROM late3 ORDER BY id;
TRUNCATE late3;
CREATE TRIGGER t1 AFTER INSERT ON late3 FOR EACH ROW EXECUTE FUNCTION look_late3();
CREATE TRIGGER t2 AFTER INSERT ON late3 FOR EACH STATEMENT EXECUTE FUNCTION look_late3();
SELECT copy_postponed('late3', $$COPY late3 (id) FROM PROGRAM 'seq 2'$$);
TRUNCATE late3;
CREATE TRIGGER t3 BEFORE INSERT ON late3 FOR EACH STATEMENT EXECUTE FUNCTION look_late3();
SELECT copy_postponed('late3', $$COPY late3 (id) FROM PROGRAM 'seq 2'$$);
SELECT bt_index_check(idx('late3'), true), count(*) FROM late3;
COMMIT;
RESET enable_seqscan;
-- partitions: one on its own, and through the table
BEGIN;
CREATE TABLE late4 (id int) PARTITION BY RANGE (id);
CREATE TABLE late4a PARTITION OF late4 FOR VALUES FROM (0) TO (5);
CREATE TABLE late4b PARTITION OF late4 FOR VALUES FROM (5) TO (10);
SELECT copy_postponed('late4a', $$COPY late4a FROM PROGRAM 'seq 4'$$);
SELECT copy_postponed('late4b', $$COPY late4 FROM PROGRAM 'seq 9'$$);
SELECT bt_index_check(idx('late4a'), true), bt_index_check(idx('late4b'), true), count(*) FROM late4;
COMMIT;
BEGIN;
CREATE TABLE late2 (id int);
COPY late2 FROM STDIN WITH (row_numbers);
5	1
7	2
\.
INSERT INTO late2 VALUES (3);
SELECT rowno(rowid), id FROM late2 ORDER BY id;
TRUNCATE late2;
\set VERBOSITY sqlstate
COPY late2 FROM STDIN WITH (row_numbers);
5	1
5	2
\.
\set VERBOSITY default
ROLLBACK;
-- a right on any column is a right to see the ROWID
CREATE ROLE regress_rd_user;
GRANT USAGE ON SCHEMA rd TO regress_rd_user;
GRANT SELECT (id), UPDATE (v) ON t TO regress_rd_user;
SET ROLE regress_rd_user;
UPDATE t SET v = 'z' WHERE rowid = (SELECT rowid FROM t WHERE id = 1);
SELECT id FROM t WHERE rowid IS NOT NULL;
SELECT rowid FROM red;
RESET ROLE;

SET client_min_messages = warning;
DROP SCHEMA rd, rd2 CASCADE;
DROP ROLE regress_rd_user;
