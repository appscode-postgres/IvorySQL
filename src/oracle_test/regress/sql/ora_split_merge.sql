--
-- SPLIT PARTITION and MERGE PARTITIONS replace partitions by new ones.  They are
-- refused, before anything is changed, if a partition has something that the
-- new ones wouldn't get.
--
CREATE SCHEMA split_merge;
SET search_path = split_merge, public;
CREATE USER regress_split_user;
-- other tests leave some behind
SET event_triggers = off;

CREATE TABLE t (id int PRIMARY KEY, n int DEFAULT 1, v varchar2(20))
  PARTITION BY RANGE (id);
CREATE TABLE t1 PARTITION OF t FOR VALUES FROM (0) TO (10);
CREATE TABLE t2 PARTITION OF t FOR VALUES FROM (10) TO (20);
INSERT INTO t VALUES (1, 1, 'a'), (11, 2, 'b');
GRANT SELECT ON t TO regress_split_user;

-- Try both commands, and show that the partitions are still the same ones
CREATE TABLE oids AS SELECT 't1'::regclass::oid AS o1, 't2'::regclass::oid AS o2;
CREATE PROCEDURE try(what varchar2) LANGUAGE plisql AS $$
DECLARE
  same boolean;
  msg text;
  det text;
BEGIN
  BEGIN
    EXECUTE 'ALTER TABLE split_merge.t MERGE PARTITIONS (t2, t1) INTO t12';
    RAISE EXCEPTION 'MERGE PARTITIONS has lost: %', what;
  EXCEPTION WHEN feature_not_supported THEN
    GET STACKED DIAGNOSTICS msg = MESSAGE_TEXT, det = PG_EXCEPTION_DETAIL;
    RAISE NOTICE '%: % %', what, msg, det;
  END;
  BEGIN
    EXECUTE 'ALTER TABLE split_merge.t SPLIT PARTITION t1 INTO
      (PARTITION ta FOR VALUES FROM (0) TO (5), PARTITION tb FOR VALUES FROM (5) TO (10))';
    RAISE EXCEPTION 'SPLIT PARTITION has lost: %', what;
  EXCEPTION WHEN feature_not_supported THEN
    NULL;
  END;
  SELECT count(*) = 2 INTO same FROM split_merge.oids o, pg_inherits i
    WHERE i.inhparent = 'split_merge.t'::regclass AND i.inhrelid IN (o.o1, o.o2);
  IF NOT same THEN
    RAISE EXCEPTION 'partitions were replaced';
  END IF;
END;
$$;
/

-- row-level security
ALTER TABLE t1 ENABLE ROW LEVEL SECURITY;
CALL try('enabled row-level security');
ALTER TABLE t1 DISABLE ROW LEVEL SECURITY;
ALTER TABLE t1 FORCE ROW LEVEL SECURITY;
CALL try('forced row-level security');
ALTER TABLE t1 NO FORCE ROW LEVEL SECURITY;
CREATE POLICY p ON t1 USING (id > 5);
CALL try('policy');
DROP POLICY p ON t1;

-- privileges
GRANT INSERT ON t1 TO regress_split_user;
CALL try('privileges');
REVOKE INSERT ON t1 FROM regress_split_user;
GRANT SELECT (n) ON t1 TO regress_split_user;
CALL try('privileges on a column');
REVOKE SELECT (n) ON t1 FROM regress_split_user;

-- triggers
CREATE FUNCTION trig() RETURNS trigger LANGUAGE plisql AS $$ BEGIN RETURN new; END; $$;
/
CREATE TRIGGER tr BEFORE INSERT ON t1 FOR EACH ROW EXECUTE FUNCTION trig();
CALL try('trigger');
DROP TRIGGER tr ON t1;
CREATE TRIGGER tr BEFORE INSERT ON t FOR EACH ROW EXECUTE FUNCTION trig();
ALTER TABLE t1 DISABLE TRIGGER tr;
CALL try('disabled trigger');
ALTER TABLE t1 ENABLE TRIGGER tr;

