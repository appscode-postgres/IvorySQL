--
-- Mathematical functions of NUMBER
--
-- These must calculate exactly, or to the 39 or 40 digits of a NUMBER, and
-- not in double precision.  The expected values are not taken from the output:
-- they are derived by hand, or they are well-known constants.
--
SET extra_float_digits = 0;

CREATE TABLE numfn (id integer, a number);
INSERT INTO numfn VALUES
  (1, 4.5), (2, 2.5), (3, -2.5), (4, 0.5), (5, -0.5), (6, 1.5),
  (7, 12345678901234567890.12),
  (8, 99999999999999999999999999999999999999),
  (9, 12345678901234567890123456789012345678.5),
  (10, -0.000000000000000000000000000000000000005),
  (11, 0), (12, NULL);

-- a half is rounded away from zero
SELECT id, round(a), round(a, 1) AS round1, round(a, -1) AS round_1 FROM numfn ORDER BY id;
SELECT id, trunc(a), trunc(a, 1) AS trunc1, trunc(a, -1) AS trunc_1 FROM numfn ORDER BY id;
SELECT id, ceil(a), floor(a), abs(a), sign(a) FROM numfn ORDER BY id;
SELECT round(15.193::number, 1), round(15.193::number, -1), round(-15::number, -1) AS r3,
       round(1250::number, -2) AS r4, round(1.005::number, 2) AS r5,
       round(4::number, -1) AS r6, round(12345::number, -10) AS r7,
       trunc(15.79::number, 1) AS t1, trunc(-15.79::number, -1) AS t2;
-- more than 30 decimal places
SELECT round(1.00000000000000000000000000000000005::number, 34),
       trunc(1.00000000000000000000000000000000009::number, 34),
       round(a, 38) AS r3, round(a, 39) AS r4 FROM numfn WHERE id = 10;

-- the first query must not return any rows
CREATE TABLE numfn_check (what text, result number, expected number);
INSERT INTO numfn_check VALUES
  ('sqrt(2)', sqrt(2::number), 1.41421356237309504880168872420969807857),
  ('sqrt(3)', sqrt(3::number), 1.73205080756887729352744634150587236694),
  ('sqrt(0.5)', sqrt(0.5::number), 0.7071067811865475244008443621048490392848),
  ('sqrt(1e40)', sqrt(1e40::number), 1e20),
  ('sqrt(1e-40)', sqrt(1e-40::number), 1e-20),
  ('sqrt(152.2756)', sqrt(152.2756::number), 12.34),
  ('sqrt(0)', sqrt(0::number), 0),
  ('exp(0)', exp(0::number), 1),
  ('exp(1)', exp(1::number), 2.71828182845904523536028747135266249776),
  ('exp(-1)', exp(-1::number), 0.3678794411714423215955237701614608674458),
  ('ln(1)', ln(1::number), 0),
  ('ln(2)', ln(2::number), 0.6931471805599453094172321214581765680755),
  ('ln(10)', ln(10::number), 2.30258509299404568401799145468436420760),
  -- x - x^2/2 + x^3/3 - x^4/4 + x^5/5
  ('ln(1+1e-10)', ln(1.0000000001::number), 0.00000000009999999999500000000033333333330833333334),
  ('log(10, 2)', log(10::number, 2), 0.3010299956639811952137388947244930267682),
  ('log(2, 1024)', log(2::number, 1024), 10),
  ('log(0.5, 8)', log(0.5::number, 8), -3),
  ('log(10, 1e-30)', log(10::number, 1e-30), -30),
  ('log(1000)', log(1000::number), 3),
  ('log10(0.001)', log10(0.001::number), -3),
  ('power(2, 0.5)', power(2::number, 0.5), 1.41421356237309504880168872420969807857),
  ('power(4, -0.5)', power(4::number, -0.5), 0.5),
  ('power(2, -2)', power(2::number, -2), 0.25),
  ('power(-2, 3)', power(-2::number, 3), -8),
  ('power(-8, -1)', power(-8::number, -1), -0.125),
  ('power(1.1, 20)', power(1.1::number, 20), 6.72749994932560009201),
  ('power(3, 100)', power(3::number, 100), 515377520732011331036461129765621272702107522001),
  ('power(10, -50)', power(10::number, -50), 1e-50),
  ('power(10, 125)', power(10::number, 125), 1e125),
  ('power(0, 0)', power(0::number, 0), 1),
  ('power(0, 2.5)', power(0::number, 2.5), 0),
  ('pow(0.1, 3)', pow(0.1::number, 3), 0.001),
  ('mod(11, 4)', mod(11::number, 4), 3),
  ('mod(-11, 4)', mod(-11::number, 4), -3),
  ('mod(11, -4)', mod(11::number, -4), 3),
  ('mod(7.25, 0)', mod(7.25::number, 0), 7.25);
