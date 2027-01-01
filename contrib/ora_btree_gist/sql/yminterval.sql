-- yminterval check

CREATE TABLE ymintervaltmp(a interval year(5) to month);

\copy ymintervaltmp from 'data/yminterval.data'

SET enable_seqscan=on;

SELECT count(*) FROM ymintervaltmp WHERE ymintervaltmp.a <  interval'12-3' year to month;

SELECT count(*) FROM ymintervaltmp WHERE ymintervaltmp.a <= interval'12-3' year to month;

SELECT count(*) FROM ymintervaltmp WHERE ymintervaltmp.a  = interval'12-3' year to month;

SELECT count(*) FROM ymintervaltmp WHERE ymintervaltmp.a >= interval'12-3' year to month;

SELECT count(*) FROM ymintervaltmp WHERE ymintervaltmp.a >  interval'12-3' year to month;

SELECT count(*) FROM ymintervaltmp WHERE ymintervaltmp.a <> interval'12-3' year to month;

SELECT a, a <-> interval'12-3' year to month FROM ymintervaltmp ORDER BY a <-> interval'12-3' year to month LIMIT 3;

CREATE INDEX ymintervalidx on ymintervaltmp USING gist(a);

SET enable_seqscan=off;

EXPLAIN (COSTS OFF)
SELECT count(*) FROM ymintervaltmp WHERE ymintervaltmp.a <  interval'12-3' year to month;
SELECT count(*) FROM ymintervaltmp WHERE ymintervaltmp.a <  interval'12-3' year to month;

EXPLAIN (COSTS OFF)
SELECT count(*) FROM ymintervaltmp WHERE ymintervaltmp.a <= interval'12-3' year to month;
SELECT count(*) FROM ymintervaltmp WHERE ymintervaltmp.a <= interval'12-3' year to month;

EXPLAIN (COSTS OFF)
SELECT count(*) FROM ymintervaltmp WHERE ymintervaltmp.a  = interval'12-3' year to month;
SELECT count(*) FROM ymintervaltmp WHERE ymintervaltmp.a  = interval'12-3' year to month;

EXPLAIN (COSTS OFF)
SELECT count(*) FROM ymintervaltmp WHERE ymintervaltmp.a >= interval'12-3' year to month;
SELECT count(*) FROM ymintervaltmp WHERE ymintervaltmp.a >= interval'12-3' year to month;

EXPLAIN (COSTS OFF)
SELECT count(*) FROM ymintervaltmp WHERE ymintervaltmp.a >  interval'12-3' year to month;
SELECT count(*) FROM ymintervaltmp WHERE ymintervaltmp.a >  interval'12-3' year to month;

EXPLAIN (COSTS OFF)
SELECT count(*) FROM ymintervaltmp WHERE ymintervaltmp.a <> interval'12-3' year to month;
SELECT count(*) FROM ymintervaltmp WHERE ymintervaltmp.a <> interval'12-3' year to month;

EXPLAIN (COSTS OFF)
SELECT a, a <-> interval'12-3' year to month FROM ymintervaltmp ORDER BY a <-> interval'12-3' year to month LIMIT 3;
SELECT a, a <-> interval'12-3' year to month FROM ymintervaltmp ORDER BY a <-> interval'12-3' year to month LIMIT 3;

-- intervals up to the largest one

CREATE TABLE ymlongtmp(id int, a interval year(9) to month);

INSERT INTO ymlongtmp VALUES (1, '-178956970-07');
INSERT INTO ymlongtmp VALUES (2, '-296534-00');
INSERT INTO ymlongtmp VALUES (3, '0-01');
INSERT INTO ymlongtmp VALUES (4, '296533-00');
INSERT INTO ymlongtmp VALUES (5, '296534-00');
INSERT INTO ymlongtmp VALUES (6, '178956970-07');

-- some more, so that the index has several pages
INSERT INTO ymlongtmp SELECT 0, numtoyminterval(0, 'month') FROM generate_series(1, 2000) g;

CREATE INDEX ymlongtmp_i ON ymlongtmp USING gist(a);

SET enable_bitmapscan=off;

SELECT id FROM ymlongtmp WHERE a < interval'296533-06' year(9) to month AND id > 0 ORDER BY id;

SELECT id FROM ymlongtmp WHERE a <= interval'296533-06' year(9) to month AND id > 0 ORDER BY id;

SELECT id FROM ymlongtmp WHERE a = interval'178956970-07' year(9) to month AND id > 0 ORDER BY id;

SELECT id FROM ymlongtmp WHERE a >= interval'296533-06' year(9) to month AND id > 0 ORDER BY id;

SELECT id FROM ymlongtmp WHERE a > interval'296533-06' year(9) to month AND id > 0 ORDER BY id;

RESET enable_bitmapscan;

DROP TABLE ymlongtmp;
