--
-- The pseudocolumn ROWID of tables that were not created WITH ROWID
--
-- The values contain file and transaction numbers, so they aren't shown here.
-- The tests with concurrent sessions are in src/oracle_test/isolation.
\set VERBOSITY terse
CREATE SCHEMA rowid_tables;
SET search_path = rowid_tables;
CREATE FUNCTION plan(query text) RETURNS SETOF text LANGUAGE plpgsql AS $$
DECLARE
  line text;
BEGIN
  FOR line IN EXECUTE 'EXPLAIN (COSTS OFF) ' || query LOOP
    RETURN NEXT regexp_replace(line, '[A-Za-z0-9+/]{18}', '...', 'g');
  END LOOP;
END;
$$;
/
CREATE FUNCTION try(query text) RETURNS SETOF text LANGUAGE plpgsql AS $$
DECLARE
  message text;
  detail text;
  hint text;
BEGIN
  EXECUTE query;
  RETURN NEXT 'success';
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS message = MESSAGE_TEXT,
    detail = PG_EXCEPTION_DETAIL, hint = PG_EXCEPTION_HINT;
  RETURN NEXT message;
  RETURN NEXT regexp_replace(detail, '[A-Za-z0-9+/]{18}', '...', 'g');
  RETURN NEXT hint;
END;
$$;
/

CREATE TABLE t (id INT, v VARCHAR2(20));
INSERT INTO t SELECT i, 'v' || i FROM generate_series(1, 5) i;
SELECT id, LENGTH(rowid), rowid = t.rowid AS same FROM t ORDER BY rowid;
SELECT COUNT(DISTINCT rowid) FROM t;
SELECT * FROM t WHERE id = 1;	-- * does not include it

