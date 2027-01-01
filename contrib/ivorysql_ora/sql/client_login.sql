--
-- What the drivers for Oracle send when they connect, and whether all data
-- types can be read and written after that
--

-- warnings about the order of strings depend on the locale of the database
SET client_min_messages = error;
CREATE TABLE regress_login (id number PRIMARY KEY, n number(10,2), i integer, bf binary_float, bd binary_double,
  v varchar2(20), ch char(3), nv nvarchar2(10), d date, ts timestamp, ts3 timestamp(3), tz timestamp with time zone,
  ltz timestamp with local time zone, ym interval year to month, ds interval day to second, c clob, b blob, r raw(4), l long);

CREATE PROCEDURE regress_login_check(what varchar2) IS
  t regress_login%ROWTYPE;
  u regress_login%ROWTYPE;
  s varchar2(100);
  ok boolean;
  n number;
BEGIN
  DELETE FROM regress_login;
  INSERT INTO regress_login VALUES (1, 1234.5, 42, 1.5, 2.5, 'text', 'abc', 'n-text',
    to_date('2026-03-01', 'YYYY-MM-DD'), to_timestamp('2026-03-01 00:11:12.123456', 'YYYY-MM-DD HH24:MI:SS.FF'),
    to_timestamp('2026-03-01 12:11:12.123', 'YYYY-MM-DD HH24:MI:SS.FF'),
    to_timestamp_tz('2026-03-01 23:11:12.5 +05:30', 'YYYY-MM-DD HH24:MI:SS.FF TZH:TZM'),
    to_timestamp('2026-03-01 11:59:59', 'YYYY-MM-DD HH24:MI:SS'),
    INTERVAL '1-2' YEAR TO MONTH, INTERVAL '3 04:05:06.7' DAY TO SECOND, 'clob', hextoraw('0102'), hextoraw('0304'), 'long');
  SELECT * INTO t FROM regress_login WHERE id = 1;
  -- write and read: implicit conversions, TO_CHAR without a format, ||
  u.d := to_char(t.d);      u.ts := to_char(t.ts);     u.ts3 := t.ts3 || '';
  u.tz := to_char(t.tz);    u.ltz := to_char(t.ltz);
  ok := u.d = t.d AND u.ts = t.ts AND u.ts3 = t.ts3 AND u.tz = t.tz AND u.ltz = t.ltz;
  s := t.d;   u.d := s;     s := t.ts;  u.ts := s;     s := t.tz;  u.tz := s;     s := t.ltz;  u.ltz := s;
  ok := ok AND u.d = t.d AND u.ts = t.ts AND u.tz = t.tz AND u.ltz = t.ltz;
  ok := ok AND to_date(to_char(t.d)) = t.d AND to_timestamp(to_char(t.ts)) = t.ts AND to_timestamp_tz(to_char(t.tz)) = t.tz;
  -- comparisons with strings
  EXECUTE IMMEDIATE 'SELECT count(*) FROM regress_login WHERE d = ''' || t.d || ''' AND ts = ''' || t.ts
    || ''' AND ts3 = ''' || t.ts3 || ''' AND tz = ''' || t.tz || ''' AND ltz = ''' || t.ltz || '''' INTO n;
  ok := ok AND n = 1;
  -- the current time
  ok := ok AND to_timestamp_tz(to_char(SYSTIMESTAMP)) BETWEEN SYSTIMESTAMP - 1 AND SYSTIMESTAMP + 1
    AND to_timestamp_tz(to_char(CURRENT_TIMESTAMP)) BETWEEN CURRENT_TIMESTAMP - 1 AND CURRENT_TIMESTAMP + 1
    AND to_timestamp(to_char(LOCALTIMESTAMP)) BETWEEN LOCALTIMESTAMP - 1 AND LOCALTIMESTAMP + 1;
  RAISE INFO '%: %', what, CASE WHEN ok THEN 'ok' ELSE 'DIFFERENT' END;
END;
/

-- OCI, as SQL*Plus and others that use it
ALTER SESSION SET NLS_LANGUAGE= 'AMERICAN' NLS_TERRITORY= 'AMERICA' NLS_CURRENCY= '$' NLS_ISO_CURRENCY= 'AMERICA' NLS_NUMERIC_CHARACTERS= '.,' NLS_CALENDAR= 'GREGORIAN' NLS_DATE_FORMAT= 'DD-MON-RR' NLS_DATE_LANGUAGE= 'AMERICAN' NLS_SORT= 'BINARY' TIME_ZONE= '+00:00' NLS_COMP= 'BINARY' NLS_DUAL_CURRENCY= '$' NLS_TIME_FORMAT= 'HH.MI.SSXFF AM' NLS_TIMESTAMP_FORMAT= 'DD-MON-RR HH.MI.SSXFF AM' NLS_TIME_TZ_FORMAT= 'HH.MI.SSXFF AM TZR' NLS_TIMESTAMP_TZ_FORMAT= 'DD-MON-RR HH.MI.SSXFF AM TZR';
CALL regress_login_check('OCI');
\x on
SELECT * FROM regress_login;
\x off
SELECT SYSTIMESTAMP IS NOT NULL AS a, CURRENT_TIMESTAMP IS NOT NULL AS b FROM dual;
-- COPY, in both directions
COPY regress_login (id, d, ts, ts3, tz, ltz) TO STDOUT;
COPY regress_login (id, d, ts, ts3, tz, ltz) FROM STDIN;
2	01-MAR-26	01-MAR-26 12.11.12.123456 AM	01-MAR-26 12.11.12.123000 PM	01-MAR-26 05.41.12.500000 PM +00:00	01-MAR-26 11.59.59 AM
\.
SELECT count(*) FROM regress_login a, regress_login b
  WHERE a.id = 1 AND b.id = 2 AND a.d = b.d AND a.ts = b.ts AND a.ts3 = b.ts3 AND a.tz = b.tz AND a.ltz = b.ltz;
RESET ALL;
SET client_min_messages = error;

-- JDBC
ALTER SESSION SET TIME_ZONE='Europe/Berlin' NLS_LANGUAGE='AMERICAN'  NLS_TERRITORY='AMERICA';
CALL regress_login_check('JDBC');
SELECT d, ts, ts3, tz, ltz FROM regress_login;
RESET ALL;
SET client_min_messages = error;

-- ODP.NET
ALTER SESSION SET  NLS_LANGUAGE='AMERICAN'  NLS_TERRITORY='AMERICA'  TIME_ZONE='Etc/UTC';
CALL regress_login_check('ODP.NET');
RESET ALL;
SET client_min_messages = error;

-- python-oracledb without OCI
ALTER SESSION SET TIME_ZONE='+00:00';
CALL regress_login_check('python-oracledb');
RESET ALL;
SET client_min_messages = error;

-- all territories, also those without formats of their own
DECLARE
  TYPE names IS TABLE OF varchar2(30);
  territories names := names('AMERICA', 'CHINA', 'GERMANY', 'FRANCE', 'UNITED KINGDOM', 'JAPAN');
BEGIN
  FOR i IN 1 .. territories.COUNT LOOP
    EXECUTE IMMEDIATE 'ALTER SESSION SET NLS_TERRITORY = ''' || territories(i) || ''' TIME_ZONE = ''-03:30''';
    regress_login_check(territories(i));
  END LOOP;
