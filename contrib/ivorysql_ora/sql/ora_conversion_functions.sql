--
-- Conversion functions and their errors, NVARCHAR2 and NCHAR, and functions
-- that were added for Oracle's applications
--
\pset null NULL
select to_char(12,'$9,999.99') a, to_char(-1234.5,'$9,999.99') b, to_char(1234.5,'fm$9,999.00') c, to_char(99999,'$9,999') d, to_char(0,'$0.00') e, to_char(-5,'$999PR') f, to_char(-5,'$999MI') g, to_char(5,'S$999') h from dual;
select to_char(255,'XX') a, to_char(255,'xxxx') b, to_char(255,'0XXX') c, to_char(255,'fm0XXX') d, to_char(256,'XX') e, to_char(-1,'XX') f, to_char(10.5,'X') g, to_char(0,'X') h, to_char(power(2,70),'fmXXXXXXXXXXXXXXXXXXXXXXXX') i from dual;
select to_char(1234.5,'TM') a, to_char(1234.5,'tm9') b, to_char(1234.5,'9.99EEEE') c, to_char(1234.5,'9G999D99','NLS_NUMERIC_CHARACTERS = '',.''') d, to_char('12','999') e, to_char(1.5::binary_double,'9.99') f from dual;
select to_char(1234.5,'9G999','foo=1') from dual;
select to_char(null,'99') from dual;
select to_number('$1,234.50','$9,999.99') a, to_number('-$12','$99') b, to_number('1.234,5','9G999D9','NLS_NUMERIC_CHARACTERS='',.''') c, to_number('ff','XX') d from dual;
select to_number('12','$99') from dual;
select mod(5,0) a, mod(-7,3) b, mod(7.5,2) c, mod((-2147483648)::int,-1) d, remainder(5,2) a, remainder(15,6) b, remainder(15,4) c, remainder(-15,4) d, remainder(11.6,2) e, remainder(3.5d,2) f from dual;
select remainder(5,0) from dual;
select soundex('Robert') a, soundex('Rupert') b, soundex('Ashcraft') c, soundex('Tymczak') d, soundex('Pfister') e, soundex('123') f, soundex('SMYTHE') g from dual;
select standard_hash('abc') a, standard_hash('abc','MD5') b, standard_hash(hextoraw('616263'),'SHA256') c, standard_hash(1) n, standard_hash(date '2024-01-01','MD5') d from dual;
select standard_hash('a','XX') from dual;
select nls_upper('abc') a, nls_lower('ABC','NLS_SORT = BINARY') b, nls_initcap('ab cd') c, nlssort('aB') d, nlssort('aB','NLS_SORT=BINARY_CI') e, nlssort('äB','NLS_SORT = BINARY_AI') f from dual;
select nlssort('a','NLS_SORT=GERMAN') from dual;
select nchr(228) a, to_nchar(12) b, to_nchar(12,'099') c, to_nclob('x') d, length2('a😀') e, length4('a😀') f, bin_to_num(1,0,1) g, bin_to_num(1) h from dual;
select translate('abc' using nchar_cs) a, translate('abc','ab','xy') b from dual;
select translate('abc' using foo) from dual;
select N'Hällo' a, nq'[it's]' b, n'a''b' c, q'{x}' d, Nq'!n'q'!' e from dual;
create table nt(a nvarchar2(3), b nchar(3), c national character varying(4), d nchar, e nvarchar2(10) default N'x', f nclob);
\d nt
insert into nt(a,b) values (N'äöü','ä'); select a,b||'|' from nt;
insert into nt(a) values ('abcd');
select to_number('abc' default 0 on conversion error) a, to_number('12' default 0 on conversion error) b, to_number('x' default null on conversion error) c, to_date('foo' default '2020-01-01' on conversion error,'YYYY-MM-DD') d, cast('abc' as number default -1 on conversion error) e, cast('2024-02-03' as date, 'YYYY-MM-DD') f, cast('x' as date default '01-02-2020' on conversion error, 'DD-MM-YYYY') g from dual;
select to_number('1x' default 'y' on conversion error) from dual;
select to_number('1' default 0 on conversion error, 'foo') from dual;
select upper('1' default 0 on conversion error) from dual;
select validate_conversion('12' as number) a, validate_conversion('1x' as number) b, validate_conversion('2024-13-01' as date,'YYYY-MM-DD') c, validate_conversion(null as date) d, validate_conversion('1 2' as interval day to second) e, validate_conversion(5 as number) from dual;
select upper('12' as number) from dual;
select sys_guid() is not null, length(sys_guid()), pg_typeof(sys_guid()) from dual;
drop table nt;

