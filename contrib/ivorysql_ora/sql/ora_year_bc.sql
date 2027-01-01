--
-- Years BC, and dates without a year or a month
--
SET nls_date_format = 'SYYYY-MM-DD HH24:MI:SS';
SET nls_timestamp_format = 'SYYYY-MM-DD HH24:MI:SS.FF';
SET nls_timestamp_tz_format = 'SYYYY-MM-DD HH24:MI:SS.FF TZH:TZM';
SET timezone = 'UTC';

-- literals; 1 BC is a leap year, as are 5 BC and 401 BC, but not 101 BC
SELECT DATE '-0001-06-01', DATE '-0001-02-29', DATE '-4712-01-01', DATE '0001-06-01' FROM dual;
SELECT DATE '-0005-02-29', DATE '-0401-02-29' FROM dual;
SELECT DATE '-0004-02-29' FROM dual;
SELECT DATE '-0101-02-29' FROM dual;
SELECT DATE '-4713-12-31' FROM dual;
SELECT DATE '0000-06-01' FROM dual;
SELECT TIMESTAMP '-0001-06-01 01:02:03.5', TIMESTAMP '-0001-02-29 00:00:00', TIMESTAMP '-4712-01-01 00:00:00', TIMESTAMP '+0001-06-01 00:00:00' FROM dual;
SELECT TIMESTAMP '-0001-06-01 01:02:03.5 +02:00', TIMESTAMP '-0001-01-01 01:00:00 +02:00' FROM dual;
SELECT TIMESTAMP '-0004-02-29 00:00:00' FROM dual;
SELECT TIMESTAMP '-4713-12-31 00:00:00' FROM dual;
SELECT TIMESTAMP '0000-06-01 00:00:00' FROM dual;
SELECT TIMESTAMP '-0000-06-01 00:00:00 +01:00' FROM dual;
-- literals with too many parts
SELECT TIMESTAMP '-0001-06-01 01:02:03 1 2' FROM dual;
SELECT TIMESTAMP '-0001-06-01 01:02:03 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22' FROM dual;
SELECT TIMESTAMP '-0001-06-01 01:02:03 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23' FROM dual;
SELECT TIMESTAMP '-0001-06-01 01:02:03 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24' FROM dual;
SELECT DATE '-0001-06-01 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25' FROM dual;

-- functions
SELECT TO_DATE('-0001-06-01', 'SYYYY-MM-DD'), TO_DATE('-0001-02-29', 'SYYYY-MM-DD'), TO_DATE('29-02--0001', 'DD-MM-SYYYY') FROM dual;
SELECT TO_DATE('0001-06-01 BC', 'YYYY-MM-DD BC'), TO_DATE('0001-02-29 BC', 'YYYY-MM-DD BC'), TO_DATE('BC 29-02-0001', 'BC DD-MM-YYYY') FROM dual;
SELECT TO_DATE('0001-06-01 AD', 'YYYY-MM-DD BC'), TO_DATE('-4712-01-01', 'SYYYY-MM-DD'), TO_DATE('4712-01-01 BC', 'YYYY-MM-DD BC') FROM dual;
SELECT TO_DATE('0001-02-29 AD', 'YYYY-MM-DD AD') FROM dual;
SELECT TO_DATE('-0004-02-29', 'SYYYY-MM-DD') FROM dual;
SELECT TO_DATE('0004-02-29 BC', 'YYYY-MM-DD BC') FROM dual;
SELECT TO_DATE('4713-12-31 BC', 'YYYY-MM-DD BC') FROM dual;
SELECT TO_DATE('-4713-12-31', 'SYYYY-MM-DD') FROM dual;
SELECT TO_DATE('0000-06-01', 'YYYY-MM-DD') FROM dual;
SELECT TO_DATE('0000-06-01', 'RRRR-MM-DD') FROM dual;
SELECT TO_DATE('0000-06-01', 'SYYYY-MM-DD') FROM dual;
SELECT TO_DATE('0,000-06-01', 'Y,YYY-MM-DD') FROM dual;
SELECT TO_DATE('30-02-2024', 'DD-MM-YYYY') FROM dual;
SELECT TO_DATE('31-04', 'DD-MM') FROM dual;
SELECT TO_TIMESTAMP('-0001-02-29 01', 'SYYYY-MM-DD HH24'), TO_TIMESTAMP('0001-06-01 BC', 'YYYY-MM-DD BC') FROM dual;
SELECT TO_TIMESTAMP_TZ('-0001-02-29 01 +02:00', 'SYYYY-MM-DD HH24 TZH:TZM') FROM dual;
SELECT TO_DATE('060 -0001', 'DDD SYYYY'), TO_DATE('366 -0001', 'DDD SYYYY'), TO_DATE('1721058', 'J'), TO_DATE('1721117', 'J') FROM dual;
SELECT TO_DATE('366 -0002', 'DDD SYYYY') FROM dual;
-- the sign after a space or another separator
SELECT TO_DATE('01-06 -0005', 'DD-MM SYYYY'), TO_DATE('01 JUN  -0005', 'DD MON SYYYY'), TO_DATE('01/06/-0005', 'DD/MM/SYYYY') FROM dual;
SELECT TO_DATE('01-06-0005', 'DD-MM-SYYYY'), TO_DATE('01-06 0005', 'DD-MM SYYYY'), TO_DATE('01-06 +0005', 'DD-MM SYYYY') FROM dual;

