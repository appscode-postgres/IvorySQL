--
-- TIMESTAMP WITH TIME ZONE: values keep their time zone
--
SET client_min_messages = warning;
ALTER SESSION SET TIME_ZONE = 'Europe/Berlin';
ALTER SESSION SET NLS_TIMESTAMP_TZ_FORMAT = 'YYYY-MM-DD HH24:MI:SS.FF TZR';
ALTER SESSION SET NLS_TIMESTAMP_FORMAT = 'YYYY-MM-DD HH24:MI:SS.FF';
ALTER SESSION SET NLS_DATE_FORMAT = 'YYYY-MM-DD HH24:MI:SS';

CREATE TABLE tz_values (id number PRIMARY KEY, t TIMESTAMP(3) WITH TIME ZONE);
INSERT INTO tz_values VALUES (1, TIMESTAMP '2026-07-01 14:00:00 +02:00');
INSERT INTO tz_values VALUES (2, TIMESTAMP '2026-07-01 14:00:00 Europe/Berlin');
INSERT INTO tz_values VALUES (3, TIMESTAMP '2026-07-01 08:00:00.123456 america/new_york');
INSERT INTO tz_values VALUES (4, TIMESTAMP '2026-07-01 12:00:00 UTC');
INSERT INTO tz_values VALUES (5, TIMESTAMP '2026-07-01 14:00:00');
INSERT INTO tz_values VALUES (6, TIMESTAMP '2026-01-01 14:00:00 -05:30');
INSERT INTO tz_values VALUES (7, to_timestamp_tz('2026-01-01 14:00 Asia/Kolkata', 'YYYY-MM-DD HH24:MI TZR'));
INSERT INTO tz_values VALUES (8, '2026-01-01 14:00:00.5 -3:00');
INSERT INTO tz_values VALUES (9, TIMESTAMP '-0044-03-15 12:00:00 Europe/Rome');
INSERT INTO tz_values VALUES (10, NULL);
SELECT id, t FROM tz_values ORDER BY id;

-- the formats
SELECT id, to_char(t, 'HH24:MI TZH:TZM') AS offset, to_char(t, 'TZR') AS region,
    to_char(t, 'TZD') AS abbreviation
  FROM tz_values ORDER BY id;
SELECT id, EXTRACT(HOUR FROM t) AS hour, EXTRACT(DAY FROM t) AS day,
    EXTRACT(TIMEZONE_HOUR FROM t) AS tzh, EXTRACT(TIMEZONE_MINUTE FROM t) AS tzm,
    EXTRACT(TIMEZONE_REGION FROM t) AS region, EXTRACT(TIMEZONE_ABBR FROM t) AS abbreviation
  FROM tz_values ORDER BY id;
-- TIMESTAMP WITH LOCAL TIME ZONE: all in the time zone of the session
SELECT EXTRACT(HOUR FROM l) AS hour, EXTRACT(DAY FROM l) AS day, EXTRACT(SECOND FROM l) AS second,
    EXTRACT(TIMEZONE_HOUR FROM l) AS tzh, EXTRACT(TIMEZONE_REGION FROM l) AS region, EXTRACT(TIMEZONE_ABBR FROM l) AS abbreviation
  FROM (SELECT CAST(TIMESTAMP '2026-07-01 23:30:05.5 UTC' AS TIMESTAMP WITH LOCAL TIME ZONE) AS l FROM dual) s;
SELECT CAST(t AS varchar2(60)) FROM tz_values WHERE id = 3;

-- The same moments are equal, whatever the time zone is.
SELECT COUNT(*), COUNT(DISTINCT t) FROM tz_values WHERE id <= 5;
SELECT COUNT(*) FROM (SELECT t FROM tz_values WHERE id IN (1, 2) UNION SELECT t FROM tz_values WHERE id = 4) u;
SELECT COUNT(*) AS n FROM tz_values GROUP BY t ORDER BY MIN(id);
SELECT a.id, b.id FROM tz_values a JOIN tz_values b ON a.t = b.t AND a.id < b.id ORDER BY 1, 2;
SET enable_hashjoin = off;
SELECT a.id, b.id FROM tz_values a JOIN tz_values b ON a.t = b.t AND a.id < b.id ORDER BY 1, 2;
SET enable_mergejoin = off;
SELECT a.id, b.id FROM tz_values a JOIN tz_values b ON a.t = b.t AND a.id < b.id ORDER BY 1, 2;
RESET enable_hashjoin;
RESET enable_mergejoin;
SELECT id, t FROM tz_values ORDER BY t, id;
SELECT MIN(t), MAX(t) FROM tz_values;
CREATE UNIQUE INDEX tz_values_t ON tz_values (t);
CREATE UNIQUE INDEX tz_values_t ON tz_values (t, id);
DELETE FROM tz_values WHERE id IN (2, 4, 5);
DROP INDEX tz_values_t;
CREATE UNIQUE INDEX tz_values_t ON tz_values (t);
INSERT INTO tz_values VALUES (11, TIMESTAMP '2026-07-01 21:00:00 Asia/Tokyo');

