--
-- Oracle partitioned tables
--
CREATE SCHEMA ora_part;
SET search_path = ora_part, public;
SET datestyle = 'ISO, YMD';

-- shows the partitions of a table with their Oracle names and bounds
CREATE VIEW ora_part.parts AS
  SELECT i.inhparent::regclass::text AS tab, c.relname,
         (SELECT option_value FROM pg_options_to_table(c.reloptions)
          WHERE option_name = 'partition_name') AS partname,
         pg_get_expr(c.relpartbound, c.oid) AS bound, c.oid AS relid
  FROM pg_class c JOIN pg_inherits i ON i.inhrelid = c.oid
  WHERE c.relkind IN ('r', 'p') AND c.relispartition;

--
-- Range partitions
--
CREATE TABLE sales (id NUMBER, d DATE, amount NUMBER(10,2))
PARTITION BY RANGE (d) (
  PARTITION p2023 VALUES LESS THAN (TO_DATE('2024-01-01', 'YYYY-MM-DD')),
  PARTITION p2024 VALUES LESS THAN (DATE '2025-01-01'),
  PARTITION p2025 VALUES LESS THAN (DATE '2025-01-01' + 365),
  PARTITION pmax VALUES LESS THAN (MAXVALUE)
);
SELECT tab, relname, partname, bound FROM parts WHERE tab = 'sales' ORDER BY relid;

-- a value equal to the bound goes to the next partition, NULL to MAXVALUE
INSERT INTO sales VALUES
  (1, DATE '2023-05-05', 10), (2, DATE '2024-01-01', 20),
  (3, DATE '2024-12-31', 30), (4, DATE '2025-01-01', 40),
  (5, DATE '2099-01-01', 50), (6, NULL, 60);
SELECT tableoid::regclass, * FROM sales ORDER BY id;

-- pruning
EXPLAIN (COSTS OFF) SELECT * FROM sales WHERE d = DATE '2024-06-01';
EXPLAIN (COSTS OFF) SELECT * FROM sales WHERE d < DATE '2024-06-01';
EXPLAIN (COSTS OFF) SELECT * FROM sales WHERE d IS NULL;

-- the partition extension clause
SELECT * FROM sales PARTITION (p2024) ORDER BY id;
SELECT s.id FROM sales PARTITION (p2024) s WHERE s.amount > 20;
SELECT * FROM sales PARTITION FOR (DATE '2023-12-31');
SELECT * FROM sales PARTITION FOR (NULL) ORDER BY id;
SELECT a.id, b.id FROM sales PARTITION (p2023) a, sales PARTITION (p2025) b;
INSERT INTO sales PARTITION (p2023) VALUES (7, DATE '2022-01-01', 70);
INSERT INTO sales PARTITION (p2023) (id, d) VALUES (8, DATE '2024-01-01');
UPDATE sales PARTITION (p2023) SET amount = amount + 1;
UPDATE sales PARTITION (p2023) SET d = DATE '2024-02-02' WHERE id = 7;
DELETE FROM sales PARTITION (p2023) WHERE id = 7;
MERGE INTO sales PARTITION (p2024) t USING (SELECT 2 AS id FROM dual) s
  ON (t.id = s.id) WHEN MATCHED THEN UPDATE SET amount = 0;
SELECT * FROM sales ORDER BY id;
SELECT * FROM sales PARTITION (nope);
SELECT * FROM sales SUBPARTITION (p2024);
SELECT * FROM parts PARTITION (p2024);
WITH sales AS (SELECT 1 AS one FROM dual) SELECT * FROM sales;

-- "partition" is still a name
SELECT partition.id FROM sales partition WHERE partition.id = 1;
SELECT partition.a FROM sales AS partition (a, b) WHERE a = 1;
SELECT id AS partition FROM sales WHERE id = 1 FOR UPDATE;

-- several key columns, where NULL is in no partition
CREATE TABLE multi (y NUMBER, m NUMBER) PARTITION BY RANGE (y, m) (
  PARTITION h1 VALUES LESS THAN (2025, 3 + 4),
  PARTITION h2 VALUES LESS THAN (2025, MAXVALUE),
  PARTITION rest VALUES LESS THAN (MAXVALUE, MAXVALUE)
);
SELECT tab, relname, partname, bound FROM parts WHERE tab = 'multi' ORDER BY relid;
INSERT INTO multi VALUES (2024, 12), (2025, 6), (2025, 7), (2026, 1);
SELECT tableoid::regclass, * FROM multi ORDER BY y, m;
SELECT * FROM multi PARTITION FOR (2025, 11);
INSERT INTO multi VALUES (2025, NULL);
INSERT INTO multi VALUES (NULL, 1);

-- without MAXVALUE, there is no place for higher values and NULL
CREATE TABLE nomax (a NUMBER) PARTITION BY RANGE (a) (
  PARTITION p1 VALUES LESS THAN (10));
INSERT INTO nomax VALUES (10);
INSERT INTO nomax VALUES (NULL);
SELECT * FROM nomax PARTITION FOR (10);

-- errors
CREATE TABLE e (a NUMBER) PARTITION BY RANGE (a) (
  PARTITION p1 VALUES LESS THAN (10), PARTITION p2 VALUES LESS THAN (10));
CREATE TABLE e (a NUMBER) PARTITION BY RANGE (a) (
  PARTITION p1 VALUES LESS THAN (MAXVALUE), PARTITION p2 VALUES LESS THAN (10));
