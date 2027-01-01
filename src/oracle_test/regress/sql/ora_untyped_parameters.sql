--
-- Parameters of the extended protocol whose type the client doesn't give
--
-- Where nothing else decides, such a parameter is a VARCHAR2, as the strings
-- that Oracle's drivers send.  Otherwise it has the type that it is used with.
--

-- any type is good for NULL tests and NVL2
SELECT NVL2($1, 1, -2) AS a FROM dual \bind x \g
SELECT NVL2($1, 1, -2) AS a FROM dual \bind '' \g
SELECT NVL2($1, $2, $3) AS a FROM dual \bind x y z \g

-- an optional condition: the type comes from the other place
CREATE TABLE untyped_t (id int, name varchar2(10), day date);
INSERT INTO untyped_t VALUES (1, 'one', DATE '2024-01-01');
INSERT INTO untyped_t VALUES (2, 'two', DATE '2024-02-01');
SELECT id FROM untyped_t WHERE $1 IS NULL OR id = $1 ORDER BY id \bind 2 \g
SELECT id FROM untyped_t WHERE $1 IS NULL OR id = $1 ORDER BY id \bind '' \g
SELECT id FROM untyped_t WHERE day >= $1 OR $1 IS NULL ORDER BY id \bind '2024-01-15' \g
EXPLAIN (COSTS OFF) SELECT id FROM untyped_t WHERE $1 IS NOT NULL \bind x \g

-- a string that is used in several ways is converted where necessary
SELECT $1 AS a, $1 || 'x' AS b, $1 + 1 AS c FROM dual \bind 2 \g
SELECT id FROM untyped_t WHERE name = $1 OR id = $1 ORDER BY id \bind 2 \g
SELECT id FROM untyped_t WHERE name || '' = $1 OR day > $1 ORDER BY id \bind '2024-01-15' \g
-- The first place decides: after a number, it is a number, and the strings are
-- converted.  A name that isn't a number is an error.
CREATE TABLE untyped_codes (id int, name varchar2(10));
INSERT INTO untyped_codes SELECT i, TO_CHAR(i, 'FM0000') FROM generate_series(1, 1000) i;
SELECT id FROM untyped_codes WHERE name = $1 OR id = $1 ORDER BY id \bind 7 \g
SELECT id FROM untyped_codes WHERE id = $1 OR name = $1 ORDER BY id \bind 7 \g
SELECT id FROM untyped_codes WHERE name = $1 OR id = $1 ORDER BY id \bind 0008 \g
SELECT id FROM untyped_t WHERE id = $1 OR name = $1 \bind 7 \g
SELECT id FROM untyped_t WHERE name = $1 OR id = $1 ORDER BY id \bind two \g
-- in the first order, both indexes are used, as the parameter is converted
CREATE INDEX untyped_codes_id ON untyped_codes (id);
CREATE INDEX untyped_codes_name ON untyped_codes (name);
ANALYZE untyped_codes;
SET plan_cache_mode = force_generic_plan;
PREPARE untyped_q AS SELECT * FROM untyped_codes WHERE name = $1 OR id = $1;
EXPLAIN (COSTS OFF) EXECUTE untyped_q('7');
DEALLOCATE untyped_q;
PREPARE untyped_q AS SELECT * FROM untyped_codes WHERE id = $1 OR name = $1;
EXPLAIN (COSTS OFF) EXECUTE untyped_q(7);
DEALLOCATE untyped_q;
RESET plan_cache_mode;
DROP TABLE untyped_codes;

-- functions with arguments of any type
SELECT JSON_OBJECT($1 VALUE 5) AS a, JSON_OBJECT('a' VALUE $2) AS b FROM dual \bind k l \g
SELECT JSON_ARRAY($1, $2) AS a, concat($3, $4) AS b FROM dual \bind k l m n \g
SELECT JSON_OBJECTAGG($1 VALUE $2) AS a, COUNT($3) AS b FROM dual \bind k l '' \g
SELECT json_object_agg($1, $2) AS a FROM dual \bind k l \g

-- a column of a subquery can be converted like every VARCHAR2
SELECT a + 1 AS b FROM (SELECT $1 a FROM dual) \bind 4 \g
SELECT $1 AS a, $2 IS NULL AS b, $3 + 1 AS c FROM dual \parse untyped_q
SELECT parameter_types FROM pg_prepared_statements WHERE name = 'untyped_q';
DEALLOCATE untyped_q;

