--
-- Oracle's interval partitioning: partitions are created for new rows
--
CREATE SCHEMA iv;
SET search_path = iv, public;
SET nls_date_format = 'YYYY-MM-DD HH24:MI:SS';
SET nls_timestamp_format = 'YYYY-MM-DD HH24:MI:SS.FF';
CREATE VIEW parts AS
  SELECT p.relname AS tab, c.relname, array_to_string(c.reloptions, ' ') AS options,
         pg_get_expr(c.relpartbound, c.oid) COLLATE "C" AS bound
  FROM pg_class p JOIN pg_inherits i ON i.inhparent = p.oid JOIN pg_class c ON c.oid = i.inhrelid
  WHERE p.relnamespace = 'iv'::regnamespace AND p.relkind = 'p';

--
-- Numbers
--
CREATE TABLE n1 (a NUMBER, b int) PARTITION BY RANGE (a) INTERVAL (10) (
  PARTITION p0 VALUES LESS THAN (0),
  PARTITION p1 VALUES LESS THAN (5));
INSERT INTO n1 VALUES (-3, 1), (4.9, 2), (5, 3), (14.99, 4), (15, 5), (1000, 6), (7, 7);
SELECT tableoid::regclass, * FROM n1 ORDER BY b;
SELECT * FROM parts WHERE tab = 'n1' ORDER BY relname;
-- these have no partition
INSERT INTO n1 VALUES (NULL, 1);
INSERT INTO n1 VALUES ('NaN'::numeric, 1);
-- the last possible values of a column
CREATE TABLE n2 (a NUMBER(4,1)) PARTITION BY RANGE (a) INTERVAL (0.5) (PARTITION p0 VALUES LESS THAN (998));
INSERT INTO n2 VALUES (998), (998.4), (998.5), (999.9);
CREATE TABLE n3 (a int) PARTITION BY RANGE (a) INTERVAL (1000000000) (PARTITION p0 VALUES LESS THAN (0));
INSERT INTO n3 VALUES (2147483647), (999999999), (1000000000);
CREATE TABLE n4 (a binary_double) PARTITION BY RANGE (a) INTERVAL (0.1) (PARTITION p0 VALUES LESS THAN (0));
INSERT INTO n4 VALUES (0), (0.3), (0.1), (0.2), (0.7), (1e10);
INSERT INTO n4 VALUES ('Infinity'::binary_double);
CREATE TABLE n5 (a bigint) PARTITION BY RANGE (a) INTERVAL (5) (PARTITION p0 VALUES LESS THAN (9223372036854775800));
INSERT INTO n5 VALUES (9223372036854775807), (9223372036854775801);
SELECT * FROM parts WHERE tab ~ '^n[2-5]' ORDER BY tab, relname;
SELECT tableoid::regclass, a FROM n4 ORDER BY a;
-- FLOAT(p) has p binary digits, so the bounds of large values can need more
CREATE TABLE f1 (a FLOAT(4)) PARTITION BY RANGE (a) INTERVAL (1) (PARTITION p0 VALUES LESS THAN (0));
INSERT INTO f1 VALUES (0), (0.5), (9.9), (99), (98.9);
INSERT INTO f1 VALUES (100);
INSERT INTO f1 VALUES (110);
INSERT INTO f1 VALUES (1e30);
ALTER TABLE f1 SET INTERVAL (10);
INSERT INTO f1 VALUES (110), (123), (989);
INSERT INTO f1 VALUES (1000);
SELECT tableoid::regclass, a FROM f1 ORDER BY a;
CREATE TABLE f2 (a FLOAT(4)) PARTITION BY RANGE (a) INTERVAL (1.25) (PARTITION p0 VALUES LESS THAN (0));
CREATE TABLE f3 (a FLOAT) PARTITION BY RANGE (a) INTERVAL (0.1) (PARTITION p0 VALUES LESS THAN (0.05));
INSERT INTO f3 VALUES (0.05), (1/3), (1e20), (123456789012345678901234567890.123456789);
INSERT INTO f3 VALUES (1e37);
INSERT INTO f3 VALUES (1e125);
SELECT tableoid::regclass, a FROM f3 ORDER BY a;
CREATE TABLE f4 (a REAL) PARTITION BY RANGE (a) INTERVAL (1) (PARTITION p0 VALUES LESS THAN (0));
INSERT INTO f4 VALUES (1234567890123456789), (1e18 - 0.5);
INSERT INTO f4 VALUES (12345678901234567890);
CREATE TABLE f5 (a binary_float) PARTITION BY RANGE (a) INTERVAL (1) (PARTITION p0 VALUES LESS THAN (0));
INSERT INTO f5 VALUES (16777214);
INSERT INTO f5 VALUES (16777216);
SELECT tab, relname, bound FROM parts WHERE tab ~ '^f[1-5]' ORDER BY tab, relname;