-- input of the types, which uses the NLS formats
SELECT CAST('-0001-02-29 00:00:00' AS DATE), CAST('-0001-02-29 00:00:00.5' AS TIMESTAMP) FROM dual;
SELECT CAST('-0001-02-29 00:00:00.5 +01:00' AS TIMESTAMP WITH TIME ZONE), CAST('-0001-02-29 00:00:00.5' AS TIMESTAMP WITH LOCAL TIME ZONE) FROM dual;
SELECT CAST('0000-06-01 00:00:00' AS DATE) FROM dual;

-- a year of two digits
SELECT TO_CHAR(TO_DATE('00-06-01', 'RR-MM-DD'), 'YYYY') AS rr00, TO_CHAR(TO_DATE('49-06-01', 'RR-MM-DD'), 'YYYY') AS rr49,
       TO_CHAR(TO_DATE('50-06-01', 'RR-MM-DD'), 'YYYY') AS rr50, TO_CHAR(TO_DATE('99-06-01', 'RRRR-MM-DD'), 'YYYY') AS rrrr99 FROM dual;
SELECT TO_DATE('00-06-01', 'YY-MM-DD') = TO_DATE(TO_CHAR(SYSDATE, 'CC') - 1 || '00-06-01', 'YYYY-MM-DD') AS yy00,
       TO_DATE('99-06-01', 'YY-MM-DD') = TO_DATE(TO_CHAR(SYSDATE, 'CC') - 1 || '99-06-01', 'YYYY-MM-DD') AS yy99 FROM dual;

-- without a year, it is the current one; without a month as well, the current
-- month; without a day, the first
SELECT TO_DATE('06-15', 'MM-DD') = ADD_MONTHS(TRUNC(SYSDATE, 'YYYY'), 5) + 14 AS month_day,
       TO_DATE('06', 'MM') = ADD_MONTHS(TRUNC(SYSDATE, 'YYYY'), 5) AS month,
       TO_DATE('15', 'DD') = TRUNC(SYSDATE, 'MM') + 14 AS day,
       TO_DATE('12:30', 'HH24:MI') = TRUNC(SYSDATE, 'MM') + INTERVAL '12:30' HOUR TO MINUTE AS hour,
       TO_DATE('2024', 'YYYY') = TO_DATE('2024-' || TO_CHAR(SYSDATE, 'MM') || '-01', 'YYYY-MM-DD') AS year,
       TO_DATE('-0001', 'SYYYY') = TO_DATE('-0001-' || TO_CHAR(SYSDATE, 'MM') || '-01', 'SYYYY-MM-DD') AS year_bc,
       TO_DATE('032', 'DDD') = TRUNC(SYSDATE, 'YYYY') + 31 AS day_of_year FROM dual;
