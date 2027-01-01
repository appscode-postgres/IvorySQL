--
-- INTERVAL YEAR TO MONTH
--

-- Valid Interval Literals
SELECT INTERVAL'1-1' YEAR TO MONTH;

SELECT INTERVAL '123-2' YEAR(3) TO MONTH;

SELECT INTERVAL'11' YEAR;

SELECT INTERVAL'356' YEAR(3);

SELECT INTERVAL'12' MONTH;

SELECT INTERVAL'1200' MONTH(3);


-- If the leading field is YEAR and the trailing field is MONTH, 
-- then the range of integer values for the month field is 0 to 11.
SELECT INTERVAL'1-11' YEAR TO MONTH;

SELECT INTERVAL'1-12' YEAR TO MONTH;	

CREATE TABLE TEST_YMINTERVAL(a interval year(4) to month);

INSERT INTO TEST_YMINTERVAL (a) VALUES ('0-1');

INSERT INTO TEST_YMINTERVAL (a) VALUES ('1-2');

INSERT INTO TEST_YMINTERVAL (a) VALUES ('12-3');

INSERT INTO TEST_YMINTERVAL (a) VALUES ('123-4');

INSERT INTO TEST_YMINTERVAL (a) VALUES ('1234-5');

-- Precision out of range
INSERT INTO TEST_YMINTERVAL (a) VALUES ('12345-6');


-- Comparison operator
SELECT * FROM TEST_YMINTERVAL WHERE TEST_YMINTERVAL.a = interval'12-3' year to month;

SELECT * FROM TEST_YMINTERVAL WHERE TEST_YMINTERVAL.a <> interval'12-3' year to month;

SELECT * FROM TEST_YMINTERVAL WHERE TEST_YMINTERVAL.a > interval'12-3' year to month;

SELECT * FROM TEST_YMINTERVAL WHERE TEST_YMINTERVAL.a >= interval'12-3' year to month;

SELECT * FROM TEST_YMINTERVAL WHERE TEST_YMINTERVAL.a < interval'12-3' year to month;

SELECT * FROM TEST_YMINTERVAL WHERE TEST_YMINTERVAL.a <= interval'12-3' year to month;


-- "+" operator
SELECT TEST_YMINTERVAL.a + interval'1-1' year to month FROM TEST_YMINTERVAL;

-- "-" operator
SELECT TEST_YMINTERVAL.a - interval'1-1' year to month FROM TEST_YMINTERVAL;


-- AGGREGATE
SELECT MAX(a) FROM TEST_YMINTERVAL;

SELECT MIN(a) FROM TEST_YMINTERVAL;


-- index 
CREATE INDEX test_yminterval_btree on TEST_YMINTERVAL(a);

CREATE INDEX test_yminterval_hash on TEST_YMINTERVAL USING hash (a);

CREATE INDEX test_yminterval_brin on TEST_YMINTERVAL USING brin (a);


--
-- INTERVAL DAY TO SECOND
--

-- Valid Interval Literals
SELECT INTERVAL '4 5:12:10.222' DAY TO SECOND(3);

SELECT INTERVAL '4 5:12' DAY TO MINUTE;

SELECT INTERVAL '400 5' DAY(3) TO HOUR;

SELECT INTERVAL '400' DAY(3);

SELECT INTERVAL '11:12:10.2222222' HOUR TO SECOND(7);

SELECT INTERVAL '11:20' HOUR TO MINUTE;

SELECT INTERVAL '10' HOUR;

SELECT INTERVAL '10:22' MINUTE TO SECOND;

SELECT INTERVAL '10' MINUTE;

SELECT INTERVAL '4' DAY;

SELECT INTERVAL '25' HOUR;

SELECT INTERVAL '40' MINUTE;

SELECT INTERVAL '120' HOUR(3);

SELECT INTERVAL '30.12345' SECOND(2,4);


-- The valid range of values for the trailing field are as follows:
-- HOUR: 0 to 23
-- MINUTE: 0 to 59
-- SECOND: 0 to 59.999999999
SELECT INTERVAL '400 24' DAY(3) TO HOUR;	--ERROR

SELECT INTERVAL '4 5:60' DAY TO MINUTE;		--ERROR

