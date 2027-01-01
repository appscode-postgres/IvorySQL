--
-- Expressions that are never reached must not raise an error, not even while
-- the statement is parsed or planned
--
CREATE TABLE unr (n number, i int, d date, s varchar2(10));
INSERT INTO unr VALUES (1, 1, DATE '2026-01-02', 'a');

-- The literals of DECODE are converted when they are needed
SELECT DECODE(1, 1, 0.5, 'x') AS c FROM dual;
SELECT DECODE(n, 1, 0.5, 'x') AS a, DECODE(i, 1, 5, 'x') AS b, DECODE(i, 1, 'a', 'x', 'b') AS c,
	DECODE(n, 1, d, 'none') = d AS e FROM unr;
SELECT DECODE(n, 2, 0.5, 'x') FROM unr;
SELECT DECODE(n, 2, 'a', 'x', 'b') FROM unr;
SELECT DECODE(n, 2, d, 'none') FROM unr;
-- but NVL and NVL2 convert them always
SELECT NVL2(n, 0.5, 'x') FROM unr;
SELECT NVL(n, 'x') FROM unr;

-- Integers are numbers
SELECT DECODE(n, 2, 5, '0.5') AS a, DECODE(n, 2, 5, '7') AS b, NVL2(NULL, 5, ' 1.5 ') AS c, NVL(i, '1.5') AS f,
	DECODE(i, '1.0', 'same', 'other') AS d, DECODE(i, 2, 'two', '1.0', 'one') AS e FROM unr;

-- Other types
SELECT DECODE(n, 1, 1.5::binary_double, 'x') AS a, DECODE(n, 1, INTERVAL '1' DAY, 'x') = INTERVAL '1' DAY AS b,
	DECODE(n, 2, 1.5::binary_double, '2e3') AS c FROM unr;

-- The settings of the session
ALTER SESSION SET NLS_NUMERIC_CHARACTERS = ',.';
SELECT DECODE(n, 2, 0.5, '1,5') * 2 AS a, DECODE(n, 2, 5, '1,5') * 2 AS b FROM unr;
SELECT DECODE(n, 2, 0.5, '1x5') FROM unr;
ALTER SESSION SET NLS_NUMERIC_CHARACTERS = '.,';

-- Views
CREATE VIEW unr_v AS SELECT DECODE(n, 1, 0.5, 'x') AS a, NVL2(n, 1, '2.5') AS b, DECODE(n, 1, 'a', 'x', 'b') AS c FROM unr;
SELECT pg_get_viewdef('unr_v'::regclass, true);
SELECT * FROM unr_v;

-- CASE with a part that raises an error on purpose
SELECT CASE WHEN n = 2 THEN 1/0 ELSE 3 END AS a, CASE n WHEN 1 THEN 4 ELSE 1/0 END AS b,
	DECODE(n, 1, 5, 1/0) AS c, COALESCE(n, 1/0) AS d, CASE WHEN n = 1 THEN 6 WHEN 1/0 = 1 THEN 7 END AS e FROM unr;
SELECT CASE WHEN count(*) = 0 THEN 1/0 END AS a FROM unr;
SELECT CASE WHEN count(*) = 1 THEN 1/0 END AS a FROM unr;
SELECT CASE WHEN n = 2 THEN (SELECT 1/0 FROM dual) END AS a FROM unr;
SELECT CASE WHEN n = 2 THEN TO_NUMBER('no such row') END AS a, CASE WHEN n = 2 THEN HEXTORAW('no such row') END AS b,
	COALESCE(n, TO_NUMBER('x')) AS c FROM unr;
SELECT CASE WHEN n = 1 THEN TO_NUMBER('no such row') END AS a FROM unr;
CREATE FUNCTION unr_fail(a int) RETURN int DETERMINISTIC IS BEGIN RAISE VALUE_ERROR; END;
/
SELECT CASE WHEN n = 2 THEN unr_fail(1) END AS a FROM unr;
SELECT CASE WHEN n = 1 THEN unr_fail(1) END AS a FROM unr;
-- no row, no error
SELECT 1/0 FROM unr WHERE n = 2;
SELECT 1/0 FROM unr;

-- The planner still knows other constants
EXPLAIN (VERBOSE, COSTS OFF)
SELECT CASE WHEN n = 3 THEN 1/0 WHEN n = 4 THEN 1 + 1 ELSE LENGTH('a' || 'b') + 1 END, 5/2, TO_NUMBER('7') FROM unr;

DROP VIEW unr_v;
DROP FUNCTION unr_fail;
DROP TABLE unr;
