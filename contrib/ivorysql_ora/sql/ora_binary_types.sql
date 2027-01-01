--
-- Which type do expressions with BINARY_FLOAT and BINARY_DOUBLE have?
--
-- BINARY_DOUBLE has the highest precedence, then BINARY_FLOAT, then NUMBER
--
CREATE TABLE bt (f binary_float, d binary_double, n number, i integer, v varchar2(10));
INSERT INTO bt VALUES (2.5, 2.5, 2.5, 3, '2.5');

CREATE VIEW bt_types AS SELECT
  NVL(f, n) AS nvl_fn, NVL(n, f) AS nvl_nf, NVL(f, 0) AS nvl_f0, NVL(n, d) AS nvl_nd, NVL(f, d) AS nvl_fd,
  COALESCE(n, i, f) AS coalesce_nif, COALESCE(f, n, d) AS coalesce_fnd,
  NVL2(i, n, f) AS nvl2_nf, NVL2(i, f, n) AS nvl2_fn, NVL2(i, d, f) AS nvl2_df,
  DECODE(i, 3, f, n) AS decode_fn, DECODE(i, 3, n, f) AS decode_nf, DECODE(i, 3, n, 4, f, d) AS decode_nfd,
  CASE WHEN i = 3 THEN f ELSE n END AS case_fn, CASE WHEN i = 3 THEN n ELSE f END AS case_nf,
  CASE i WHEN 3 THEN i WHEN 4 THEN n ELSE d END AS case_ind, CASE WHEN i = 3 THEN f END AS case_f,
  GREATEST(f, n) AS greatest_fn, LEAST(n, f, d) AS least_nfd,
  NULLIF(f, n + 1) AS nullif_fn, NULLIF(n, f + 1) AS nullif_nf, NULLIF(f, d + 1) AS nullif_fd,
  f + n AS f_plus_n, i * f AS i_times_f, d / n AS d_by_n, f - d AS f_minus_d
  FROM bt;
\d bt_types
SELECT * FROM bt_types \gx
-- the order of the queries doesn't matter
CREATE VIEW bt_union AS
  SELECT n AS a, f AS b, f AS c FROM bt UNION ALL SELECT f, n, d FROM bt UNION ALL SELECT i, i, n FROM bt;
\d bt_union
SELECT * FROM bt_union ORDER BY a, b, c;
SELECT DECODE(f, n, 'same', 'different') AS fn, DECODE(n, d, 'same', 'different') AS nd,
  DECODE(TO_BINARY_FLOAT(0.1), 0.1, 'same', 'different') AS f01 FROM bt;

-- Functions that keep the type
CREATE VIEW bt_same AS SELECT -f AS minus_f, -d AS minus_d, +f AS plus_f, +d AS plus_d,
  ABS(-f) AS abs_f, ABS(-d) AS abs_d, CEIL(f) AS ceil_f, CEIL(d) AS ceil_d, FLOOR(f) AS floor_f, FLOOR(d) AS floor_d,
  ROUND(f) AS round_f, ROUND(d) AS round_d, TRUNC(f) AS trunc_f, TRUNC(d) AS trunc_d, SQRT(f) AS sqrt_f, SQRT(d) AS sqrt_d,
  MOD(f, 2) AS mod_f, MOD(7, f) AS mod_nf, MOD(f, d) AS mod_fd, REMAINDER(f, 2) AS rem_f, REMAINDER(d, 2) AS rem_d,
  NANVL(f, n) AS nanvl_fn, NANVL(f, d) AS nanvl_fd FROM bt;
\d bt_same
SELECT * FROM bt_same \gx
-- that always return a BINARY_DOUBLE
CREATE VIEW bt_double AS SELECT
  EXP(f) AS exp, LN(f) AS ln, LOG(10, f) AS log, LOG(f, 10) AS log_f, LOG(2, 8d) AS log_d, POWER(f, 2) AS power_f, POWER(2, f) AS power_nf,
  POWER(d, 2) AS power_d, SIN(f) AS sin, COS(f) AS cos, TAN(f) AS tan, ASIN(f / 5) AS asin, ACOS(f / 5) AS acos,
  ATAN(f) AS atan, ATAN2(f, 1) AS atan2, SINH(f) AS sinh, COSH(f) AS cosh, TANH(f) AS tanh FROM bt;
\d bt_double
SELECT ROUND(exp, 10), ROUND(ln, 10), ROUND(log, 10), ROUND(log_f, 10), log_d, power_f, ROUND(power_nf, 10), power_d,
  ROUND(sin, 10), ROUND(cos, 10), ROUND(tan, 10), ROUND(asin, 10), ROUND(acos, 10), ROUND(atan, 10), ROUND(atan2, 10),
  ROUND(sinh, 10), ROUND(cosh, 10), ROUND(tanh, 10) FROM bt_double \gx
-- and a NUMBER
CREATE VIEW bt_number AS SELECT SIGN(f) AS sign_f, SIGN(d) AS sign_d, ROUND(f, 1) AS round_f, ROUND(d, 1) AS round_d,
  TRUNC(f, 1) AS trunc_f, TRUNC(d, 1) AS trunc_d, BITAND(f, 2) AS bitand_f FROM bt;
\d bt_number
SELECT * FROM bt_number;

-- There are no errors for special values
SELECT SIGN(0d), SIGN(-0.5f), SIGN(0d/0), SIGN(-1d/0) FROM dual;
SELECT MOD(f, 0), MOD(-5d, 3), REMAINDER(5d, 0), SQRT(-1f), LN(0d), LN(-1f), LOG(10, -1d), ASIN(2d), ACOS(2f) FROM bt;
SELECT POWER(-8f, 1/3), POWER(0d, -1), POWER(0d, 0), EXP(1000d), COSH(1000d), POWER(1e200d, 2) FROM dual;
SELECT CAST(1e200d AS BINARY_FLOAT) AS big, CAST(1e-60d AS BINARY_FLOAT) AS small, CAST(1e39 AS BINARY_FLOAT) AS num FROM dual;
SELECT ROUND(-0.4d), CEIL(-0.5f), -(0d), 1/(-(0d)) FROM dual;
SELECT ROUND(2.5d), ROUND(3.5f), ROUND(-2.5d), ROUND(2.5) FROM dual;