CREATE TABLE e (a NUMBER) PARTITION BY RANGE (a) (
  PARTITION p1 VALUES LESS THAN (1), PARTITION p1 VALUES LESS THAN (2));
CREATE TABLE e (a NUMBER) PARTITION BY RANGE (a) (PARTITION p1 VALUES LESS THAN (1, 2));
CREATE TABLE e (a NUMBER) PARTITION BY RANGE (a) (PARTITION p1 VALUES LESS THAN (NULL));
CREATE TABLE e (a NUMBER) PARTITION BY RANGE (a) (PARTITION p1 VALUES LESS THAN (a));
CREATE TABLE e (a NUMBER) PARTITION BY RANGE (a) (PARTITION p1 VALUES (1));
CREATE TABLE e (a NUMBER) PARTITION BY RANGE (a) (PARTITION p1);
CREATE TABLE e (a NUMBER) PARTITION BY RANGE (a) PARTITIONS 3;
CREATE TABLE e (a NUMBER) PARTITION BY RANGE (b) (PARTITION p1 VALUES LESS THAN (1));
CREATE TABLE e (a NUMBER) PARTITION BY RANGE (a) (
  PARTITION p1 VALUES LESS THAN (1) (SUBPARTITION s1));
CREATE TEMPORARY TABLE e (a NUMBER) PARTITION BY RANGE (a) (
  PARTITION p1 VALUES LESS THAN (1));
CREATE TABLE e (d DATE) PARTITION BY RANGE (d)
  INTERVAL (NUMTOYMINTERVAL(1, 'MONTH'))
  (PARTITION p1 VALUES LESS THAN (DATE '2025-01-01'));
CREATE TABLE e (a NUMBER) PARTITION BY REFERENCE (fk);
CREATE TABLE e (a NUMBER) PARTITION BY SYSTEM (PARTITION p1, PARTITION p2);
CREATE TABLE e (a NUMBER PRIMARY KEY, b NUMBER) PARTITION BY RANGE (b) (
  PARTITION p1 VALUES LESS THAN (1));

--
-- List partitions
--
CREATE TABLE cust (id NUMBER, country VARCHAR2(10)) PARTITION BY LIST (country) (
  PARTITION p_eu VALUES ('DE', 'FR'),
  PARTITION p_null VALUES (NULL),
  PARTITION p_other VALUES (DEFAULT)
);
SELECT tab, relname, partname, bound FROM parts WHERE tab = 'cust' ORDER BY relid;
INSERT INTO cust VALUES (1, 'DE'), (2, 'FR'), (3, NULL), (4, 'US'), (5, '');
SELECT tableoid::regclass, * FROM cust ORDER BY id;
EXPLAIN (COSTS OFF) SELECT * FROM cust WHERE country = 'FR';
SELECT * FROM cust PARTITION FOR ('CA');
CREATE TABLE e (a NUMBER) PARTITION BY LIST (a) (
  PARTITION p1 VALUES (DEFAULT), PARTITION p2 VALUES (1));
CREATE TABLE e (a NUMBER) PARTITION BY LIST (a) (
  PARTITION p1 VALUES (1), PARTITION p2 VALUES (2, 1));
CREATE TABLE e (a NUMBER) PARTITION BY LIST (a) (PARTITION p1 VALUES LESS THAN (1));

--
-- Hash partitions
--
CREATE TABLE hash1 (a NUMBER) PARTITION BY HASH (a) PARTITIONS 4;
CREATE TABLE hash2 (a NUMBER, b DATE) PARTITION BY HASH (a, b) (
  PARTITION h1, PARTITION h2, PARTITION);
SELECT tab, relname, partname, bound FROM parts WHERE tab LIKE 'hash%' ORDER BY relid;
INSERT INTO hash1 SELECT i FROM generate_series(1, 100) i;
INSERT INTO hash1 VALUES (NULL);
SELECT count(*), count(DISTINCT tableoid) FROM hash1;
SELECT * FROM hash1 PARTITION FOR (42) WHERE a = 42;
CREATE TABLE e (a NUMBER) PARTITION BY HASH (a) PARTITIONS 0;
CREATE TABLE e (a NUMBER) PARTITION BY HASH (a) (PARTITION p1 VALUES (1));
ALTER TABLE hash1 ADD PARTITION p5;
ALTER TABLE hash1 DROP PARTITION sys_p1;
ALTER TABLE hash1 SPLIT PARTITION sys_p1 AT (1);
ALTER TABLE hash1 MERGE PARTITIONS sys_p1, sys_p2;

--
-- Subpartitions
--
CREATE TABLE comp (id NUMBER, d DATE, country VARCHAR2(10))
PARTITION BY RANGE (d) SUBPARTITION BY LIST (country)
SUBPARTITION TEMPLATE (
  SUBPARTITION eu VALUES ('DE', 'FR'),
  SUBPARTITION other VALUES (DEFAULT))
( PARTITION p1 VALUES LESS THAN (DATE '2025-01-01'),
  PARTITION p2 VALUES LESS THAN (DATE '2026-01-01') (
    SUBPARTITION p2_de VALUES ('DE'),
    SUBPARTITION p2_rest VALUES (DEFAULT)),
  PARTITION p3 VALUES LESS THAN (MAXVALUE));
