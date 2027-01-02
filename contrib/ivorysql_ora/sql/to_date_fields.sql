--
-- Fields of TO_DATE that say the same thing twice must agree
--
ALTER SESSION SET NLS_DATE_FORMAT = 'SYYYY-MM-DD HH24:MI:SS';

-- the Julian day is the whole date
SELECT to_date('2461043', 'J') AS d FROM dual;
SELECT to_date('2461043 2026 01 02 Friday', 'J YYYY MM DD Day') AS d FROM dual;
SELECT to_date('2461043 26 JAN 6', 'J RR MON D') AS d FROM dual;
SELECT to_date('1 BC 1721060', 'YYYY BC J') AS d FROM dual;
SELECT to_date('2461043 2025', 'J YYYY') AS d FROM dual;
-- the day of the year can't be there as well, even if it fits
SELECT to_date('2461043 002', 'J DDD') AS d FROM dual;
SELECT to_date('002 2026 2461043', 'DDD YYYY J') AS d FROM dual;
SELECT to_date('2461043 07', 'J MM') AS d FROM dual;
SELECT to_date('2461043 July', 'J Month') AS d FROM dual;
SELECT to_date('2461043 03', 'J DD') AS d FROM dual;
SELECT to_date('2461043 Mon', 'J DY') AS d FROM dual;
SELECT to_date('2 BC 1721060', 'YYYY BC J') AS d FROM dual;
SELECT to_date('0', 'J') AS d FROM dual;
SELECT to_date('5373484', 'J') AS d FROM dual;
SELECT to_date('5373485', 'J') AS d FROM dual;

-- the day of the year
SELECT to_date('2024 060', 'YYYY DDD') AS d, to_date('2026 060', 'YYYY DDD') AS d2 FROM dual;
SELECT to_date('29 02 2024 060', 'DD MM YYYY DDD') AS d, to_date('060 2024 29', 'DDD YYYY DD') AS d2, to_date('02 060 2024', 'MM DDD YYYY') AS d3 FROM dual;
SELECT to_date('2026 002 03', 'YYYY DDD MM') AS d FROM dual;
SELECT to_date('2026 002 03', 'YYYY DDD DD') AS d FROM dual;
SELECT to_date('2026 01 15 050', 'YYYY MM DD DDD') AS d FROM dual;
SELECT to_date('2025 03 15 366', 'YYYY MM DD DDD') AS d FROM dual;

-- the day of the week
SELECT to_date('Friday 02 January 2026', 'Day DD Month YYYY') AS d, to_date('02.01.2026 fri', 'DD.MM.YYYY DY') AS d2 FROM dual;
SELECT to_date('Monday 02 January 2026', 'Day DD Month YYYY') AS d FROM dual;
SELECT to_date('02.01.2026 sat', 'DD.MM.YYYY DY') AS d FROM dual;
SELECT to_date('Monday 30 February 2026', 'Day DD Month YYYY') AS d FROM dual;
SELECT to_date('8 2026', 'D YYYY') AS d FROM dual;
-- its number depends on the territory
ALTER SESSION SET NLS_TERRITORY = GERMANY NLS_DATE_FORMAT = 'SYYYY-MM-DD HH24:MI:SS';
SELECT to_date('5 02.01.2026', 'D DD.MM.YYYY') AS d FROM dual;
SELECT to_date('6 02.01.2026', 'D DD.MM.YYYY') AS d FROM dual;
ALTER SESSION SET NLS_TERRITORY = AMERICA NLS_DATE_FORMAT = 'SYYYY-MM-DD HH24:MI:SS';
-- alone it must be that of the first day of the month
SELECT to_date(to_char(trunc(SYSDATE, 'MM'), 'Day'), 'Day') = trunc(SYSDATE, 'MM') AS ok FROM dual;
SELECT to_date(to_char(trunc(SYSDATE, 'MM') + 1, 'Day'), 'Day') AS d FROM dual;

-- the seconds of the day are the whole time
SELECT to_char(to_date('46861 13 01 01', 'SSSSS HH24 MI SS'), 'HH24:MI:SS') AS t, to_char(to_date('46861 01 01 01 PM', 'SSSSS HH MI SS PM'), 'HH24:MI:SS') AS t2,
  to_char(to_date('0 12 am', 'SSSSS HH AM'), 'HH24:MI:SS') AS t3, to_char(to_date('46861 pm', 'SSSSS PM'), 'HH24:MI:SS') AS t4 FROM dual;
SELECT to_date('3661 0', 'SSSSS HH24') AS d FROM dual;
SELECT to_date('0 05', 'SSSSS HH24') AS d FROM dual;
SELECT to_date('3661 01 PM', 'SSSSS HH PM') AS d FROM dual;
SELECT to_date('3661 PM', 'SSSSS PM') AS d FROM dual;
SELECT to_date('3661 05', 'SSSSS MI') AS d FROM dual;
SELECT to_date('3661 02', 'SSSSS SS') AS d FROM dual;
SELECT to_date('86400', 'SSSSS') AS d FROM dual;

-- the same in the other functions, in strings that are converted, and in PL/iSQL
SELECT to_timestamp('Monday 02.01.2026', 'Day DD.MM.YYYY') AS t FROM dual;
SELECT to_timestamp_tz('2461043 07 +01:00', 'J MM TZH:TZM') AS t FROM dual;
ALTER SESSION SET NLS_DATE_FORMAT = 'DY DD.MM.YYYY';
CREATE TABLE date_fields (d date);
INSERT INTO date_fields VALUES ('FRI 02.01.2026');
INSERT INTO date_fields VALUES ('MON 02.01.2026');
SELECT d FROM date_fields;
DROP TABLE date_fields;
DECLARE
  d date;
BEGIN
  d := to_date('MON 02.01.2026');
EXCEPTION
  WHEN OTHERS THEN
    RAISE INFO '% %', sqlcode, sqlerrm;
END;
/

-- PostgreSQL mode isn't as strict
SET ivorysql.compatible_mode = pg;
SELECT to_date('Monday 02 January 2026', 'Day DD Month YYYY') AS d, to_timestamp('2461043 07', 'J MM')::timestamp AS t, to_timestamp('3661 05', 'SSSSS HH24')::timestamp AS t2;
RESET ivorysql.compatible_mode;