-- An index-only scan returns the time zone of each value.
VACUUM ANALYZE tz_values;
SET enable_seqscan = off;
SET enable_bitmapscan = off;
EXPLAIN (COSTS OFF) SELECT t FROM tz_values WHERE t >= TIMESTAMP '2026-07-01 00:00:00 UTC';
SELECT t FROM tz_values WHERE t >= TIMESTAMP '2026-07-01 00:00:00 UTC';
-- other types in the same index
SELECT id FROM tz_values WHERE t = DATE '2026-07-01' + 14/24;
SELECT id FROM tz_values WHERE t = CAST(TIMESTAMP '2026-07-01 14:00:00' AS TIMESTAMP WITH LOCAL TIME ZONE);
RESET enable_seqscan;
RESET enable_bitmapscan;
DROP TABLE tz_values;

-- conversions
SELECT CAST(x AS DATE) AS "DATE", CAST(x AS TIMESTAMP) AS "TIMESTAMP",
    CAST(x AS TIMESTAMP WITH LOCAL TIME ZONE) AS local, sys_extract_utc(x) AS utc
  FROM (SELECT TIMESTAMP '2026-07-01 08:00:00.25 America/New_York' AS x FROM dual) s;
SELECT TRUNC(x), LAST_DAY(x), ADD_MONTHS(x, 1)
  FROM (SELECT TIMESTAMP '2026-07-01 01:30:00 Asia/Tokyo' AS x FROM dual) s;
SELECT CAST(DATE '2026-07-01' AS TIMESTAMP WITH TIME ZONE),
    CAST(TIMESTAMP '2026-01-01 12:00:00' AS TIMESTAMP WITH TIME ZONE),
    CAST(CAST(TIMESTAMP '2026-01-01 12:00:00' AS TIMESTAMP WITH LOCAL TIME ZONE) AS TIMESTAMP WITH TIME ZONE)
  FROM dual;
SELECT to_char(CAST(TIMESTAMP '2026-01-01 12:00:00' AS TIMESTAMP WITH LOCAL TIME ZONE), 'TZR TZD') FROM dual;
SELECT to_char(CURRENT_TIMESTAMP, 'TZR') AS current_zone,
    EXTRACT(TIMEZONE_REGION FROM SYSTIMESTAMP) AS system_zone FROM dual;
ALTER SESSION SET TIME_ZONE = '+05:30';
SELECT to_char(CURRENT_TIMESTAMP, 'TZR') AS current_zone,
    CAST(DATE '2026-07-01' AS TIMESTAMP WITH TIME ZONE) AS d FROM dual;
ALTER SESSION SET TIME_ZONE = 'Europe/Berlin';
SELECT NVL(CAST(NULL AS TIMESTAMP WITH TIME ZONE), TIMESTAMP '2026-01-01 12:00:00') FROM dual;
SELECT GREATEST(TIMESTAMP '2026-01-01 12:00:00 UTC', TIMESTAMP '2026-01-01 12:30:00 Europe/Berlin') FROM dual;

-- FROM_TZ and AT TIME ZONE
SELECT FROM_TZ(TIMESTAMP '2026-07-01 12:00:00', 'ASIA/tokyo'),
    FROM_TZ(TIMESTAMP '2026-07-01 12:00:00', '-3:00'),
    FROM_TZ(TIMESTAMP '2026-07-01 12:00:00', '5:30') FROM dual;
SELECT FROM_TZ(TIMESTAMP '2026-07-01 12:00:00', 'Europe/Nowhere') FROM dual;
SELECT FROM_TZ(TIMESTAMP '2026-07-01 12:00:00', '+16:00') FROM dual;
SELECT FROM_TZ(TIMESTAMP '2026-07-01 12:00:00', 'foo5') FROM dual;
SELECT TIMESTAMP '2026-07-01 12:00:00 UTC' AT TIME ZONE 'America/New_York' AS a,
    TIMESTAMP '2026-07-01 12:00:00 UTC' AT TIME ZONE '+02:00' AS b,
    TIMESTAMP '2026-07-01 12:00:00' AT TIME ZONE 'UTC' AS c,
    CAST(TIMESTAMP '2026-07-01 12:00:00' AS TIMESTAMP WITH LOCAL TIME ZONE) AT TIME ZONE 'Asia/Tokyo' AS d
  FROM dual;
SELECT TIMESTAMP '2026-07-01 12:00:00 UTC' AT LOCAL AS a,
    TIMESTAMP '2026-07-01 12:00:00 UTC' AT TIME ZONE SESSIONTIMEZONE AS b FROM dual;

-- arithmetic
SELECT TIMESTAMP '2026-03-28 12:00:00 Europe/Berlin' + INTERVAL '1' DAY AS day,
    TIMESTAMP '2026-03-15 12:00:00 Europe/Berlin' + INTERVAL '1' MONTH AS month,
    TIMESTAMP '2026-03-28 12:00:00 Europe/Berlin' - INTERVAL '12' HOUR AS hours,
    INTERVAL '1' YEAR + TIMESTAMP '2026-03-28 12:00:00 -08:00' AS year FROM dual;