CREATE TABLE comp2 (a NUMBER, b NUMBER)
PARTITION BY LIST (a) SUBPARTITION BY HASH (b) SUBPARTITIONS 2
( PARTITION p1 VALUES (1),
  PARTITION p2 VALUES (2) SUBPARTITIONS 1,
  PARTITION p3 VALUES (3) (SUBPARTITION s1, SUBPARTITION s2));
CREATE TABLE comp3 (a NUMBER, b NUMBER)
PARTITION BY HASH (a) SUBPARTITION BY RANGE (b) (
  PARTITION p1 (SUBPARTITION r1 VALUES LESS THAN (10),
                SUBPARTITION r2 VALUES LESS THAN (20)),
  PARTITION p2);
SELECT tab, relname, partname, bound FROM parts WHERE tab LIKE 'comp%' ORDER BY relid;
INSERT INTO comp VALUES
  (1, DATE '2024-01-01', 'DE'), (2, DATE '2025-01-01', 'DE'),
  (3, DATE '2025-01-01', 'FR'), (4, NULL, NULL);
SELECT tableoid::regclass, * FROM comp ORDER BY id;
SELECT * FROM comp PARTITION (p2) ORDER BY id;
SELECT * FROM comp SUBPARTITION (p2_rest);
EXPLAIN (COSTS OFF) SELECT * FROM comp WHERE d = DATE '2025-06-01' AND country = 'DE';
CREATE TABLE e (a NUMBER, b NUMBER) PARTITION BY RANGE (a) SUBPARTITION BY HASH (b) (
  PARTITION p1 VALUES LESS THAN (1) (SUBPARTITION s),
  PARTITION p2 VALUES LESS THAN (2) (SUBPARTITION s));

--
-- ALTER TABLE ... PARTITION
--
CREATE INDEX sales_id ON sales (id);
CREATE TABLE rng (a NUMBER, b VARCHAR2(10)) PARTITION BY RANGE (a) (
  PARTITION p1 VALUES LESS THAN (10), PARTITION p2 VALUES LESS THAN (20));
CREATE INDEX rng_b ON rng (b);
ALTER TABLE rng ADD PARTITION p3 VALUES LESS THAN (30);
ALTER TABLE rng ADD PARTITION p2 VALUES LESS THAN (40);
ALTER TABLE rng ADD PARTITION p4 VALUES LESS THAN (30);
ALTER TABLE rng ADD PARTITION p4 VALUES LESS THAN (40),
                    PARTITION pm VALUES LESS THAN (MAXVALUE);
ALTER TABLE rng ADD PARTITION p5 VALUES LESS THAN (50);
INSERT INTO rng SELECT i, 'r' || i FROM generate_series(5, 55, 10) i;
INSERT INTO rng VALUES (NULL, 'null');

-- the range of a dropped partition goes to the next one
ALTER TABLE rng DROP PARTITION p2;
INSERT INTO rng VALUES (15, 'new');
SELECT tableoid::regclass, * FROM rng ORDER BY a;
SELECT tab, relname, partname, bound FROM parts WHERE tab = 'rng' ORDER BY relid;
ALTER TABLE rng DROP PARTITION p4 UPDATE GLOBAL INDEXES;
INSERT INTO rng VALUES (35, 'new');
SELECT * FROM rng PARTITION (pm) ORDER BY a;

-- split
ALTER TABLE rng SPLIT PARTITION pm AT (40) INTO (PARTITION p4, PARTITION pm);
ALTER TABLE rng SPLIT PARTITION p3 AT (20);
ALTER TABLE rng SPLIT PARTITION p4 AT (30);
ALTER TABLE rng SPLIT PARTITION p4 AT (40);
ALTER TABLE rng SPLIT PARTITION p4 VALUES (35);
ALTER TABLE rng SPLIT PARTITION p4 AT (35) INTO (PARTITION x, PARTITION p1);
SELECT tableoid::regclass, * FROM rng ORDER BY a;
SELECT tab, relname, partname, bound FROM parts WHERE tab = 'rng' ORDER BY relid;

-- merge
ALTER TABLE rng MERGE PARTITIONS p1, p4;
ALTER TABLE rng MERGE PARTITIONS p1, p1;
ALTER TABLE rng MERGE PARTITIONS sys_p1, sys_p2 INTO PARTITION p2;
ALTER TABLE rng MERGE PARTITIONS p4, pm INTO PARTITION pm;
SELECT tableoid::regclass, * FROM rng ORDER BY a;

-- rename: the relation follows, but its own name doesn't matter
ALTER TABLE rng RENAME PARTITION p2 TO p1;
ALTER TABLE rng RENAME PARTITION p2 TO "Two";
SELECT * FROM rng PARTITION ("Two") ORDER BY a;
ALTER TABLE rng RENAME TO rng2;
ALTER TABLE rng_p1 RENAME TO something_else;
SELECT * FROM rng2 PARTITION (p1);
SELECT tab, relname, partname FROM parts WHERE tab = 'rng2' ORDER BY relid;

-- truncate
ALTER TABLE rng2 TRUNCATE PARTITION p1 DROP STORAGE UPDATE INDEXES;
SELECT count(*) FROM rng2 PARTITION (p1);
SELECT count(*) FROM rng2;

-- each partition has got the index
SELECT count(*) FROM pg_index WHERE indrelid IN (SELECT relid FROM parts WHERE tab = 'rng2');

