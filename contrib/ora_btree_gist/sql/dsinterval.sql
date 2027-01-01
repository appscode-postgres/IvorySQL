-- dsinterval check

CREATE TABLE dsintervaltmp(a interval day(4) to second(6));

\copy dsintervaltmp from 'data/dsinterval.data'

SET enable_seqscan=on;

SELECT count(*) FROM dsintervaltmp WHERE dsintervaltmp.a <  interval'12 1:1:1.123456' day to second;

SELECT count(*) FROM dsintervaltmp WHERE dsintervaltmp.a <= interval'12 1:1:1.123456' day to second;

SELECT count(*) FROM dsintervaltmp WHERE dsintervaltmp.a  = interval'12 1:1:1.123456' day to second;

SELECT count(*) FROM dsintervaltmp WHERE dsintervaltmp.a >= interval'12 1:1:1.123456' day to second;

SELECT count(*) FROM dsintervaltmp WHERE dsintervaltmp.a >  interval'12 1:1:1.123456' day to second;

SELECT count(*) FROM dsintervaltmp WHERE dsintervaltmp.a <> interval'12 1:1:1.123456' day to second;

SELECT a, a <-> interval'12 1:1:1.123456' day to second FROM dsintervaltmp ORDER BY a <-> interval'12 1:1:1.123456' day to second LIMIT 3;

CREATE INDEX dsintervalidx on dsintervaltmp USING gist(a);

SET enable_seqscan=off;

EXPLAIN (COSTS OFF)
SELECT count(*) FROM dsintervaltmp WHERE dsintervaltmp.a <  interval'12 1:1:1.123456' day to second;
SELECT count(*) FROM dsintervaltmp WHERE dsintervaltmp.a <  interval'12 1:1:1.123456' day to second;

EXPLAIN (COSTS OFF)
SELECT count(*) FROM dsintervaltmp WHERE dsintervaltmp.a <= interval'12 1:1:1.123456' day to second;
SELECT count(*) FROM dsintervaltmp WHERE dsintervaltmp.a <= interval'12 1:1:1.123456' day to second;

EXPLAIN (COSTS OFF)
SELECT count(*) FROM dsintervaltmp WHERE dsintervaltmp.a  = interval'12 1:1:1.123456' day to second;
SELECT count(*) FROM dsintervaltmp WHERE dsintervaltmp.a  = interval'12 1:1:1.123456' day to second;

EXPLAIN (COSTS OFF)
SELECT count(*) FROM dsintervaltmp WHERE dsintervaltmp.a >= interval'12 1:1:1.123456' day to second;
SELECT count(*) FROM dsintervaltmp WHERE dsintervaltmp.a >= interval'12 1:1:1.123456' day to second;

EXPLAIN (COSTS OFF)
SELECT count(*) FROM dsintervaltmp WHERE dsintervaltmp.a >  interval'12 1:1:1.123456' day to second;
SELECT count(*) FROM dsintervaltmp WHERE dsintervaltmp.a >  interval'12 1:1:1.123456' day to second;

EXPLAIN (COSTS OFF)
SELECT count(*) FROM dsintervaltmp WHERE dsintervaltmp.a <> interval'12 1:1:1.123456' day to second;
SELECT count(*) FROM dsintervaltmp WHERE dsintervaltmp.a <> interval'12 1:1:1.123456' day to second;

EXPLAIN (COSTS OFF)
SELECT a, a <-> interval'12 1:1:1.123456' day to second FROM dsintervaltmp ORDER BY a <-> interval'12 1:1:1.123456' day to second LIMIT 3;
SELECT a, a <-> interval'12 1:1:1.123456' day to second FROM dsintervaltmp ORDER BY a <-> interval'12 1:1:1.123456' day to second LIMIT 3;

-- intervals up to the largest one

CREATE TABLE dslongtmp(id int, a interval day(9) to second(6));

INSERT INTO dslongtmp VALUES (1, '-999999999 23:59:59.999999');
INSERT INTO dslongtmp VALUES (2, '-106751992 00:00:00');
INSERT INTO dslongtmp VALUES (3, '0 00:00:01');
INSERT INTO dslongtmp VALUES (4, '106751991 00:00:00');
INSERT INTO dslongtmp VALUES (5, '106751992 00:00:00');
INSERT INTO dslongtmp VALUES (6, '999999999 23:59:59.999999');

-- some more, so that the index has several pages
INSERT INTO dslongtmp SELECT 0, numtodsinterval(0.001 * g, 'second') FROM generate_series(1, 2000) g;

CREATE INDEX dslongtmp_i ON dslongtmp USING gist(a);

SET enable_bitmapscan=off;

SELECT id FROM dslongtmp WHERE a < interval'106751991 12:00:00' day(9) to second AND id > 0 ORDER BY id;

SELECT id FROM dslongtmp WHERE a <= interval'106751991 12:00:00' day(9) to second AND id > 0 ORDER BY id;

SELECT id FROM dslongtmp WHERE a = interval'999999999 23:59:59.999999' day(9) to second(6) AND id > 0 ORDER BY id;

SELECT id FROM dslongtmp WHERE a >= interval'106751991 12:00:00' day(9) to second AND id > 0 ORDER BY id;

SELECT id FROM dslongtmp WHERE a > interval'106751991 12:00:00' day(9) to second AND id > 0 ORDER BY id;

RESET enable_bitmapscan;

DROP TABLE dslongtmp;
