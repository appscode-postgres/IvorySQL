--
-- Every way to create a table WITH ROWID must give each row its own ROWID, and
-- an entry in the index.  And the sequence of the row numbers must not get in
-- the way.
--
CREATE SCHEMA rowid_create;
SET search_path = rowid_create, public;
CREATE TABLE src (a int, b varchar2(20));
INSERT INTO src SELECT i, 'row ' || i FROM generate_series(1, 2000) i;
ANALYZE src;

-- all rows, distinct ROWIDs, and rows that the index finds
CREATE FUNCTION check_rowids(tab text) RETURNS text LANGUAGE plpgsql AS $$
DECLARE
  total int8; ids int8; valid int8; found int8 := 0; ind text;
BEGIN
  EXECUTE 'SELECT count(*), count(DISTINCT rowid), count(*) FILTER (WHERE (rowid).rowno > 0) FROM ONLY ' || tab
    INTO total, ids, valid;
  SELECT min(indexrelid::regclass::text) INTO ind FROM pg_index
    WHERE indrelid = tab::regclass AND indkey::text = '-7' AND indisvalid;
  IF ind IS NOT NULL THEN
    SET LOCAL enable_seqscan = off;
    SET LOCAL enable_hashjoin = off;
    SET LOCAL enable_mergejoin = off;
    SET LOCAL enable_material = off;
    EXECUTE 'SELECT count(*) FROM src s, LATERAL (SELECT t.rowid r FROM ONLY ' || tab ||
      ' t OFFSET s.a - 1 LIMIT 1) x JOIN ONLY ' || tab || ' y ON y.rowid = x.r' INTO found;
    RESET enable_seqscan; RESET enable_hashjoin; RESET enable_mergejoin; RESET enable_material;
  END IF;
  RETURN total || ' rows, ' || ids || ' ROWIDs, ' || valid || ' valid, ' ||
    CASE WHEN ind IS NULL THEN 'no index' ELSE found || ' by index' END;
END $$;
/

CREATE TABLE c1 WITH ROWID AS SELECT * FROM src WHERE a <= 50;
SELECT check_rowids('c1');
INSERT INTO c1 VALUES (51, 'new');
SELECT check_rowids('c1');
DECLARE
  r rowid;
BEGIN
  SELECT rowid INTO r FROM c1 WHERE a = 7;
  DELETE FROM c1 WHERE rowid = r;
  RAISE NOTICE 'deleted %', SQL%ROWCOUNT;
END;
/
CREATE TABLE c2 WITH ROWID AS SELECT * FROM src WITH NO DATA;
INSERT INTO c2 SELECT * FROM src WHERE a <= 50;
SELECT check_rowids('c2');
PREPARE p AS SELECT * FROM src WHERE a <= 50;
CREATE TABLE c3 WITH ROWID AS EXECUTE p;
SELECT check_rowids('c3');
EXPLAIN (ANALYZE, COSTS OFF, TIMING OFF, SUMMARY OFF, BUFFERS OFF)
  CREATE TABLE c4 WITH ROWID AS SELECT * FROM src WHERE a <= 50;
SELECT check_rowids('c4');
CREATE UNLOGGED TABLE c5 WITH ROWID AS SELECT * FROM src WHERE a <= 50;
SELECT check_rowids('c5');
CREATE TEMP TABLE c6 WITH ROWID AS SELECT * FROM src WHERE a <= 50;
SELECT check_rowids('c6');
BEGIN
  EXECUTE IMMEDIATE 'CREATE TABLE c7 WITH ROWID AS SELECT * FROM src WHERE a <= 50';