--
-- Dates and time stamps
--
CREATE TABLE d1 (a DATE, b int) PARTITION BY RANGE (a) INTERVAL (NUMTOYMINTERVAL(1, 'MONTH'))
  (PARTITION p0 VALUES LESS THAN (DATE '2024-01-15'));
INSERT INTO d1 VALUES (DATE '2024-01-14', 1), (DATE '2024-01-15', 2), (DATE '2024-02-14', 3),
  (DATE '2024-02-15', 4), (DATE '2025-01-01', 5), (DATE '9999-12-31', 6);
SELECT tableoid::regclass, * FROM d1 ORDER BY b;
CREATE TABLE d2 (a DATE) PARTITION BY RANGE (a) INTERVAL (INTERVAL '2' YEAR)
  (PARTITION p0 VALUES LESS THAN (TO_DATE('2024-02-28 12:00:00', 'YYYY-MM-DD HH24:MI:SS')));
INSERT INTO d2 VALUES (TO_DATE('2026-02-28 11:59:59', 'YYYY-MM-DD HH24:MI:SS')), (TO_DATE('2026-02-28 12:00:00', 'YYYY-MM-DD HH24:MI:SS'));
CREATE TABLE d3 (a TIMESTAMP(3)) PARTITION BY RANGE (a) INTERVAL (NUMTODSINTERVAL(1.5, 'SECOND'))
  (PARTITION p0 VALUES LESS THAN (TIMESTAMP '2024-01-01 00:00:00'));
INSERT INTO d3 VALUES (TIMESTAMP '2024-01-01 00:00:02.999'), (TIMESTAMP '2024-01-01 00:00:03');
CREATE TABLE d4 (a pg_catalog.date) PARTITION BY RANGE (a) INTERVAL (NUMTODSINTERVAL(7, 'DAY'))
  (PARTITION p0 VALUES LESS THAN ('2024-01-01'));
INSERT INTO d4 VALUES ('2024-01-07'), ('2024-01-08');
INSERT INTO d4 VALUES ('5874897-12-31');
INSERT INTO d4 VALUES ('infinity');
CREATE TABLE d5 (a pg_catalog.timestamp) PARTITION BY RANGE (a) INTERVAL (NUMTOYMINTERVAL(18, 'MONTH'))
  (PARTITION p0 VALUES LESS THAN ('0044-03-15 BC'));
INSERT INTO d5 VALUES ('0044-03-15 BC'), ('0042-09-15 BC'), ('0042-09-14 BC'), ('2024-01-01'), ('294276-12-31');
SELECT * FROM parts WHERE tab ~ '^d[1-5]' ORDER BY tab, relname;

-- the dictionary, which has the tables of all schemas
CREATE TABLE iv_dict1 (a NUMBER) PARTITION BY RANGE (a) INTERVAL (0.50) (PARTITION p0 VALUES LESS THAN (0));
CREATE TABLE iv_dict2 (a DATE) PARTITION BY RANGE (a) INTERVAL (NUMTOYMINTERVAL(12, 'MONTH')) (PARTITION p0 VALUES LESS THAN (DATE '2024-01-01'));
CREATE TABLE iv_dict3 (a TIMESTAMP) PARTITION BY RANGE (a) INTERVAL (NUMTODSINTERVAL(1.5, 'SECOND')) (PARTITION p0 VALUES LESS THAN (TIMESTAMP '2024-01-01 00:00:00'));
CREATE TABLE iv_dict4 (a DATE) PARTITION BY RANGE (a) INTERVAL (INTERVAL '36' HOUR) (PARTITION p0 VALUES LESS THAN (DATE '2024-01-01'));
CREATE TABLE iv_dict5 (a DATE) PARTITION BY RANGE (a) (PARTITION p0 VALUES LESS THAN (DATE '2024-01-01'));
INSERT INTO iv_dict1 VALUES (1), (-1);
INSERT INTO iv_dict2 VALUES (DATE '2024-12-31');
SELECT table_name, interval, partition_count FROM user_part_tables WHERE table_name LIKE 'IV%DICT_' ORDER BY 1;
SELECT table_name, partition_name, interval, high_value FROM user_tab_partitions WHERE table_name LIKE 'IV%DICT_' ORDER BY 1, partition_position;