-- Strings become a NUMBER, as before
SELECT -v, +v, ABS(v), SQRT('4'), MOD('5', 3), LOG('10', 100), -'5', - NULL FROM bt;
SELECT LOG(2, 8), LOG(2.5, 6.25), POWER(2, 3), SQRT(2) FROM dual;

-- Aggregates
CREATE TABLE ba (k integer, f binary_float, d binary_double);
INSERT INTO ba VALUES (1, 16777216, 1), (1, 1, 2), (1, 1, 3), (1, 1, NULL);
INSERT INTO ba SELECT 2, 0.1, 0.1 FROM dual CONNECT BY LEVEL <= 10;
INSERT INTO ba VALUES (3, 3e38, 1e200), (3, 3e38, 2e200), (4, 2.5, 2.5), (4, 4, 4), (5, NULL, NULL), (6, 1f/0, 7);
CREATE VIEW ba_types AS SELECT SUM(f) AS sum_f, SUM(d) AS sum_d, AVG(f) AS avg_f, AVG(d) AS avg_d,
  MIN(f) AS min_f, MIN(d) AS min_d, MAX(f) AS max_f, MAX(d) AS max_d, MEDIAN(f) AS median_f, MEDIAN(d) AS median_d,
  STDDEV(f) AS stddev_f, STDDEV(d) AS stddev_d, STDDEV_POP(f) AS stddev_pop_f, STDDEV_POP(d) AS stddev_pop_d,
  STDDEV_SAMP(f) AS stddev_samp_f, STDDEV_SAMP(d) AS stddev_samp_d, VARIANCE(f) AS variance_f, VARIANCE(d) AS variance_d,
  VAR_POP(f) AS var_pop_f, VAR_POP(d) AS var_pop_d, VAR_SAMP(f) AS var_samp_f, VAR_SAMP(d) AS var_samp_d,
  CORR(f, f) AS corr_f, CORR(d, d) AS corr_d, COVAR_POP(f, d) AS covar_pop_fd, COVAR_SAMP(f, k) AS covar_samp_fk,
  REGR_SLOPE(f, f) AS slope_f, REGR_INTERCEPT(d, d) AS intercept_d, REGR_R2(f, f) AS r2_f,
  REGR_AVGX(f, f) AS avgx_f, REGR_AVGY(d, d) AS avgy_d, REGR_SXX(f, f) AS sxx_f, REGR_SYY(d, d) AS syy_d, REGR_SXY(f, f) AS sxy_f,
  PERCENTILE_CONT(0.5) WITHIN GROUP (ORDER BY f) AS cont_f, PERCENTILE_CONT(0.5) WITHIN GROUP (ORDER BY d) AS cont_d,
  PERCENTILE_DISC(0.5) WITHIN GROUP (ORDER BY f) AS disc_f, PERCENTILE_DISC(0.5) WITHIN GROUP (ORDER BY d) AS disc_d
  FROM ba WHERE k = 4;
\d ba_types
SELECT * FROM ba_types \gx
-- BINARY_FLOAT is added in single precision, and there is no overflow
SELECT k, SUM(f), AVG(f), SUM(d), AVG(d), MAX(f), MIN(d), MEDIAN(d) FROM ba GROUP BY k ORDER BY k;
SELECT k, VARIANCE(f), STDDEV(d), VAR_SAMP(d) FROM ba WHERE k > 2 GROUP BY k ORDER BY k;
SELECT SUM(f), AVG(d), VARIANCE(f), MEDIAN(d) FROM ba WHERE k = 7;
SELECT f, SUM(f) OVER (ORDER BY d ROWS 1 PRECEDING), RATIO_TO_REPORT(f) OVER (), RATIO_TO_REPORT(d) OVER () FROM ba WHERE k = 4 ORDER BY d;
-- the same in parallel
CREATE TABLE bp (d binary_double, f binary_float);
INSERT INTO bp SELECT MOD(LEVEL, 100), MOD(LEVEL, 8) FROM dual CONNECT BY LEVEL <= 2000;
SET parallel_setup_cost = 0;
SET parallel_tuple_cost = 0;
SET min_parallel_table_scan_size = 0;
SET debug_parallel_query = regress;
EXPLAIN (COSTS OFF) SELECT SUM(d), AVG(f) FROM bp;
SELECT SUM(d), AVG(d), ROUND(VARIANCE(d), 5) AS variance, SUM(f), AVG(f), MAX(d), ROUND(STDDEV(f), 5) AS stddev FROM bp;
RESET debug_parallel_query;
RESET min_parallel_table_scan_size;
RESET parallel_tuple_cost;
RESET parallel_setup_cost;

-- With sys in the search_path, calls in PostgreSQL mode find the same
-- functions as before
SET ivorysql.compatible_mode TO pg;
SET search_path TO public, sys, pg_catalog;
SELECT pg_typeof(sqrt(2)), pg_typeof(atan2(1, 2)), pg_typeof(log(2, 8)), pg_typeof(exp(1::float4)), pg_typeof(round(2.5)), pg_typeof(avg(1::float8));
RESET search_path;
RESET ivorysql.compatible_mode;

DROP VIEW ba_types, bt_number, bt_double, bt_same, bt_union, bt_types;
DROP TABLE bt, ba, bp;