ALTER TABLE rng2 DROP PARTITION p1;
ALTER TABLE rng2 DROP PARTITION "Two";
ALTER TABLE rng2 DROP PARTITION pm;
ALTER TABLE rng2 DROP PARTITION nope;
ALTER TABLE parts DROP PARTITION p1;
ALTER TABLE IF EXISTS nope DROP PARTITION p1;

-- list partitions
ALTER TABLE cust ADD PARTITION p_us VALUES ('US');
ALTER TABLE cust SPLIT PARTITION p_other VALUES ('US', 'CA')
  INTO (PARTITION p_na, PARTITION p_other);
ALTER TABLE cust SPLIT PARTITION p_other VALUES ('DE') INTO (PARTITION x, PARTITION y);
ALTER TABLE cust SPLIT PARTITION p_na VALUES ('US', 'MX');
ALTER TABLE cust SPLIT PARTITION p_na VALUES ('US', 'CA');
ALTER TABLE cust SPLIT PARTITION p_na AT ('US');
ALTER TABLE cust MERGE PARTITIONS p_eu, p_null INTO PARTITION p_eu;
ALTER TABLE cust DROP PARTITION p_other;
ALTER TABLE cust ADD PARTITION p_asia VALUES ('JP', 'CN');
SELECT tab, relname, partname, bound FROM parts WHERE tab = 'cust' ORDER BY relid;
SELECT tableoid::regclass, * FROM cust ORDER BY id;

-- subpartitions
ALTER TABLE comp SPLIT PARTITION p3 AT (DATE '2027-01-01');
ALTER TABLE comp MERGE PARTITIONS p1, p2;
ALTER TABLE comp DROP PARTITION p3;
ALTER TABLE comp ADD PARTITION p3 VALUES LESS THAN (DATE '2027-01-01');
ALTER TABLE comp ADD PARTITION p3 VALUES LESS THAN (DATE '2027-01-01') (
  SUBPARTITION p3_a VALUES ('DE'), SUBPARTITION p3_b VALUES (DEFAULT));
ALTER TABLE comp DROP PARTITION p2;
INSERT INTO comp VALUES (2, DATE '2025-01-01', 'DE'), (3, DATE '2025-01-01', 'FR');
ALTER TABLE comp SPLIT SUBPARTITION p3_b VALUES ('FR')
  INTO (SUBPARTITION p3_fr, SUBPARTITION p3_b);
ALTER TABLE comp MERGE SUBPARTITIONS p3_a, p3_fr INTO SUBPARTITION p3_eu;
ALTER TABLE comp RENAME SUBPARTITION p3_eu TO p3_e;
ALTER TABLE comp TRUNCATE SUBPARTITION p1_eu;
ALTER TABLE comp DROP SUBPARTITION p3_b;
SELECT tab, relname, partname, bound FROM parts WHERE tab IN ('comp', 'comp_p1', 'comp_p3') ORDER BY relid;
SELECT tableoid::regclass, * FROM comp ORDER BY id;

-- a query on a subpartition keeps the partition from losing it
BEGIN;
SELECT count(*) FROM comp SUBPARTITION (p1_eu);
SELECT DISTINCT mode FROM pg_locks WHERE relation = 'comp_p1'::regclass AND pid = pg_backend_pid();
COMMIT;

-- new partitions number the rows that move to them
CREATE TABLE rid (a NUMBER) PARTITION BY RANGE (a) (
  PARTITION p1 VALUES LESS THAN (10), PARTITION p2 VALUES LESS THAN (20)) WITH ROWID;
CREATE VIEW rid_rows AS SELECT tableoid::regclass AS part, (rowid).rowno, a FROM rid;
CREATE VIEW rid_indexes AS SELECT indrelid::regclass AS part, indkey, indisunique, indisvalid
  FROM pg_index WHERE indrelid IN (SELECT inhrelid FROM pg_inherits WHERE inhparent = 'rid'::regclass);
INSERT INTO rid VALUES (1), (2), (6), (7), (11), (12);
DELETE FROM rid WHERE a = 1;
CREATE TABLE rid_old AS SELECT a, rowid AS r FROM rid;
ALTER TABLE rid SPLIT PARTITION p1 AT (5) INTO (PARTITION p1a, PARTITION p1b);
SELECT * FROM rid_rows ORDER BY a;
ALTER TABLE rid MERGE PARTITIONS p1b, p2 INTO PARTITION p2;
INSERT INTO rid VALUES (3), (13);
SELECT * FROM rid_rows ORDER BY a;
SELECT * FROM rid_indexes ORDER BY part::text;
-- a ROWID from before finds no other row
SELECT o.a, rid.a FROM rid_old o JOIN rid ON ROWIDTOCHAR(rid.rowid) = ROWIDTOCHAR(o.r) ORDER BY 1;
-- both tables of an exchange get new numbers
CREATE TABLE rid_stage (a NUMBER) WITH ROWID;
CREATE TABLE rid_plain (a NUMBER);
INSERT INTO rid_stage VALUES (4);
INSERT INTO rid_plain VALUES (0), (1);
TRUNCATE rid_old;
INSERT INTO rid_old SELECT a, rowid FROM rid UNION ALL SELECT a, rowid FROM rid_stage;
ALTER TABLE rid EXCHANGE PARTITION p1a WITH TABLE rid_stage;
SELECT * FROM rid_rows ORDER BY a;
SELECT (rowid).rowno, a FROM rid_stage ORDER BY a;
SELECT o.a, t.a FROM rid_old o JOIN (SELECT rowid AS r, a FROM rid UNION ALL SELECT rowid, a FROM rid_stage) t ON t.r = o.r ORDER BY 1;
-- also if only one of them had some
ALTER TABLE rid EXCHANGE PARTITION p1a WITH TABLE rid_plain;
SELECT * FROM rid_rows ORDER BY a;
SELECT a FROM rid_plain;
SELECT p.a FROM rid_plain p WHERE rowid = (SELECT rowid FROM rid_plain);
INSERT INTO rid VALUES (3);
SELECT count(*), count(DISTINCT rowid) FROM rid;
SELECT * FROM rid_indexes ORDER BY part::text;
DROP VIEW rid_rows, rid_indexes;
DROP TABLE rid, rid_old, rid_stage, rid_plain;