INSERT INTO numfn_check
  SELECT 'power(12345678901234567890.12, 2)', power(a, 2), a * a FROM numfn WHERE id = 7;
SELECT what, result, expected FROM numfn_check WHERE result <> expected OR result IS NULL;
SELECT count(*) FROM numfn_check WHERE result = expected;
DROP TABLE numfn_check;

-- null
SELECT round(a), trunc(a, 1), sqrt(a), exp(a), ln(a), log(2, a), log(a, 2), power(a, 2), power(2, a),
       mod(a, 2), sin(a), atan2(a, 1), to_char(a, '9') FROM numfn WHERE id = 12;

-- errors
SELECT sqrt(-1::number);
SELECT ln(0::number);
SELECT ln(-1::number);
SELECT log(1::number, 5);
SELECT log(0::number, 5);
SELECT log(10::number, 0);
SELECT log(-10::number, 100);
SELECT power(0::number, -1);
SELECT power(-8::number, 0.5);
SELECT exp(100000::number);
SELECT power(10::number, 1000000);
SELECT acos(2::number);

-- the trigonometric functions only have double precision, but return a NUMBER
SELECT sin(0::number), cos(0::number), tan(0::number), tanh(0::number), sinh(0::number), cosh(0::number), atan2(0::number, 1);
SELECT round(acos(-1::number), 14) AS pi, round(asin(1::number), 14) AS pi_2,
       round(atan(1::number), 14) AS pi_4, round(atan2(1::number, 1), 14) AS pi_4_too;
SELECT pg_typeof(sin(a)), pg_typeof(atan2(a, 1)), pg_typeof(tanh(a)) FROM numfn WHERE id = 1;

-- formatting used to lose digits as well
SELECT to_char(a, 'FM99999999999999999999999999999999999990.09') FROM numfn WHERE id IN (1, 7, 9) ORDER BY id;

-- a value on the boundary belongs to the upper bucket
SELECT width_bucket(5.3::number, 0, 10, 100), width_bucket(0.3::number, 0, 1, 10),
       width_bucket(-1::number, 0, 1, 10) AS below, width_bucket(1::number, 0, 1, 10) AS above;

--
-- Mixed argument types: floating point only if an argument is
--
CREATE TABLE numfn_types (n number, d number(10,2), num pg_catalog.numeric, i integer, b bigint,
  f8 float8, f4 float4, bf binary_float, bd binary_double, v varchar2(10), c char(5), t text);
INSERT INTO numfn_types VALUES (2.5, 2.5, 2.5, 2, 2, 2.5, 2.5, 2.5, 2.5, '2.5', '2.5', '2.5');

SELECT round(n) AS n, round(d) AS d, round(num) AS num, round(v) AS v, round(c) AS c, round(t) AS t, round('2.5') AS u,
       round(f8) AS f8, round(f4) AS f4, round(bf) AS bf, round(bd) AS bd FROM numfn_types;
SELECT pg_typeof(abs(n)) AS n, pg_typeof(abs(i)) AS i, pg_typeof(abs(v)) AS v, pg_typeof(abs('1')) AS u, pg_typeof(abs(null)) AS null,
       pg_typeof(abs(f8)) AS f8, pg_typeof(abs(bd)) AS bd FROM numfn_types;