SELECT TIMESTAMP '2026-01-31 12:00:00 Europe/Berlin' + INTERVAL '1' MONTH FROM dual;
SELECT TIMESTAMP '2026-07-01 12:00:00 America/New_York' + 1 AS a,
    1/2 + TIMESTAMP '2026-07-01 12:00:00 America/New_York' AS b,
    TIMESTAMP '2026-07-01 12:00:00 America/New_York' - 1 AS c FROM dual;
SELECT TIMESTAMP '2026-07-01 12:00:00 America/New_York' - TIMESTAMP '2026-07-01 12:00:00 Europe/Berlin' AS a,
    TIMESTAMP '2026-07-01 12:00:00 UTC' - TIMESTAMP '2026-07-01 12:00:00' AS b,
    DATE '2026-07-02' - TIMESTAMP '2026-07-01 12:00:00 UTC' AS c FROM dual;

-- The day in UTC counts for months.
SELECT TIMESTAMP '2026-05-31 01:00:00 +03:00' + INTERVAL '1' MONTH AS a,
    TIMESTAMP '2026-03-01 01:00:00 +03:00' + INTERVAL '1' MONTH AS b FROM dual;
SELECT TIMESTAMP '2026-04-30 22:00:00 -06:00' - INTERVAL '2' MONTH AS a FROM dual;
SELECT TIMESTAMP '2026-05-30 22:00:00 -06:00' + INTERVAL '1' MONTH FROM dual;

-- a sign in the place of a blank is a separator
SELECT to_timestamp_tz('2026-05-01 09:00:00-04:00', 'YYYY-MM-DD HH24:MI:SS TZR') AS a,
    to_timestamp_tz('2026-05-01 09:00:00 -04:00', 'YYYY-MM-DD HH24:MI:SS TZR') AS b,
    to_timestamp_tz('2026-05-01 09:00:00-04:00', 'YYYY-MM-DD HH24:MI:SSTZR') AS c,
    to_timestamp_tz('2026-05-01 09:00:00-04:00', 'YYYY-MM-DD HH24:MI:SS TZH:TZM') AS d,
    to_timestamp_tz('2026-05-01 09:00:00-04:00', 'YYYY-MM-DD HH24:MI:SSTZH:TZM') AS e,
    to_timestamp_tz('2026-05-01 09:00:00 -04', 'YYYY-MM-DD HH24:MI:SS TZR') AS f FROM dual;
SELECT to_timestamp_tz('2026-05-01 09:00:00 -0400', 'YYYY-MM-DD HH24:MI:SS TZR') FROM dual;

-- local times that don't exist
SELECT TIMESTAMP '2026-03-29 02:30:00 Europe/Berlin' FROM dual;
SELECT TIMESTAMP '2026-03-29 02:30:00 +01:00', TIMESTAMP '2026-03-29 03:00:00 Europe/Berlin' FROM dual;
SELECT FROM_TZ(TIMESTAMP '2026-03-29 02:30:00', 'Europe/Berlin') FROM dual;
SELECT TO_TIMESTAMP_TZ('2026-03-29 02:30:00', 'YYYY-MM-DD HH24:MI:SS') FROM dual;
SELECT CAST(TIMESTAMP '2026-03-29 02:30:00' AS TIMESTAMP WITH TIME ZONE) FROM dual;
SELECT 1 FROM dual WHERE DATE '2026-03-29' + 2.5/24 < TIMESTAMP '2026-03-29 12:00:00 UTC';
-- and those that exist twice
SELECT TIMESTAMP '2026-10-25 02:30:00 Europe/Berlin' AS standard,
    sys_extract_utc(TIMESTAMP '2026-10-25 02:30:00 Europe/Berlin') AS utc,
    sys_extract_utc(TIMESTAMP '2026-10-25 02:30:00 Europe/Berlin CEST') AS summer,
    sys_extract_utc(TO_TIMESTAMP_TZ('2026-10-25 02:30 Europe/Berlin CEST', 'YYYY-MM-DD HH24:MI TZR TZD')) AS summer2
  FROM dual;
SELECT TIMESTAMP '2026-07-01 12:00:00 Europe/Berlin CET' FROM dual;
ALTER SESSION SET ERROR_ON_OVERLAP_TIME = TRUE;
SELECT sys_extract_utc(TIMESTAMP '2026-10-25 02:30:00 Europe/Berlin') AS literal,
    sys_extract_utc(FROM_TZ(TIMESTAMP '2026-10-25 02:30:00', 'Europe/Berlin')) AS from_tz FROM dual;
SELECT TO_TIMESTAMP_TZ('2026-10-25 02:30 Europe/Berlin', 'YYYY-MM-DD HH24:MI TZR') FROM dual;
SELECT TO_TIMESTAMP_TZ('2026-10-25 02:30 Europe/Berlin CET', 'YYYY-MM-DD HH24:MI TZR TZD') FROM dual;
SELECT CAST(TIMESTAMP '2026-10-25 02:30:00' AS TIMESTAMP WITH TIME ZONE) FROM dual;
ALTER SESSION SET ERROR_ON_OVERLAP_TIME = FALSE;
-- seconds before 1970
SELECT TIMESTAMP '1969-12-31 23:59:59.5 UTC', TIMESTAMP '1945-05-24 01:59:59.999999 Europe/Berlin' FROM dual;

