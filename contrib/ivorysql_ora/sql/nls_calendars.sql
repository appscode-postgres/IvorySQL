--
-- NLS_CALENDAR
--
SET ivorysql.datetime_ignore_nls_mask = 0;

CREATE TABLE cal_days (id number, d date);
INSERT INTO cal_days VALUES (1, DATE '2026-01-02');
INSERT INTO cal_days VALUES (2, DATE '2024-03-20');
INSERT INTO cal_days VALUES (3, DATE '2023-09-11');
INSERT INTO cal_days VALUES (4, DATE '2019-04-30');
INSERT INTO cal_days VALUES (5, DATE '2019-05-01');

-- each calendar with its own format
ALTER SESSION SET NLS_CALENDAR = 'Thai Buddha';
SELECT value FROM nls_session_parameters WHERE parameter IN ('NLS_CALENDAR', 'NLS_DATE_FORMAT') ORDER BY parameter COLLATE "C";
SELECT id, to_char(d) AS day FROM cal_days ORDER BY id;
ALTER SESSION SET NLS_CALENDAR = 'ROC Official';
SELECT id, to_char(d) AS day, to_char(d, 'YYY/MM/DD') AS day3 FROM cal_days ORDER BY id;
ALTER SESSION SET NLS_CALENDAR = 'Japanese Imperial';
SELECT id, to_char(d) AS day, to_char(d, 'E YY.MM.DD') AS short FROM cal_days ORDER BY id;
ALTER SESSION SET NLS_CALENDAR = 'Persian';
SELECT id, to_char(d) AS day, to_char(d, 'YYYY/MM/DD') AS day2 FROM cal_days ORDER BY id;
ALTER SESSION SET NLS_CALENDAR = 'Arabic Hijrah';
SELECT id, to_char(d) AS day, to_char(d, 'YYYY/MM/DD') AS day2 FROM cal_days ORDER BY id;
ALTER SESSION SET NLS_CALENDAR = 'English Hijrah';
SELECT id, to_char(d) AS day, to_char(d, 'fmDD MON YYYY') AS day2 FROM cal_days ORDER BY id;
ALTER SESSION SET NLS_CALENDAR = 'Ethiopian';
SELECT id, to_char(d) AS day, to_char(d, 'YYYY/MM/DD') AS day2 FROM cal_days ORDER BY id;
SELECT sys_context('userenv', 'nls_calendar') FROM dual;
ALTER SESSION SET NLS_CALENDAR = gregorian;
SELECT value FROM nls_session_parameters WHERE parameter IN ('NLS_CALENDAR', 'NLS_DATE_FORMAT') ORDER BY parameter COLLATE "C";

-- other settings in the same command win
ALTER SESSION SET NLS_DATE_FORMAT = 'YYYY-MM-DD' NLS_CALENDAR = 'Persian' NLS_TERRITORY = IRAN;
SELECT d, d || '' AS s FROM cal_days WHERE id = 1;
ALTER SESSION SET NLS_TERRITORY = AMERICA NLS_CALENDAR = 'GREGORIAN' NLS_DATE_FORMAT = 'YYYY-MM-DD';

-- as an argument
SELECT to_char(d, 'DD Month YYYY HH24:MI', 'NLS_CALENDAR = ''english hijrah''') FROM cal_days WHERE id = 1;
SELECT to_char(d, 'fmDay, DD Month EE YYYY', 'NLS_CALENDAR=''Thai Buddha'' NLS_DATE_LANGUAGE=THAI') FROM cal_days WHERE id = 1;
SELECT to_date('24 Ramadan 1422', 'DD Month YYYY', 'NLS_CALENDAR = ''English Hijrah''') AS d FROM dual;
SELECT to_date('S 64-01-07', 'E YY-MM-DD', 'NLS_CALENDAR = ''Japanese Imperial''') AS d FROM dual;
SELECT to_timestamp('1404-10-12 13:14:15.16', 'YYYY-MM-DD HH24:MI:SS.FF', 'NLS_CALENDAR = Persian') AS t FROM dual;
SELECT to_char(to_timestamp('2026-01-02 13:14:15.16', 'YYYY-MM-DD HH24:MI:SS.FF'), 'YYYY-MM-DD HH24:MI:SS.FF2', 'NLS_CALENDAR = Ethiopian') FROM dual;