-- A row is found without reading the whole table
SELECT rowid AS r1 FROM t WHERE id = 1 \gset
SELECT rowid AS r2 FROM t WHERE id = 2 \gset
SELECT plan('SELECT * FROM t WHERE rowid = ''' || :'r1' || '''');
SELECT plan('SELECT * FROM t WHERE rowid IN (''' || :'r1' || ''', ''' || :'r2' || ''')');
SELECT * FROM t WHERE rowid = :'r1';
SELECT * FROM t WHERE rowid IN (:'r1', :'r2') ORDER BY id;
SELECT * FROM t WHERE rowid = :'r1' OR rowid = :'r2' ORDER BY id;
-- as a bind value with the type of a string
SELECT * FROM t WHERE rowid = $1 \bind :r1 \g

-- The ROWID from before an update still works
UPDATE t SET v = 'new' WHERE rowid = :'r1';
UPDATE t SET v = v || '!' WHERE rowid = :'r1';
SELECT * FROM t WHERE rowid = :'r1';
SELECT rowid = :'r1' AS same, ROWIDTOCHAR(rowid) = :'r1' AS same_string FROM t WHERE id = 1;
SELECT id FROM t WHERE rowid <> :'r1' ORDER BY id;
SELECT id FROM t WHERE rowid NOT IN (:'r1', :'r2') ORDER BY id;
UPDATE t SET v = 'x' WHERE id = 3 RETURNING id, LENGTH(rowid);
-- a deleted row is not there, and does not make other conditions null
DELETE FROM t WHERE rowid = :'r2';
SELECT * FROM t WHERE rowid = :'r2';
SELECT id FROM t WHERE rowid <> :'r2' ORDER BY id;

-- When the old version is gone, nobody knows which row it was.  From here on,
-- these are temporary tables: other sessions can't delay their cleanup.
CREATE TEMP TABLE gone (id INT, v VARCHAR2(20));
INSERT INTO gone SELECT i, 'v' || i FROM generate_series(1, 5) i;
SELECT rowid AS r1 FROM gone WHERE id = 1 \gset
SELECT rowid AS r2 FROM gone WHERE id = 2 \gset
UPDATE gone SET v = 'new' WHERE rowid = :'r1';
DELETE FROM gone WHERE rowid = :'r2';
VACUUM gone;
SELECT try('UPDATE gone SET v = ''lost'' WHERE rowid = ''' || :'r1' || '''');
SELECT id FROM gone WHERE rowid <> :'r1';
-- also when another row has the place now
INSERT INTO gone SELECT i, 'v' || i FROM generate_series(11, 15) i;
SELECT * FROM gone WHERE rowid = :'r1';
SELECT * FROM gone WHERE rowid = :'r2';
SELECT * FROM gone WHERE rowid IN (SELECT chartorowid(:'r2') FROM dual);
SELECT * FROM gone ORDER BY id;
DROP TABLE gone;

-- A query that cleans up a full page has the same effect, after any commit.  In
-- this table every second update needs the cleanup.
CREATE TEMP TABLE wide (id INT, v CHAR(2000));
INSERT INTO wide SELECT i, i FROM generate_series(1, 3) i;
SELECT rowid AS r1 FROM wide WHERE id = 1 \gset
UPDATE wide SET v = 'a' WHERE rowid = :'r1';
SELECT COUNT(*) FROM wide;	-- this does the cleanup
UPDATE wide SET v = 'b' WHERE rowid = :'r1';
-- The new ROWID is fine, and so is the one from RETURNING
UPDATE wide SET v = 'c' WHERE id = 1 RETURNING rowid AS r1 \gset
UPDATE wide SET v = 'd' WHERE rowid = :'r1';
-- If one transaction inserted the row and updated it, the cleanup leaves enough
-- information to find the row
TRUNCATE wide;
BEGIN;
INSERT INTO wide SELECT i, i FROM generate_series(1, 2) i;
INSERT INTO wide VALUES (3, 'x') RETURNING rowid AS r3 \gset
UPDATE wide SET v = 'y' WHERE rowid = :'r3';
COMMIT;
SELECT COUNT(*) FROM wide;
SELECT id, TRIM(v) FROM wide WHERE rowid = :'r3';
DROP TABLE wide;

-- Whatever moves the rows makes the ROWIDs invalid
SELECT rowid AS r1 FROM t WHERE id = 1 \gset
VACUUM FULL t;
SELECT * FROM t WHERE rowid = :'r1';
SELECT rowid AS r1 FROM t WHERE id = 1 \gset
TRUNCATE t;
INSERT INTO t VALUES (1, 'other');
SELECT * FROM t WHERE rowid = :'r1';
-- also in the transaction that created the table
BEGIN;
CREATE TABLE fresh (id INT);
INSERT INTO fresh VALUES (1) RETURNING rowid AS r1 \gset
TRUNCATE fresh;
INSERT INTO fresh VALUES (2);
SELECT * FROM fresh WHERE rowid = :'r1';
ROLLBACK;
-- a ROWID of another table
CREATE TABLE other (id INT);
INSERT INTO other VALUES (1) RETURNING rowid AS r1 \gset
SELECT try('SELECT * FROM t WHERE rowid = ''' || :'r1' || '''');
SELECT * FROM t WHERE rowid = 'AAAhtIAAAAAAUAAALV0';
SELECT * FROM t WHERE rowid = 'AAAAAAAAAAAAAAAAAA';

-- Drivers split the text into four numbers of 32, 16, 32 and 16 bits, and make
-- it from them again.  So the highest bits of each number must be zero.
CREATE FUNCTION fits_driver(r rowid) RETURN boolean AS
BEGIN
  RETURN rowidtochar(r) ~ '^[A-D][A-Za-z0-9+/]{5}[A-P][A-Za-z0-9+/]{2}[A-D][A-Za-z0-9+/]{5}[A-P][A-Za-z0-9+/]{2}$';
END;
/
SELECT bool_and(fits_driver(rowid)) FROM t;
-- the smallest and largest values: numbered rows, the first 16 GB of other
-- tables, and the rest
SELECT x, fits_driver(x), rowidsend(x), x::varchar2(18)::rowid = x AS same
  FROM unnest(ARRAY['AAAEAAAAAAAAAAAAAB', 'D/////H//D/////P//',
                    'AAAEAAIAAAArwAAAAB', 'D/////L//D/////P8j',
                    'AAAEAAMAFB4AEAAAAB', 'AAAEAAP//D/////P0j']::rowid[]) WITH ORDINALITY u(x, n)
  ORDER BY n;
SELECT x, pg_input_is_valid(x, 'rowid') FROM unnest(ARRAY[
  'EAAEAAAAAAAAAAAAAB',		-- object too large
  'AAAEAAQAAAAAAAAAAB',		-- file too large
  'AAAEAAAAAEAAAAAAAB',		-- block too large
  'AAAEAAAAAAAAAAAQAB',		-- row too large
  'AAAEAAMAFB4AAAAAoB',		-- the long form for a block that doesn't need it
  'AAAEAAIAAAArwAAAoA',		-- no offset
  'AAAEAAMAAAP////P4B',		-- no block
  'AAAEAAAAAAAAAAAAA',
  'AAAEAAAAAAAAAAAAABA',
  'AAAEAAAAAAAAAAAAA-']) WITH ORDINALITY u(x, n) ORDER BY n;
SELECT rowno('D/////H//D/////P//'::rowid);
SELECT '(16384,9223372036854775807)'::rowid, '(16384,9223372036854775808)'::rowid;
DROP FUNCTION fits_driver;

-- Savepoints
TRUNCATE t;
INSERT INTO t VALUES (1, 'one') RETURNING rowid AS r1 \gset
BEGIN;
SAVEPOINT a;
UPDATE t SET v = 'undone' WHERE rowid = :'r1' RETURNING rowid AS r2 \gset
SELECT v FROM t WHERE rowid = :'r2';
ROLLBACK TO a;
SELECT v FROM t WHERE rowid = :'r1';
SELECT v FROM t WHERE rowid = :'r2';	-- this version never existed
ROLLBACK TO a;
INSERT INTO t VALUES (2, 'two') RETURNING rowid AS r2 \gset
ROLLBACK TO a;
SELECT v FROM t WHERE rowid = :'r2';	-- this row never existed
COMMIT;

-- Joins, subqueries, and how duplicates are usually deleted
TRUNCATE t;
INSERT INTO t SELECT i, 'v' || i FROM generate_series(1, 1000) i;
ANALYZE t;
-- these rows are in the last page, which has space and needs no cleanup
CREATE TABLE ids AS SELECT id, rowid AS r, ROWIDTOCHAR(rowid) AS s FROM t WHERE id IN (997, 998, 999);
UPDATE t SET v = v || 'u' WHERE id = 998;
SELECT t.* FROM t, ids WHERE t.rowid = ids.r ORDER BY 1;
SELECT t.* FROM ids JOIN t ON ids.s = t.rowid ORDER BY 1;
SELECT * FROM t WHERE rowid IN (SELECT r FROM ids) ORDER BY 1;
SELECT COUNT(*) FROM t WHERE rowid NOT IN (SELECT r FROM ids);
SELECT COUNT(*) FROM t WHERE NOT EXISTS (SELECT 1 FROM ids WHERE ids.r = t.rowid);
ANALYZE ids;
SELECT plan('SELECT t.* FROM t, ids WHERE t.rowid = ids.r');
MERGE INTO t USING ids ON (t.rowid = ids.r) WHEN MATCHED THEN UPDATE SET v = 'merged';
SELECT * FROM t WHERE v = 'merged' ORDER BY 1;
INSERT INTO t SELECT * FROM t WHERE id <= 10;
DELETE FROM t WHERE rowid NOT IN (SELECT MIN(rowid) FROM t GROUP BY id);
SELECT COUNT(*), COUNT(DISTINCT id) FROM t;
INSERT INTO t SELECT * FROM t WHERE id <= 10;
DELETE FROM t a WHERE a.rowid > (SELECT MIN(b.rowid) FROM t b WHERE a.id = b.id);
SELECT COUNT(*), COUNT(DISTINCT id) FROM t;
INSERT INTO t SELECT * FROM t WHERE id <= 10;
DELETE FROM t WHERE rowid IN (SELECT rid FROM
  (SELECT rowid AS rid, ROW_NUMBER() OVER (PARTITION BY id ORDER BY id) AS n FROM t) WHERE n > 1);
SELECT COUNT(*), COUNT(DISTINCT id) FROM t;
SELECT t.rowid FROM ids LEFT JOIN t ON t.id = -ids.id;	-- null
SELECT rowid FROM t, ids;	-- ambiguous
DROP TABLE ids;
-- one value that is out of date is enough for an error
CREATE TEMP TABLE tt AS SELECT * FROM t WHERE id <= 5;
CREATE TEMP TABLE ids AS SELECT id, rowid AS r FROM tt;
UPDATE tt SET v = 'new' WHERE id = 2;
SELECT COUNT(*) FROM tt, ids WHERE tt.rowid = ids.r;
VACUUM tt;
SELECT COUNT(*) FROM tt, ids WHERE tt.rowid = ids.r;
SELECT COUNT(*) FROM tt WHERE rowid IN (SELECT r FROM ids);
DELETE FROM tt WHERE rowid NOT IN (SELECT r FROM ids);
DROP TABLE tt, ids;

-- Partitions
CREATE TABLE p (id INT, region VARCHAR2(5), v VARCHAR2(20)) PARTITION BY LIST (region)
  (PARTITION pa VALUES ('a'), PARTITION pb VALUES ('b'));
INSERT INTO p VALUES (1, 'a', 'x');
INSERT INTO p VALUES (2, 'b', 'y');
SELECT rowid AS r1 FROM p WHERE id = 1 \gset
SELECT rowid AS r2 FROM p WHERE id = 2 \gset
SELECT plan('SELECT * FROM p WHERE rowid = ''' || :'r2' || '''');
UPDATE p SET v = 'new' WHERE rowid = :'r2';
SELECT * FROM p WHERE rowid IN (:'r1', :'r2') ORDER BY id;
SELECT * FROM p WHERE rowid = :'r2' AND region = 'a';
UPDATE p SET region = 'b' WHERE rowid = :'r1';
SELECT try('SELECT * FROM p WHERE rowid = ''' || :'r1' || '''');	-- it was moved

-- Views and subqueries pass the ROWID on if they have it in their select list
CREATE VIEW vt AS SELECT rowid AS rid, id, v FROM t;
CREATE VIEW vfirst AS SELECT id FROM t x WHERE rowid = (SELECT MIN(y.rowid) FROM t y);
SELECT pg_get_viewdef('vt'), pg_get_viewdef('vfirst');
SELECT rid AS r1 FROM vt WHERE id = 5 \gset
UPDATE t SET v = 'in view' WHERE id = 5;
SELECT id, v FROM vt WHERE rid = :'r1';
SELECT id, v FROM (SELECT rowid AS rid, t.* FROM t) WHERE rid = :'r1';
WITH q AS (SELECT rowid AS rid, t.* FROM t) SELECT id, v FROM q WHERE rid = :'r1';
SELECT plan('SELECT id FROM vt WHERE rid = ''' || :'r1' || '''');
SELECT count(rowid) FROM vt;
SELECT count(rowid) FROM (SELECT * FROM t);
DROP VIEW vt, vfirst;
CREATE MATERIALIZED VIEW mt AS SELECT * FROM t WHERE id < 3;
SELECT COUNT(rowid) FROM mt;
DROP MATERIALIZED VIEW mt;
CREATE TEMP TABLE tt (id INT);
INSERT INTO tt VALUES (1) RETURNING rowid AS r1 \gset
UPDATE tt SET id = 2 WHERE rowid = :'r1';
SELECT * FROM tt WHERE rowid = :'r1';
DROP TABLE tt;

-- Where it is not allowed
CREATE TABLE bad (id INT, r ROWID GENERATED ALWAYS AS (rowid) STORED);
CREATE TABLE bad (id INT CHECK (rowid IS NOT NULL));
CREATE TABLE bad (rowid INT);
CREATE INDEX ON t (rowid);
CREATE INDEX ON t (LENGTH(rowid));
INSERT INTO t (rowid) VALUES ('x');
UPDATE t SET rowid = 'x';

-- One needs the privilege to read a column of the table
CREATE USER regress_rowid_user;
GRANT USAGE ON SCHEMA rowid_tables TO regress_rowid_user;
SET ROLE regress_rowid_user;
SELECT COUNT(rowid) FROM t;
RESET ROLE;
GRANT SELECT (id), UPDATE (v) ON t TO regress_rowid_user;
SET ROLE regress_rowid_user;
SELECT COUNT(rowid) FROM t;
UPDATE t SET v = 'x' WHERE rowid = (SELECT rowid FROM t WHERE id = 1);
RESET ROLE;
DROP OWNED BY regress_rowid_user;
DROP USER regress_rowid_user;

-- The types
CREATE TABLE types (r ROWID, u UROWID, s VARCHAR2(18), c CHAR(20));
INSERT INTO types SELECT rowid, rowid, rowid, rowid FROM t WHERE id = 1;
INSERT INTO types (r, u) SELECT s, c FROM types;
SELECT COUNT(*), COUNT(DISTINCT r), COUNT(DISTINCT u) FROM types WHERE r = u;
SELECT r = s, u = c, s = r, r = CHARTOROWID(s), ROWIDTONCHAR(u) = s, 'x' || r = 'x' || s FROM types WHERE s IS NOT NULL;
CREATE INDEX ON types (r);
CREATE INDEX ON types USING hash (u);
SELECT COUNT(*) FROM types a, types b WHERE a.r = b.u;
SELECT CHARTOROWID('nothing') FROM dual;
SELECT CHARTOROWID(NULL) IS NULL FROM dual;
-- the format that dumps of old versions have
SELECT rowno(r), rowoid(r), r FROM (SELECT '(16384,4294967298)'::ROWID r FROM dual);
SELECT rowno(r) FROM types;
SELECT '(1,2'::ROWID FROM dual;
DROP TABLE types;

-- PL/iSQL
DECLARE
  r ROWID;
  u UROWID;
  s VARCHAR2(18);
  p t.rowid%TYPE;
  n INT;
  CURSOR c IS SELECT rowid, id FROM t WHERE id < 4 FOR UPDATE;
BEGIN
  INSERT INTO t VALUES (2000, 'plisql') RETURNING rowid INTO r;
  s := r;
  u := s;
  p := u;
  UPDATE t SET v = v || ' r' WHERE rowid = r;
  UPDATE t SET v = v || ' u' WHERE rowid = u;
  UPDATE t SET v = v || ' s' WHERE rowid = s;
  UPDATE t SET v = v || ' p' WHERE rowid = p RETURNING v INTO s;
  RAISE INFO '%', s;
  EXECUTE IMMEDIATE 'DELETE FROM t WHERE rowid = :1' USING r;
  SELECT COUNT(*) INTO n FROM t WHERE rowid = p;
  RAISE INFO '%', n;
  FOR x IN c LOOP
    UPDATE t SET v = 'loop ' || x.id WHERE rowid = x.rowid;
  END LOOP;
  BEGIN
    r := 'abc';
  EXCEPTION WHEN OTHERS THEN
    RAISE INFO '% %', SQLCODE, SQLERRM;
  END;
END;
/
SELECT * FROM t WHERE id < 5 ORDER BY id;

-- In PostgreSQL mode, t.rowid is known, so that dumps can be restored there
CREATE VIEW dumped AS SELECT rowid AS rid, id FROM t WHERE rowid IN (SELECT rowid FROM t WHERE id = 1);
SELECT rowid AS r1 FROM t WHERE id = 1 \gset
UPDATE t SET v = 'pg' WHERE id = 1;
SET ivorysql.compatible_mode = pg;
SELECT rowid FROM t;
SELECT pg_get_viewdef('dumped');
SELECT id, v FROM t WHERE t.rowid = :'r1';
SELECT id, v FROM t WHERE t.rowid = :'r1'::text;
-- a table with its own column of that name keeps working
CREATE TABLE own (rowid int, b int);
INSERT INTO own VALUES (1, 2);
SELECT rowid, own.rowid FROM own;
SET ivorysql.compatible_mode = oracle;
SELECT rowid, own.rowid, b FROM own;
SELECT rowid, t.id FROM own, t WHERE t.id = 1;
UPDATE own SET b = 5 WHERE rowid = 1;
SELECT * FROM own;

--
-- RETURNING for partitions that do not number their rows
--
CREATE TABLE ret (id int, v int) PARTITION BY RANGE (id) WITHOUT ROWID;
CREATE TABLE ret1 PARTITION OF ret FOR VALUES FROM (0) TO (10) WITHOUT ROWID;
CREATE TABLE ret2 (x int, v int, id int) WITHOUT ROWID;
ALTER TABLE ret2 DROP COLUMN x;
ALTER TABLE ret ATTACH PARTITION ret2 FOR VALUES FROM (10) TO (20);
CREATE TABLE ret3 PARTITION OF ret FOR VALUES FROM (20) TO (30) WITH ROWID;
CREATE TABLE ret_ids (id int, r rowid);
WITH i AS (INSERT INTO ret VALUES (1, 0), (11, 0), (21, 0), (2, 0) RETURNING id, rowid AS r)
  INSERT INTO ret_ids SELECT id, r FROM i;
SELECT ret.tableoid::regclass, id, ret.rowid = r AS same FROM ret JOIN ret_ids USING (id) ORDER BY id;
-- moved to another partition
TRUNCATE ret_ids;
WITH u AS (UPDATE ret SET id = CASE id WHEN 11 THEN 3 WHEN 21 THEN 4 ELSE 12 END WHERE id IN (2, 11, 21) RETURNING id, rowid AS r)
  INSERT INTO ret_ids SELECT id, r FROM u;
SELECT ret.tableoid::regclass, id, ret.rowid = r AS same FROM ret JOIN ret_ids USING (id) ORDER BY id;
DECLARE
  r rowid;
  n int;
BEGIN
  INSERT INTO ret VALUES (5, 50) RETURNING rowid INTO r;
  SELECT v INTO n FROM ret WHERE rowid = r;
  RAISE NOTICE '%', n;
END;
/
-- ON CONFLICT
CREATE UNIQUE INDEX ret_idx ON ret (id);
TRUNCATE ret_ids;
WITH i AS (INSERT INTO ret VALUES (5, 0), (6, 0), (12, 0), (21, 0) ON CONFLICT (id) DO UPDATE SET v = ret.v + 1 RETURNING id, rowid AS r)
  INSERT INTO ret_ids SELECT id, r FROM i;
WITH i AS (INSERT INTO ret VALUES (21, 0) ON CONFLICT (id) DO UPDATE SET v = ret.v + 1 RETURNING id, rowid AS r)
  INSERT INTO ret_ids SELECT id + 100, r FROM i;
SELECT ret.tableoid::regclass, ret.id, v, ret.rowid = r AS same FROM ret JOIN ret_ids i ON ret.id = mod(i.id, 100) ORDER BY i.id;
DROP TABLE ret, ret_ids;

DROP SCHEMA rowid_tables CASCADE;