-- records, arrays and ranges
CREATE TYPE tz_object AS OBJECT (id number, t TIMESTAMP WITH TIME ZONE);
/
CREATE TABLE tz_parts (o tz_object, a TIMESTAMP WITH TIME ZONE[]);
INSERT INTO tz_parts VALUES (tz_object(1, TIMESTAMP '2026-07-01 12:00:00 Asia/Tokyo'),
  ARRAY[TIMESTAMP '2026-07-01 12:00:00 Asia/Tokyo', NULL, TIMESTAMP '2026-07-01 12:00:00 -01:00']);
SELECT p.o, p.a, p.a[3] FROM tz_parts p;
SELECT x FROM tz_parts, unnest(a) x ORDER BY x;
SELECT array_agg(x ORDER BY x DESC) FROM tz_parts, unnest(a) x;
DROP TABLE tz_parts;
DROP TYPE tz_object;
CREATE TYPE tz_range AS RANGE (subtype = sys.oratimestamptz);
SELECT tz_range(TIMESTAMP '2026-07-01 12:00:00 UTC', TIMESTAMP '2026-07-01 12:00:00 -05:00') @>
    TIMESTAMP '2026-07-01 18:00:00 Europe/Berlin' AS inside;
DROP TYPE tz_range;

-- partitions, foreign keys and statistics
CREATE TABLE tz_partitions (t TIMESTAMP WITH TIME ZONE, n number) PARTITION BY RANGE (t);
CREATE TABLE tz_partitions_1 PARTITION OF tz_partitions
  FOR VALUES FROM (TIMESTAMP '2026-01-01 00:00:00 UTC') TO (TIMESTAMP '2026-07-01 00:00:00 UTC');
CREATE TABLE tz_partitions_2 PARTITION OF tz_partitions
  FOR VALUES FROM (TIMESTAMP '2026-07-01 00:00:00 UTC') TO (TIMESTAMP '2027-01-01 00:00:00 UTC');
INSERT INTO tz_partitions VALUES (TIMESTAMP '2026-07-01 00:30:00 Europe/Berlin', 1);
INSERT INTO tz_partitions VALUES (TIMESTAMP '2026-06-30 20:30:00 America/New_York', 2);
SELECT tableoid::regclass::text AS partition, t FROM tz_partitions ORDER BY n;
EXPLAIN (COSTS OFF) SELECT * FROM tz_partitions WHERE t < TIMESTAMP '2026-07-01 01:00:00 Europe/Berlin';
DROP TABLE tz_partitions;
CREATE TABLE tz_hash (t TIMESTAMP WITH TIME ZONE) PARTITION BY HASH (t);
CREATE TABLE tz_hash_0 PARTITION OF tz_hash FOR VALUES WITH (MODULUS 2, REMAINDER 0);
CREATE TABLE tz_hash_1 PARTITION OF tz_hash FOR VALUES WITH (MODULUS 2, REMAINDER 1);
INSERT INTO tz_hash SELECT TIMESTAMP '2026-07-01 12:00:00 UTC' + numtodsinterval(g, 'hour') FROM generate_series(1, 20) g;
-- equal moments are in the same partition, and a hash join finds them
INSERT INTO tz_hash SELECT t AT TIME ZONE 'Asia/Tokyo' FROM tz_hash;
SELECT COUNT(*), COUNT(DISTINCT t) FROM tz_hash;
SELECT COUNT(*) FROM (SELECT t FROM tz_hash GROUP BY t HAVING COUNT(DISTINCT tableoid) > 1) s;
SET enable_partitionwise_join = on;
SET enable_mergejoin = off;
SET enable_nestloop = off;
SELECT COUNT(*) FROM tz_hash a JOIN tz_hash b ON a.t = b.t;
SET parallel_setup_cost = 0;
SET parallel_tuple_cost = 0;
SET min_parallel_table_scan_size = 0;
SET enable_partitionwise_join = off;
CREATE TABLE tz_hash_copy AS SELECT t FROM tz_hash;
ALTER TABLE tz_hash_copy SET (parallel_workers = 2);
ANALYZE tz_hash, tz_hash_copy;
EXPLAIN (COSTS OFF) SELECT COUNT(*) FROM tz_hash_copy a JOIN tz_hash_copy b ON a.t = b.t;
SELECT COUNT(*) FROM tz_hash_copy a JOIN tz_hash_copy b ON a.t = b.t;
DROP TABLE tz_hash_copy;
RESET parallel_setup_cost;
RESET parallel_tuple_cost;
RESET min_parallel_table_scan_size;
RESET enable_partitionwise_join;
RESET enable_mergejoin;
RESET enable_nestloop;
SELECT COUNT(DISTINCT tableoid) FROM tz_hash WHERE t = TIMESTAMP '2026-07-01 20:00:00 Europe/Berlin';
DROP TABLE tz_hash;
-- foreign keys from other types, whose values are times in the session's zone
CREATE TABLE tz_primary (t TIMESTAMP WITH TIME ZONE PRIMARY KEY);
CREATE TABLE tz_foreign (t TIMESTAMP WITH TIME ZONE REFERENCES tz_primary,
  l TIMESTAMP WITH LOCAL TIME ZONE REFERENCES tz_primary);