-- names of months that begin in the same way
SELECT to_date('05 SHAW 1447', 'DD MON YYYY', 'NLS_CALENDAR = ''English Hijrah''') AS shawwal,
  to_date('05 sha 1447', 'DD MON YYYY', 'NLS_CALENDAR = ''English Hijrah''') AS shaban,
  to_date('05 Rabi II 1447', 'DD MON YYYY', 'NLS_CALENDAR = ''English Hijrah''') AS rabi2,
  to_date('05 rabi i 1447', 'DD Month YYYY', 'NLS_CALENDAR = ''English Hijrah''') AS rabi1 FROM dual;

-- two and three digits of a year mean the current century of the calendar
SELECT to_date('69-03-04', 'YY-MM-DD', 'NLS_CALENDAR = ''Thai Buddha''') AS thai,
  to_date('115-03-04', 'YYY-MM-DD', 'NLS_CALENDAR = ''ROC Official''') AS roc,
  to_date('15-03-04', 'YY-MM-DD', 'NLS_CALENDAR = ''ROC Official''') AS roc2,
  to_date('47-03-04', 'RR-MM-DD', 'NLS_CALENDAR = ''Arabic Hijrah''') AS hijrah FROM dual;

-- the day of the week, the Julian day and the time are the same everywhere
SELECT to_char(d, 'fmDay DY D J HH AM') AS greg, to_char(d, 'fmDay DY D J HH AM', 'NLS_CALENDAR = Ethiopian') AS eth,
  to_date(to_char(d, 'J', 'NLS_CALENDAR = Persian'), 'J', 'NLS_CALENDAR = Persian') AS julian FROM cal_days WHERE id = 1;
SELECT to_date('2461043 13 07 1447', 'J DD MM YYYY', 'NLS_CALENDAR = ''Arabic Hijrah''') AS julian FROM dual;
-- summer time depends on the Gregorian date
SELECT to_char(to_timestamp_tz('1447-07-13 12:00 Europe/Berlin', 'YYYY-MM-DD HH24:MI TZR', 'NLS_CALENDAR = ''Arabic Hijrah''') AT TIME ZONE 'UTC', 'YYYY-MM-DD HH24:MI') AS winter,
  to_char(to_timestamp_tz('1448-02-02 12:00 Europe/Berlin', 'YYYY-MM-DD HH24:MI TZR', 'NLS_CALENDAR = ''Arabic Hijrah''') AT TIME ZONE 'UTC', 'YYYY-MM-DD HH24:MI') AS summer FROM dual;
-- a year without an era is one of the present one
SELECT to_date('08-05-01', 'YY-MM-DD', 'NLS_CALENDAR = ''Japanese Imperial''') AS d,
  to_date('0045-05-01', 'YYYY-MM-DD', 'NLS_CALENDAR = ''Japanese Imperial''') AS future FROM dual;
-- Weeks of the year, centuries and the like are Gregorian, while quarters, weeks
-- of the month and Roman months belong to the calendar.
CREATE FUNCTION cal_elements(d date, calendar varchar2) RETURN varchar2 AS
  nls varchar2(100) := 'NLS_CALENDAR = ''' || calendar || '''';
BEGIN
  RETURN to_char(d, 'AD CC IW WW DDD D J', nls) || ' / ' || to_char(d, 'YYYY-MM-DD Q W RM', nls);
END;
/
SELECT id, cal_elements(d, 'GREGORIAN') AS greg, cal_elements(d, 'Arabic Hijrah') AS hijrah FROM cal_days WHERE id < 5 ORDER BY id;
SELECT id, cal_elements(d, 'Persian') AS persian, cal_elements(d, 'ROC Official') AS roc FROM cal_days WHERE id < 5 ORDER BY id;
SELECT cal_elements(DATE '-0099-06-07', 'GREGORIAN') AS greg, cal_elements(DATE '-0099-06-07', 'Thai Buddha') AS thai FROM dual;
DROP FUNCTION cal_elements(date, varchar2);
SELECT to_char(DATE '2027-01-01', 'YYYY IYYY IYY IY I IW', 'NLS_CALENDAR = ''Thai Buddha''') AS thai,
  to_char(DATE '2027-01-01', 'YYYY IYYY fmIYYY IW', 'NLS_CALENDAR = ''ROC Official''') AS roc,
  to_char(DATE '2027-01-01', 'YYYY IYYY IYY IY I IW') AS greg FROM dual;
SELECT to_char(DATE '2026-02-03', 'DS, DL', 'NLS_CALENDAR = ''Japanese Imperial''') AS japan,
  to_char(DATE '2026-02-03', 'DS, DL', 'NLS_CALENDAR = ''ROC Official''') AS roc FROM dual;