-- DECODE compares with the type of the first search value, and has the type of
-- the first result
SELECT DECODE($1, 123, 'a', 4, 'b', 'c') AS a FROM dual \bind 123.0 \g
SELECT DECODE($1, '123', 'a', 4, 'b', 'c') AS a FROM dual \bind 123.0 \g
SELECT DECODE($1, $2, 1, 2) AS a FROM dual \bind x x \g
SELECT DECODE($1, NULL, 1, 2) AS a FROM dual \bind '' \g
SELECT DECODE(5, $1, $2, $3) AS a FROM dual \bind 5 a b \g
SELECT DECODE(DATE '2024-01-01', $1, 1, 2) AS a FROM dual \bind '2024-01-01' \g
SELECT DECODE(5, 6, 1, $1) + 1 AS a FROM dual \bind 7.5 \g
SELECT DECODE(1, 1, DATE '2024-01-01', $1) AS a FROM dual \bind '2024-02-01' \g

-- INSERT ALL: the type is that of the column
CREATE TABLE untyped_all (d date, n number, i int, v varchar2(10), r raw(4));
CREATE TABLE untyped_names (name varchar2(10));
INSERT ALL INTO untyped_all VALUES (a, b, c, d, e)
  SELECT $1 a, $2 b, $3 c, $4 d, $5 e FROM dual \bind '2024-01-01' 2.5 3 four 05ff \g
INSERT ALL WHEN n > 1 THEN INTO untyped_all (n, i)
  SELECT $1 n, $2 i FROM dual \bind 2 3 \g
-- columns of different types take a VARCHAR2
INSERT ALL INTO untyped_all (d) VALUES (a) INTO untyped_names VALUES (a)
  SELECT $1 a FROM dual \bind '2024-03-01' \g
SELECT * FROM untyped_all ORDER BY d, n;
SELECT * FROM untyped_names;

-- a NUMBER in arithmetic, also with an integer
SELECT $1 + 1 AS a, 7 - $1 AS b, $1 * 2 AS c, 5 / $1 AS d, -$1 AS e FROM dual \bind 2.5 \g
SELECT $1 + $2 AS a, $1 - $2 AS b, $1 * $2 AS c, $1 / $2 AS d FROM dual \bind 7.5 2.5 \g
SELECT $1 + 1.5 AS a, $1 || 1 AS b FROM dual \bind 2.5 \g
SELECT $1 + 1 AS a FROM dual \bind x \g
-- or with a date, where it is a number of days
SELECT TO_CHAR(DATE '2024-03-10' + $1, 'YYYY-MM-DD HH24') AS a,
       TO_CHAR($1 + DATE '2024-03-10', 'YYYY-MM-DD HH24') AS b,
       TO_CHAR(DATE '2024-03-10' - $1, 'YYYY-MM-DD HH24') AS c FROM dual \bind 1.5 \g
SELECT INTERVAL '2' DAY * $1 AS a, INTERVAL '2' DAY / $1 AS b FROM dual \bind 2.5 \g

-- functions of numbers
SELECT ROUND($1) AS a, TRUNC($1) AS b, ROUND($1, $2) AS c, TRUNC($1, $2) AS d,
       ROUND($1, 1) AS e, ROUND(2.345, $2) AS f FROM dual \bind 2.555 2 \g
SELECT MOD($1, 2) AS a, MOD(7, $1) AS b, ABS($1) AS c, POWER($1, 2) AS d FROM dual \bind 2.5 \g
SELECT SUM($1) AS a, AVG($1) AS b, MAX($1) AS c FROM untyped_t \bind 2.5 \g
-- the fraction of a position or a number of rows is ignored
SELECT SUBSTR('abcdef', $1) AS a, SUBSTR('abcdef', 1, $1) AS b, LPAD('x', $1, '-') AS c FROM dual \bind 2.9 \g
SELECT id FROM untyped_t WHERE ROWNUM <= $1 ORDER BY id \bind 1.5 \g
SELECT id FROM untyped_t ORDER BY id FETCH FIRST $1 ROWS ONLY \bind 1.5 \g
SELECT id FROM untyped_t ORDER BY id OFFSET $1 ROWS FETCH NEXT $2 ROWS ONLY \bind 1 1 \g