INSERT INTO tz_primary VALUES (TIMESTAMP '2026-07-01 12:00:00 Asia/Tokyo');
INSERT INTO tz_foreign VALUES (TIMESTAMP '2026-07-01 03:00:00 UTC', TIMESTAMP '2026-07-01 05:00:00');
INSERT INTO tz_foreign VALUES (TIMESTAMP '2026-07-01 03:00:01 UTC', NULL);
INSERT INTO tz_foreign VALUES (NULL, TIMESTAMP '2026-07-01 12:00:00');
UPDATE tz_primary SET t = t AT TIME ZONE 'UTC';
SELECT p.t, f.t FROM tz_primary p JOIN tz_foreign f ON p.t = f.l;
DELETE FROM tz_primary;
DROP TABLE tz_foreign, tz_primary;

CREATE TABLE tz_statistics AS
  SELECT TIMESTAMP '2026-07-01 12:00:00 Asia/Tokyo' + numtodsinterval(MOD(g, 500), 'hour') AS t
    FROM generate_series(1, 5000) g;
ANALYZE tz_statistics;
SELECT n_distinct, array_length(histogram_bounds::text::sys._oratimestamptz, 1) > 10 AS histogram
  FROM pg_stats WHERE tablename = 'tz_statistics';
DROP TABLE tz_statistics;

-- many values: sorting in memory and on disk, indexes, and parallel plans
CREATE TABLE tz_many AS
  SELECT g AS id, FROM_TZ(TIMESTAMP '2026-01-01 00:00:00' + numtodsinterval(MOD(g * 7919, 100003), 'minute'),
      CASE MOD(g, 3) WHEN 0 THEN '+02:00' WHEN 1 THEN 'Asia/Tokyo' ELSE 'UTC' END) AS t
    FROM generate_series(1, 20000) g;
SET work_mem = '64kB';
SELECT COUNT(*) FROM (SELECT t, LAG(t) OVER (ORDER BY t) AS p FROM tz_many) s WHERE p > t;
RESET work_mem;
CREATE INDEX tz_many_t ON tz_many (t);
CREATE INDEX tz_many_brin ON tz_many USING brin (t);
CREATE INDEX tz_many_hash ON tz_many USING hash (t);
ANALYZE tz_many;
SELECT COUNT(*) FROM tz_many a JOIN tz_many b ON a.t = b.t AND a.id = b.id;
SELECT COUNT(DISTINCT id) FROM tz_many WHERE t BETWEEN TIMESTAMP '2026-01-02 00:00:00 UTC' AND TIMESTAMP '2026-01-03 00:00:00 UTC';
SET enable_seqscan = off;
SELECT COUNT(DISTINCT id) FROM tz_many WHERE t BETWEEN TIMESTAMP '2026-01-02 00:00:00 UTC' AND TIMESTAMP '2026-01-03 00:00:00 UTC';
RESET enable_seqscan;
SELECT percentile_cont(0.5) WITHIN GROUP (ORDER BY t) FROM tz_many WHERE id IN (1, 4);
DROP TABLE tz_many;

-- the format for dumps and other servers
SET ivorysql.iso_datetime_io = on;
SELECT TIMESTAMP '2026-07-01 14:00:00.5 europe/berlin' AS region, TIMESTAMP '2026-07-01 14:00:00 -05:30' AS offset,
    TIMESTAMP '-0044-03-15 12:00:00 UTC' AS bc;
SELECT '2026-10-25 02:30:00.000000+02:00 Europe/Berlin'::sys.oratimestamptz AS summer,
    '2026-10-25 02:30:00.000000+01:00 Europe/Berlin'::sys.oratimestamptz AS winter;
SELECT '0044-03-15 12:00:00.000000+00:49 BC Europe/Rome'::sys.oratimestamptz AS bc,
    '2026-07-01 14:00:00.000000+00:00'::sys.oratimestamptz AS old_server;
SELECT '2026-10-25 02:30:00.000000+02:00 Europe/Nowhere'::sys.oratimestamptz;
RESET ivorysql.iso_datetime_io;

-- the binary format: with the time zone, and only the moment as before
CREATE TABLE tz_binary (t TIMESTAMP WITH TIME ZONE);
SELECT sys.oratimestamptz_send(TIMESTAMP '2000-01-01 01:00:00 Europe/Berlin') AS region,
    sys.oratimestamptz_send(TIMESTAMP '2000-01-01 01:00:00 -01:00') AS offset;
SELECT sys.oratimestamptz_send(TIMESTAMP '1850-01-01 12:00:00 Europe/Berlin') AS region;
DROP TABLE tz_binary;

-- views, defaults and constraints keep the time zone
CREATE TABLE tz_default (t TIMESTAMP WITH TIME ZONE DEFAULT TIMESTAMP '2026-07-01 12:00:00 Asia/Tokyo'
  CHECK (t > TIMESTAMP '2026-01-01 00:00:00 -08:00'));