END;
/
SELECT check_rowids('c7');
SET ivorysql.default_with_rowids = on;
CREATE TABLE c8 AS SELECT * FROM src WHERE a <= 50;
SELECT check_rowids('c8');
SELECT * INTO c9 FROM src WHERE a <= 50;
SELECT check_rowids('c9');
RESET ivorysql.default_with_rowids;
CREATE TABLE c10 WITH ROWID AS SELECT * FROM src WHERE a < 0;
SELECT check_rowids('c10');
-- with a parallel query
SET parallel_setup_cost = 0;
SET parallel_tuple_cost = 0;
SET min_parallel_table_scan_size = 0;
ALTER TABLE src SET (parallel_workers = 2);
EXPLAIN (COSTS OFF) CREATE TABLE c11 WITH ROWID AS SELECT * FROM src WHERE a % 2 = 0;
CREATE TABLE c11 WITH ROWID AS SELECT * FROM src WHERE a % 2 = 0;
RESET parallel_setup_cost;
RESET parallel_tuple_cost;
RESET min_parallel_table_scan_size;
SELECT check_rowids('c11');
-- rewrites and other changes of such a table
ALTER TABLE c11 ADD v float DEFAULT random();
ALTER TABLE c11 SET UNLOGGED;
VACUUM FULL c11;
REPACK c11;
ALTER TABLE c11 SET WITH ROWID;
SELECT check_rowids('c11');
ALTER TABLE c11 SET WITHOUT ROWID;
ALTER TABLE c11 SET WITH ROWID;
CREATE INDEX ON c11 (rowid);
SELECT check_rowids('c11');

-- with values in the TOAST table
CREATE TABLE c12 (id int PRIMARY KEY, t text) WITH ROWID;
ALTER TABLE c12 ALTER t SET STORAGE EXTERNAL;
INSERT INTO c12 SELECT a, rpad('x', 9000, 'y') FROM src WHERE a <= 5;
DELETE FROM c12 WHERE id = 2;
ALTER TABLE c12 ADD v float DEFAULT random();
SELECT check_rowids('c12');
VACUUM FULL c12;
CREATE TABLE c13 WITH ROWID AS SELECT * FROM c12;
SELECT (rowid).rowno, id, length(t) FROM c12 ORDER BY id;
SELECT check_rowids('c12'), check_rowids('c13');

-- A sequence with the same name doesn't matter
CREATE SEQUENCE s1_rowid_seq;
CREATE TABLE s1 (a int);
INSERT INTO s1 VALUES (1), (2);
ALTER TABLE s1 SET WITH ROWID;
SELECT check_rowids('s1');
SELECT s1_rowid_seq.NEXTVAL FROM dual;
-- children get their own numbers
CREATE TABLE inh1 (a int);
CREATE TABLE inh2 (b int) INHERITS (inh1);
INSERT INTO inh1 VALUES (1);
INSERT INTO inh2 VALUES (1, 1), (2, 2);
ALTER TABLE inh1 SET WITH ROWID;
SELECT check_rowids('inh1'), check_rowids('inh2');

-- The sequence follows its table
CREATE SCHEMA rowid_create2;
CREATE TABLE rowid_create2.moved WITH ROWID AS SELECT 1 AS a FROM dual;
ALTER TABLE rowid_create2.moved SET SCHEMA rowid_create;
DROP SCHEMA rowid_create2 CASCADE;
INSERT INTO moved VALUES (2);
SELECT check_rowids('moved');

-- INSERT is the only right that is needed
CREATE USER regress_rowid_owner;
CREATE USER regress_rowid_insert;
CREATE USER regress_rowid_column;
GRANT USAGE, CREATE ON SCHEMA rowid_create TO regress_rowid_owner;
GRANT USAGE ON SCHEMA rowid_create TO regress_rowid_insert, regress_rowid_column;
GRANT SELECT ON src TO PUBLIC;
SET ROLE regress_rowid_owner;
CREATE TABLE r (a int, b varchar2(20)) WITH ROWID;
CREATE TABLE r2 (a int, b varchar2(20)) PARTITION BY RANGE (a) WITH ROWID;
CREATE TABLE r2a PARTITION OF r2 FOR VALUES FROM (0) TO (100);
CREATE VIEW rv AS SELECT * FROM r;
CREATE TABLE rls (a int, b varchar2(20)) WITH ROWID;
ALTER TABLE rls ENABLE ROW LEVEL SECURITY;
CREATE POLICY pol ON rls USING (a < 10) WITH CHECK (a < 10);
CREATE PROCEDURE own_rights AUTHID DEFINER IS
BEGIN
  INSERT INTO r VALUES (30, 'definer');
END;
/
GRANT ALL ON r, r2, rv, rls TO regress_rowid_insert;
GRANT INSERT (a) ON r TO regress_rowid_column;
GRANT EXECUTE ON PROCEDURE own_rights TO regress_rowid_column;
SET ROLE regress_rowid_insert;
INSERT INTO r VALUES (1, 'insert') RETURNING (rowid).rowno;
INSERT INTO rv VALUES (2, 'view');
COPY r FROM stdin;
3	copy
\.
MERGE INTO r USING (SELECT 4 AS a FROM dual) s ON (r.a = s.a)
  WHEN NOT MATCHED THEN INSERT VALUES (s.a, 'merge');
