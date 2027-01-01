--
-- Results of built-in functions in special cases
--

-- an empty result is null
CREATE TABLE fr_t (v varchar2(10), c char(4), l clob, t text);
INSERT INTO fr_t VALUES ('aaa', 'aa', 'aaa', 'aaa');
SELECT ltrim(v, 'a') IS NULL AS v, ltrim(c, 'a') IS NULL AS c, ltrim(l, 'a') IS NULL AS l, ltrim(t, 'a') IS NULL AS t FROM fr_t;
SELECT rtrim(v, 'a') IS NULL AS v, rtrim(c, 'a') IS NULL AS c, rtrim(l, 'a') IS NULL AS l, rtrim(t, 'a') IS NULL AS t FROM fr_t;
SELECT ltrim('  ') IS NULL AS l, rtrim('  ') IS NULL AS r, trim('  ') IS NULL AS t, nvl(rtrim('xx', 'x'), 'null') AS nvl FROM dual;
SELECT lpad(v, 0) IS NULL AS v, rpad(v, 0, 'x') IS NULL AS r, lpad('abc', 0) IS NULL AS l, rpad('abc', -1) IS NULL AS n, lpad('abc', 0.5) IS NULL AS f FROM fr_t;
SELECT ltrim('  ab '), rtrim(' ab  '), ltrim('xxab', 'x'), rtrim('abxx', 'x') FROM dual;
SELECT lpad('ab', 4), rpad('ab', 4, '*'), lpad('abc', 2), rpad('abc', 2), lpad(12, 5, '0') FROM dual;
-- an integer argument has no fraction
SELECT lpad('a', 2.9, 'x'), rpad('a', 2.9, 'x'), lpad(v, 5/2), rpad(v, 5/2, 'x') FROM fr_t;
DROP TABLE fr_t;

-- nothing is at position 0
SELECT instr('abcabc', 'a', 0), instr('abcabc', 'a', 0, 2), instr('abcabc', 'a', 0.9), instr('abcabc', 'a'::varchar2(1), 0) FROM dual;
SELECT instr('abcabc', 'a', 1), instr('abcabc', 'a', 1.9), instr('abcabc', 'a', 2), instr('abcabc', 'a', -1), instr('abcabc', 'c', 1, 2), instr('abcabc', 'c', 3/2, 5/2) FROM dual;
SELECT instr('abcabc', 'a', 1, 0) FROM dual;
SELECT substrb('abcdef', 7/2, 5/2), substrb('abcdef', 7/2), instrb('abcabc', 'c', 9/2) FROM dual;

-- the fraction of a number of months is ignored
SELECT add_months(date '2026-01-31', 1.9), add_months(date '2026-01-31', -1.9), add_months(date '2026-01-31', 0.5) FROM dual;

-- to_number must not lose digits at a separator, or the sign
SELECT to_number('12345', '9,999') FROM dual;
SELECT to_number('1234', '9,999') FROM dual;
SELECT to_number('1234', '9G999') FROM dual;
SELECT to_number('1,234', '9,999'), to_number('123', '9,999'), to_number('-123', '9,999'), to_number('-1,234', '9,999'),
  to_number('234,567', '9,999,999'), to_number('-1,234.5', '9,999,999.99') FROM dual;
SELECT to_number('-123', '9G999'), to_number('123', '9G999'), to_number('1,234.5', '9G999D9') FROM dual;
-- this crashed
SELECT to_number('12.5', '99') FROM dual;
SELECT to_number('.5', '99') FROM dual;
SELECT to_number('-34', '99999'), to_number('+34', '99999'), to_number('-.5', '9.9'), to_number('-0.5', '9.9'), to_number('-1,234', '0,000,000'),
  to_number('-1,234', '9,999,999'), to_number('-12,345,678.25', '999,999,999.99') FROM dual;

-- INSTR searching backward for an occurrence that isn't there, after a match
-- at the start of the string
SELECT INSTR('abc def', 'a', -5, 3) AS a, INSTR('äöäö', 'ä', -2, 3) AS b,
  INSTRB('abc def', 'a', -5, 3) AS c, INSTR('abc', 'a', -3, 2) AS d,
  INSTR('abcabc', 'a', -1, 2) AS e, INSTR('abcabc', 'a', -3, 2) AS f,
  INSTR('abcabc', 'a', -6, 1) AS g, INSTR('abcabc', 'a', -7, 1) AS h FROM dual;

-- these are a NUMBER, with its digits
SELECT MONTHS_BETWEEN(DATE '1995-02-02', DATE '1995-01-01') AS months, pg_typeof(MONTHS_BETWEEN(DATE '1995-02-02', DATE '1995-01-01')) AS type FROM dual;
SELECT MONTHS_BETWEEN(TO_DATE('2026-03-15 18:00:00', 'YYYY-MM-DD HH24:MI:SS'), DATE '2026-01-14') AS later,
  MONTHS_BETWEEN(DATE '2026-01-14', TO_DATE('2026-03-15 18:00:00', 'YYYY-MM-DD HH24:MI:SS')) AS earlier,
  MONTHS_BETWEEN(TO_DATE('2026-03-15 18:00:00', 'YYYY-MM-DD HH24:MI:SS'), DATE '2026-01-15') AS same_day,
  MONTHS_BETWEEN(DATE '2026-02-28', DATE '2025-12-31') AS last_days, MONTHS_BETWEEN(DATE '2026-02-28', DATE '2025-12-30') AS not_last,
  MONTHS_BETWEEN(NULL, SYSDATE) AS none FROM dual;
CREATE TABLE regress_ranks AS SELECT level AS id, TRUNC(SQRT(level)) AS v, MOD(level, 2) AS p FROM dual CONNECT BY level <= 7;
SELECT id, v, PERCENT_RANK() OVER (ORDER BY v) AS pr, CUME_DIST() OVER (ORDER BY v) AS cd,
  PERCENT_RANK() OVER (PARTITION BY p ORDER BY v DESC) AS pr_p, CUME_DIST() OVER (PARTITION BY p ORDER BY v DESC) AS cd_p
  FROM regress_ranks ORDER BY id;
SELECT DISTINCT pg_typeof(PERCENT_RANK() OVER (ORDER BY v)) AS pr, pg_typeof(CUME_DIST() OVER (ORDER BY v)) AS cd FROM regress_ranks;
SELECT PERCENT_RANK() OVER (ORDER BY v) AS pr, CUME_DIST() OVER (ORDER BY v) AS cd FROM regress_ranks WHERE id = 1;
SELECT COUNT(*) AS different FROM (SELECT PERCENT_RANK() OVER (ORDER BY v) AS a, pg_catalog.percent_rank() OVER (ORDER BY v) AS b,
  CUME_DIST() OVER (ORDER BY v) AS c, pg_catalog.cume_dist() OVER (ORDER BY v) AS d FROM (SELECT MOD(level * 7919, 1000) AS v FROM dual CONNECT BY level <= 5000) t) t
  WHERE ABS(a - b) > 0.000000001 OR ABS(c - d) > 0.000000001;
DROP TABLE regress_ranks;
-- other types than NUMBER in the dictionary: INTEGER and SMALLINT have no precision
CREATE TABLE regress_ints (i INTEGER, s SMALLINT, n NUMBER(5), m NUMBER);
SELECT column_name, data_type, data_length, data_precision, data_scale, char_length FROM user_tab_columns WHERE table_name = 'REGRESS_INTS' ORDER BY column_id;
DROP TABLE regress_ints;