-- exchange
CREATE TABLE ref (id NUMBER PRIMARY KEY);
INSERT INTO ref VALUES (1), (2);
CREATE TABLE exch (a NUMBER, r NUMBER REFERENCES ref, t VARCHAR2(4000) NOT NULL,
                   PRIMARY KEY (a), CHECK (a > 0))
PARTITION BY RANGE (a) (
  PARTITION p1 VALUES LESS THAN (10), PARTITION p2 VALUES LESS THAN (20));
CREATE TABLE stage (a NUMBER, r NUMBER, t VARCHAR2(4000));
CREATE INDEX stage_t ON stage (r);
INSERT INTO exch VALUES (1, 1, 'part'), (11, 1, 'other');
INSERT INTO stage VALUES (2, 2, (SELECT string_agg(md5(i::text), '') FROM generate_series(1, 100) i));
ALTER TABLE exch EXCHANGE PARTITION p1 WITH TABLE stage INCLUDING INDEXES WITH VALIDATION;
SELECT tableoid::regclass, a, r, length(t) FROM exch ORDER BY a;
SELECT a, r, t FROM stage;
SET enable_seqscan = off;
SET enable_bitmapscan = off;
EXPLAIN (COSTS OFF) SELECT a FROM stage WHERE r = 1;
SELECT a FROM stage WHERE r = 1;
SELECT a FROM exch WHERE a = 2;
SELECT a FROM exch WHERE a = 1;
RESET enable_seqscan;
RESET enable_bitmapscan;
-- the rows must satisfy the constraints, even if told otherwise
UPDATE stage SET a = 15;
ALTER TABLE exch EXCHANGE PARTITION p1 WITH TABLE stage WITHOUT VALIDATION;
UPDATE stage SET a = -1;
ALTER TABLE exch EXCHANGE PARTITION p1 WITH TABLE stage;
UPDATE stage SET a = 1, r = 3;
ALTER TABLE exch EXCHANGE PARTITION p1 WITH TABLE stage;
UPDATE stage SET r = 1, t = NULL;
ALTER TABLE exch EXCHANGE PARTITION p1 WITH TABLE stage;
UPDATE stage SET t = 'x';
INSERT INTO stage SELECT * FROM stage;
ALTER TABLE exch EXCHANGE PARTITION p1 WITH TABLE stage;
SELECT tableoid::regclass, a, r, length(t) FROM exch ORDER BY a;
-- unsuitable tables
CREATE TABLE stage2 (a NUMBER, r VARCHAR2(10), t VARCHAR2(4000));
ALTER TABLE exch EXCHANGE PARTITION p1 WITH TABLE stage2;
ALTER TABLE exch EXCHANGE PARTITION p1 WITH TABLE ref;
ALTER TABLE exch EXCHANGE PARTITION p1 WITH TABLE exch_p2;
ALTER TABLE exch EXCHANGE PARTITION p1 WITH TABLE parts;
ALTER TABLE comp EXCHANGE PARTITION p1 WITH TABLE stage;

-- Storage that is new in the transaction: an exchange in a subtransaction must
-- not make the old storage look like new once it is rolled back, or TRUNCATE
-- would not be undone.
CREATE TABLE sub (a NUMBER) PARTITION BY RANGE (a) (PARTITION p1 VALUES LESS THAN (10));
INSERT INTO sub VALUES (1);
BEGIN;
CREATE TABLE substage (a NUMBER);
INSERT INTO substage VALUES (2);
SAVEPOINT s;
ALTER TABLE sub EXCHANGE PARTITION p1 WITH TABLE substage;
ROLLBACK TO s;
RELEASE s;
TRUNCATE sub_p1;
ROLLBACK;
SELECT * FROM sub;
BEGIN;
CREATE TABLE substage (a NUMBER);
INSERT INTO substage VALUES (2);
ALTER TABLE sub EXCHANGE PARTITION p1 WITH TABLE substage;
SELECT * FROM sub;
ROLLBACK;
SELECT * FROM sub;
DROP TABLE sub;

-- foreign keys that reference a partitioned table
CREATE TABLE child (a NUMBER REFERENCES exch);
INSERT INTO child VALUES (2);
INSERT INTO child VALUES (3);
ALTER TABLE exch DROP PARTITION p1;
ALTER TABLE exch TRUNCATE PARTITION p1;
ALTER TABLE exch EXCHANGE PARTITION p1 WITH TABLE stage;
DROP TABLE child;