SELECT pg_typeof(power(n, n)) AS n, pg_typeof(power(n, 2.5)) AS literal, pg_typeof(power(2.5, n)) AS literal2,
       pg_typeof(power(n, i)) AS i, pg_typeof(power(b, n)) AS b, pg_typeof(power(n, v)) AS v, pg_typeof(power(n, t)) AS t,
       pg_typeof(power(n, '2')) AS u, pg_typeof(power(null, n)) AS null FROM numfn_types;
SELECT pg_typeof(power(n, f8)) AS f8, pg_typeof(power(f4, n)) AS f4, pg_typeof(power(n, bf)) AS bf, pg_typeof(power(bd, n)) AS bd,
       pg_typeof(power(num, f8)) AS num_f8, pg_typeof(power(i, bd)) AS i_bd FROM numfn_types;
SELECT pg_typeof(mod(n, num)) AS num, pg_typeof(mod(i, n)) AS i, pg_typeof(mod(num, v)) AS v, pg_typeof(mod(num, t)) AS t,
       pg_typeof(mod(i, b)) AS int, pg_typeof(mod(n, f8)) AS f8 FROM numfn_types;
SELECT pg_typeof(nanvl(n, 1)) AS n, pg_typeof(nanvl(n, bf)) AS bf, pg_typeof(nanvl(f8, n)) AS f8, pg_typeof(nanvl(bd, bf)) AS bd_bf FROM numfn_types;
SELECT width_bucket(n, 1, 10.5, n), width_bucket(num, 1, 10, 5), width_bucket(f8, 1, 10, i) FROM numfn_types;
-- integers are numbers, too
SELECT power(2, 100), sqrt(2), round(9007199254740993), sqrt(2.0), log(2, 8), log('2', '8'), power(i, -1), exp(0) FROM numfn_types;
-- domains
CREATE DOMAIN numfn_domain AS number;
SELECT round(2.5::numfn_domain), power(2.5::numfn_domain, 2), power(2, 2.5::numfn_domain);
DROP DOMAIN numfn_domain;
-- a function of a user with other types
CREATE FUNCTION power(numfn_types, number) RETURN varchar2 IS BEGIN RETURN 'mine'; END;
/
SELECT power(x, 2), power(x.n, 2) FROM numfn_types x;
DROP FUNCTION power(numfn_types, number);

-- PL/iSQL
DECLARE
  n number := 2.5;
  r number;
  k integer := 3;
BEGIN
  r := round(-n);
  RAISE NOTICE '% % %', r, round(n), trunc(n * 3, 0);
  RAISE NOTICE '% %', power(n, 2), power(k, 50);
END;
/

--
-- Aggregates
--
-- the large offset must not matter
CREATE TABLE numfn_regr (y number, x number);
INSERT INTO numfn_regr VALUES (1, 2), (2, 4), (3, 5), (4, 4), (5, 5), (NULL, 3), (3, NULL);
SELECT covar_pop(y, x), covar_samp(y, x), regr_slope(y, x), regr_intercept(y, x), regr_r2(y, x), regr_count(y, x) FROM numfn_regr;
SELECT regr_avgx(y, x), regr_avgy(y, x), regr_sxx(y, x), regr_syy(y, x), regr_sxy(y, x), corr(y, x) FROM numfn_regr;
SELECT covar_pop(y + 1e25, x - 1e25), covar_samp(y + 1e25, x - 1e25), corr(y + 1e25, x - 1e25) = sqrt(0.6) AS corr,
       regr_slope(y + 1e25, x - 1e25), regr_r2(y + 1e25, x - 1e25) FROM numfn_regr;