--
-- What can't have an interval
--
CREATE TABLE e (a NUMBER) PARTITION BY RANGE (a) INTERVAL (10);
CREATE TABLE e (a NUMBER) PARTITION BY RANGE (a) INTERVAL (0) (PARTITION p0 VALUES LESS THAN (1));
CREATE TABLE e (a NUMBER) PARTITION BY RANGE (a) INTERVAL (-1) (PARTITION p0 VALUES LESS THAN (1));
CREATE TABLE e (a NUMBER) PARTITION BY RANGE (a) INTERVAL (NULL) (PARTITION p0 VALUES LESS THAN (1));
CREATE TABLE e (a NUMBER) PARTITION BY RANGE (a) INTERVAL (a) (PARTITION p0 VALUES LESS THAN (1));
CREATE TABLE e (a NUMBER) PARTITION BY RANGE (a) INTERVAL (DATE '2024-01-01') (PARTITION p0 VALUES LESS THAN (1));
CREATE TABLE e (a NUMBER(5)) PARTITION BY RANGE (a) INTERVAL (0.5) (PARTITION p0 VALUES LESS THAN (1));
CREATE TABLE e (a NUMBER) PARTITION BY RANGE (a) INTERVAL (1) (PARTITION p0 VALUES LESS THAN (MAXVALUE));
CREATE TABLE e (a NUMBER) PARTITION BY RANGE (a) INTERVAL (NUMTODSINTERVAL(1, 'DAY')) (PARTITION p0 VALUES LESS THAN (1));
CREATE TABLE e (a NUMBER) PARTITION BY LIST (a) INTERVAL (1) (PARTITION p0 VALUES (1));
CREATE TABLE e (a NUMBER, b NUMBER) PARTITION BY RANGE (a, b) INTERVAL (1) (PARTITION p0 VALUES LESS THAN (1, 1));
CREATE TABLE e (a VARCHAR2(10)) PARTITION BY RANGE (a) INTERVAL (1) (PARTITION p0 VALUES LESS THAN ('a'));
CREATE TABLE e (a TIMESTAMP WITH TIME ZONE) PARTITION BY RANGE (a) INTERVAL (NUMTODSINTERVAL(1, 'DAY'))
  (PARTITION p0 VALUES LESS THAN (TIMESTAMP '2024-01-01 00:00:00'));
CREATE TABLE e (a DATE) PARTITION BY RANGE (a) INTERVAL (1) (PARTITION p0 VALUES LESS THAN (DATE '2024-01-01'));
CREATE TABLE e (a DATE) PARTITION BY RANGE (a) INTERVAL (NUMTODSINTERVAL(0.5, 'SECOND')) (PARTITION p0 VALUES LESS THAN (DATE '2024-01-01'));
CREATE TABLE e (a DATE) PARTITION BY RANGE (a) INTERVAL (NUMTOYMINTERVAL(1, 'MONTH')) (PARTITION p0 VALUES LESS THAN (DATE '2024-01-29'));
CREATE TABLE e (a NUMBER) PARTITION BY RANGE (a) INTERVAL (1) STORE IN (x) (PARTITION p0 VALUES LESS THAN (1));
CREATE TABLE e (a int) PARTITION BY RANGE (a) WITH (partition_interval = 'NUMTODSINTERVAL(1.5, ''DAY'')');
CREATE TABLE e (a int) PARTITION BY RANGE (a) WITH (partition_interval = '-1');
CREATE TABLE e (a int) WITH (partition_interval = '1');
-- wrong options are found at the latest when they are used
CREATE TABLE e (a int) PARTITION BY RANGE (a) WITH (partition_interval = 'numtoyminterval( 1,''month'')');
CREATE TABLE e1 PARTITION OF e FOR VALUES FROM (1) TO (2);
INSERT INTO e VALUES (5);
DROP TABLE e;

--
-- All commands that insert rows
--
CREATE TABLE w (a int, b int DEFAULT 0) PARTITION BY RANGE (a) INTERVAL (10) (PARTITION p0 VALUES LESS THAN (0));
CREATE FUNCTION w_parts() RETURNS text LANGUAGE sql AS $$
  SELECT string_agg(relname || ' ' || bound, E'\n' ORDER BY length(relname), relname) FROM iv.parts WHERE tab = 'w' $$;