-- and functions stay Gregorian
ALTER SESSION SET NLS_CALENDAR = 'English Hijrah';
SELECT to_char(trunc(d, 'MM'), 'DD Mon YYYY', 'NLS_CALENDAR = Gregorian') AS month, extract(year FROM d) AS y FROM cal_days WHERE id = 1;
SELECT to_char(d, 'DS') AS ds, to_char(d, 'DL') AS dl FROM cal_days WHERE id = 1;

-- Dates of the client, in the session and in PL/iSQL
SELECT d FROM cal_days WHERE id = 1;
INSERT INTO cal_days VALUES (6, '01 Muharram 1448');
DECLARE
  s varchar2(50);
  x date := '02 Safar 1448';
BEGIN
  s := x;
  RAISE INFO '% %', s, to_char(x, 'DD.MM.YYYY', 'NLS_CALENDAR = GREGORIAN');
END;
/
COPY cal_days TO stdout;
COPY cal_days FROM stdin;
7	15 Shaban 1447
\.
ALTER SESSION SET NLS_CALENDAR = GREGORIAN NLS_DATE_FORMAT = 'YYYY-MM-DD';
SELECT * FROM cal_days WHERE id > 5 ORDER BY id;

-- a query whose plan is kept follows the setting
CREATE FUNCTION cal_plan RETURN varchar2 AS
  s varchar2(100);
BEGIN
  SELECT to_char(d, 'YYYY') || ' ' || to_char(DATE '2025-06-07', 'YYYY') INTO s FROM cal_days WHERE id = 1;
  RETURN s;
END;
/
SELECT cal_plan() FROM dual;
ALTER SESSION SET NLS_CALENDAR = 'Thai Buddha';
SELECT cal_plan() FROM dual;
DROP FUNCTION cal_plan();
-- indexes and generated columns don't
CREATE TABLE cal_gen (d date, y varchar2(10) GENERATED ALWAYS AS (to_char(d, 'YYYY')) STORED);
INSERT INTO cal_gen (d) VALUES (DATE '2026-01-02');
SELECT to_char(d, 'YYYY') AS q, y FROM cal_gen;
-- nor do views depend on the calendar that they are made with
CREATE VIEW cal_view AS SELECT to_char(d, 'YYYY') AS y FROM cal_days WHERE id = 1 AND d > '01 january พุทธศักราช 2560';
SELECT y FROM cal_view;
ALTER SESSION SET NLS_CALENDAR = GREGORIAN;
SELECT y FROM cal_view;
DROP VIEW cal_view;

-- Every day of some years there and back, and the next day is the next one.
CREATE FUNCTION cal_check(calendar varchar2, format varchar2, first date, n number) RETURN varchar2 AS
  nls varchar2(100) := 'NLS_CALENDAR = ''' || calendar || '''';
  s varchar2(200);
  wrong number := 0;
  last_ymd varchar2(20) := '0';
  ymd varchar2(20);
  months number := 0;
BEGIN
  FOR i IN 0 .. n LOOP
    s := to_char(first + i, format, nls);
    IF to_date(s, format, nls) <> first + i THEN wrong := wrong + 1; END IF;
    ymd := to_char(first + i, 'YYYYMMDD', nls);
    IF substr(ymd, 7) = '01' THEN months := months + 1;
    ELSIF i > 0 AND to_number(ymd) <> to_number(last_ymd) + 1 THEN wrong := wrong + 1;
    END IF;
    last_ymd := ymd;
  END LOOP;
  RETURN wrong || ' wrong, ' || months || ' months, ' || s;
END;
/
SELECT cal_check('GREGORIAN', 'DD Month YYYY', DATE '1999-01-01', 1500) FROM dual;
SELECT cal_check('Thai Buddha', 'DD MONTH EE YYYY', DATE '1999-01-01', 1500) FROM dual;
SELECT cal_check('ROC Official', 'E YYY-MM-DD', DATE '1912-01-01', 1500) FROM dual;
SELECT cal_check('Persian', 'DD Month YYYY', DATE '2020-01-01', 3000) FROM dual;
SELECT cal_check('Arabic Hijrah', 'DD MON YYYY', DATE '2020-01-01', 11000) FROM dual;
SELECT cal_check('English Hijrah', 'DD mon YYYY', DATE '2020-01-01', 11000) FROM dual;
SELECT cal_check('Ethiopian', 'Month DD YYYY', DATE '2020-01-01', 3000) FROM dual;
-- the first days of Japan's eras
SELECT to_char(d - 1, 'E YY-MM-DD', 'NLS_CALENDAR = ''Japanese Imperial''') AS before, to_char(d, 'E YY-MM-DD', 'NLS_CALENDAR = ''Japanese Imperial''') AS first
FROM (SELECT DATE '1912-07-30' AS d FROM dual UNION ALL SELECT DATE '1926-12-25' FROM dual UNION ALL
  SELECT DATE '1989-01-08' FROM dual UNION ALL SELECT DATE '2019-05-01' FROM dual) e ORDER BY e.d;