SELECT TO_TIMESTAMP('12:30', 'HH24:MI') = TRUNC(SYSDATE, 'MM') + INTERVAL '12:30' HOUR TO MINUTE AS ts,
       TO_TIMESTAMP_TZ('12:30 +00:00', 'HH24:MI TZH:TZM') = TRUNC(SYSDATE, 'MM') + INTERVAL '12:30' HOUR TO MINUTE AS tstz FROM dual;
-- February 29 depends on the current year
DECLARE
  leap boolean := TO_CHAR(ADD_MONTHS(TRUNC(SYSDATE, 'YYYY'), 2) - 1, 'DD') = '29';
  d date;
BEGIN
  d := TO_DATE('29-02', 'DD-MM');
  RAISE NOTICE 'as expected: %', leap AND TO_CHAR(d, 'DD-MM') = '29-02';
EXCEPTION WHEN OTHERS THEN
  RAISE NOTICE 'as expected: %', NOT leap AND SQLERRM LIKE 'ORA-01839%';
END;
/
SET nls_date_format = 'MM-DD';
SET nls_timestamp_format = 'HH24:MI';
SET nls_timestamp_tz_format = 'HH24:MI TZH:TZM';
SELECT CAST('06-15' AS DATE) = ADD_MONTHS(TRUNC(SYSDATE, 'YYYY'), 5) + 14 AS d,
       CAST('12:30' AS TIMESTAMP) = TRUNC(SYSDATE, 'MM') + INTERVAL '12:30' HOUR TO MINUTE AS t,
       CAST('12:30 +00:00' AS TIMESTAMP WITH TIME ZONE) = TRUNC(SYSDATE, 'MM') + INTERVAL '12:30' HOUR TO MINUTE AS tz FROM dual;
SELECT CAST('02-30' AS DATE) FROM dual;
SET nls_date_format = 'SYYYY-MM-DD HH24:MI:SS';
SET nls_timestamp_format = 'SYYYY-MM-DD HH24:MI:SS.FF';
SET nls_timestamp_tz_format = 'SYYYY-MM-DD HH24:MI:SS.FF TZH:TZM';

-- calculations that end or start in 1 BC
SELECT DATE '0001-01-01' - 1 AS d1, DATE '0001-01-01' - 366 AS d366, DATE '0001-01-01' - 367 AS d367, DATE '0001-01-01' - DATE '-0001-01-01' AS days FROM dual;
SELECT ADD_MONTHS(DATE '0001-01-15', -1), ADD_MONTHS(DATE '-0002-12-31', 2), LAST_DAY(DATE '-0001-02-01'), NEXT_DAY(DATE '-0001-12-31', 'MONDAY') FROM dual;
SELECT MONTHS_BETWEEN(DATE '0001-01-01', DATE '-0001-01-01') FROM dual;
SELECT TRUNC(DATE '-0001-06-16', 'YYYY'), TRUNC(DATE '-0001-06-16', 'MM'), TRUNC(DATE '-0001-06-16', 'Q'), ROUND(DATE '-0001-07-01', 'YYYY'), ROUND(DATE '-0001-06-16', 'MM') FROM dual;
SELECT TIMESTAMP '0001-01-01 00:00:00' - INTERVAL '1' MONTH, TIMESTAMP '0001-01-01 00:00:00' - INTERVAL '1' DAY, TIMESTAMP '-0001-02-29 00:00:00' + INTERVAL '4' YEAR FROM dual;
SELECT EXTRACT(YEAR FROM DATE '-0001-06-01'), EXTRACT(MONTH FROM DATE '-0001-06-01'), EXTRACT(YEAR FROM TIMESTAMP '-0001-06-01 00:00:00') FROM dual;
SELECT TO_CHAR(DATE '-0001-12-31', 'SYYYY YYYY YY BC J DDD WW IYYY-IW D DAY Q') FROM dual;
SELECT CAST(DATE '-0001-06-01' AS TIMESTAMP), CAST(DATE '-0001-06-01' AS TIMESTAMP WITH TIME ZONE), CAST(DATE '-0001-06-01' AS TIMESTAMP WITH LOCAL TIME ZONE) FROM dual;
SELECT CAST(TIMESTAMP '-0001-06-01 00:00:00 +00:00' AS DATE), CAST(TIMESTAMP '-0001-06-01 00:00:00' AS DATE) FROM dual;