INSERT INTO tz_default VALUES (DEFAULT);
CREATE VIEW tz_view AS SELECT t, EXTRACT(TIMEZONE_REGION FROM t) AS region, t AT LOCAL AS l FROM tz_default
  WHERE t <> TIMESTAMP '2026-07-01 12:00:00 Europe/Berlin';
SELECT * FROM tz_view;
SELECT pg_get_viewdef('tz_view'::regclass);
DROP VIEW tz_view;
DROP TABLE tz_default;

-- A view that becomes invalid is stored as text, and keeps the time in summer.
CREATE TABLE tz_source (n number);
CREATE VIEW tz_view AS SELECT n, TIMESTAMP '2026-10-25 02:30:00 Europe/Berlin CEST' AS t,
    TIMESTAMP '-0044-03-15 12:00:00 UTC' AS bc, DATE '-0044-03-15' AS d FROM tz_source;
DROP TABLE tz_source;
CREATE TABLE tz_source (n number);
INSERT INTO tz_source VALUES (1);
SELECT sys_extract_utc(t) AS utc, to_char(bc, 'SYYYY-MM-DD TZR') AS bc, to_char(d, 'SYYYY-MM-DD') AS d FROM tz_view;
DROP VIEW tz_view;
DROP TABLE tz_source;

-- PL/iSQL
SET client_min_messages = notice;
DECLARE
  v TIMESTAMP WITH TIME ZONE := TIMESTAMP '2026-07-01 12:00:00 Asia/Tokyo';
  TYPE list IS TABLE OF TIMESTAMP WITH TIME ZONE INDEX BY PLS_INTEGER;
  l list;
BEGIN
  l(1) := v + INTERVAL '1' HOUR;
  l(2) := v AT TIME ZONE 'UTC';
  RAISE NOTICE '% / % / %', v, l(1), l(2);
  IF v = l(2) THEN
    RAISE NOTICE 'equal';
  END IF;
END;
/

-- PostgreSQL mode shows the offset
SET ivorysql.compatible_mode = pg;
SET nls_timestamp_tz_format = 'pg';
SELECT '2026-07-01 12:00:00 Asia/Tokyo'::sys.oratimestamptz AS region, '2026-07-01 12:00:00-05:30'::sys.oratimestamptz AS offset,
  '2026-07-01 12:00:00'::sys.oratimestamptz AS session;
SET ivorysql.compatible_mode = oracle;

-- PostgreSQL mode: offsets, and the formats mean the same as in Oracle mode
RESET nls_timestamp_tz_format;
CREATE TABLE tz_port (t TIMESTAMP WITH TIME ZONE);
INSERT INTO tz_port VALUES (TIMESTAMP '2026-07-01 12:00:00 Asia/Tokyo');
INSERT INTO tz_port VALUES (TIMESTAMP '2026-07-01 12:00:00 -03:30');
SET ivorysql.compatible_mode = pg;
SELECT t, t::text::sys.oratimestamptz = t AS same, t::timestamptz AT TIME ZONE 'UTC' AS utc FROM tz_port;
SELECT v, v::sys.oratimestamptz FROM (VALUES ('2026-07-01 12:00:00.5 Europe/Berlin'), ('2026-07-01 12:00:00-08'),
  ('2026-07-01 12:00:00.25+05:30'), ('2026-07-01T12:00:00Z'), ('2026-07-01 12:00:00 -08:00'), ('2026-07-01')) x(v);
SET nls_timestamp_tz_format = 'DD-MON-RR HH.MI.SSXFF AM TZR TZD';
SELECT t FROM tz_port;
SET nls_timestamp_format = 'DL HH24:MI:SSXFF';
SELECT '2026-09-30 12:00:00'::timestamp::sys.oratimestamp;
SET nls_date_format = 'DL TS';
SELECT '2026-09-30'::date::sys.oradate;
SELECT to_char(timestamp '2026-09-30 12:00:00', 'SSXFF3 E');
RESET nls_date_format;
RESET nls_timestamp_format;
RESET nls_timestamp_tz_format;
SET ivorysql.compatible_mode = oracle;
DROP TABLE tz_port;

-- COPY keeps the offset and the region with the default format, in both modes
CREATE TABLE tz_copy (id int, t TIMESTAMP WITH TIME ZONE, a TIMESTAMP WITH TIME ZONE[]);
INSERT INTO tz_copy VALUES (1, TIMESTAMP '2026-10-25 02:30:00 Europe/Berlin CEST', ARRAY[TIMESTAMP '2026-07-01 12:00:00 UTC']);
INSERT INTO tz_copy VALUES (2, TIMESTAMP '2026-10-25 02:30:00 Europe/Berlin CET', NULL);
INSERT INTO tz_copy VALUES (3, TIMESTAMP '2026-10-25 02:30:00 -08:00', NULL);
INSERT INTO tz_copy VALUES (4, TIMESTAMP '-0044-03-15 12:00:00 Europe/Rome', NULL);
COPY tz_copy TO stdout;
SET ivorysql.compatible_mode = pg;
COPY tz_copy TO stdout (FORMAT csv);
SELECT id, t FROM tz_copy ORDER BY id;
CREATE TEMP TABLE tz_copied (LIKE tz_copy);
COPY tz_copied FROM stdin (FORMAT csv);
1,2026-10-25 02:30:00.000000 +02:00 Europe/Berlin,{2026-07-01 12:00:00.000000 +00:00 UTC}
2,2026-10-25 02:30:00.000000 +01:00 Europe/Berlin,
3,2026-10-25 02:30:00.000000 -08:00,
\.
SET ivorysql.compatible_mode = oracle;
COPY tz_copied FROM stdin;
4	0044-03-15 12:00:00.000000 +00:49 BC Europe/Rome	\N
\.
COPY (SELECT id, t, CAST(t AS varchar2(60)) AS c FROM tz_copied ORDER BY id) TO stdout;
SELECT c.id, c.t - o.t AS difference, to_char(c.t, 'TZR TZD') AS zone, c.a
  FROM tz_copy o JOIN tz_copied c ON c.id = o.id ORDER BY c.id;