-- the first day of Persian years with the days that are published
SELECT to_date(y || '-01-01', 'YYYY-MM-DD', 'NLS_CALENDAR = Persian') AS d
FROM (SELECT 1399 AS y FROM dual UNION ALL SELECT 1400 FROM dual UNION ALL SELECT 1403 FROM dual UNION ALL SELECT 1404 FROM dual) ORDER BY 1;

-- errors
ALTER SESSION SET NLS_CALENDAR = 'Mayan';
SET nls_calendar = 'Mayan';
SELECT to_char(DATE '2026-01-02', 'YYYY', 'NLS_CALENDAR = Mayan') FROM dual;
SELECT to_char(DATE '1911-12-31', 'YYYY', 'NLS_CALENDAR = ''ROC Official''') FROM dual;
SELECT to_char(DATE '1868-10-22', 'E YY', 'NLS_CALENDAR = ''Japanese Imperial''') FROM dual;
SELECT to_char(DATE '1899-03-20', 'YYYY', 'NLS_CALENDAR = Persian') FROM dual;
SELECT to_char(DATE '1899-03-21', 'YYYY', 'NLS_CALENDAR = Persian') FROM dual;
SELECT to_char(DATE '2120-03-20', 'YYYY', 'NLS_CALENDAR = Persian') FROM dual;
SELECT to_char(DATE '2120-03-21', 'YYYY', 'NLS_CALENDAR = Persian') FROM dual;
SELECT to_date('1499-01-01', 'YYYY-MM-DD', 'NLS_CALENDAR = Persian') FROM dual;
SELECT to_date('1404-12-30', 'YYYY-MM-DD', 'NLS_CALENDAR = Persian') FROM dual;
SELECT to_date('1404-13-01', 'YYYY-MM-DD', 'NLS_CALENDAR = Persian') FROM dual;
SELECT to_date('2018-13-06', 'YYYY-MM-DD', 'NLS_CALENDAR = Ethiopian') FROM dual;
SELECT to_date('2461043 1446', 'J YYYY', 'NLS_CALENDAR = ''Arabic Hijrah''') FROM dual;
SELECT to_date('2461043 01', 'J MM', 'NLS_CALENDAR = ''Arabic Hijrah''') FROM dual;
SELECT to_date('2461043 02', 'J DD', 'NLS_CALENDAR = ''Arabic Hijrah''') FROM dual;
SELECT to_date('H 31-05-01', 'E YY-MM-DD', 'NLS_CALENDAR = ''Japanese Imperial''') FROM dual;
SELECT to_date('H 05-01', 'E MM-DD', 'NLS_CALENDAR = ''Japanese Imperial''') FROM dual;
SELECT to_date('01-04-30', 'YY-MM-DD', 'NLS_CALENDAR = ''Japanese Imperial''') FROM dual;
SELECT to_date('X 08-05-01', 'E YY-MM-DD', 'NLS_CALENDAR = ''Japanese Imperial''') FROM dual;
SELECT to_char(DATE '2026-01-02', 'EE YYYY') FROM dual;
SELECT to_char(DATE '2026-01-02', 'E YYYY', 'NLS_CALENDAR = Persian') FROM dual;
SELECT to_char(DATE '2026-01-02', 'IYYY', 'NLS_CALENDAR = Persian') FROM dual;
SELECT to_char(DATE '2026-01-02', 'IDDD', 'NLS_CALENDAR = ''Thai Buddha''') FROM dual;
SELECT to_char(DATE '2023-09-11', 'Q', 'NLS_CALENDAR = Ethiopian') FROM dual;
SELECT to_char(DATE '2023-09-11', 'RM', 'NLS_CALENDAR = Ethiopian') FROM dual;
SELECT to_date('2569 1', 'YYYY Q', 'NLS_CALENDAR = ''Thai Buddha''') FROM dual;
SELECT to_date('033 1404', 'DDD YYYY', 'NLS_CALENDAR = Persian') FROM dual;
SELECT to_date('1404 AD', 'YYYY AD', 'NLS_CALENDAR = Persian') FROM dual;

DROP FUNCTION cal_check(varchar2, varchar2, date, number);
DROP TABLE cal_gen;
DROP TABLE cal_days;