-- columns named "partition"
CREATE TABLE cols (partition NUMBER, subpartition NUMBER, less NUMBER, exchange NUMBER);
ALTER TABLE cols RENAME partition TO partition2;
ALTER TABLE cols ADD partition VARCHAR2(10);
ALTER TABLE cols DROP partition;
ALTER TABLE cols ADD COLUMN partition text, DROP COLUMN subpartition;
SELECT partition, less, exchange FROM cols;
DROP TABLE cols;

--
-- Modifying a partition
--
-- statement-level triggers of the table would not fire
CREATE TABLE trg (a NUMBER) PARTITION BY RANGE (a) (PARTITION p1 VALUES LESS THAN (10));
CREATE VIEW trg_view AS SELECT * FROM trg PARTITION (p1);
CREATE FUNCTION trg_func() RETURNS trigger LANGUAGE plpgsql AS
  $$ BEGIN RAISE NOTICE '% %', tg_level, tg_op; RETURN new; END $$;
/
PREPARE trg_insert AS INSERT INTO trg PARTITION (p1) VALUES (1);
; EXECUTE trg_insert;
CREATE TRIGGER trg_row BEFORE INSERT ON trg FOR EACH ROW EXECUTE FUNCTION trg_func();
; EXECUTE trg_insert;
CREATE TRIGGER trg_stmt AFTER INSERT ON trg EXECUTE FUNCTION trg_func();
; EXECUTE trg_insert;
INSERT INTO trg VALUES (2);
INSERT INTO trg PARTITION (p1) VALUES (3);
INSERT INTO trg_view VALUES (3);
MERGE INTO trg PARTITION (p1) t USING (SELECT 3 AS a FROM dual) s
  ON (t.a = s.a) WHEN NOT MATCHED THEN INSERT VALUES (s.a);
UPDATE trg PARTITION (p1) SET a = 4 WHERE a = 2;
DELETE FROM trg PARTITION (p1) WHERE a = 4;
ALTER TABLE trg DISABLE TRIGGER trg_stmt;
INSERT INTO trg PARTITION (p1) VALUES (3);
DEALLOCATE trg_insert;
DROP TABLE trg CASCADE;
DROP FUNCTION trg_func;
-- an attached partition can have its columns in another order
CREATE TABLE ord (a NUMBER, b NUMBER) PARTITION BY LIST (a) (PARTITION p1 VALUES (1));
CREATE TABLE ord2 (b NUMBER, a NUMBER);
ALTER TABLE ord ATTACH PARTITION ord2 FOR VALUES IN (2);
INSERT INTO ord PARTITION (ord2) VALUES (2, 1);
SELECT * FROM ord PARTITION (ord2);
DROP TABLE ord;

-- hierarchical query on a partition
CREATE TABLE tree (id NUMBER, parent NUMBER) PARTITION BY RANGE (id) (
  PARTITION p1 VALUES LESS THAN (10), PARTITION p2 VALUES LESS THAN (20));
INSERT INTO tree VALUES (1, NULL), (2, 1), (3, 2), (11, 1);
SELECT LEVEL, id FROM tree START WITH parent IS NULL
  CONNECT BY PRIOR id = parent ORDER SIBLINGS BY id;
SELECT LEVEL, id FROM tree PARTITION (p1) START WITH parent IS NULL
  CONNECT BY PRIOR id = parent ORDER SIBLINGS BY id;
DROP TABLE tree;

--
-- PostgreSQL's syntax still works, and both can be used together
--
CREATE TABLE pg (a int, b text) PARTITION BY RANGE (a);
CREATE TABLE pg1 PARTITION OF pg FOR VALUES FROM (0) TO (10);
CREATE TABLE pg2 PARTITION OF pg FOR VALUES FROM (10) TO (20) WITH (partition_name = 'second');
CREATE TABLE pg3 PARTITION OF pg FOR VALUES FROM (20) TO (30) WITH (partition_name = 'second');
CREATE TABLE pg4 PARTITION OF pg FOR VALUES FROM (30) TO (40) WITH (partition_name = '');
INSERT INTO pg VALUES (1), (11), (21);
SELECT * FROM pg PARTITION (pg1);
SELECT * FROM pg PARTITION (second);
ALTER TABLE pg3 SET (partition_name = 'third');
SELECT * FROM pg PARTITION (second);
ALTER TABLE pg SPLIT PARTITION pg1 INTO
  (PARTITION pg1a FOR VALUES FROM (0) TO (5), PARTITION pg1b FOR VALUES FROM (5) TO (10));
ALTER TABLE pg MERGE PARTITIONS (pg1a, pg1b) INTO pg1;
ALTER TABLE pg DETACH PARTITION pg1;
ALTER TABLE pg ATTACH PARTITION pg1 FOR VALUES FROM (0) TO (10);
ALTER TABLE pg ADD PARTITION fourth VALUES LESS THAN (40);
SELECT tab, relname, partname, bound FROM parts WHERE tab = 'pg' ORDER BY relname COLLATE "C";

--
-- Names that are long or taken
--
CREATE TABLE long_table_name_long_table_name_long_table_name (a NUMBER)
PARTITION BY RANGE (a) (
  PARTITION long_partition_name_long_partition_name_1 VALUES LESS THAN (1),
  PARTITION long_partition_name_long_partition_name_2 VALUES LESS THAN (2));
