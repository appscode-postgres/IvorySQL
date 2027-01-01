--
-- NLS_LANGUAGE and NLS_TERRITORY: all languages and territories
--

-- Each month and day must be read back as it was written, in all three cases
-- and in both lengths.  Shows only what fails.
DECLARE
  TYPE formats IS TABLE OF varchar2(40);
  months formats := formats('DD MONTH YYYY', 'DD Month YYYY', 'DD month YYYY', 'DD MON YYYY', 'DD Mon YYYY', 'DD mon YYYY',
    'DDMONYYYY', 'YYYYMONTHDD', 'fmMONTH DD, YYYY', 'DD-MON-RR');
  days formats := formats('DAY DD.MM.YYYY', 'Day DD.MM.YYYY', 'day DD.MM.YYYY', 'DY DD.MM.YYYY', 'Dy DD.MM.YYYY', 'fmdy, DD.MM.YYYY');
  others formats := formats('DD.MM.YYYY HH:MI AM', 'DD.MM.YYYY pm HH:MI', 'YYYY AD MM DD HH24:MI', 'YYYY bc MM DD HH24:MI');
  d date;
  s varchar2(200);
  n number := 0;
  languages number := 0;

  PROCEDURE check_format(language varchar2, d date, f varchar2) IS
    s varchar2(200);
    r date;
  BEGIN
    s := to_char(d, f);
    r := to_date(s, f);
    n := n + 1;
    IF r <> d OR r IS NULL THEN
      RAISE INFO '% %: % is read as %', language, f, s, to_char(r, 'YYYY-MM-DD HH24:MI');
    END IF;
  EXCEPTION WHEN OTHERS THEN
    RAISE INFO '% %: % %', language, f, s, SQLERRM;
  END;
