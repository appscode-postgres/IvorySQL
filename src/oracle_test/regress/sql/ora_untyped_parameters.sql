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

-- the partition must be known before there are values
CREATE TABLE untyped_part (k int) PARTITION BY RANGE (k) (PARTITION p1 VALUES LESS THAN (10));
SELECT * FROM untyped_part PARTITION FOR ($1) \bind 5 \g
SELECT * FROM untyped_part PARTITION FOR (4 + $1) \bind 5 \g

-- nothing changes for a function that doesn't exist
SELECT untyped_nofunc($1) FROM dual \bind 5 \g

DROP TABLE untyped_t, untyped_all, untyped_names, untyped_part;