END;
/
RESET ALL;
DROP PROCEDURE regress_login_check(varchar2);
DROP TABLE regress_login;

-- the format elements X, TZR and TZD, and fractions of a second
ALTER SESSION SET TIME_ZONE = '+02:00';
SELECT to_char(to_timestamp('2026-03-01 10:11:12.123456', 'YYYY-MM-DD HH24:MI:SS.FF'), f) AS result, f
  FROM (VALUES ('HH24:MI:SSXFF'), ('HH24:MI:SSxff'), ('SSXFF1'), ('SSXFF2'), ('SSXFF3'), ('SSXFF4'), ('SSXFF5'),
    ('SSXFF6'), ('SSXFF7'), ('SSXFF8'), ('SSXFF9'), ('SSxFf')) AS t(f);
SELECT to_char(to_timestamp_tz('2026-03-01 10:11:12 -08:00', 'YYYY-MM-DD HH24:MI:SS TZR'), 'DD HH24:MI TZR|TZD|tzr') AS result FROM dual;
ALTER SESSION SET TIME_ZONE = 'America/Los_Angeles';
SELECT to_char(to_timestamp_tz('2026-07-01 10:11:12 Europe/Berlin', 'YYYY-MM-DD HH24:MI:SS TZR'), 'DD HH24:MI TZR TZD') AS summer,
  to_char(to_timestamp_tz('2026-01-01 10:11:12 europe/berlin', 'YYYY-MM-DD HH24:MI:SS TZR'), 'DD HH24:MI TZR TZD') AS winter FROM dual;