-- indexes and constraints
CREATE INDEX t1_v ON t1 (v);
CALL try('index');
DROP INDEX t1_v;
ALTER TABLE t1 ADD CONSTRAINT t1_unique UNIQUE (v);
CALL try('unique constraint');
ALTER TABLE t1 DROP CONSTRAINT t1_unique;
ALTER TABLE t1 ADD CONSTRAINT t1_check CHECK (n > 0);
CALL try('check constraint');
ALTER TABLE t1 DROP CONSTRAINT t1_check;
ALTER TABLE t1 ALTER COLUMN n SET NOT NULL;
CALL try('not null constraint');
ALTER TABLE t1 ALTER COLUMN n DROP NOT NULL;
CREATE TABLE fk (id int PRIMARY KEY);
INSERT INTO fk VALUES (1);
ALTER TABLE t1 ADD CONSTRAINT t1_fk FOREIGN KEY (id) REFERENCES fk;
CALL try('foreign key');
ALTER TABLE t1 DROP CONSTRAINT t1_fk;

-- publications
SET client_min_messages = error;
CREATE PUBLICATION regress_split_pub FOR TABLE t1;
RESET client_min_messages;
CALL try('publication');
DROP PUBLICATION regress_split_pub;
CREATE RULE r AS ON DELETE TO t1 DO INSTEAD NOTHING;
CALL try('rule');
DROP RULE r ON t1;

-- other properties
CREATE STATISTICS st ON n, v FROM t1;
CALL try('extended statistics');
DROP STATISTICS st;
ALTER TABLE t1 REPLICA IDENTITY FULL;
CALL try('replica identity');
ALTER TABLE t1 REPLICA IDENTITY DEFAULT;
ALTER TABLE t1 SET (fillfactor = 50);
CALL try('storage parameter');
ALTER TABLE t1 RESET (fillfactor);
COMMENT ON TABLE t1 IS 'x';
CALL try('comment');
COMMENT ON TABLE t1 IS NULL;
COMMENT ON COLUMN t1.n IS 'x';
CALL try('comment on a column');
COMMENT ON COLUMN t1.n IS NULL;

-- columns
ALTER TABLE t1 ALTER COLUMN n SET DEFAULT 7;
CALL try('default');
ALTER TABLE t1 ALTER COLUMN n SET DEFAULT 1;
ALTER TABLE t1 ALTER COLUMN v SET STORAGE PLAIN;
CALL try('storage of a column');
ALTER TABLE t1 ALTER COLUMN v SET STORAGE EXTENDED;
ALTER TABLE t1 ALTER COLUMN n SET STATISTICS 5;
CALL try('statistics target');
ALTER TABLE t1 ALTER COLUMN n SET STATISTICS DEFAULT;
ALTER TABLE t1 ALTER COLUMN n SET (n_distinct = 5);
CALL try('options of a column');
ALTER TABLE t1 ALTER COLUMN n RESET (n_distinct);

-- a generated column with another expression
CREATE TABLE g (id int, c int GENERATED ALWAYS AS (1) STORED) PARTITION BY RANGE (id);
CREATE TABLE g1 (id int, c int GENERATED ALWAYS AS (2) STORED);
ALTER TABLE g ATTACH PARTITION g1 FOR VALUES FROM (0) TO (10);
ALTER TABLE g SPLIT PARTITION g1 INTO
  (PARTITION ga FOR VALUES FROM (0) TO (5), PARTITION gb FOR VALUES FROM (5) TO (10));
DROP TABLE g;

-- Now there's nothing left that would be lost
ALTER TABLE t MERGE PARTITIONS (t2, t1) INTO t12;
SELECT tableoid::regclass, * FROM t ORDER BY id;
SELECT tgname FROM pg_trigger WHERE tgrelid = 't12'::regclass;
ALTER TABLE t SPLIT PARTITION t12 INTO
  (PARTITION t1 FOR VALUES FROM (0) TO (10), PARTITION t2 FOR VALUES FROM (10) TO (20));
SELECT tableoid::regclass, * FROM t ORDER BY id;
-- Privileges like those of the table are kept
GRANT SELECT ON t1, t2 TO regress_split_user;
ALTER TABLE t MERGE PARTITIONS (t2, t1) INTO t12;
SELECT has_table_privilege('regress_split_user', 't12', 'SELECT') AS sel,
  has_table_privilege('regress_split_user', 't12', 'INSERT') AS ins;

-- In PostgreSQL mode, neither command exists
SET ivorysql.compatible_mode = pg;
ALTER TABLE split_merge.t SPLIT PARTITION t12 INTO
  (PARTITION t1 FOR VALUES FROM (0) TO (10), PARTITION t2 FOR VALUES FROM (10) TO (20));
RESET ivorysql.compatible_mode;

SET client_min_messages = warning;
DROP SCHEMA split_merge CASCADE;
DROP USER regress_split_user;