/
INSERT INTO w SELECT i * 5, i FROM generate_series(1, 5) i;
INSERT INTO w SELECT a + 20, b FROM w;
SELECT tableoid::regclass, count(*), min(a), max(a) FROM w GROUP BY 1 ORDER BY 3;
COPY w FROM STDIN;
100	1
-5	2
105	3
111	4
5	5
111	6
\.
UPDATE w SET a = a + 1000 WHERE a = 105;
MERGE INTO w USING (SELECT 100 AS a FROM dual UNION ALL SELECT 2005 FROM dual) s ON (w.a = s.a)
  WHEN MATCHED THEN UPDATE SET b = 77 WHEN NOT MATCHED THEN INSERT (a, b) VALUES (s.a, 88);
INSERT ALL INTO w VALUES (3001, 1) INTO w VALUES (3002, 2) INTO w (a) VALUES (3011) SELECT * FROM dual;
WITH x AS (INSERT INTO w VALUES (4001, 1) RETURNING a), y AS (INSERT INTO w VALUES (4002, 2) RETURNING a)
  INSERT INTO w SELECT a + 1, 3 FROM x UNION ALL SELECT a + 10, 4 FROM y;
SELECT tableoid::regclass, a, b FROM w WHERE a >= 100 ORDER BY a, b;
SELECT w_parts();
INSERT INTO w VALUES ($1, 5) RETURNING tableoid::regclass, a \parse ins
\bind_named ins 5000 \g
\bind_named ins 5010 \g
\bind_named ins 5001 \g
-- a query that is running doesn't see new partitions
BEGIN;
DECLARE c CURSOR FOR SELECT a FROM w WHERE a >= 5000 ORDER BY a;
INSERT INTO w VALUES (6000);
FETCH ALL FROM c;
SELECT count(*) FROM w WHERE a = 6000;
ROLLBACK;
SELECT count(*) FROM parts WHERE bound ~ '6000';
-- the partition is a part of the transaction
BEGIN;
SAVEPOINT s;
INSERT INTO w VALUES (7000);
ROLLBACK TO s;
INSERT INTO w VALUES (7005);
SELECT tableoid::regclass, a FROM w WHERE a >= 7000;
COMMIT;
-- or of the statement, if that fails; what the block did before remains
DECLARE
  n int;
BEGIN
  BEGIN
    INSERT INTO w VALUES (8000);
    INSERT INTO w SELECT 8010 / i FROM generate_series(1, 0, -1) i;
  EXCEPTION WHEN OTHERS THEN
    SELECT count(*) INTO n FROM parts WHERE bound ~ 'FROM \(80';
    RAISE NOTICE 'partitions: %, %', n, SQLERRM;
  END;
  FOR i IN 1 .. 3 LOOP
    INSERT INTO w VALUES (8000 + i * 10);
  END LOOP;
  SELECT count(*) INTO n FROM parts WHERE bound ~ 'FROM \(80';
  RAISE NOTICE 'partitions: %', n;
END;
/
-- PARTITION FOR doesn't create any
SELECT a FROM w PARTITION FOR (8015);
INSERT INTO w PARTITION FOR (9000) VALUES (9000, 1);
DROP TABLE w;

--
-- Everything that belongs to the table
--
CREATE TABLE cust (id int PRIMARY KEY);
CREATE TABLE ord (id int, d DATE NOT NULL, cust int REFERENCES cust, parent int, pd DATE, t varchar2(20) DEFAULT 'x' CHECK (t <> 'bad'),
    up varchar2(20) GENERATED ALWAYS AS (upper(t)) STORED, dropped int, PRIMARY KEY (id, d))
  PARTITION BY RANGE (d) INTERVAL (NUMTODSINTERVAL(1, 'DAY')) (PARTITION p0 VALUES LESS THAN (DATE '2024-01-01'));