-- an integer is compared with the number, and not with a rounded one
SELECT COUNT(*) FROM untyped_t WHERE id = $1 \bind 1.5 \g
SELECT COUNT(*) FROM untyped_t WHERE id <> $1 \bind 1.5 \g
SELECT id FROM untyped_t WHERE id < $1 ORDER BY id \bind 1.5 \g
SELECT id FROM untyped_t WHERE $1 <= id ORDER BY id \bind 1.5 \g
SELECT id FROM untyped_t WHERE id BETWEEN $1 AND $2 ORDER BY id \bind 1.5 2.5 \g
SELECT id FROM untyped_t WHERE id IN ($1, $2) ORDER BY id \bind 1.5 2 \g
SELECT id FROM untyped_t WHERE id NOT IN ($1, $2) ORDER BY id \bind 1.5 2 \g
SELECT id FROM untyped_t WHERE id IN ($1, 1, 2.5) ORDER BY id \bind 7 \g
SELECT id FROM untyped_t WHERE id + 1 = $1 ORDER BY id \bind 3 \g
-- also if the expression is the smallest bigint
SELECT COUNT(*) FROM dual WHERE (-9223372036854775807 - 1)::pg_catalog.int8 IN ($1, 1) \bind 2.5 \g
SELECT COUNT(*) FROM dual WHERE (-9223372036854775807 - 1)::pg_catalog.int8 NOT IN ($1, 1) \bind 2.5 \g
SELECT COUNT(*) FROM dual WHERE (-9223372036854775807 - 1)::pg_catalog.int8 IN ($1, 1) \bind -9223372036854775808 \g
SELECT COUNT(*) FROM untyped_t WHERE id < $1 \bind 1e30 \g
SELECT COUNT(*) FROM untyped_t WHERE id = $1 \bind 1e30 \g
SELECT COUNT(*) FROM untyped_t WHERE id = $1 \bind x \g
-- and is rounded when it is stored
UPDATE untyped_t SET id = $1 WHERE id = 2 \bind 7.5 \g
INSERT INTO untyped_t (id) VALUES ($1) \bind 2.5 \g
SELECT id FROM untyped_t ORDER BY id;

-- the types that are kinds of NUMBER
CREATE TABLE untyped_floats (f float(10), r real, d double precision, n numeric(5,2));
INSERT INTO untyped_floats VALUES (2.5, 2.5, 2.5, 2.5);
SELECT COUNT(*) FROM untyped_floats WHERE f = $1 AND r = $1 AND d = $1 AND n = $1 \bind 2.5 \g
SELECT COUNT(*) FROM untyped_floats WHERE $1 IN (f, r, n) AND n IN ($1, 1) AND f < $2 \bind 2.5 2.6 \g
SELECT f + $1 AS f, $1 * r AS r, d - $1 AS d, $1 / n AS n FROM untyped_floats \bind 1.25 \g
SELECT CAST($1 AS FLOAT) + 1 AS f, CAST($1 AS FLOAT(4)) + $2 AS f4, CAST($1 AS REAL) + 1 AS r,
       CAST($1 AS NUMERIC(5,2)) + 1 AS n, CAST($1 AS DECIMAL(5)) + $2 AS d FROM dual \bind 2.567 1 \g
INSERT INTO untyped_floats VALUES ($1, $1, $1, $1) \bind 123.456789 \g
UPDATE untyped_floats SET f = $1, n = n + $2 WHERE n = 2.5 \bind 0.123456789 0.005 \g
SELECT * FROM untyped_floats ORDER BY n;
INSERT INTO untyped_floats (n) VALUES ($1) \bind 1234.5 \g
SELECT COUNT(*) FROM untyped_floats WHERE f = $1 \bind x \g
DROP TABLE untyped_floats;

-- the index is used all the same
CREATE TABLE untyped_index (i int PRIMARY KEY, n number UNIQUE);
SET enable_seqscan = off;
SET enable_bitmapscan = off;
SET plan_cache_mode = force_generic_plan;
PREPARE untyped_1 AS SELECT * FROM untyped_index WHERE i = $1;
PREPARE untyped_2 AS SELECT * FROM untyped_index WHERE i = $1 + 1;
PREPARE untyped_3 AS SELECT * FROM untyped_index WHERE i BETWEEN $1 AND $2;
PREPARE untyped_4 AS SELECT * FROM untyped_index WHERE i IN ($1, $2);
PREPARE untyped_5 AS SELECT * FROM untyped_index WHERE n = $1 + 1;
EXPLAIN (COSTS OFF) EXECUTE untyped_1(1);
EXPLAIN (COSTS OFF) EXECUTE untyped_2(1);
EXPLAIN (COSTS OFF) EXECUTE untyped_3(1, 2);
EXPLAIN (COSTS OFF) EXECUTE untyped_4(1, 2);
EXPLAIN (COSTS OFF) EXECUTE untyped_5(1);
RESET enable_seqscan;
RESET enable_bitmapscan;
RESET plan_cache_mode;
DEALLOCATE untyped_1;
DEALLOCATE untyped_2;
DEALLOCATE untyped_3;
DEALLOCATE untyped_4;
DEALLOCATE untyped_5;

-- the partition must be known before there are values
CREATE TABLE untyped_part (k int) PARTITION BY RANGE (k) (PARTITION p1 VALUES LESS THAN (10));
SELECT * FROM untyped_part PARTITION FOR ($1) \bind 5 \g
SELECT * FROM untyped_part PARTITION FOR (4 + $1) \bind 5 \g

-- nothing changes for a function that doesn't exist
SELECT untyped_nofunc($1) FROM dual \bind 5 \g

DROP TABLE untyped_t, untyped_all, untyped_names, untyped_part, untyped_index;
