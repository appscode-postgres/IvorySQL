--
-- COPY FROM ... (ROW_NUMBERS), and WITH ROWID together with other parameters
--
CREATE SCHEMA rowid_copy;
SET search_path = rowid_copy, public;

-- WITH ROWID and storage parameters, in both orders.  Older versions of pg_dump
-- wrote the first form.
CREATE TABLE w1 (a int) WITH ROWID
WITH (fillfactor='50');
CREATE TABLE w2 (a int) WITH (fillfactor = 50) WITH ROWID;
CREATE TABLE w3 (a int) WITHOUT ROWID WITH (fillfactor = 50);
CREATE TABLE w4 (a int) WITH (fillfactor = 50) WITHOUT ROWID;
CREATE TABLE w5 (a int) WITH (rowid, fillfactor = 50);
CREATE TABLE w6 (a int) WITH (rowid = 'true');
CREATE TABLE w7 WITH ROWID WITH (fillfactor = 50) AS SELECT 1 AS a FROM dual;
CREATE TABLE w8 (a int) PARTITION BY RANGE (a) WITH ROWID;
CREATE TABLE w9 (a int) USING heap WITH ROWID WITH (fillfactor = 50) TABLESPACE pg_default;
SELECT relname, relkind, relhasrowid, reloptions FROM pg_class
  WHERE relnamespace = 'rowid_copy'::regnamespace AND relkind IN ('r', 'p') ORDER BY relname;
CREATE TABLE bad (a int) WITH ROWID WITHOUT ROWID;

-- The first field is the row number
CREATE TABLE t (id int PRIMARY KEY, c varchar2(20)) WITH ROWID;
COPY t FROM stdin WITH (ROW_NUMBERS);
5	1	five
7	2	\N
5000000000	3	big
\.
SELECT (rowid).rowno, * FROM t ORDER BY id;
-- new rows continue after the highest number
INSERT INTO t VALUES (4, 'new') RETURNING (rowid).rowno;
-- a lower number doesn't set the sequence back
COPY t (c, id) FROM stdin WITH (ROW_NUMBERS, FORMAT csv, HEADER);
rowno,c,id
6,"six",5
\.
INSERT INTO t VALUES (6, 'new') RETURNING (rowid).rowno;
-- rows without a valid number get a new one
COPY t FROM stdin WITH (ROW_NUMBERS);
\N	10	null
0	11	zero
-1	12	negative
\.
SELECT (rowid).rowno, * FROM t ORDER BY id;
-- the index has the numbers, too
SET enable_seqscan = off;
SELECT count(*) FROM t WHERE id = (SELECT x.id FROM t x WHERE x.rowid = t.rowid);
RESET enable_seqscan;

-- Single inserts because of a trigger, filtered and wrong rows
CREATE FUNCTION trg() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF new.id = 21 THEN RETURN NULL; END IF;
  new.c := new.c || ' trigger';
  RETURN new;
END $$;
/
CREATE TRIGGER trg BEFORE INSERT ON t FOR EACH ROW EXECUTE FUNCTION trg();
COPY t FROM stdin WITH (ROW_NUMBERS, ON_ERROR ignore) WHERE id <> 22;
6000000020	20	a
6000000021	21	skipped
6000000022	22	filtered
6000000023	x	wrong
6000000024	24	b
\.
SELECT (rowid).rowno, * FROM t WHERE id >= 20 ORDER BY id;
INSERT INTO t VALUES (30, 'new') RETURNING (rowid).rowno;
DROP TRIGGER trg ON t;

-- Only the rows of the COPY get the numbers of the file
CREATE TABLE copy_log (id int, t text) WITH ROWID;
ALTER TABLE copy_log ALTER t SET STORAGE EXTERNAL;
CREATE TABLE copy_part (id int, t text) PARTITION BY RANGE (id) WITH ROWID;
CREATE TABLE copy_part1 PARTITION OF copy_part FOR VALUES FROM (0) TO (100);
CREATE FUNCTION trg_log() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  INSERT INTO copy_log VALUES (new.id, rpad(TG_WHEN, 5000, 'x'));
  INSERT INTO copy_part VALUES (new.id, TG_WHEN);
  RETURN new;