INSERT ALL INTO r VALUES (a, 'all') INTO r2 VALUES (a, 'all') SELECT 5 AS a FROM dual;
INSERT INTO r2 VALUES (6, 'partition');
INSERT INTO rls VALUES (7, 'policy');
INSERT INTO rls VALUES (17, 'policy');
SELECT (rowid).rowno, * FROM rls;
SET ROLE regress_rowid_column;
INSERT INTO r (a) VALUES (20);
INSERT INTO r VALUES (21, 'x');
CALL own_rights();
SET ROLE regress_rowid_insert;
SELECT (rowid).rowno, * FROM r ORDER BY 1;
SELECT (rowid).rowno, * FROM r2 ORDER BY 1;

-- but the sequence is for nobody else
SELECT r_rowid_seq.NEXTVAL FROM dual;
SELECT r_rowid_seq.CURRVAL FROM dual;
SELECT nextval('r_rowid_seq');
SELECT currval('r_rowid_seq');
SELECT setval('r_rowid_seq', 1);
SET ROLE regress_rowid_owner;
SELECT nextval('r_rowid_seq');
SELECT currval('r_rowid_seq');
GRANT ALL ON SEQUENCE r_rowid_seq TO regress_rowid_insert;
ALTER SEQUENCE r_rowid_seq RESTART;
ALTER SEQUENCE r_rowid_seq OWNED BY NONE;
ALTER SEQUENCE r_rowid_seq RENAME TO x;
ALTER TABLE r_rowid_seq RENAME TO x;
ALTER SEQUENCE r_rowid_seq SET SCHEMA public;
ALTER SEQUENCE r_rowid_seq OWNER TO regress_rowid_owner;
DROP SEQUENCE r_rowid_seq;
DROP SEQUENCE r_rowid_seq CASCADE;
SELECT sequence_name FROM user_sequences ORDER BY 1;
SELECT sequence_name FROM all_sequences WHERE sequence_owner = 'REGRESS_ROWID_OWNER' ORDER BY 1;
SELECT object_name, object_type FROM user_objects WHERE object_type = 'SEQUENCE' ORDER BY 1;
SET ROLE regress_rowid_insert;
SELECT setval('r_rowid_seq', 1);
SELECT nextval('r_rowid_seq');
RESET ROLE;

-- INSERT doesn't change what lastval() returns
CREATE SEQUENCE userseq START WITH 500;
CREATE TABLE lv (a int8 DEFAULT nextval('userseq')) WITH ROWID;
INSERT INTO lv DEFAULT VALUES;
SELECT lastval(), a FROM lv;

-- A table without the sequence, as CREATE TABLE AS made it in older versions.
-- Its rows had the number 0.
CREATE TABLE old WITH ROWID AS SELECT * FROM src WHERE a <= 3;
DELETE FROM pg_depend WHERE refobjid = 'old'::regclass AND objid = 'old_rowid_seq'::regclass;
DROP SEQUENCE old_rowid_seq;
SELECT c.oid::regclass AS affected FROM pg_class c
  WHERE c.relhasrowid AND c.relkind IN ('r', 'p') AND NOT EXISTS
    (SELECT 1 FROM pg_depend d JOIN pg_class s ON s.oid = d.objid
      WHERE d.classid = 'pg_class'::regclass AND d.refclassid = 'pg_class'::regclass
        AND d.refobjid = c.oid AND s.relkind = 'S' AND s.relhasrowid)
  ORDER BY 1;
INSERT INTO old VALUES (4, 'x');
COPY old FROM stdin;
4	x
\.
ALTER TABLE old SET WITHOUT ROWID;
ALTER TABLE old SET WITH ROWID;
CREATE INDEX ON old (rowid);
INSERT INTO old VALUES (4, 'x');
SELECT check_rowids('old');

SET client_min_messages = warning;
DROP SCHEMA rowid_create CASCADE;
DROP USER regress_rowid_owner;
DROP USER regress_rowid_insert;
DROP USER regress_rowid_column;