CREATE TABLE taken_p1 (a NUMBER);
CREATE TABLE taken (a NUMBER) PARTITION BY LIST (a) (
  PARTITION p1 VALUES (1), PARTITION "p 2" VALUES (2), PARTITION VALUES (3));
SELECT tab, relname, partname, bound FROM parts
  WHERE tab LIKE 'long%' OR tab = 'taken' ORDER BY relid;
INSERT INTO long_table_name_long_table_name_long_table_name VALUES (0), (1);
SELECT * FROM long_table_name_long_table_name_long_table_name
  PARTITION (long_partition_name_long_partition_name_2);

--
-- Synonyms
--
CREATE SYNONYM syn FOR sales;
SELECT syn.id FROM syn PARTITION (p2024) ORDER BY syn.id;
UPDATE syn PARTITION (p2024) SET amount = 1 WHERE syn.id = 2;
SELECT * FROM syn PARTITION (nope);
ALTER TABLE syn DROP PARTITION p2024;
DROP SYNONYM syn;
-- a partition can't have the name of a synonym
CREATE SYNONYM nomax_p2 FOR sales;
ALTER TABLE nomax ADD PARTITION p2 VALUES LESS THAN (20);
ALTER TABLE nomax RENAME PARTITION p1 TO p2;
DROP SYNONYM nomax_p2;

--
-- Tablespaces
--
SET allow_in_place_tablespaces = true;
SET ivorysql.enable_emptystring_to_NULL = off;
CREATE TABLESPACE regress_ora_part_ts1 LOCATION '';
CREATE TABLESPACE regress_ora_part_ts2 LOCATION '';
RESET ivorysql.enable_emptystring_to_NULL;
CREATE TABLE tbs (a NUMBER) TABLESPACE regress_ora_part_ts1 PARTITION BY RANGE (a) (
  PARTITION p1 VALUES LESS THAN (1) TABLESPACE regress_ora_part_ts2,
  PARTITION p2 VALUES LESS THAN (2));
ALTER TABLE tbs ADD PARTITION p3 VALUES LESS THAN (10) TABLESPACE regress_ora_part_ts2;
ALTER TABLE tbs SPLIT PARTITION p3 AT (5) INTO (
  PARTITION p3 TABLESPACE regress_ora_part_ts1, PARTITION p4);
ALTER TABLE tbs ADD PARTITION p5 VALUES LESS THAN (20) TABLESPACE regress_nope;
SELECT c.relname, t.spcname FROM pg_class c JOIN pg_tablespace t ON t.oid = c.reltablespace
  WHERE c.relnamespace = 'ora_part'::regnamespace ORDER BY c.relname COLLATE "C";
DROP TABLE tbs;
DROP TABLESPACE regress_ora_part_ts1;
DROP TABLESPACE regress_ora_part_ts2;

--
-- Privileges
--
CREATE ROLE regress_ora_part_owner;
CREATE ROLE regress_ora_part_user;
GRANT USAGE, CREATE ON SCHEMA ora_part TO regress_ora_part_owner, regress_ora_part_user;
SET ROLE regress_ora_part_owner;
CREATE TABLE priv (a NUMBER) PARTITION BY RANGE (a) (PARTITION p1 VALUES LESS THAN (1));
INSERT INTO priv VALUES (0);
GRANT SELECT ON priv TO regress_ora_part_user;
RESET ROLE;
-- a new partition belongs to the owner of the table
ALTER TABLE priv ADD PARTITION p2 VALUES LESS THAN (2);
SELECT relname, relowner::regrole FROM pg_class WHERE relname IN ('priv', 'priv_p1', 'priv_p2') ORDER BY oid;
CREATE TABLE priv_stage (a NUMBER);
ALTER TABLE priv EXCHANGE PARTITION p1 WITH TABLE priv_stage;
SET ROLE regress_ora_part_user;
SELECT * FROM priv;
-- privileges on the table are sufficient, but only when using its name
SELECT * FROM priv PARTITION (p1);
SELECT * FROM priv_p1;
DELETE FROM priv PARTITION (p1);
CREATE VIEW priv_view AS SELECT * FROM priv PARTITION (p1);
SELECT * FROM priv_view;
ALTER TABLE priv ADD PARTITION p3 VALUES LESS THAN (3);
ALTER TABLE priv DROP PARTITION p1;
ALTER TABLE priv TRUNCATE PARTITION p1;
ALTER TABLE priv RENAME PARTITION p1 TO p3;
SET ROLE regress_ora_part_owner;
ALTER TABLE priv EXCHANGE PARTITION p1 WITH TABLE priv_stage;
-- column privileges, with other column numbers in the partition
CREATE TABLE privcol (a NUMBER, b NUMBER, c NUMBER) PARTITION BY LIST (a) (PARTITION p1 VALUES (1));
CREATE TABLE privcol_p2 (dropped NUMBER, a NUMBER, b NUMBER, c NUMBER);
ALTER TABLE privcol_p2 DROP COLUMN dropped;
ALTER TABLE privcol ATTACH PARTITION privcol_p2 FOR VALUES IN (2);
INSERT INTO privcol VALUES (2, 20, 200);
GRANT SELECT (a, b), INSERT (a, b), UPDATE (b) ON privcol TO regress_ora_part_user;
SET ROLE regress_ora_part_user;
SELECT a, b FROM privcol PARTITION (privcol_p2);
SELECT c FROM privcol PARTITION (privcol_p2);
SELECT * FROM privcol PARTITION (privcol_p2);
INSERT INTO privcol PARTITION (privcol_p2) (a, b) VALUES (2, 21);
INSERT INTO privcol PARTITION (privcol_p2) VALUES (2, 21, 210);
UPDATE privcol PARTITION (privcol_p2) SET b = 22 WHERE b = 21;
UPDATE privcol PARTITION (privcol_p2) SET c = 22;
SET ROLE regress_ora_part_owner;
SELECT * FROM privcol ORDER BY b;
-- row-level security of the table is not bypassed
ALTER TABLE priv ENABLE ROW LEVEL SECURITY;
SET ROLE regress_ora_part_user;
SELECT * FROM priv;
SELECT * FROM priv PARTITION (p1);
SELECT * FROM priv_view;
SET ROLE regress_ora_part_owner;
ALTER TABLE priv DISABLE ROW LEVEL SECURITY;
-- the partition no longer belongs to the table
ALTER TABLE priv DETACH PARTITION priv_p1;
SET ROLE regress_ora_part_user;
SELECT * FROM priv_view;
RESET ROLE;
DROP VIEW priv_view;
DROP TABLE priv, priv_p1, priv_stage, privcol;
DROP OWNED BY regress_ora_part_owner, regress_ora_part_user;
DROP ROLE regress_ora_part_owner, regress_ora_part_user;