END $$;
/
CREATE TRIGGER trg1 BEFORE INSERT ON t FOR EACH ROW EXECUTE FUNCTION trg_log();
CREATE TRIGGER trg2 AFTER INSERT ON t FOR EACH ROW EXECUTE FUNCTION trg_log();
COPY t FROM stdin WITH (ROW_NUMBERS);
7000000041	41	a
7000000042	42	b
\.
SELECT (rowid).rowno, * FROM t WHERE id > 40 ORDER BY id;
SELECT (rowid).rowno, id, length(t) FROM copy_log ORDER BY 1;
SELECT (rowid).rowno, tableoid::regclass, * FROM copy_part ORDER BY 1;
DROP TRIGGER trg1 ON t;
DROP TRIGGER trg2 ON t;

-- No columns, FREEZE, wide rows, object tables
CREATE TABLE nocol () WITH ROWID;
COPY nocol FROM stdin WITH (ROW_NUMBERS);
3
4
\.
SELECT (rowid).rowno FROM nocol ORDER BY 1;
BEGIN;
TRUNCATE nocol;
COPY nocol FROM stdin WITH (ROW_NUMBERS, FREEZE);
8
\.
COMMIT;
SELECT (rowid).rowno FROM nocol ORDER BY 1;
CREATE TYPE ty AS OBJECT (id int, n int);
/
CREATE TABLE ot OF ty;
COPY ot FROM stdin WITH (ROW_NUMBERS);
4	1	10
9	2	20
\.
CREATE TABLE refs (r REF ty);
INSERT INTO refs SELECT REF(o) FROM ot o;
SELECT (DEREF(r)).id FROM refs ORDER BY 1;
SELECT r IS NULL FROM refs;
-- each ROWID is only once in an object table (the message has an OID)
\set VERBOSITY sqlstate
COPY ot FROM stdin WITH (ROW_NUMBERS);
9	3	30
\.
\set VERBOSITY default

-- Errors
COPY t FROM stdin WITH (ROW_NUMBERS);
x	40	a
\.
COPY t FROM stdin WITH (ROW_NUMBERS);
99999999999999999999	40	a
\.
COPY t FROM stdin WITH (ROW_NUMBERS);
7000000000	40
\.
COPY t FROM stdin WITH (ROW_NUMBERS);
7000000000	40	a	b
\.
COPY t FROM stdin WITH (ROW_NUMBERS, FORMAT binary);
\.
COPY t FROM stdin WITH (ROW_NUMBERS, HEADER match);
\.
COPY t FROM stdin WITH (ROW_NUMBERS, DEFAULT 'x');
\.
COPY t FROM stdin WITH (ROW_NUMBERS, ROW_NUMBERS);
\.
COPY t TO stdout WITH (ROW_NUMBERS);
COPY refs FROM stdin WITH (ROW_NUMBERS);
\.
COPY w8 FROM stdin WITH (ROW_NUMBERS);
\.
-- only the owner can choose the numbers
CREATE USER regress_rowid_copy;
GRANT USAGE ON SCHEMA rowid_copy TO regress_rowid_copy;
GRANT ALL ON t TO regress_rowid_copy;
SET ROLE regress_rowid_copy;
COPY t FROM stdin WITH (ROW_NUMBERS);
\.
RESET ROLE;

-- Foreign tables have no row numbers
CREATE FOREIGN DATA WRAPPER rowid_copy_fdw;
CREATE SERVER rowid_copy_server FOREIGN DATA WRAPPER rowid_copy_fdw;
CREATE FOREIGN TABLE ft (a int) SERVER rowid_copy_server;
ALTER FOREIGN TABLE ft SET WITH ROWID;
ALTER TABLE ft SET WITH ROWID;

SET client_min_messages = warning;
DROP SCHEMA rowid_copy CASCADE;
DROP FOREIGN DATA WRAPPER rowid_copy_fdw CASCADE;
DROP USER regress_rowid_copy;