BEGIN
  FOR l IN (SELECT value FROM v$nls_valid_values WHERE parameter = 'LANGUAGE' ORDER BY value COLLATE "C") LOOP
    EXECUTE IMMEDIATE 'ALTER SESSION SET NLS_LANGUAGE = ''' || l.value || '''';
    languages := languages + 1;
    FOR i IN 0 .. 11 LOOP
      d := add_months(to_date('2026-01-07', 'YYYY-MM-DD'), i);
      FOR j IN 1 .. months.COUNT LOOP check_format(l.value, d, months(j)); END LOOP;
    END LOOP;
    FOR i IN 1 .. 7 LOOP
      d := to_date('2026-03-01', 'YYYY-MM-DD') + i;
      FOR j IN 1 .. days.COUNT LOOP check_format(l.value, d, days(j)); END LOOP;
      -- the next day with this name is a week later
      IF next_day(d, to_char(d, 'fmDay')) <> d + 7 OR next_day(d, to_char(d, 'fmDY')) <> d + 7 THEN
        RAISE INFO '%: wrong day after %', l.value, to_char(d, 'Day');
      END IF;
    END LOOP;
    FOR j IN 1 .. others.COUNT LOOP
      check_format(l.value, to_date('2026-03-01 00:30', 'YYYY-MM-DD HH24:MI'), others(j));
      check_format(l.value, to_date('2026-03-01 13:30', 'YYYY-MM-DD HH24:MI'), others(j));
    END LOOP;
    check_format(l.value, to_date('-0044-03-15 12:00', 'SYYYY-MM-DD HH24:MI'), 'YYYY AD MM DD HH24:MI');
    -- all names of a kind have the same width
    SELECT count(DISTINCT length(to_char(to_date(level, 'MM'), 'Month'))) + count(DISTINCT length(to_char(to_date(level, 'MM'), 'mon')))
      INTO s FROM dual CONNECT BY level <= 12;
    IF s <> 2 THEN RAISE INFO '%: names have different widths', l.value; END IF;
  END LOOP;
  RAISE INFO '% languages, % conversions', languages, n;
END;
/

-- The same for the formats of the territories, with values converted by them
DECLARE
  d date := to_date('2026-08-09', 'YYYY-MM-DD');
  t timestamp := to_timestamp('2026-08-09 17:05:06.125', 'YYYY-MM-DD HH24:MI:SS.FF');
  s varchar2(300);
  x number;
  n number := 0;
BEGIN
  EXECUTE IMMEDIATE 'ALTER SESSION SET NLS_LANGUAGE = AMERICAN';
  FOR l IN (SELECT value FROM v$nls_valid_values WHERE parameter = 'TERRITORY' ORDER BY value COLLATE "C") LOOP
    EXECUTE IMMEDIATE 'ALTER SESSION SET NLS_TERRITORY = ''' || l.value || '''';
    n := n + 1;
    BEGIN
      s := d;
      IF to_date(s) <> d THEN RAISE INFO '%: % is another date', l.value, s; END IF;
      s := t;
      IF to_timestamp(s) <> t THEN RAISE INFO '%: % is another timestamp', l.value, s; END IF;
      s := 1234567.5;
      x := s;
      IF x <> 1234567.5 THEN RAISE INFO '%: % is another number', l.value, s; END IF;
      s := to_char(-1234567.5, 'FML9G999G999D00');
      IF to_number(s, 'L9G999G999D00') <> -1234567.5 THEN RAISE INFO '%: % is another amount', l.value, s; END IF;
      s := to_char(1234.5, 'FMC9G999D00');
      IF to_number(s, 'C9G999D00') <> 1234.5 THEN RAISE INFO '%: % is another amount', l.value, s; END IF;
      s := to_char(1234.5, 'FMU9G999D00');
      IF to_char(t, 'DS') IS NULL OR to_char(t, 'DL') IS NULL OR to_char(t, 'TS') IS NULL THEN RAISE INFO '%: no date', l.value; END IF;
      -- the first day of the week has number 1
      IF to_char(trunc(d, 'D'), 'D') <> 1 OR d - trunc(d, 'D') NOT BETWEEN 0 AND 6 THEN RAISE INFO '%: wrong week', l.value; END IF;
    EXCEPTION WHEN OTHERS THEN
      RAISE INFO '%: % %', l.value, s, SQLERRM;
    END;
  END LOOP;
  RAISE INFO '% territories', n;
END;
/
RESET ALL;

-- Some countries.  In the lines with a width, the names have blanks at the end.
CREATE PROCEDURE regress_country(language varchar2, territory varchar2) IS
  d date := to_date('2026-02-08 17:05:06', 'YYYY-MM-DD HH24:MI:SS');
BEGIN
  EXECUTE IMMEDIATE 'ALTER SESSION SET NLS_LANGUAGE = ''' || language || ''' NLS_TERRITORY = ''' || territory || '''';
  RAISE INFO '% % (%)', language, territory, sys_context('USERENV', 'LANG');
  RAISE INFO '  DS, DL, TS: % | % | %', to_char(d, 'DS'), to_char(d, 'DL'), to_char(d, 'TS');
  RAISE INFO '  Month, Day: [%] [%] [%] [%]', to_char(d, 'MONTH'), to_char(d, 'Month'), to_char(d, 'DAY'), to_char(d, 'day');
  RAISE INFO '  Mon, Dy, AM, BC: [%] [%] [%] [%]', to_char(d, 'Mon'), to_char(d, 'Dy'), to_char(d, 'PM'), to_char(d, 'AD');
  RAISE INFO '  Sunday is day % of the week, which begins on %', to_char(d, 'D'), to_char(trunc(d, 'D'), 'YYYY-MM-DD');
  RAISE INFO '  date %, timestamp %', d, CAST(d AS timestamp(0));
  RAISE INFO '  numbers: % | % | % | %', to_char(1234.5), to_char(-9876543.21, 'FML9G999G999D00'), to_char(9876543.21, 'FM9G999G999D00C'), to_char(1, 'FMU9');
END;
/
CALL regress_country('JAPANESE', 'JAPAN');
CALL regress_country('SIMPLIFIED CHINESE', 'CHINA');
CALL regress_country('RUSSIAN', 'RUSSIA');
CALL regress_country('GREEK', 'GREECE');
CALL regress_country('TURKISH', 'TURKIYE');
CALL regress_country('HEBREW', 'ISRAEL');
CALL regress_country('ARABIC', 'SAUDI ARABIA');
CALL regress_country('THAI', 'THAILAND');
CALL regress_country('BRAZILIAN PORTUGUESE', 'BRAZIL');
CALL regress_country('POLISH', 'POLAND');
CALL regress_country('VIETNAMESE', 'VIETNAM');
DROP PROCEDURE regress_country(varchar2, varchar2);

-- the two letters i of Turkish
ALTER SESSION SET NLS_LANGUAGE = TURKISH;
SELECT to_char(to_date('2026-04-05', 'YYYY-MM-DD'), 'fmMONTH Month month') AS april,
  to_char(to_date('2026-01-05', 'YYYY-MM-DD'), 'fmMONTH Month month') AS january FROM dual;
SELECT to_char(to_date('05 nisan 2026', 'DD MONTH YYYY'), 'YYYY-MM-DD') AS a, to_char(to_date('05 KASIM 2026', 'DD MONTH YYYY'), 'YYYY-MM-DD') AS b,
  to_char(to_date('05 kasım 2026', 'DD MONTH YYYY'), 'YYYY-MM-DD') AS c FROM dual;
SELECT to_date('05 kasim 2026', 'DD MONTH YYYY') FROM dual;
-- a name that is the beginning of another one
ALTER SESSION SET NLS_LANGUAGE = VIETNAMESE;
SELECT to_char(to_date('03 ' || to_char(add_months(to_date('2026-01-01', 'YYYY-MM-DD'), level - 1), 'fmmonth') || ' 2026', 'DD MONTH YYYY'), 'MM') AS month
  FROM dual CONNECT BY level <= 12;
-- as an argument, and obsolete names
SELECT to_char(to_date('2026-03-01', 'YYYY-MM-DD'), 'fmDay, DD Month', 'NLS_DATE_LANGUAGE = DUTCH') AS dutch,
  to_char(to_date('2026-03-01', 'YYYY-MM-DD'), 'fmDay, DD Month', 'NLS_DATE_LANGUAGE = ''LATIN AMERICAN SPANISH''') AS spanish FROM dual;
