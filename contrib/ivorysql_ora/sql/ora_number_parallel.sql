--
-- NUMBER and the other types of Oracle in parallel plans, in the estimates of
-- the planner, and in JSON
--
CREATE TABLE par_agg AS
  SELECT level / 3 AS n, level AS i, CAST(level AS varchar2(10)) AS v,
         CAST(level / 4 AS binary_float) AS f, CAST(level / 4 AS binary_double) AS d,
         DATE '2020-01-01' + level AS dt
  FROM dual CONNECT BY level <= 1000;
ANALYZE par_agg;

-- every aggregate of these types is safe for parallel plans
SELECT p.oid::regprocedure AS aggregate FROM pg_proc p
WHERE p.pronamespace = 'sys'::regnamespace AND p.prokind = 'a' AND p.proparallel <> 's'
ORDER BY p.oid;

SET parallel_setup_cost = 0;
SET parallel_tuple_cost = 0;
SET min_parallel_table_scan_size = 0;
SET max_parallel_workers_per_gather = 2;
EXPLAIN (COSTS OFF)
SELECT sum(n), avg(n), min(n), max(n), stddev(n), variance(n), min(v), max(dt), min(f)
FROM par_agg;
SELECT sum(n), avg(n), min(n), max(n), min(v), max(v), min(dt), max(dt), min(f) FROM par_agg;
SELECT variance(n), var_pop(n), var_samp(n) FROM par_agg;
SELECT stddev(n), stddev_pop(n), stddev_samp(n) FROM par_agg;
SET max_parallel_workers_per_gather = 0;
SELECT sum(n), avg(n), min(n), max(n), min(v), max(v), min(dt), max(dt), min(f) FROM par_agg;
SELECT variance(n), var_pop(n), var_samp(n) FROM par_agg;
SELECT stddev(n), stddev_pop(n), stddev_samp(n) FROM par_agg;
RESET max_parallel_workers_per_gather;
RESET min_parallel_table_scan_size;
RESET parallel_tuple_cost;
RESET parallel_setup_cost;

-- the histogram of a NUMBER is used inside of its steps, too
CREATE FUNCTION estimated_rows(query text) RETURNS int LANGUAGE plpgsql AS $$
DECLARE
  plan json;
BEGIN
  EXECUTE 'EXPLAIN (FORMAT JSON) ' || query INTO plan;
  RETURN plan->0->'Plan'->>'Plan Rows';
END $$;
/
ALTER TABLE par_agg ALTER COLUMN n SET STATISTICS 1;
ANALYZE par_agg;
SELECT estimated_rows('SELECT * FROM par_agg WHERE n < 33') BETWEEN 80 AND 120 AS ok,
       estimated_rows('SELECT * FROM par_agg WHERE n > 300') BETWEEN 80 AND 120 AS ok;
DROP FUNCTION estimated_rows(text);

-- numbers are numbers in JSON
SELECT row_to_json(x) FROM (SELECT n, i, f, d, v, dt FROM par_agg WHERE i = 2) x;
SELECT to_jsonb(x) FROM (SELECT n, i, f, d, v, dt FROM par_agg WHERE i = 2) x;
SELECT to_json(-0.5) AS a, to_json(CAST('NaN' AS binary_double)) AS b, to_json(1e30) AS c FROM dual;
DROP TABLE par_agg;