-- a format of the user is used as it is
SET nls_timestamp_tz_format = 'DD.MM.YYYY HH24:MI TZR TZD';
COPY tz_copied (id, t) TO stdout;
RESET nls_timestamp_tz_format;

-- JSON and XML
SELECT json_build_object('t', t) FROM tz_copied WHERE id = 1;
SELECT to_char(t), TO_TIMESTAMP_TZ(to_char(t)) - t AS difference FROM tz_copied WHERE id = 2;
SELECT XMLELEMENT("t", t) FROM tz_copied WHERE id = 1;
DROP TABLE tz_copied;
DROP TABLE tz_copy;

-- The offset of a region has whole minutes, also before standard time
SET nls_timestamp_tz_format = 'SYYYY-MM-DD HH24:MI:SS TZR TZH:TZM';
CREATE TABLE tz_old (id NUMBER, t TIMESTAMP WITH TIME ZONE);
INSERT INTO tz_old VALUES (1, TIMESTAMP '1850-01-01 12:00:00 Europe/Berlin');
INSERT INTO tz_old VALUES (2, TIMESTAMP '1850-01-01 12:00:00 America/New_York');
INSERT INTO tz_old VALUES (3, TIMESTAMP '1850-01-01 12:00:00 Asia/Tokyo');
INSERT INTO tz_old VALUES (4, TIMESTAMP '1971-06-01 12:00:00 Africa/Monrovia');
INSERT INTO tz_old VALUES (5, TO_TIMESTAMP_TZ('-0044-03-15 12:00:00 Europe/Rome', 'SYYYY-MM-DD HH24:MI:SS TZR'));
INSERT INTO tz_old VALUES (6, FROM_TZ(TIMESTAMP '1850-01-01 12:00:00', 'Europe/Berlin'));
SELECT id, t, to_char(sys_extract_utc(t), 'SYYYY-MM-DD HH24:MI:SS') AS utc, CAST(t AS TIMESTAMP(0)) AS local FROM tz_old ORDER BY id;
ALTER SESSION SET TIME_ZONE = 'Europe/Berlin';
SELECT id FROM tz_old WHERE t = TIMESTAMP '1850-01-01 12:00:00' ORDER BY id;
RESET nls_timestamp_tz_format;
CREATE TABLE tz_old2 (LIKE tz_old);
SET ivorysql.compatible_mode = pg;
SELECT id, t FROM tz_old ORDER BY id;
SET ivorysql.compatible_mode = oracle;
-- (the default format doesn't show BC)
INSERT INTO tz_old2 SELECT id, to_char(t) FROM tz_old WHERE id <> 5;
SELECT count(*) FROM tz_old o JOIN tz_old2 n ON n.id = o.id AND n.t = o.t;
ALTER SESSION SET TIME_ZONE = 'UTC';
DROP TABLE tz_old;
DROP TABLE tz_old2;

-- FROM_TZ doesn't depend on the session, so it can be used in columns and indexes
CREATE TABLE tz_from (t TIMESTAMP, z TIMESTAMP WITH TIME ZONE GENERATED ALWAYS AS (FROM_TZ(t, 'Europe/Berlin')) STORED);
CREATE INDEX ON tz_from (FROM_TZ(t, 'Asia/Tokyo'));
INSERT INTO tz_from (t) VALUES (TIMESTAMP '2026-10-25 02:30:00');
SET error_on_overlap_time = on;
ALTER SESSION SET TIME_ZONE = 'America/New_York';
INSERT INTO tz_from (t) VALUES (TIMESTAMP '2026-10-25 02:30:00');
SELECT to_char(z, 'YYYY-MM-DD HH24:MI TZR TZH:TZM') AS z, count(*) FROM tz_from GROUP BY 1;
RESET error_on_overlap_time;
-- AT TIME ZONE takes a TIMESTAMP in the time zone of the session
CREATE INDEX ON tz_from ((t AT TIME ZONE 'Asia/Tokyo'));
ALTER SESSION SET TIME_ZONE = 'UTC';
DROP TABLE tz_from;

-- regions that only Oracle has
ALTER SESSION SET TIME_ZONE = 'UTC';
SELECT z.name, to_char(FROM_TZ(TIMESTAMP '2026-01-15 12:00:00', z.name), 'TZR TZD TZH:TZM') AS winter,
    to_char(FROM_TZ(TIMESTAMP '2026-07-15 12:00:00', z.name), 'TZR TZD TZH:TZM') AS summer
  FROM (VALUES ('PST'), ('cst'), ('US/Pacific-New'), ('Canada/East-Saskatchewan'), ('EST'), ('MST'), ('HST')) AS z(name) ORDER BY z.name COLLATE "C";
SELECT TIMESTAMP '2026-07-15 12:00:00 PST' - TIMESTAMP '2026-07-15 12:00:00 America/Los_Angeles' AS pst FROM dual;
SELECT FROM_TZ(TIMESTAMP '2026-07-15 12:00:00', 'Africa/Doula') FROM dual;
SELECT TZ_OFFSET('PST') = TZ_OFFSET('America/Los_Angeles') AS same FROM dual;
ALTER SESSION SET TIME_ZONE = 'pst';
SELECT SESSIONTIMEZONE FROM dual;
-- TZD
ALTER SESSION SET TIME_ZONE = 'UTC';
CREATE TABLE tz_tzd (id NUMBER, t TIMESTAMP WITH TIME ZONE);
INSERT INTO tz_tzd VALUES (1, TIMESTAMP '2026-07-15 12:00:00 UTC');
INSERT INTO tz_tzd VALUES (2, TIMESTAMP '2026-07-15 12:00:00 Asia/Kathmandu');
INSERT INTO tz_tzd VALUES (3, TIMESTAMP '2026-07-15 12:00:00 America/Sao_Paulo');
INSERT INTO tz_tzd VALUES (4, TIMESTAMP '2026-07-15 12:00:00 +05:45');
INSERT INTO tz_tzd VALUES (5, TIMESTAMP '2026-07-15 12:00:00 Europe/London');
SELECT id, to_char(t, 'TZR') AS tzr, to_char(t, 'TZD') AS tzd FROM tz_tzd ORDER BY id;
SELECT to_char(CAST(t AS TIMESTAMP WITH LOCAL TIME ZONE), 'TZD') FROM tz_tzd WHERE id = 1;
SELECT z.zone, to_char(FROM_TZ(TIMESTAMP '2026-07-15 12:00:00', z.zone), 'TZD') AS tzd,
    EXTRACT(TIMEZONE_ABBR FROM FROM_TZ(TIMESTAMP '2026-07-15 12:00:00', z.zone)) AS abbreviation,
    EXTRACT(TIMEZONE_REGION FROM FROM_TZ(TIMESTAMP '2026-07-15 12:00:00', z.zone)) AS region
  FROM (VALUES ('UTC'), ('Etc/UTC'), ('GMT'), ('Asia/Kathmandu'), ('America/Sao_Paulo'), ('Europe/Berlin'), ('+05:45')) AS z(zone);
ALTER SESSION SET TIME_ZONE = 'Etc/UTC';
SELECT to_char(CAST(t AS TIMESTAMP WITH LOCAL TIME ZONE), 'TZD') FROM tz_tzd WHERE id = 1;
ALTER SESSION SET TIME_ZONE = 'UTC';
-- what it shows can be read again
SELECT id, TO_TIMESTAMP_TZ(to_char(t, 'YYYY-MM-DD HH24:MI:SS TZR TZD'), 'YYYY-MM-DD HH24:MI:SS TZR TZD') - t AS difference
  FROM tz_tzd WHERE id <> 4 ORDER BY id;
SELECT TIMESTAMP '2026-07-15 12:00:00 UTC GMT' AS a, TIMESTAMP '2026-07-15 12:00:00 UTC UTC' AS b FROM dual;
SELECT TIMESTAMP '2026-07-15 12:00:00 Asia/Kathmandu +0530' FROM dual;
DROP TABLE tz_tzd;
-- whole minutes for the time zone of the session
ALTER SESSION SET TIME_ZONE = 'Europe/Berlin';
CREATE TABLE tz_local (l TIMESTAMP WITH LOCAL TIME ZONE, t TIMESTAMP WITH TIME ZONE);
INSERT INTO tz_local VALUES (TIMESTAMP '1850-01-01 12:00:00', TIMESTAMP '1850-01-01 12:00:00');
INSERT INTO tz_local VALUES (TO_TIMESTAMP('1850-01-01 12:00:00', 'YYYY-MM-DD HH24:MI:SS'), DATE '1850-01-01' + 0.5);
SELECT l = t AS same, l = TIMESTAMP '1850-01-01 12:00:00' AS same2, to_char(l, 'YYYY-MM-DD HH24:MI:SS TZH:TZM') AS l,
    CAST(l AS DATE) = DATE '1850-01-01' + 0.5 AS d, to_char(CAST(l AS TIMESTAMP), 'HH24:MI:SS') AS ts,
    to_char(sys_extract_utc(l), 'HH24:MI:SS') AS utc FROM tz_local;
ALTER SESSION SET TIME_ZONE = 'UTC';
SELECT to_char(l, 'YYYY-MM-DD HH24:MI:SS') AS l FROM tz_local;
DROP TABLE tz_local;