ALTER SESSION SET TIME_ZONE = '+00:00';
-- the fraction can be missing, with its decimal character
SELECT to_timestamp('01-MAR-26 11.00.00 AM', 'DD-MON-RR HH.MI.SSXFF AM') AS a, to_timestamp('01-MAR-26 11.00.00.5 PM', 'DD-MON-RR HH.MI.SSXFF AM') AS b,
  to_timestamp('01-MAR-26', 'DD-MON-RR HH.MI.SSXFF AM') AS c, to_timestamp_tz('01-MAR-26 11.00.00 PM +01:00', 'DD-MON-RR HH.MI.SSXFF AM TZR') AS d FROM dual;
SELECT to_timestamp('10:11:12,5', 'HH24:MI:SSXFF') FROM dual;
SELECT to_timestamp('10:11:12:5', 'HH24:MI:SSXFF') FROM dual;
SELECT to_char(to_timestamp('10:11:12.', 'HH24:MI:SSXFF'), 'HH24:MI:SSXFF') AS r FROM dual;
SELECT to_timestamp('10:11:12 5', 'FXHH24:MI:SSXFF') FROM dual;
SELECT to_timestamp_tz('10:11:12 Mars/Base', 'HH24:MI:SS TZR') FROM dual;
SELECT to_timestamp_tz('10:11:12 foo5', 'HH24:MI:SS TZR') FROM dual;
SELECT to_timestamp_tz('10:11:12 +123', 'HH24:MI:SS TZR') FROM dual;
SELECT to_timestamp_tz('10:11:12 +25:00', 'HH24:MI:SS TZR') FROM dual;
SELECT to_timestamp_tz('10:11:12 PST', 'HH24:MI:SS TZD') FROM dual;

-- a format with an unknown element is an error at once
ALTER SESSION SET NLS_DATE_FORMAT = 'DD.MM.YYYY KK';
ALTER SESSION SET NLS_TIMESTAMP_FORMAT = 'DD.MM.YYYY HH24:MI:SSNFF';
ALTER SESSION SET NLS_TIMESTAMP_TZ_FORMAT = 'DD.MM.YYYY HH24:MI:SSXFF ZZZ' NLS_DATE_FORMAT = 'DD.MM.YYYY';
SHOW nls_date_format;
ALTER SESSION SET NLS_DATE_FORMAT = 'DD.MM.YYYY "at" HH24:MI';
SELECT to_date('01.03.2026 at 10:11') AS d FROM dual;
RESET ALL;

-- in PostgreSQL mode they are ordinary text
SET ivorysql.compatible_mode = pg;
SELECT pg_catalog.to_char('2026-03-01 10:11:12'::pg_catalog.timestamp, 'SSXFF3 x');
SET ivorysql.compatible_mode = oracle;
SELECT to_char(to_timestamp('10:11:12.5', 'HH24:MI:SS.FF'), 'SSxFF3 x') FROM dual;
