-- btree_gist in Oracle mode
CREATE EXTENSION btree_gist;

-- its operator classes are for the types of PostgreSQL
SELECT opcname, opcintype::regtype, opckeytype::regtype FROM pg_opclass
  WHERE opcname IN ('gist_date_ops', 'gist_time_ops', 'gist_timetz_ops', 'gist_timestamp_ops',
    'gist_timestamptz_ops', 'gist_interval_ops', 'gist_numeric_ops', 'gist_float8_ops', 'gist_float4_ops')
  ORDER BY opcname;
SELECT oprleft::regtype, oprright::regtype, oprresult::regtype FROM pg_operator
  WHERE oprcode::text LIKE '%\_dist' ESCAPE '\' ORDER BY oprcode::text;

CREATE TABLE gist_t (i integer, d pg_catalog.date, t pg_catalog.timestamp, v pg_catalog.interval, f float8);
INSERT INTO gist_t SELECT g, pg_catalog.date '2026-01-01' + g, pg_catalog.timestamp '2026-01-01 00:00:00' + g * pg_catalog.interval '1 hour',
  g * pg_catalog.interval '1 hour', g / 4 FROM generate_series(1, 1000) g;
CREATE INDEX gist_t_idx ON gist_t USING gist (i, d, t, v, f);
ANALYZE gist_t;
SET enable_seqscan = off;
SET enable_sort = off;
EXPLAIN (COSTS OFF) SELECT i FROM gist_t WHERE d = pg_catalog.date '2026-04-11';
SELECT i FROM gist_t WHERE d = pg_catalog.date '2026-04-11';
SELECT i FROM gist_t WHERE t = pg_catalog.timestamp '2026-01-05 04:00:00';
SELECT i FROM gist_t WHERE v = pg_catalog.interval '100 hours';
SELECT i FROM gist_t WHERE f = 25;
SELECT i FROM gist_t ORDER BY i <-> 500 FETCH FIRST ROW ONLY;
SELECT i FROM gist_t ORDER BY d <-> pg_catalog.date '2025-01-01' FETCH FIRST ROW ONLY;
RESET enable_seqscan;
RESET enable_sort;

-- an equality together with a range in an exclusion constraint
CREATE TABLE gist_room (room integer, during int4range, EXCLUDE USING gist (room WITH =, during WITH &&));
INSERT INTO gist_room VALUES (1, '[1,5)');
INSERT INTO gist_room VALUES (2, '[1,5)');
INSERT INTO gist_room VALUES (1, '[4,6)');

DROP TABLE gist_t;
DROP TABLE gist_room;
