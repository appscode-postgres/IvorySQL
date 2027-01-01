-- Test UTL_RAW package

-- Basic CAST_TO_RAW: verify bytes are preserved
SELECT UTL_RAW.CAST_TO_RAW('hello');
SELECT UTL_RAW.CAST_TO_RAW('ABC');

-- NULL input returns NULL
SELECT UTL_RAW.CAST_TO_RAW(NULL) IS NULL;

-- Empty string
SELECT UTL_RAW.CAST_TO_RAW('');

-- Multi-byte characters (Chinese)
SELECT UTL_RAW.CAST_TO_RAW('你好');

-- Mixed Chinese and ASCII characters
SELECT UTL_RAW.CAST_TO_RAW('你好ABC世界');

-- Package constants
SELECT UTL_RAW.big_endian;

-- Special characters
SELECT UTL_RAW.CAST_TO_RAW('a b c');
SELECT UTL_RAW.CAST_TO_RAW('\n');

-- The other functions.  NULL as an argument of CONCAT is an empty value.
\pset null NULL
select utl_raw.cast_to_varchar2('616263') a, utl_raw.length('AABB') b, utl_raw.concat('01','02',null,'FF') c, utl_raw.concat() c2, utl_raw.substr('01020304',2,2) d, utl_raw.substr('01020304',-3) e, utl_raw.compare('0102','0103') f, utl_raw.compare('01','0100') g, utl_raw.compare('01','01FF','FF') h, utl_raw.reverse('0102F3') i from dual;
select utl_raw.bit_and('0F0F','FF') a, utl_raw.bit_or('0F','F000') b, utl_raw.bit_xor('FF','0F') c, utl_raw.bit_complement('0F') d, utl_raw.copies('AB',3) e, utl_raw.cast_from_number(123.45) f, utl_raw.cast_from_number(-123) g, utl_raw.cast_from_number(0) h, utl_raw.cast_to_number('C2021846') i, utl_raw.cast_to_number(utl_raw.cast_from_number(-0.00123)) j from dual;
select utl_raw.cast_from_binary_integer(1) a, utl_raw.cast_from_binary_integer(1,2) b, utl_raw.cast_to_binary_integer('FF') c, utl_raw.cast_to_binary_integer('FFFFFFFF') d, utl_raw.cast_to_binary_integer('01000000',2) e from dual;
select utl_raw.substr('01',0) from dual;
select utl_raw.substr('0102',2,2) from dual;
select utl_raw.cast_to_binary_integer('0102030405') from dual;
select n from (select count(*) n from (select level l, utl_raw.cast_to_number(utl_raw.cast_from_number((level-500)*1.37)) v from dual connect by level < 1000) where v = (l-500)*1.37);
declare r raw(100); n number; l varchar2(40); s int;
begin
  n := utl_raw.cast_to_binary_integer('01000000',utl_raw.little_endian); raise notice '%',n;
  begin r := utl_raw.substr('01',3); exception when value_error then raise notice 'substr %', sqlcode; end;
  begin r := utl_raw.reverse(null); exception when value_error then raise notice 'reverse %', sqlcode; end;
  begin r := utl_raw.copies('01',0); exception when value_error then raise notice 'copies %', sqlcode; end;
  begin n := utl_raw.cast_to_number('FFAB'); exception when value_error then raise notice '% %', sqlcode, sqlerrm; end;
  begin n := utl_raw.cast_to_binary_integer('0102030405'); exception when value_error then raise notice '% %', sqlcode, sqlerrm; end;
  r := utl_raw.cast_to_raw('abc'); dbms_output.enable; dbms_output.put_line(r); dbms_output.get_line(l, s); raise notice '%', l;
end;
/
\pset null ''

-- CAST_TO_RAW preserves bytes in a non-UTF8 database
\set original_db :DBNAME
CREATE DATABASE utl_raw_latin1
    TEMPLATE template0 ENCODING 'LATIN1' LC_COLLATE 'C' LC_CTYPE 'C';
\c utl_raw_latin1
SELECT pg_catalog.encode(
    UTL_RAW.CAST_TO_RAW(pg_catalog.convert_from(pg_catalog.decode('e9', 'hex'), 'LATIN1')),
    'hex');
\c :original_db
DROP DATABASE utl_raw_latin1;