ALTER TABLE ord DROP COLUMN dropped;
ALTER TABLE ord ADD FOREIGN KEY (parent, pd) REFERENCES ord (id, d) ON DELETE CASCADE;
CREATE TABLE items (ord int, d DATE, FOREIGN KEY (ord, d) REFERENCES ord (id, d));
CREATE INDEX ord_up ON ord (lower(t));
CREATE FUNCTION ord_trig() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN RAISE NOTICE '% % %', TG_WHEN, TG_TABLE_NAME, NEW.id; RETURN NEW; END $$;
/
CREATE TRIGGER ord_trig BEFORE INSERT ON ord FOR EACH ROW EXECUTE FUNCTION ord_trig();
CREATE TRIGGER ord_trig2 AFTER INSERT ON ord FOR EACH ROW EXECUTE FUNCTION ord_trig();
INSERT INTO cust VALUES (1);
INSERT INTO ord (id, d, cust) VALUES (1, DATE '2024-01-01', 1);
INSERT INTO ord (id, d, cust, parent, pd) VALUES (2, DATE '2024-01-02', 1, 1, DATE '2024-01-01');
INSERT INTO ord (id, d, cust) VALUES (3, DATE '2024-01-03', 2);
INSERT INTO ord (id, d, t) VALUES (3, DATE '2024-01-03', 'bad');
INSERT INTO ord (id, d, parent, pd) VALUES (3, DATE '2024-01-03', 9, DATE '2024-01-01');
INSERT INTO ord (id, d) VALUES (1, DATE '2024-01-01') ON CONFLICT (id, d) DO UPDATE SET t = 'again';
INSERT INTO ord (id, d) VALUES (4, DATE '2024-01-04') ON CONFLICT (id, d) DO UPDATE SET t = 'again';
INSERT INTO items VALUES (4, DATE '2024-01-04');
INSERT INTO items VALUES (4, DATE '2024-01-05');
DELETE FROM ord WHERE id = 4;
DELETE FROM cust;
DELETE FROM ord WHERE id = 1;
SELECT tableoid::regclass, id, t, up FROM ord ORDER BY id;
\d ord_sys_p2
DROP TABLE items, ord, cust;

CREATE TABLE ident (id int GENERATED ALWAYS AS IDENTITY, a int, s int DEFAULT 7) PARTITION BY RANGE (a) INTERVAL (10) (PARTITION p0 VALUES LESS THAN (0));
INSERT INTO ident (a) VALUES (-1), (1), (11), (12);
INSERT INTO ident (a) VALUES (21);
SELECT tableoid::regclass, * FROM ident ORDER BY id;
DROP TABLE ident;

-- subpartitions are those of the last partition
CREATE TABLE sub (a int, b int, c int) PARTITION BY RANGE (a) INTERVAL (10)
  SUBPARTITION BY LIST (b) (
    PARTITION p0 VALUES LESS THAN (0) (SUBPARTITION s1 VALUES (1), SUBPARTITION s2 VALUES (2)),
    PARTITION p1 VALUES LESS THAN (10) (SUBPARTITION t1 VALUES (1, 2), SUBPARTITION t2 VALUES (DEFAULT)));
CREATE INDEX sub_c ON sub (c);
INSERT INTO sub VALUES (11, 1, 1), (12, 2, 2), (13, 3, 3), (25, 1, 4);
SELECT tableoid::regclass, * FROM sub ORDER BY c;
SELECT relid, parentrelid, level FROM pg_partition_tree('sub') WHERE level > 0 ORDER BY relid::text COLLATE "C";
SELECT count(*) FROM pg_index i, pg_class t, pg_attribute a WHERE t.relnamespace = 'iv'::regnamespace
  AND i.indrelid = t.oid AND i.indnatts = 1 AND a.attrelid = t.oid AND a.attnum = ANY (i.indkey) AND a.attname = 'c';
CREATE TABLE sub2 (a int, b int) PARTITION BY RANGE (a) INTERVAL (10) SUBPARTITION BY HASH (b) SUBPARTITIONS 3 (PARTITION p0 VALUES LESS THAN (0));
INSERT INTO sub2 SELECT i, i FROM generate_series(1, 15) i;
SELECT * FROM parts WHERE tab ~ '^sub2' ORDER BY relname;
DROP TABLE sub, sub2;

-- whoever inserts, the partition belongs to the owner, who also runs functions
CREATE ROLE regress_iv_owner;
CREATE ROLE regress_iv_user;
GRANT USAGE ON SCHEMA iv TO regress_iv_owner, regress_iv_user;
GRANT CREATE ON SCHEMA iv TO regress_iv_owner;
SET ROLE regress_iv_owner;
CREATE FUNCTION who(int) RETURNS text IMMUTABLE LANGUAGE plpgsql AS $$
BEGIN
  IF current_user <> 'regress_iv_owner' THEN RAISE EXCEPTION 'called by %', current_user; END IF;
  RETURN current_user;
