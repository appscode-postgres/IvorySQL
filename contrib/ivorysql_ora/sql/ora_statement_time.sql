--
-- SYSDATE, SYSTIMESTAMP, CURRENT_DATE, CURRENT_TIMESTAMP and LOCALTIMESTAMP
-- are the same in all rows of a statement, and advance between the statements
-- of a transaction.
--
SELECT count(DISTINCT d) AS d, count(DISTINCT t) AS t, count(DISTINCT cd) AS cd, count(DISTINCT ct) AS ct, count(DISTINCT lt) AS lt
  FROM (SELECT sysdate d, systimestamp t, current_date cd, current_timestamp ct, localtimestamp lt, pg_sleep(0.4)
		FROM generate_series(1, 4)) x;

BEGIN;
CREATE TABLE st_t (n int, d date, t timestamp with time zone, cd date, ct timestamp with time zone, lt timestamp);
INSERT INTO st_t VALUES (1, sysdate, systimestamp, current_date, current_timestamp, localtimestamp);
SELECT pg_sleep(1.1);
INSERT INTO st_t VALUES (2, sysdate, systimestamp, current_date, current_timestamp, localtimestamp);
COMMIT;
SELECT b.d > a.d AS d, b.t > a.t AS t, b.cd > a.cd AS cd, b.ct > a.ct AS ct, b.lt > a.lt AS lt
  FROM st_t a, st_t b WHERE a.n = 1 AND b.n = 2;
DROP TABLE st_t;

DECLARE
  t1 timestamp;
  t2 timestamp;
  d1 date;
  d2 date;
BEGIN
  t1 := systimestamp;
  d1 := sysdate;
  PERFORM pg_sleep(1.1);
  t2 := systimestamp;
  d2 := sysdate;
  RAISE NOTICE 'assignments: % %', t2 > t1, d2 > d1;
  SELECT systimestamp INTO t1 FROM dual;
  PERFORM pg_sleep(0.1);
  SELECT systimestamp INTO t2 FROM dual;
  RAISE NOTICE 'queries: %', t2 > t1;
END;
/

-- a function that is called by the statement doesn't change its time
CREATE FUNCTION st_slow(i int) RETURN int IS
  t timestamp;
BEGIN
  PERFORM pg_sleep(0.1);
  t := systimestamp;
  RETURN i;
END;
/
SELECT count(DISTINCT t) FROM (SELECT st_slow(g), systimestamp t FROM generate_series(1, 3) g) x;
DROP FUNCTION st_slow(int);

-- parallel workers have the time of the leader
CREATE TABLE st_big AS SELECT g AS id FROM generate_series(1, 20000) g;
ANALYZE st_big;
SET parallel_setup_cost = 0;
SET parallel_tuple_cost = 0;
SET min_parallel_table_scan_size = 0;
SET debug_parallel_query = on;
EXPLAIN (COSTS OFF) SELECT count(*) FROM st_big WHERE systimestamp = (SELECT systimestamp FROM dual);
SELECT count(*) FROM st_big WHERE systimestamp = (SELECT systimestamp FROM dual);
DROP TABLE st_big;