SELECT INTERVAL '4 5:12:60' DAY TO SECOND(3);	--ERROR	


CREATE TABLE TEST_DSINTERVAL(a interval day(4) to second(6));

INSERT INTO TEST_DSINTERVAL (a) VALUES ('0 0:0:0');

INSERT INTO TEST_DSINTERVAL (a) VALUES ('1 1:1:1.123');

INSERT INTO TEST_DSINTERVAL (a) VALUES ('12 1:1:1.123456');

INSERT INTO TEST_DSINTERVAL (a) VALUES ('123 1:1:1.123456789');

INSERT INTO TEST_DSINTERVAL (a) VALUES ('1234 1:1:1.123456789');

-- Precision out of range
INSERT INTO TEST_DSINTERVAL (a) VALUES ('12345 1:1:1.123456');


-- Comparison operator
SELECT * FROM TEST_DSINTERVAL WHERE TEST_DSINTERVAL.a = interval'12 1:1:1.123456' day to second;

SELECT * FROM TEST_DSINTERVAL WHERE TEST_DSINTERVAL.a <> interval'12 1:1:1.123456' day to second;

SELECT * FROM TEST_DSINTERVAL WHERE TEST_DSINTERVAL.a > interval'12 1:1:1.123456' day to second;

SELECT * FROM TEST_DSINTERVAL WHERE TEST_DSINTERVAL.a >= interval'12 1:1:1.123456' day to second;

SELECT * FROM TEST_DSINTERVAL WHERE TEST_DSINTERVAL.a < interval'12 1:1:1.123456' day to second;

SELECT * FROM TEST_DSINTERVAL WHERE TEST_DSINTERVAL.a <= interval'12 1:1:1.123456' day to second;


-- "+" operator
SELECT TEST_DSINTERVAL.a + interval'1 1:1:1' day to second FROM TEST_DSINTERVAL;

-- "-" operator
SELECT TEST_DSINTERVAL.a - interval'1 1:1:1' day to second FROM TEST_DSINTERVAL;

-- AGGREGATE
SELECT MAX(a) FROM TEST_DSINTERVAL;

SELECT MIN(a) FROM TEST_DSINTERVAL;


-- index
CREATE INDEX test_dsinterval_btree on TEST_DSINTERVAL(a);

CREATE INDEX test_dsinterval_hash on TEST_DSINTERVAL USING hash (a);

CREATE INDEX test_dsinterval_brin on TEST_DSINTERVAL USING brin (a);


-- drop table
DROP TABLE TEST_YMINTERVAL;

DROP TABLE TEST_DSINTERVAL;


--
-- intervals up to the largest one, whose microseconds don't fit into 64 bits
--
CREATE TABLE test_long_ds(id int, a interval day(9) to second(6));

INSERT INTO test_long_ds VALUES (1, '-999999999 23:59:59.999999');
INSERT INTO test_long_ds VALUES (2, '-213503982 08:01:49.551616');
INSERT INTO test_long_ds VALUES (3, '-106751992 00:00:00');
INSERT INTO test_long_ds VALUES (4, '0 00:00:00');
INSERT INTO test_long_ds VALUES (5, '0 00:00:00.000001');
-- 2^63 - 1, 2^63 and 2^64 microseconds
INSERT INTO test_long_ds VALUES (6, '106751991 04:00:54.775807');
INSERT INTO test_long_ds VALUES (7, '106751991 04:00:54.775808');
INSERT INTO test_long_ds VALUES (8, '213503982 08:01:49.551616');
INSERT INTO test_long_ds VALUES (9, '999999999 23:59:59.999999');

SELECT id, a FROM test_long_ds ORDER BY a;
SELECT id, a FROM test_long_ds ORDER BY a DESC;
SELECT MIN(a), MAX(a) FROM test_long_ds;
-- all of these are in the same order as the ids
SELECT x.id, y.id FROM test_long_ds x, test_long_ds y
  WHERE (x.a < y.a) <> (x.id < y.id) OR (x.a <= y.a) <> (x.id <= y.id) OR
        (x.a = y.a) <> (x.id = y.id) OR (x.a <> y.a) <> (x.id <> y.id) OR
        (x.a >= y.a) <> (x.id >= y.id) OR (x.a > y.a) <> (x.id > y.id);

