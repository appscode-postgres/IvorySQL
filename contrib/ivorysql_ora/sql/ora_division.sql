--
-- The quotient of two integers is a NUMBER, and quotients, averages and
-- variances have the precision of a NUMBER.
--
CREATE TABLE div_t (s smallint, i int, b bigint, n number);
INSERT INTO div_t VALUES (7, 7, 7, 7), (-7, -7, -7, -7), (8, 8, 8, 8);

SELECT 5/2, 7/2, -7/2, 6/3, 0/3, 1/3, 2/3, 10/3, 1/3*3 FROM dual;
SELECT pg_typeof(5/2), pg_typeof(s/2), pg_typeof(i/b), pg_typeof(n/2) FROM div_t WHERE i = 8;
SELECT s/2::smallint, s/2, s/2::bigint, i/2::smallint, i/2, i/2::bigint,
  b/2::smallint, b/2, b/2::bigint, n/2 FROM div_t ORDER BY i;
SELECT i/b, i/s, s/b, n/i, i/n FROM div_t ORDER BY i;

-- 39 or 40 digits, aligned to pairs of digits
SELECT 1/7, 10/7, 100/7, 1000/7, 1/700, 2::number/3, 1e-20::number/3, 123456789012345678901234567890::number/7 FROM dual;
SELECT 999999999999999999999::number/1000000000000000000000 FROM dual;
SELECT (-2147483648)/(-1), (-9223372036854775808)/(-1), 9223372036854775807/2 FROM dual;
SELECT 'NaN'::number/2, 2/'NaN'::number, 'Infinity'::number/2, 2/'Infinity'::number FROM dual;

-- errors
SELECT 1/0 FROM dual;
SELECT i/0 FROM div_t;
SELECT n/0 FROM div_t;
SELECT NULL/0, 1/NULL, i/NULL FROM div_t WHERE i = 8;

-- integer division is still available
SELECT trunc(7/2), trunc(-7/2), mod(7, 2), mod(-7, 2), div(7, 2), 7 OPERATOR(pg_catalog./) 2 FROM dual;

-- assignment rounds
CREATE TABLE div_a (i int, n2 number(5,2), v varchar2(10));
INSERT INTO div_a VALUES (7/2, 2/3, 7/2), (-7/2, -2/3, 1/8), (5/4, 1/3, 6/3);
SELECT * FROM div_a;
UPDATE div_a SET i = i/2;
SELECT i FROM div_a;
SELECT cast(7/2 AS int), cast(5/4 AS int) FROM dual;

-- other uses in SQL
SELECT i FROM div_t WHERE i/2 = 3.5;
SELECT i FROM div_t WHERE i/2 > 3 ORDER BY i/2;
SELECT i FROM div_t ORDER BY i LIMIT 5/2;
SELECT i FROM div_t ORDER BY i OFFSET (3/2) ROWS FETCH FIRST (3/2) ROWS ONLY;
SELECT count(*) FROM div_t WHERE rownum <= 5/2;
SELECT substr('abcdef', 5/2), substr('abcdef', 5/2, 5/2), instr('abcabc', 'b', 5/2),
  lpad('a', 5/2, '*'), rpad('a', 7/2, '*'), round(2.345, 3/2), chr(131/2) FROM dual;
SELECT to_char(5/2), 5/2 || 'x', to_char(1/4, '0.99'), nvl(NULL, 5/2), decode(5/2, 2.5, 'y', 'n') FROM dual;
SELECT (ARRAY[10, 20, 30])[5/2] FROM dual;

-- averages, variances
SELECT avg(s), avg(i), avg(b), avg(n) FROM div_t;
SELECT pg_typeof(avg(s)), pg_typeof(avg(i)), pg_typeof(avg(b)), pg_typeof(avg(n)) FROM div_t;
SELECT var_pop(i), var_samp(i), variance(i) FROM div_t;
SELECT stddev_pop(i), stddev_samp(i), stddev(i) FROM div_t;
SELECT variance(s) = variance(n), variance(b) = variance(n), stddev(s) = stddev(n), stddev(b) = stddev(n) FROM div_t;
-- a single value has no sample variance, but VARIANCE and STDDEV return 0
SELECT variance(i), stddev(i), variance(n), stddev(n), var_samp(i), stddev_samp(n), variance(i::float8), stddev(i::float8)
  FROM div_t WHERE i = 7;
SELECT avg(i), variance(i), stddev(n) FROM div_t WHERE i = 100;
SELECT i, avg(n) OVER (ORDER BY i ROWS 1 PRECEDING), stddev(i) OVER (ORDER BY i ROWS 1 PRECEDING) FROM div_t ORDER BY i;
SELECT avg(1e100::number), variance(1e100::number) FROM generate_series(1, 2);

-- differences of dates are as exact as quotients
SELECT to_date('2026-03-01 00:00:10', 'yyyy-mm-dd hh24:mi:ss') - to_date('2026-03-01', 'yyyy-mm-dd') FROM dual;
SELECT to_date('2026-03-01 00:00:10', 'yyyy-mm-dd hh24:mi:ss') - to_date('2026-03-01', 'yyyy-mm-dd') = 10/86400 AS eq,
  to_date('2026-03-01', 'yyyy-mm-dd') - to_date('2026-04-01', 'yyyy-mm-dd') AS d FROM dual;
SELECT to_char(to_date('2026-03-01', 'yyyy-mm-dd') + 1/24, 'hh24:mi:ss'), to_char(to_date('2026-03-01', 'yyyy-mm-dd') + 90/1440, 'hh24:mi:ss') FROM dual;

-- a stored expression keeps its operator, and is shown so that it can be restored
CREATE VIEW div_v AS SELECT i/2 AS h, i OPERATOR(pg_catalog./) 2 AS p FROM div_t ORDER BY i LIMIT 5/2;
SELECT * FROM div_v;
SELECT pg_get_viewdef('div_v'::regclass);
CREATE INDEX div_i ON div_t ((i/2));
CREATE INDEX div_i2 ON div_t ((i OPERATOR(pg_catalog./) 2));
SELECT pg_get_indexdef('div_i'::regclass), pg_get_indexdef('div_i2'::regclass);
SET enable_seqscan = off;
EXPLAIN (COSTS OFF) SELECT i FROM div_t WHERE i/2 = 3.5;
SELECT i FROM div_t WHERE i/2 = 3.5;
RESET enable_seqscan;

-- the body of a function is parsed in Oracle mode, too
CREATE FUNCTION div_sql(a int, b int) RETURNS number AS 'SELECT a/b' LANGUAGE sql;
CREATE FUNCTION div_std(a int, b int) RETURNS number LANGUAGE sql RETURN a/b;
/
CREATE FUNCTION div_int(a int, b int) RETURN int IS BEGIN RETURN a/b; END;
/
SELECT div_sql(7, 2), div_std(7, 2), div_int(7, 2) FROM dual;

DROP VIEW div_v;
DROP TABLE div_t, div_a;
DROP FUNCTION div_sql(int, int);
DROP FUNCTION div_std(int, int);
DROP FUNCTION div_int(int, int);