-- errors of dates have Oracle's numbers
\set VERBOSITY terse
select to_date('2024-13-01','YYYY-MM-DD') from dual;
select to_date('2024-02-30','YYYY-MM-DD') from dual;
select to_date('32','DD') from dual;
select to_date('0','DD') from dual;
select to_date('2024 400','YYYY DDD') from dual;
select to_date('0000-01-01','YYYY-MM-DD') from dual;
select to_date('0000-01-01','SYYYY-MM-DD') from dual;
select to_date('0000-01-01','RRRR-MM-DD') from dual;
select to_date('0,000-01-01','Y,YYY-MM-DD') from dual;
select to_timestamp('0000-01-01','YYYY-MM-DD') from dual;
select to_date('000-01-01','YYY-MM-DD') a, to_date('00-01-01','RR-MM-DD') b, to_date('00-01-01','RRRR-MM-DD') c from dual;
select to_date('2024-01','YYYY-MM-DD') from dual;
select to_date('2024-01-01 xx','YYYY-MM-DD') from dual;
select to_date('abc','YYYY') from dual;
select to_date('Foo 2024','Month YYYY') from dual;
select to_date('24:00','HH24:MI') from dual;
select to_date('0:00 AM','HH:MI AM') from dual;
select to_date('10:60','HH24:MI') from dual;
select to_date('10:10:60','HH24:MI:SS') from dual;
select to_date('10:10 xM','HH:MI AM') from dual;
select to_char(sysdate,'zz') from dual;
-- and so have those of numbers
select to_number('abc') from dual;
select to_number('12x','99') from dual;
select to_number('1234','99') from dual;
select to_number('12','zz') from dual;
select to_char(12,'zz') from dual;
select to_number('1g','XX') from dual;
\set VERBOSITY default

-- only the time can be missing at the end of a date, and a name of a month
-- can have another length than the format
select to_date('2024-01-02','YYYY-MM-DD HH24:MI:SS') a, to_date('01-JAN-2024','DD-MM-YYYY') b,
  to_date('01-JANUARY-2024','DD-MON-YYYY') c, to_date('01-JAN-2024','DD-MONTH-YYYY') d from dual;
select to_date('01-JAN-2024','FXDD-MM-YYYY') from dual;
-- FM is for all elements that follow
select to_char(date '2024-01-05','fmDay DD Month YYYY') a, to_char(date '2024-01-05','fmMonth fmDD, YYYY') b from dual;

create table rt(a int) with rowid; insert into rt values(1);
select count(*) from rt where rowid = chartorowid(rowidtochar(rowid));
drop table rt;
select empty_clob() is null a, length(empty_clob()) b, empty_blob() is null c, length(empty_blob()) d from dual;
create table gt(id raw(16) default sys_guid() primary key, n number);
insert into gt(n) values (1); insert into gt(n) values (2);
select length(id), count(distinct id) from gt group by length(id);
drop table gt;
create function nf(x nvarchar2, y in nchar) return nvarchar2 is begin return x||y; end;
/
select nf(N'a',N'b') from dual;
drop function nf(nvarchar2, nchar);
create view conv_view as select to_number(s default 0 on conversion error) a, cast(s as date default null on conversion error,'YYYY') b,
  N'x' c, mod(5,2) d, to_char(5,'$9') e, validate_conversion(s as number) f from (select 'a' s from dual);
select * from conv_view;
select pg_get_viewdef('conv_view'::regclass);
drop view conv_view;
-- a result of TO_CHAR can be converted back with the same format
select count(*) from (select level l from dual connect by level <= 2000) where to_number(to_char(l*37,'XXXXXX'),'XXXXXX') = l*37
  and to_number(to_char(l*3.17,'$99,999.99'),'$99,999.99') = l*3.17;
\pset null ''

-- CONVERT
SELECT CONVERT('Ä Ê Í Õ Ø A B C D E €', 'US7ASCII') AS ascii, CONVERT('Ññ ç Ǻ Å', 'us7ascii', 'AL32UTF8') AS letters,
  CONVERT('日本', 'US7ASCII') AS none, CONVERT('abc', 'WE8ISO8859P1') AS same, CONVERT('äöü', 'UTF8', 'AL32UTF8') AS utf8 FROM dual;
-- a string that was stored in a wrong character set
SELECT CONVERT('ä', 'AL32UTF8', 'WE8ISO8859P1') AS twice, CONVERT('Ã¤', 'WE8ISO8859P1') AS repaired, CONVERT('grÃ¼n', 'WE8MSWIN1252', 'AL32UTF8') AS repaired2 FROM dual;
SELECT CONVERT('ä', 'WE8ISO8859P1') FROM dual;
SELECT CONVERT('ä', 'KLINGON') FROM dual;
SELECT CONVERT('ä', 'AL16UTF16') FROM dual;
SELECT CONVERT(NULL, 'US7ASCII') AS a, CONVERT('a', NULL) AS b, CONVERT('a', 'UTF8', NULL) AS c, CONVERT('', 'UTF8') AS d FROM dual;
CREATE TABLE regress_convert (v varchar2(20), c char(5), l clob, s varchar2(20));
INSERT INTO regress_convert VALUES ('é', 'è', 'ê', 'US7ASCII');
SELECT CONVERT(v, s) AS v, CONVERT(c, s) || '.' AS c, CONVERT(l, s) AS l, pg_typeof(CONVERT(v, s)) AS tv, pg_typeof(CONVERT(c, s)) AS tc, pg_typeof(CONVERT(l, s)) AS tl FROM regress_convert;
DECLARE
  x varchar2(20) := CONVERT('Élan', 'US7ASCII');
  y clob := 'Ünder';
BEGIN
  y := CONVERT(y, 'US7ASCII', 'UTF8');
  RAISE NOTICE '% %', x, y;
END;
/
DROP TABLE regress_convert;