END $$;
/
CREATE TABLE own (a int) PARTITION BY RANGE (a) INTERVAL (10) (PARTITION p0 VALUES LESS THAN (0));
CREATE INDEX own_i ON own ((who(1)));
GRANT INSERT ON own TO regress_iv_user;
RESET ROLE;
SET ROLE regress_iv_user;
INSERT INTO own VALUES (15);
SELECT current_user, has_table_privilege('own_sys_p1', 'SELECT, INSERT');
RESET ROLE;
SELECT relname, relowner::regrole, relacl FROM pg_class WHERE relnamespace = 'iv'::regnamespace AND relname ~ '^own_(p|sys)' AND relkind = 'r' ORDER BY 1;
DROP TABLE own;
DROP FUNCTION who;
-- the owner must be able to create tables there
SET ROLE regress_iv_owner;
CREATE TABLE own (a int) PARTITION BY RANGE (a) INTERVAL (10) (PARTITION p0 VALUES LESS THAN (0));
RESET ROLE;
REVOKE CREATE ON SCHEMA iv FROM regress_iv_owner;
INSERT INTO own VALUES (15);
DROP TABLE own;
REVOKE ALL ON SCHEMA iv FROM regress_iv_owner, regress_iv_user;
DROP ROLE regress_iv_owner, regress_iv_user;

--
-- ALTER TABLE
--
CREATE TABLE m (a int) PARTITION BY RANGE (a) INTERVAL (10) (PARTITION p0 VALUES LESS THAN (0), PARTITION p1 VALUES LESS THAN (10));
INSERT INTO m VALUES (15), (35), (55), (75), (95);
ALTER TABLE m ADD PARTITION p2 VALUES LESS THAN (200);
-- this one is created again
ALTER TABLE m DROP PARTITION FOR (55);
SELECT * FROM parts WHERE tab = 'm' ORDER BY bound;
INSERT INTO m VALUES (51);
-- the partitions up to this one become range partitions
ALTER TABLE m SPLIT PARTITION FOR (35) AT (33) INTO (PARTITION a, PARTITION b);
SELECT * FROM parts WHERE tab = 'm' ORDER BY bound;
INSERT INTO m VALUES (22), (42);
ALTER TABLE m MERGE PARTITIONS FOR (42), FOR (51) INTO PARTITION c;
SELECT * FROM parts WHERE tab = 'm' ORDER BY bound;
ALTER TABLE m RENAME PARTITION FOR (75) TO seventies;
ALTER TABLE m TRUNCATE PARTITION seventies;
CREATE TABLE x (a int);
INSERT INTO x VALUES (71);
ALTER TABLE m EXCHANGE PARTITION seventies WITH TABLE x;
-- without the last range partition, the next one takes over its range
ALTER TABLE m DROP PARTITION c;
SELECT * FROM parts WHERE tab = 'm' ORDER BY bound;
INSERT INTO m VALUES (41), (82);
SELECT tableoid::regclass, a FROM m ORDER BY a;
-- another interval starts at the last partition
ALTER TABLE m SET INTERVAL (100);
INSERT INTO m VALUES (100), (199), (200);
SELECT * FROM parts WHERE tab = 'm' ORDER BY bound;
ALTER TABLE m SET INTERVAL ();
INSERT INTO m VALUES (300);
ALTER TABLE m ADD PARTITION p9 VALUES LESS THAN (MAXVALUE);
SELECT * FROM parts WHERE tab = 'm' ORDER BY bound;
ALTER TABLE m SET INTERVAL ();
ALTER TABLE m SET INTERVAL (5);
ALTER TABLE x SET INTERVAL (5);
DROP TABLE m, x;
CREATE TABLE m (a DATE) PARTITION BY RANGE (a);
ALTER TABLE m SET INTERVAL (NUMTOYMINTERVAL(1, 'MONTH'));
ALTER TABLE m ADD PARTITION p0 VALUES LESS THAN (DATE '2024-01-31');
ALTER TABLE m SET INTERVAL (NUMTOYMINTERVAL(1, 'MONTH'));
ALTER TABLE m SET INTERVAL (NUMTODSINTERVAL(1, 'HOUR'));
INSERT INTO m VALUES (DATE '2024-02-29');
SELECT * FROM parts WHERE tab = 'm' ORDER BY bound;
DROP TABLE m;

