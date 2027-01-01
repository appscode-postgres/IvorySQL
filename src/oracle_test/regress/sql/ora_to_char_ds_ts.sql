--
-- ORA_TO_CHAR_DS_TS
-- Oracle's DS (short date) and TS (time) format elements.
--
-- DS prints month/day/year without leading zeroes, TS prints a 12-hour clock
-- with a bare hour.  Both are accepted in lower case as well.
--

SELECT TO_CHAR(DATE '2024-02-29', 'DS') AS ds_feb,
       TO_CHAR(DATE '2024-01-05', 'DS') AS ds_jan,
       TO_CHAR(DATE '2024-12-31', 'DS') AS ds_dec;

SELECT TO_CHAR(DATE '2024-02-29', 'ds') AS ds_lower;

SELECT TO_CHAR(TIMESTAMP '2024-02-29 00:00:00', 'TS') AS ts_midnight,
       TO_CHAR(TIMESTAMP '2024-02-29 12:00:00', 'TS') AS ts_noon;

SELECT TO_CHAR(TIMESTAMP '2024-02-29 13:45:56', 'TS') AS ts_pm,
       TO_CHAR(TIMESTAMP '2024-02-29 23:59:59', 'TS') AS ts_last_minute;

SELECT TO_CHAR(TIMESTAMP '2024-02-29 13:45:56', 'ts') AS ts_lower;

-- both elements combine with the ordinary ones
SELECT TO_CHAR(TIMESTAMP '2024-02-29 13:45:56', 'DS TS') AS combined;

-- DL is the long date
SELECT TO_CHAR(DATE '2026-03-05', 'DL') AS dl, TO_CHAR(DATE '2026-09-30', 'dl') AS dl_lower,
       TO_CHAR(DATE '2026-03-05', 'fmDL') AS fm, TO_CHAR(DATE '2026-03-05', 'DL TS') AS dl_ts;
SELECT TO_CHAR(DATE '2026-09-30', 'DLDLDLDL') AS many;

-- not for the conversion of a string
SELECT TO_DATE('Thursday, March 05, 2026', 'DL');
SELECT TO_DATE('3/5/2026', 'DS');
SELECT TO_TIMESTAMP('1:02:03 PM', 'TS');

-- PostgreSQL doesn't know them: D is the day of the week, and the rest is text
SET ivorysql.compatible_mode = pg;
SELECT TO_CHAR(DATE '2024-02-29', 'DS') AS pg_ds, TO_CHAR(DATE '2024-02-29', 'DL') AS pg_dl,
       TO_CHAR(TIMESTAMP '2024-02-29 13:45:56', 'TS') AS pg_ts;
RESET ivorysql.compatible_mode;