-- equal values that are made in different ways have the same hash value
SET enable_mergejoin = off;
SET enable_nestloop = off;
SELECT x.id, y.id FROM test_long_ds x, test_long_ds y
  WHERE x.a = y.a + interval '999999998 23:59:59' day(9) to second - interval '999999998 23:59:59' day(9) to second
  ORDER BY x.id;
RESET enable_mergejoin;
RESET enable_nestloop;

-- with the indexes
SET enable_seqscan = off;
CREATE INDEX test_long_ds_i ON test_long_ds(a);
SELECT id FROM test_long_ds WHERE a > interval '106751991 04:00:54' day(9) to second ORDER BY a;
SELECT id FROM test_long_ds WHERE a = interval '999999999 23:59:59.999999' day(9) to second;
DROP INDEX test_long_ds_i;
CREATE INDEX test_long_ds_i ON test_long_ds USING hash (a);
SELECT id FROM test_long_ds WHERE a = interval '999999999 23:59:59.999999' day(9) to second;
DROP INDEX test_long_ds_i;
CREATE INDEX test_long_ds_i ON test_long_ds USING brin (a);
SELECT id FROM test_long_ds WHERE a > interval '106751991 04:00:54' day(9) to second ORDER BY id;
RESET enable_seqscan;

-- the frame of a window function
SELECT id, COUNT(*) OVER (ORDER BY a RANGE BETWEEN interval '106751993' day(9) PRECEDING AND CURRENT ROW) AS n
  FROM test_long_ds ORDER BY id;

-- sums and differences
SELECT MAX(a) - interval '999999999 23:59:59' day(9) to second FROM test_long_ds;
SELECT interval '500000000' day(9) - interval '-499999999 23:59:59' day(9) to second FROM dual;
SELECT interval '0 01:00:00' day to second - interval '1' day FROM dual;
SELECT interval '5 01:00:00' day to second + interval '-3 02:00:00' day to second FROM dual;
SELECT interval '-5 01:00:00' day to second + interval '3 02:00:00' day to second FROM dual;
SELECT numtodsinterval(106751992, 'day'), numtodsinterval(-999999999, 'day') FROM dual;
SELECT numtodsinterval(5e13, 'second') FROM dual;
SELECT numtodsinterval(1e14, 'second') FROM dual;	-- error, as it has ten digits
SELECT numtodsinterval(3e9, 'day') FROM dual;	-- error
DROP TABLE test_long_ds;

CREATE TABLE test_long_ym(id int, a interval year(9) to month);

INSERT INTO test_long_ym VALUES (1, '-178956970-07');
INSERT INTO test_long_ym VALUES (2, '-296534-00');
INSERT INTO test_long_ym VALUES (3, '0-01');
INSERT INTO test_long_ym VALUES (4, '296533-00');
INSERT INTO test_long_ym VALUES (5, '296534-00');
INSERT INTO test_long_ym VALUES (6, '178956970-07');

SELECT id, a FROM test_long_ym ORDER BY a;
SELECT x.id, y.id FROM test_long_ym x, test_long_ym y
  WHERE (x.a < y.a) <> (x.id < y.id) OR (x.a <= y.a) <> (x.id <= y.id) OR
        (x.a = y.a) <> (x.id = y.id) OR (x.a <> y.a) <> (x.id <> y.id) OR
        (x.a >= y.a) <> (x.id >= y.id) OR (x.a > y.a) <> (x.id > y.id);
SET enable_seqscan = off;
CREATE INDEX test_long_ym_i ON test_long_ym USING hash (a);
SELECT id FROM test_long_ym WHERE a = interval '178956970-07' year(9) to month;
RESET enable_seqscan;
DROP TABLE test_long_ym;

-- hash partitions stay the same for all lengths
SELECT i, dsinterval_hash(i) FROM (SELECT interval '999999999' day(9) AS i FROM dual UNION ALL SELECT interval '106751992' day(9) FROM dual UNION ALL SELECT interval '3' day FROM dual) ORDER BY i;
