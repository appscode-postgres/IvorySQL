--
-- Operands of different types
--
ALTER SESSION SET NLS_DATE_FORMAT = 'YYYY-MM-DD';
ALTER SESSION SET NLS_TIMESTAMP_FORMAT = 'YYYY-MM-DD HH24:MI:SS';
CREATE TABLE operand_t (d date, ts timestamp, n number, i integer, s smallint,
  v varchar2(20), c char(3), bd binary_double, r raw(4),
  ds interval day to second, ym interval year to month);
INSERT INTO operand_t VALUES (DATE '2024-03-10', TIMESTAMP '2024-03-10 00:00:00',
  11, 11, 11, '1', '1', 11, HEXTORAW('11'), INTERVAL '1' DAY, INTERVAL '1' YEAR);

-- The result of || and of many functions is converted like a VARCHAR2
SELECT COUNT(*) FROM operand_t WHERE d = '2024-' || '03-10';
SELECT COUNT(*) FROM operand_t WHERE '2024-' || '03-11' >= d;
SELECT COUNT(*) FROM operand_t WHERE d BETWEEN '2024-' || '03-09' AND UPPER('2024-03-11');
SELECT COUNT(*) FROM operand_t WHERE d IN ('2024-' || '03-10', '2024-' || '03-12');
SELECT COUNT(*) FROM operand_t WHERE ts < '2024-' || '03-11 00:00:00';
SELECT COUNT(*) FROM operand_t WHERE n = v || '1';
SELECT COUNT(*) FROM operand_t WHERE i > '9' || '';
SELECT COUNT(*) FROM operand_t WHERE bd >= v || '0';
SELECT n + (v || '0') AS a, (v || '5') * 2 AS b, (v || '') - (v || '1') AS c, i / (v || '0') AS d FROM operand_t;
SELECT COUNT(*) FROM operand_t WHERE d = v || 'x';	-- error
SELECT COUNT(*) FROM operand_t WHERE n = v || 'x';	-- error
-- strings are still compared as strings
SELECT COUNT(*) FROM operand_t WHERE v || '0' < '9';
SELECT COUNT(*) FROM operand_t WHERE v || '' = v;

-- A string that is added to a date is a number of days
SELECT d + v AS a, v + d AS b, d - v AS c, d + '1' AS e, d - '1.0' AS f FROM operand_t;
SELECT d + c AS a, d - c AS b, d + (v || '0') AS c, d - TO_CHAR(1) AS e FROM operand_t;
SELECT ts + v AS a, ts - '1' AS b FROM operand_t;
SELECT d - '2024-03-08' AS a FROM operand_t;	-- error

-- A date isn't compared with a number
SELECT COUNT(*) FROM operand_t WHERE d = 1;
SELECT COUNT(*) FROM operand_t WHERE 1 = d;
SELECT COUNT(*) FROM operand_t WHERE d = i;
SELECT COUNT(*) FROM operand_t WHERE d <> n;
SELECT COUNT(*) FROM operand_t WHERE ts > i;
SELECT COUNT(*) FROM operand_t WHERE ts >= 1.5;
SELECT COUNT(*) FROM operand_t WHERE ds = 1;
SELECT COUNT(*) FROM operand_t WHERE n < ym;
SELECT COUNT(*) FROM operand_t WHERE r = i;
SELECT COUNT(*) FROM operand_t WHERE d BETWEEN 1 AND 2;
SELECT COUNT(*) FROM operand_t WHERE d IN (1, 2);
SELECT COUNT(*) FROM operand_t WHERE d IN (SELECT 1 FROM dual);
SELECT COUNT(*) FROM operand_t WHERE d = (SELECT 1 FROM dual);
SELECT NULLIF(d, 1) FROM operand_t;
SELECT i - d FROM operand_t;
-- nor with the result of arithmetic without a value
SELECT COUNT(*) FROM operand_t WHERE LAST_DAY(d) > (NULL + 1);
SELECT COUNT(*) FROM operand_t WHERE d < (NULL - 1);
SELECT COUNT(*) FROM operand_t WHERE d < (-NULL);
SELECT NULL + 1 AS a, NULL - 1 AS b, -NULL AS c, NULL * NULL AS d FROM dual;
DROP TABLE operand_t;

-- A string that is a number, but no integer, is a NUMBER
SELECT '2.5' + 1 AS a, 1 - '2.5' AS b, '2.5' * 2 AS c, 5 / '2.5' AS d, '1e3' + 1 AS e,
       ' .5 ' + 1 AS f, '3000000000' + 1 AS g FROM dual;
SELECT MOD('2.5', 2) AS a, MOD(7, '2.5') AS b, ABS('-2.5') AS c, POWER('2.5', 2) AS d,
       SUBSTR('abcdef', '2.9', '2.1') AS e, LPAD('x', '3.7', '-') AS f FROM dual;
