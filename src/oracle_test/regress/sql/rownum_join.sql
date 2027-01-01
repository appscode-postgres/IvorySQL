--
-- ROWNUM numbers the rows of a query, not those of the tables below a join,
-- of its subqueries or of each parallel process.
--
CREATE TABLE rj_a (id int, g int);
CREATE TABLE rj_b (id int, n varchar2(5));
INSERT INTO rj_a SELECT x, mod(x, 3) FROM generate_series(1, 6) x;
INSERT INTO rj_b SELECT x, 'n' || x FROM generate_series(2, 9) x;
ANALYZE rj_a, rj_b;

-- each kind of join
SET enable_mergejoin = off;
SET enable_nestloop = off;
EXPLAIN (COSTS OFF) SELECT rownum, a.id FROM rj_a a, rj_b b WHERE a.id = b.id;
SELECT rownum, a.id FROM rj_a a, rj_b b WHERE a.id = b.id;
SELECT rownum, a.id, b.id FROM rj_a a LEFT JOIN rj_b b ON a.id = b.id;
SET enable_hashjoin = off;
SET enable_mergejoin = on;
EXPLAIN (COSTS OFF) SELECT rownum, a.id FROM rj_a a, rj_b b WHERE a.id = b.id;
SELECT rownum, a.id FROM rj_a a, rj_b b WHERE a.id = b.id;
SELECT rownum, a.id, b.id FROM rj_a a FULL JOIN rj_b b ON a.id = b.id;
SET enable_mergejoin = off;
SET enable_nestloop = on;
EXPLAIN (COSTS OFF) SELECT rownum, a.id FROM rj_a a, rj_b b WHERE a.id = b.id;
SELECT rownum, a.id FROM rj_a a, rj_b b WHERE a.id = b.id;
RESET enable_hashjoin;
RESET enable_mergejoin;

-- conditions
SELECT a.id FROM rj_a a, rj_b b WHERE a.id = b.id AND rownum <= 7/2;
SELECT a.id FROM rj_a a, rj_b b WHERE a.id = b.id AND rownum BETWEEN 1 AND 2 AND a.id > 2;
SELECT count(*) FROM rj_a a, rj_b b WHERE a.id = b.id AND rownum > 1;
SELECT count(*) FROM (SELECT a.id FROM rj_a a, rj_b b WHERE a.id = b.id AND rownum <= 3 ORDER BY a.id DESC) x;
SELECT rownum, a.id FROM rj_a a WHERE EXISTS (SELECT 1 FROM rj_b b WHERE b.id = a.id) AND rownum < 3.5;
SELECT rownum, a.id FROM rj_a a WHERE NOT EXISTS (SELECT 1 FROM rj_b b WHERE b.id = a.id + 5) AND rownum < 1.5;
DECLARE
  m int := 2;
  c int;
BEGIN
  SELECT count(*) INTO c FROM rj_a a, rj_b b WHERE a.id = b.id AND rownum <= m;
  RAISE NOTICE 'count %', c;
END;
/

-- three tables, aggregates, window functions, DISTINCT
SELECT rownum, a.id FROM rj_a a, rj_b b, rj_a c WHERE a.id = b.id AND b.id = c.id;
SELECT sum(rownum), max(rownum), count(*) FROM rj_a a, rj_b b WHERE a.id = b.id;
SELECT DISTINCT rownum FROM rj_a a, rj_b b WHERE a.id = b.id ORDER BY 1;
SELECT rownum, row_number() OVER (ORDER BY id DESC) AS rn, id FROM rj_a ORDER BY id;
SELECT rownum + 1 AS r, sum(g) OVER (ORDER BY id) AS s, sum(rownum) OVER (ORDER BY id DESC) AS d, id FROM rj_a ORDER BY id;