--
-- Partitions that were made with PostgreSQL's commands
--
CREATE TABLE pg (a int) PARTITION BY RANGE (a) WITH (partition_interval = 10);
INSERT INTO pg VALUES (1);
CREATE TABLE pg1 PARTITION OF pg FOR VALUES FROM (0) TO (10);
INSERT INTO pg VALUES (-1);
CREATE TABLE pg2 PARTITION OF pg FOR VALUES FROM (23) TO (26) WITH (interval_partition);
CREATE TABLE pg3 PARTITION OF pg FOR VALUES FROM (27) TO (29) WITH (interval_partition);
INSERT INTO pg VALUES (20), (26), (29), (24);
SELECT * FROM parts WHERE tab = 'pg' ORDER BY bound;
ALTER TABLE pg DETACH PARTITION pg_sys_p1;
INSERT INTO pg VALUES (20);
SELECT tableoid::regclass, a FROM pg ORDER BY a;
DROP TABLE pg, pg_sys_p1;
CREATE TEMP TABLE tmp (a int) PARTITION BY RANGE (a) WITH (partition_interval = 10);
CREATE TEMP TABLE tmp1 PARTITION OF tmp FOR VALUES FROM (0) TO (10);
INSERT INTO tmp VALUES (11);
SELECT tableoid::regclass, a FROM tmp;
DROP TABLE tmp;
CREATE TABLE many (a int) PARTITION BY RANGE (a) INTERVAL (10) (PARTITION p0 VALUES LESS THAN (0));
-- many at once
INSERT INTO many SELECT i * 10 FROM generate_series(0, 299) i;
SELECT count(*), count(DISTINCT tableoid) FROM many;

--
-- Intervals that are too large.  The second would have been positive again after
-- an overflow.
--
CREATE TABLE big (a timestamp) PARTITION BY RANGE (a) INTERVAL (NUMTODSINTERVAL(200000000, 'DAY')) (PARTITION p0 VALUES LESS THAN (TIMESTAMP '2024-01-01 00:00:00'));
CREATE TABLE big (a timestamp) PARTITION BY RANGE (a) INTERVAL (NUMTODSINTERVAL(250000000, 'DAY')) (PARTITION p0 VALUES LESS THAN (TIMESTAMP '2024-01-01 00:00:00'));
CREATE TABLE big (a timestamp) PARTITION BY RANGE (a) INTERVAL (INTERVAL '200000000' DAY(9)) (PARTITION p0 VALUES LESS THAN (TIMESTAMP '2024-01-01 00:00:00'));
CREATE TABLE big (a timestamp) PARTITION BY RANGE (a) INTERVAL (INTERVAL '250000000' DAY(9)) (PARTITION p0 VALUES LESS THAN (TIMESTAMP '2024-01-01 00:00:00'));
CREATE TABLE big (a timestamp) PARTITION BY RANGE (a) INTERVAL (INTERVAL '-250000000' DAY(9)) (PARTITION p0 VALUES LESS THAN (TIMESTAMP '2024-01-01 00:00:00'));
-- the largest one, for both types of time stamps
CREATE TABLE big (a timestamp) PARTITION BY RANGE (a) INTERVAL (NUMTODSINTERVAL(106751991, 'DAY')) (PARTITION p0 VALUES LESS THAN (TIMESTAMP '-4712-01-02 00:00:00'));
INSERT INTO big VALUES (TIMESTAMP '-4712-01-02 00:00:00'), (TIMESTAMP '9999-12-31 23:59:59.999999'), (TIMESTAMP '2024-01-01 00:00:00');
SELECT * FROM parts WHERE tab = 'big' ORDER BY bound;
DROP TABLE big;
CREATE TABLE big (a pg_catalog.timestamp) PARTITION BY RANGE (a) INTERVAL (NUMTODSINTERVAL(106751991, 'DAY')) (PARTITION p0 VALUES LESS THAN ('4712-01-02 BC'));
INSERT INTO big VALUES ('4712-01-02 BC');
INSERT INTO big VALUES ('294276-12-31 23:59:59');
SELECT tableoid::regclass, a FROM big ORDER BY a;
SELECT * FROM parts WHERE tab = 'big' ORDER BY bound;
DROP TABLE big;
CREATE TABLE big (a pg_catalog.timestamp) PARTITION BY RANGE (a) INTERVAL (INTERVAL '178956970' YEAR(9)) (PARTITION p0 VALUES LESS THAN ('4712-01-02 BC'));
INSERT INTO big VALUES ('294276-12-31 23:59:59');
SELECT * FROM parts WHERE tab = 'big' ORDER BY bound;
DROP TABLE big;