--
-- PL/iSQL
--
DECLARE
  n NUMBER;
BEGIN
  FOR i IN 3..4 LOOP
    EXECUTE IMMEDIATE 'ALTER TABLE nomax ADD PARTITION p' || i ||
      ' VALUES LESS THAN (' || i * 10 || ')';
  END LOOP;
  INSERT INTO nomax PARTITION (p1) VALUES (1);
  INSERT INTO nomax PARTITION (p4) VALUES (35);
  SELECT count(*) INTO n FROM nomax PARTITION (p4);
  RAISE NOTICE 'rows: %', n;
END;
/
-- plans are renewed when a range is handed on (psql takes EXECUTE at the start
-- of a line for a procedure call)
PREPARE q AS SELECT tableoid::regclass, a FROM nomax WHERE a = $1;
INSERT INTO nomax VALUES (5); EXECUTE q(5);
ALTER TABLE nomax DROP PARTITION p1;
INSERT INTO nomax VALUES (5); EXECUTE q(5);
DEALLOCATE q;

--
-- Dump and restore
--
DROP TABLE hash1, hash2, multi, nomax, exch, stage, stage2, ref, pg, taken, taken_p1,
  rng2, cust, comp, comp2, long_table_name_long_table_name_long_table_name;
DROP VIEW parts;
CREATE TABLE times (id NUMBER GENERATED ALWAYS AS IDENTITY, d DATE) PARTITION BY RANGE (d) (
  PARTITION am VALUES LESS THAN (TO_DATE('2025-01-01 12:30:00', 'YYYY-MM-DD HH24:MI:SS')),
  PARTITION "P'm" VALUES LESS THAN (MAXVALUE));
INSERT INTO times (d) VALUES (TO_DATE('2025-01-01 12:29:59', 'YYYY-MM-DD HH24:MI:SS')),
  (TO_DATE('2025-01-01 12:30:00', 'YYYY-MM-DD HH24:MI:SS')), (NULL);
ALTER TABLE sales RENAME PARTITION p2023 TO p2023_old;
ALTER TABLE sales RENAME TO orders;
CREATE VIEW v2024 AS SELECT id, amount FROM orders PARTITION (p2024);
\getenv abs_builddir PG_ABS_BUILDDIR
\set dumpfile :abs_builddir '/results/ora_partition.dump'
\setenv DUMPFILE :dumpfile
\setenv PGHOST :HOST
\setenv PGPORT :PORT
\setenv PGDATABASE :DBNAME
\! pg_dump -Fc -n ora_part -f "$DUMPFILE" 2>/dev/null || echo "pg_dump failed"
SET client_min_messages = warning;
DROP SCHEMA ora_part CASCADE;
RESET client_min_messages;
\! pg_restore -d "$PGDATABASE" "$DUMPFILE"
SELECT c.relname, c.reloptions, pg_get_expr(c.relpartbound, c.oid)
  FROM pg_class c WHERE c.relnamespace = 'ora_part'::regnamespace AND c.relispartition
    AND c.relkind IN ('r', 'p')
  ORDER BY c.relname COLLATE "C";
SELECT tableoid::regclass, id, TO_CHAR(d, 'YYYY-MM-DD HH24:MI:SS') AS d FROM times ORDER BY id;
INSERT INTO times (d) VALUES (NULL);
SELECT id > 3 AS new_id FROM times PARTITION ("P'm") WHERE id NOT IN (2, 3);
SELECT * FROM orders PARTITION (p2023_old);
SELECT * FROM v2024 ORDER BY id;
ALTER TABLE orders SPLIT PARTITION p2024 AT (DATE '2024-07-01') INTO (PARTITION a, PARTITION b);

SET client_min_messages = warning;
DROP SCHEMA ora_part CASCADE;
RESET client_min_messages;