SELECT pg_typeof('2' + 1) AS a, pg_typeof('2.0' + 1) AS b, pg_typeof(MOD('7', 2)) AS c FROM dual;
CREATE TABLE operand_l (id int PRIMARY KEY, b bigint UNIQUE);
INSERT INTO operand_l SELECT g, g FROM generate_series(1, 4) g;
SELECT COUNT(*) FROM operand_l WHERE id = '2.5' OR b = '2.5' OR '2.5' = id;
SELECT id FROM operand_l WHERE id <> '2.5' AND b > '2.5' AND '3.5' >= id AND b <= '3.0' ORDER BY id;
SELECT id FROM operand_l WHERE id BETWEEN '1.5' AND '3.5' ORDER BY id;
SELECT id FROM operand_l WHERE id IN ('2.5', '3', 4) ORDER BY id;
SELECT id FROM operand_l WHERE id NOT IN ('2.5', '3.0', 4) ORDER BY id;
SELECT id FROM operand_l WHERE b IN ('2.5', '3.0', '4', 1) ORDER BY id;
SELECT COUNT(*) FROM dual WHERE '2.5' IN (1, 2) OR '2.0' IN (1, 2);
SET enable_seqscan = off;
SET enable_bitmapscan = off;
EXPLAIN (COSTS OFF) SELECT * FROM operand_l WHERE id = '2';
EXPLAIN (COSTS OFF) SELECT * FROM operand_l WHERE id > '2.5';
EXPLAIN (COSTS OFF) SELECT * FROM operand_l WHERE id IN ('2.5', '3');
EXPLAIN (COSTS OFF) SELECT * FROM operand_l WHERE b = '2';
RESET enable_seqscan;
RESET enable_bitmapscan;
-- no numbers
SELECT 'x' + 1 FROM dual;
SELECT 'nan' + 1 FROM dual;
SELECT MOD('2.5x', 2) FROM dual;
SELECT id FROM operand_l WHERE id = '2,5';
DROP TABLE operand_l;

-- An integer column is compared with a NUMBER without converting the column, so
-- that an index can be used.  The result is that of the numbers.
CREATE TABLE operand_i (i integer, s smallint);
INSERT INTO operand_i SELECT g, g FROM generate_series(-3, 3) g;
INSERT INTO operand_i VALUES (-2147483648, -32768);
INSERT INTO operand_i VALUES (2147483647, 32767);
INSERT INTO operand_i VALUES (NULL, NULL);
CREATE INDEX operand_i_i ON operand_i (i);
CREATE TABLE operand_n (n number);
INSERT INTO operand_n VALUES (-2147483649), (-2147483648), (-3.5), (-3), (-0.5), (0), (0.5),
  (1), (2.999), (3), (3.001), (2147483647), (2147483648), (-1e30), (1e30),
  (-9223372036854775808), (9223372036854775807), (9223372036854775808), (NULL);
CREATE FUNCTION operand_check(x number) RETURNS SETOF pg_catalog.text LANGUAGE plpgsql AS $$
DECLARE
  op pg_catalog.text;
  col pg_catalog.text;
  plain pg_catalog.text;
  other pg_catalog.text;
BEGIN
  FOREACH op IN ARRAY ARRAY['=', '<>', '<', '<=', '>', '>='] LOOP
    FOREACH col IN ARRAY ARRAY['i', 's'] LOOP
      -- the column of a table in the second query isn't replaced
      EXECUTE pg_catalog.format('SELECT pg_catalog.array_agg(%1$s ORDER BY %1$s)::pg_catalog.text FROM operand_i WHERE %1$s %2$s $1', col, op) INTO plain USING x;
      EXECUTE pg_catalog.format('SELECT pg_catalog.array_agg(%1$s ORDER BY %1$s)::pg_catalog.text FROM operand_i, (SELECT $1 AS y OFFSET 0) q WHERE %1$s %2$s y', col, op) INTO other USING x;
      IF plain IS DISTINCT FROM other THEN
        RETURN NEXT pg_catalog.format('%s %s %s: %s, not %s', col, op, x, plain, other);
      END IF;
      EXECUTE pg_catalog.format('SELECT pg_catalog.array_agg(%1$s ORDER BY %1$s)::pg_catalog.text FROM operand_i WHERE $1 %2$s %1$s', col, op) INTO plain USING x;
      EXECUTE pg_catalog.format('SELECT pg_catalog.array_agg(%1$s ORDER BY %1$s)::pg_catalog.text FROM operand_i, (SELECT $1 AS y OFFSET 0) q WHERE y %2$s %1$s', col, op) INTO other USING x;
      IF plain IS DISTINCT FROM other THEN
        RETURN NEXT pg_catalog.format('%s %s %s: %s, not %s', x, op, col, plain, other);
      END IF;
    END LOOP;
  END LOOP;
END $$;
/
SELECT n, operand_check(n) FROM operand_n;	-- no rows
SET enable_seqscan = off;
SET enable_bitmapscan = off;
SET plan_cache_mode = force_generic_plan;
PREPARE operand_1(number) AS SELECT i FROM operand_i WHERE i = $1;
PREPARE operand_2(number) AS SELECT i FROM operand_i WHERE i >= $1 AND i < $1 + 2;
PREPARE operand_3(varchar2) AS SELECT i FROM operand_i WHERE $1 >= i;
EXPLAIN (COSTS OFF) EXECUTE operand_1(1);
EXPLAIN (COSTS OFF) EXECUTE operand_2(1);
EXPLAIN (COSTS OFF) EXECUTE operand_3('1');
DEALLOCATE operand_1;
DEALLOCATE operand_2;
DEALLOCATE operand_3;
RESET enable_seqscan;
RESET enable_bitmapscan;
RESET plan_cache_mode;
DROP FUNCTION operand_check;
DROP TABLE operand_i, operand_n;