--
-- A default partition can have the rows of a gap that is closed
--
CREATE TABLE def (a int) PARTITION BY RANGE (a) INTERVAL (10) (PARTITION p0 VALUES LESS THAN (0));
INSERT INTO def VALUES (-1), (25), (45);
CREATE TABLE def_rest PARTITION OF def DEFAULT;
INSERT INTO def VALUES (5), (55);
SELECT tableoid::regclass, a FROM def ORDER BY a;
ALTER TABLE def SET INTERVAL ();
ALTER TABLE def SET INTERVAL (100);
ALTER TABLE def DROP PARTITION p0;
ALTER TABLE def MERGE PARTITIONS FOR (25), FOR (45) INTO PARTITION m;
ALTER TABLE def SPLIT PARTITION FOR (25) AT (22);
SELECT * FROM parts WHERE tab = 'def' ORDER BY bound;
SELECT count(*) FROM def WHERE a = 5;
-- these rows are not in a gap
UPDATE def SET a = 65 WHERE a = 5;
ALTER TABLE def SET INTERVAL ();
SELECT * FROM parts WHERE tab = 'def' ORDER BY bound;
INSERT INTO def_rest VALUES (5);
INSERT INTO def VALUES (5);
SELECT tableoid::regclass, a FROM def ORDER BY a;
-- with a default partition first
ALTER TABLE def SET INTERVAL (10);
ALTER TABLE def SET (partition_interval = 10);
INSERT INTO def VALUES (75);
SELECT tableoid::regclass, a FROM def WHERE a > 50 ORDER BY a;
DROP TABLE def;

--
-- The new partitions number their rows like the table, and have the index
--
CREATE VIEW rowids AS
  SELECT c.relname, c.relkind, c.relhasrowid,
         (SELECT count(*) FROM pg_index i WHERE i.indrelid = c.oid AND i.indkey::text = '-7' AND i.indisunique AND i.indisvalid) AS indexes
    FROM pg_class c WHERE c.relnamespace = 'iv'::regnamespace AND c.relkind IN ('r', 'p');
SET ivorysql.default_with_rowids = on;
CREATE TABLE ri (a int, b int) PARTITION BY RANGE (a) INTERVAL (10) (PARTITION p0 VALUES LESS THAN (0));
INSERT INTO ri VALUES (-1, 0), (5, 1), (6, 2), (15, 3);
SELECT * FROM rowids WHERE relname LIKE 'ri%' ORDER BY relname COLLATE "C";
DECLARE
  r rowid;
  s rowid;
  n int;
BEGIN
  INSERT INTO ri VALUES (25, 4) RETURNING rowid INTO r;
  UPDATE ri SET b = 40 WHERE rowid = r;
  SELECT rowid, b INTO s, n FROM ri WHERE a = 25;
  RAISE NOTICE '% %', r = s, n;
END;
/
SELECT tableoid::regclass, a, b, (rowid).rowno FROM ri ORDER BY a;
-- subpartitions
CREATE TABLE rs (a int, b int) PARTITION BY RANGE (a) INTERVAL (10) SUBPARTITION BY LIST (b)
  (PARTITION p0 VALUES LESS THAN (0) (SUBPARTITION s1 VALUES (1), SUBPARTITION s2 VALUES (DEFAULT)));
INSERT INTO rs VALUES (1, 1), (2, 2);
SELECT * FROM rowids WHERE relname LIKE 'rs%' ORDER BY relname COLLATE "C";
-- without the number, and without the index
CREATE TABLE rw (a int) PARTITION BY RANGE (a) INTERVAL (10) (PARTITION p0 VALUES LESS THAN (0)) WITHOUT ROWID;
INSERT INTO rw VALUES (1);
SELECT * FROM rowids WHERE relname LIKE 'rw%' ORDER BY relname COLLATE "C";
SET ivorysql.create_rowid_index = off;
INSERT INTO ri VALUES (35, 5);
RESET ivorysql.create_rowid_index;
SELECT * FROM rowids WHERE relname LIKE 'ri%' ORDER BY relname COLLATE "C";
ALTER TABLE ri SET WITH ROWID;
SELECT * FROM rowids WHERE relname LIKE 'ri%' ORDER BY relname COLLATE "C";
DROP TABLE ri, rs, rw;
RESET ivorysql.default_with_rowids;

SET client_min_messages = warning;
DROP SCHEMA iv CASCADE;
