--
-- Indexes on ROWID: HOT updates, and tables that got the ROWID later
--
CREATE SCHEMA rowid_index;
SET search_path = rowid_index, public;
SET client_min_messages = warning;

-- Updates of a table since the last call in this transaction.  The counters can
-- contain earlier transactions, so only the difference is stable.
CREATE FUNCTION upd(t text) RETURNS text LANGUAGE plpgsql VOLATILE AS $$
DECLARE
  u int := pg_stat_get_xact_tuples_updated(t::regclass);
  h int := pg_stat_get_xact_tuples_hot_updated(t::regclass);
  old text := current_setting('rowid_index.last', true);
  res text := 'start';
BEGIN
  IF old LIKE '% %' THEN
    res := format('updated %s, HOT %s', u - split_part(old, ' ', 1)::int, h - split_part(old, ' ', 2)::int);
  END IF;
  PERFORM set_config('rowid_index.last', u || ' ' || h, true);
  RETURN res;
END $$;
/

-- The index on ROWID doesn't prevent HOT updates
CREATE TABLE t1 (id int PRIMARY KEY, n int, c varchar2(20)) WITH ROWID;
INSERT INTO t1 SELECT i, i, 'x' FROM generate_series(1, 10) i;
CREATE TABLE saved AS SELECT id, (rowid).rowno AS rowno FROM t1;
BEGIN;
SELECT upd('t1');
UPDATE t1 SET n = n + 1;
UPDATE t1 SET c = 'a longer text' WHERE id <= 5;
SELECT upd('t1');
-- a column with an index still does
UPDATE t1 SET id = id + 100 WHERE id = 10;
SELECT upd('t1');
COMMIT;
UPDATE t1 SET id = 10 WHERE id = 110;

ANALYZE t1;
-- its name contains the OID of the table
CREATE FUNCTION rename_index() RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  EXECUTE (SELECT format('ALTER INDEX %s RENAME TO t1_rowid', indexrelid::regclass) FROM pg_index
             WHERE indrelid = 't1'::regclass AND NOT indisprimary);
END $$;
/
SELECT rename_index();

-- All versions have the same ROWID, and the index finds the newest one
SET enable_seqscan = off;
EXPLAIN (COSTS OFF) SELECT t.n FROM t1 t WHERE t.rowid = (SELECT x.rowid FROM t1 x WHERE x.id = 7);
SELECT t.id, t.n, t.c FROM t1 t WHERE t.rowid = (SELECT x.rowid FROM t1 x WHERE x.id = 7);
SELECT count(*) FROM t1 a WHERE id = (SELECT b.id FROM t1 b WHERE b.rowid = a.rowid);
VACUUM t1;
UPDATE t1 SET n = n + 1;
SELECT count(*) FROM t1 a WHERE id = (SELECT b.id FROM t1 b WHERE b.rowid = a.rowid);
RESET enable_seqscan;
SELECT count(*) FROM t1 JOIN saved s ON s.id = t1.id AND s.rowno = (t1.rowid).rowno;

-- An index that is built when there are HOT chains
CREATE INDEX t1_r2 ON t1 (rowid, n);
CREATE INDEX t1_r3 ON t1 (((rowid).rowno)) WHERE (rowid).rowno > 5;
BEGIN;
SELECT upd('t1');
UPDATE t1 SET c = 'y';
SELECT upd('t1');
UPDATE t1 SET n = 0 WHERE id = 1;
SELECT upd('t1');
COMMIT;
SET enable_seqscan = off;
SELECT id, n, c FROM t1 WHERE (rowid).rowno = 7 AND (rowid).rowno > 5;
RESET enable_seqscan;

-- Object tables have a unique index
CREATE TYPE ty AS OBJECT (id int, n int);
/
CREATE TABLE ot OF ty;
INSERT INTO ot VALUES (1, 1), (2, 2);
CREATE TABLE refs (r REF ty);
INSERT INTO refs SELECT REF(o) FROM ot o WHERE id = 2;
BEGIN;
SELECT upd('ot');
UPDATE ot SET n = n + 10;
SELECT upd('ot');
SELECT DEREF(r) FROM refs;
COMMIT;

-- ON CONFLICT
INSERT INTO t1 VALUES (3, 3, 'z') ON CONFLICT (id) DO UPDATE SET c = excluded.c;
SELECT t1.id, c, s.rowno = (t1.rowid).rowno AS same FROM t1 JOIN saved s ON s.id = t1.id WHERE t1.id = 3;

-- A table that gets the ROWID later has the same catalog entry
CREATE TABLE t2 (a int) WITH (fillfactor = 50);
ALTER TABLE t2 SET WITH ROWID;
SELECT attrelid::regclass, atttypid::regtype, attlen, attbyval, attalign, attstorage, attnotnull
  FROM pg_attribute WHERE attrelid IN ('t1'::regclass, 't2'::regclass) AND attname = 'rowid' ORDER BY 1;
INSERT INTO t2 SELECT i FROM generate_series(1, 1000) i;
CREATE UNIQUE INDEX t2_r ON t2 (rowid);
SELECT indexrelid::regclass, opcintype::regtype FROM pg_index JOIN pg_opclass o ON o.oid = indclass[0]
  WHERE indexrelid = 't2_r'::regclass;
ANALYZE t2;
EXPLAIN (COSTS OFF) SELECT t.a FROM t2 t WHERE t.rowid = (SELECT x.rowid FROM t2 x WHERE x.a = 500);
SELECT t.a FROM t2 t WHERE t.rowid = (SELECT x.rowid FROM t2 x WHERE x.a = 500);
BEGIN;
SELECT upd('t2');
UPDATE t2 SET a = a WHERE a = 500;
SELECT upd('t2');
COMMIT;
SELECT t.a FROM t2 t WHERE t.rowid = (SELECT x.rowid FROM t2 x WHERE x.a = 500);

-- So has a child that had it before its parent
CREATE TABLE par (a int);
CREATE TABLE chi (b int) INHERITS (par) WITH ROWID;
CREATE TABLE chi2 (b int) INHERITS (par);
ALTER TABLE par SET WITH ROWID;
SELECT attrelid::regclass, atttypid::regtype, attinhcount FROM pg_attribute
  WHERE attrelid IN ('par'::regclass, 'chi'::regclass, 'chi2'::regclass) AND attname = 'rowid' ORDER BY 1;

ALTER TABLE t2 SET WITHOUT ROWID;
SELECT indexrelid::regclass FROM pg_index WHERE indrelid = 't2'::regclass;
ALTER TABLE t2 SET WITH ROWID;
SELECT count(*), count(DISTINCT (rowid).rowno) FROM t2;

DROP SCHEMA rowid_index CASCADE;