-- each query level has a ROWNUM of its own
SELECT x.rn, x.id, b.n FROM (SELECT rownum rn, id FROM rj_a) x, rj_b b WHERE x.id = b.id ORDER BY x.id;
SELECT x.rn, y.rn, x.id FROM (SELECT rownum rn, id FROM rj_a) x, (SELECT rownum rn, id FROM rj_b) y WHERE x.id = y.id ORDER BY x.id;
SELECT rownum, a.id, (SELECT max(rownum) FROM rj_a z, rj_b y WHERE z.id = y.id AND z.id <= a.id) AS s
  FROM rj_a a, rj_b b WHERE a.id = b.id ORDER BY a.id;
SELECT rownum, id FROM rj_a WHERE id IN (SELECT id FROM rj_b WHERE rownum <= 2);
SELECT a.id FROM rj_a a WHERE a.id IN (SELECT y.id FROM rj_a z, rj_b y WHERE z.id = y.id AND rownum <= 2) ORDER BY a.id;
SELECT id FROM rj_a a WHERE EXISTS (SELECT 1 FROM rj_b b WHERE b.id = a.id AND rownum <= 1) ORDER BY id;
WITH c AS MATERIALIZED (SELECT rownum r, id FROM rj_a) SELECT rownum, r, id FROM c;
SELECT rownum, id FROM (SELECT id FROM rj_a WHERE id < 3 UNION ALL SELECT id FROM rj_b WHERE id < 5);
SELECT rownum, a.id FROM rj_a a, rj_b b WHERE a.id = b.id AND a.id < 4 UNION ALL SELECT rownum, id FROM rj_a WHERE id < 3;

-- an outer condition doesn't change the numbers in a subquery
SELECT * FROM (SELECT rownum rn, id FROM rj_a) WHERE id > 3;
SELECT * FROM (SELECT id FROM rj_a WHERE rownum <= 7/2) WHERE id > 1;
SELECT * FROM (SELECT id FROM rj_a WHERE rownum BETWEEN 1 AND 3) WHERE id > 1;
CREATE VIEW rj_v AS SELECT rownum rn, id FROM rj_a;
SELECT * FROM rj_v WHERE id = 5;
SELECT v.rn, v.id FROM rj_v v, rj_b b WHERE v.id = b.id AND b.id = 5;
DROP VIEW rj_v;

-- partitions
CREATE TABLE rj_p (id int) PARTITION BY RANGE (id);
CREATE TABLE rj_p1 PARTITION OF rj_p FOR VALUES FROM (1) TO (4);
CREATE TABLE rj_p2 PARTITION OF rj_p FOR VALUES FROM (4) TO (10);
INSERT INTO rj_p SELECT x FROM generate_series(1, 6) x;
SET enable_partitionwise_join = on;
SELECT rownum, x.id FROM rj_p x, rj_p y WHERE x.id = y.id;
RESET enable_partitionwise_join;

-- data modification
CREATE TABLE rj_c AS SELECT rownum rn, a.id FROM rj_a a, rj_b b WHERE a.id = b.id;
SELECT min(rn), max(rn), count(DISTINCT rn) FROM rj_c;
UPDATE rj_a SET g = 100 WHERE id IN (SELECT a.id FROM rj_a a, rj_b b WHERE a.id = b.id AND rownum <= 2);
DELETE FROM rj_a WHERE g < 100 AND rownum <= 3;
SELECT count(*) FROM rj_a;

-- ROWNUM can't be used in a parallel plan
CREATE TABLE rj_big AS SELECT g AS id FROM generate_series(1, 20000) g;
ANALYZE rj_big;
SET parallel_setup_cost = 0;
SET parallel_tuple_cost = 0;
SET min_parallel_table_scan_size = 0;
EXPLAIN (COSTS OFF) SELECT count(*) FROM rj_big;
EXPLAIN (COSTS OFF) SELECT max(r) FROM (SELECT rownum r FROM rj_big) x;
SELECT count(*), max(r), count(DISTINCT r) FROM (SELECT rownum r FROM rj_big) x;
SELECT count(*) FROM rj_big WHERE rownum <= 7/2;

DROP TABLE rj_a, rj_b, rj_c, rj_p, rj_big;