-- few or constant values
SELECT covar_pop(y, x), covar_samp(y, x), corr(y, x), regr_slope(y, x), regr_r2(y, x) FROM numfn_regr WHERE y = 1;
SELECT covar_pop(y, x), corr(y, x), regr_r2(y, x), regr_avgx(y, x) FROM numfn_regr WHERE y > 5;
SELECT corr(1::number, x), regr_r2(1::number, x), regr_slope(1::number, x), regr_r2(y, 1) FROM numfn_regr;
SELECT y, covar_pop(y, x) OVER (ORDER BY y ROWS 1 PRECEDING) FROM numfn_regr WHERE x IS NOT NULL ORDER BY y;
-- double precision as before
SELECT pg_typeof(covar_pop(y::float8, x::float8)), pg_typeof(corr(y, x::binary_double)) FROM numfn_regr;

SELECT percentile_cont(0.5) WITHIN GROUP (ORDER BY a), percentile_cont(0.75) WITHIN GROUP (ORDER BY a) AS cont_75,
       percentile_cont(1) WITHIN GROUP (ORDER BY a DESC) AS cont_100, percentile_disc(0.5) WITHIN GROUP (ORDER BY a DESC) FROM numfn;
SELECT percentile_cont(0.5) WITHIN GROUP (ORDER BY a) FROM numfn WHERE id IN (7, 8);
-- 0.07 * 100 is more than 7 in double precision
SELECT percentile_disc(0.07) WITHIN GROUP (ORDER BY g::number), percentile_cont(0.29) WITHIN GROUP (ORDER BY g::number)
FROM generate_series(1, 101) g WHERE g <> 50;
SELECT percentile_cont(0.5) WITHIN GROUP (ORDER BY a), percentile_disc(0.5) WITHIN GROUP (ORDER BY a) FROM numfn WHERE id = 12;
SELECT percentile_cont(NULL) WITHIN GROUP (ORDER BY a) FROM numfn;
SELECT percentile_cont(1.01) WITHIN GROUP (ORDER BY a) FROM numfn;
SELECT percentile_disc(-0.01) WITHIN GROUP (ORDER BY a) FROM numfn;
SELECT sum(round(a)), pg_typeof(sum(round(a))) FROM numfn WHERE id < 8;

--
-- Views and indexes
--
CREATE VIEW numfn_view AS SELECT id, round(a) AS r, power(a, 2) AS p, power(a, id) AS q, mod(a, 0.3) AS m, sqrt(id) AS s FROM numfn;
SELECT pg_get_viewdef('numfn_view'::regclass);
SELECT r, p, q, m, s FROM numfn_view WHERE id = 1;

CREATE TABLE numfn_index (a number);
INSERT INTO numfn_index SELECT (g - 500) / 10.0 FROM generate_series(1, 1000) g;
CREATE INDEX numfn_round ON numfn_index (round(a));
CREATE INDEX numfn_abs ON numfn_index (abs(a));
CREATE INDEX numfn_power ON numfn_index (power(a, 2));
ANALYZE numfn_index;
SET enable_seqscan = off;
SET enable_bitmapscan = off;
EXPLAIN (COSTS OFF) SELECT a FROM numfn_index WHERE round(a) = 3 ORDER BY a;
-- 2.5 to 3.4
SELECT count(*), min(a), max(a) FROM numfn_index WHERE round(a) = 3;
EXPLAIN (COSTS OFF) SELECT a FROM numfn_index WHERE abs(a) = 2.5 ORDER BY a;
SELECT a FROM numfn_index WHERE abs(a) = 2.5 ORDER BY a;
EXPLAIN (COSTS OFF) SELECT a FROM numfn_index WHERE power(a, 2) = 6.25 ORDER BY a;
SELECT a FROM numfn_index WHERE power(a, 2) = 6.25 ORDER BY a;
RESET enable_seqscan;
RESET enable_bitmapscan;

DROP VIEW numfn_view;
DROP TABLE numfn, numfn_types, numfn_regr, numfn_index;

-- PostgreSQL mode keeps its own functions
SET ivorysql.compatible_mode TO pg;
SET search_path TO "$user", public;
SELECT pg_typeof(round(4)), pg_typeof(power(2, 3)), pg_typeof(sqrt(2.5)), pg_typeof(log('2', '8')), pg_typeof(mod(5.5, 2));
RESET search_path;
RESET ivorysql.compatible_mode;