ALTER SESSION SET NLS_LANGUAGE = BENGALI NLS_TERRITORY = 'MACEDONIA';
SHOW nls_language;
SHOW nls_territory;
SELECT value, isdeprecated FROM v$nls_valid_values WHERE isdeprecated = 'TRUE' ORDER BY value COLLATE "C";
SELECT parameter, count(*) AS n FROM v$nls_valid_values WHERE isdeprecated = 'FALSE' GROUP BY parameter ORDER BY parameter COLLATE "C";

-- unknown ones, in each place
ALTER SESSION SET NLS_LANGUAGE = KLINGON;
ALTER SESSION SET NLS_DATE_LANGUAGE = KLINGON;
ALTER SESSION SET NLS_TERRITORY = ATLANTIS;
ALTER SESSION SET NLS_ISO_CURRENCY = ATLANTIS;
ALTER SESSION SET NLS_TERRITORY = YUGOSLAVIA;
ALTER SESSION SET NLS_TERRITORY = 'CZECHOSLOVAKIA' NLS_LANGUAGE = CZECH;
ALTER SESSION SET NLS_ISO_CURRENCY = 'SERBIA AND MONTENEGRO';
SHOW nls_language;
SELECT to_char(SYSDATE, 'Month', 'NLS_DATE_LANGUAGE = KLINGON') FROM dual;
SELECT to_date('1 May 2026', 'DD Month YYYY', 'NLS_DATE_LANGUAGE = KLINGON') FROM dual;
RESET ALL;

-- where the values are from
SELECT field, value, source FROM nls_locale_data WHERE kind = 'TERRITORY' AND name = 'JAPAN' ORDER BY field COLLATE "C";
SELECT field, value, source FROM nls_locale_data WHERE kind = 'LANGUAGE' AND name = 'RUSSIAN' ORDER BY field COLLATE "C";
SELECT kind, source, count(*) AS n FROM nls_locale_data GROUP BY kind, source ORDER BY kind COLLATE "C", source COLLATE "C";
SELECT parameter, value FROM nls_database_parameters WHERE parameter IN ('NLS_LENGTH_SEMANTICS', 'NLS_DATE_FORMAT', 'NLS_TERRITORY') ORDER BY parameter COLLATE "C";