-- PostgreSQL's types and functions
SELECT '0001-06-01 BC'::pg_catalog.timestamp, '0001-02-29 BC'::pg_catalog.date, '0001-06-01 BC'::pg_catalog.timestamptz, '4713-01-01 BC'::pg_catalog.date;
SELECT '0002-06-01 BC'::pg_catalog.timestamp + '1 year'::pg_catalog.interval AS plus, pg_catalog.date_trunc('year', '0001-06-01 BC'::pg_catalog.timestamp),
       pg_catalog.make_date(-1, 2, 29), pg_catalog.make_timestamp(-1, 6, 1, 0, 0, 0);
SELECT pg_catalog.date_part('doy', '0001-06-01 BC'::pg_catalog.date), pg_catalog.date_part('year', '0001-06-01 BC'::pg_catalog.date), pg_catalog.date_part('julian', '0001-01-01 BC'::pg_catalog.date);
SELECT pg_catalog.to_date('0001-06-01 BC', 'YYYY-MM-DD BC'), pg_catalog.to_date('06-01', 'MM-DD');
SELECT d::pg_catalog.date FROM pg_catalog.generate_series('0001-11-15 BC'::pg_catalog.timestamp, '0001-02-15', '1 month') d;

-- text and back
CREATE TABLE year_bc (d DATE, t TIMESTAMP, z TIMESTAMP WITH TIME ZONE, l TIMESTAMP WITH LOCAL TIME ZONE, p pg_catalog.date, q pg_catalog.timestamptz);
INSERT INTO year_bc VALUES (DATE '-0001-02-29', DATE '-0001-02-29', DATE '-0001-02-29', DATE '-0001-02-29', '0001-02-29 BC', '0001-02-29 BC');
COPY year_bc TO STDOUT;
COPY year_bc FROM STDIN;
-0001-02-29 00:00:00	-0001-02-29 00:00:00.000000	-0001-02-29 00:00:00.000000 +00:00	-0001-02-29 00:00:00.000000	0001-02-29 BC	0001-02-29 00:00:00+00 BC
\.
SELECT count(*), count(DISTINCT year_bc::text) FROM year_bc;
-- also in PostgreSQL mode, where SYYYY of PostgreSQL's functions is YYYY
SET ivorysql.compatible_mode = pg;
SELECT d::text::sys.oradate, t::text::sys.oratimestamp, z::text::sys.oratimestamptz, '2024-06-01'::sys.oradate FROM year_bc LIMIT 1;
SELECT '0000-06-01'::sys.oradate;
SELECT '2024-00-01'::sys.oradate;
SELECT '2023-02-29'::sys.oradate;
SELECT '0001-06-01 BC'::date, '0001-06-01 BC'::timestamp + '1 month', to_date('0001-06-01 BC', 'YYYY-MM-DD BC'), to_date('-0005-06-01', 'SYYYY-MM-DD'), to_date('06-01', 'MM-DD');
SET ivorysql.compatible_mode = oracle;
DROP TABLE year_bc;
