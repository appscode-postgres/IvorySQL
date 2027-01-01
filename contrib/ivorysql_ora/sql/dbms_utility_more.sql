--
-- The rest of DBMS_UTILITY, GET_LINES of DBMS_OUTPUT with its type, and the
-- packages that everybody can use
--
CREATE USER regress_plain_user;
CREATE TABLE regress_util_t (n number);
GRANT CREATE ON SCHEMA public TO regress_plain_user;
SET ROLE regress_plain_user;

DECLARE
  t0 number := DBMS_UTILITY.GET_TIME;
  c0 number := DBMS_UTILITY.GET_CPU_TIME;
  t1 number;
BEGIN
  DBMS_SESSION.SLEEP(0.2);
  t1 := DBMS_UTILITY.GET_TIME;
  RAISE NOTICE 'time %', CASE WHEN t1 - t0 BETWEEN 19 AND 2000 THEN 'ok' ELSE 'is ' || (t1 - t0) END;
  RAISE NOTICE 'cpu time %', CASE WHEN DBMS_UTILITY.GET_CPU_TIME - c0 BETWEEN 0 AND 2000 THEN 'ok' END;
END;
/

-- a hash value is in the range, and always the same
SELECT COUNT(DISTINCT h) > 30 AS spread, MIN(h) >= 100 AS low, MAX(h) < 164 AS high FROM (SELECT DBMS_UTILITY.GET_HASH_VALUE('name' || level, 100, 64) AS h FROM dual CONNECT BY level <= 500);
SELECT DBMS_UTILITY.GET_HASH_VALUE('a', 0, 1) AS only, DBMS_UTILITY.GET_HASH_VALUE('a', 1, 1024) - DBMS_UTILITY.GET_HASH_VALUE('a', 0, 1024) AS same FROM dual;
SELECT DBMS_UTILITY.GET_HASH_VALUE('a', 0, 0) FROM dual;
SELECT DBMS_UTILITY.GET_HASH_VALUE('a', 5000000000, 10) FROM dual;

-- lists
DECLARE
  PROCEDURE show(l varchar2) IS
    t DBMS_UTILITY.UNCL_ARRAY;
    n BINARY_INTEGER;
    m BINARY_INTEGER;
    s varchar2(1000);
  BEGIN
    DBMS_UTILITY.COMMA_TO_TABLE(l, n, t);
    FOR i IN 1 .. n LOOP
      s := s || '[' || t(i) || ']';
    END LOOP;
    RAISE NOTICE '% % %', n, s, CASE WHEN t(n + 1) IS NULL THEN 'end' END;
    DBMS_UTILITY.TABLE_TO_COMMA(t, m, s);
    RAISE NOTICE '% %', m, CASE WHEN s = l THEN 'same' ELSE s END;
  EXCEPTION WHEN OTHERS THEN
    RAISE NOTICE '%', SQLERRM;
  END;
BEGIN
  show('emp');
  show('emp, dept ,scott.salgrade,a.b.c@db.world');
  show('"a,b",x$1#_,"Ä b"."c"');
  show('a,,b');
  show('a,');
  show(',a');
  show('1a');
  show('a b');
  show('"a');
  show('a.');
  show('""');
  show(NULL);
  show(' ');
  show(RPAD('a', 228, 'a'));
END;
/
DECLARE
  t DBMS_UTILITY.UNCL_ARRAY;
  n BINARY_INTEGER;
  s varchar2(100);
BEGIN
  DBMS_UTILITY.TABLE_TO_COMMA(t, n, s);
  RAISE NOTICE '% <%>', n, s;
  t(1) := 'a'; t(2) := 'b'; t(4) := 'd';
  DBMS_UTILITY.TABLE_TO_COMMA(t, n, s);
  RAISE NOTICE '% <%>', n, s;
END;
/

-- DDL with the rights of the caller
BEGIN
  DBMS_UTILITY.EXEC_DDL_STATEMENT('CREATE TABLE regress_util_ddl (a number)');
  DBMS_UTILITY.EXEC_DDL_STATEMENT('  drop table regress_util_ddl');
END;
/
CALL DBMS_UTILITY.EXEC_DDL_STATEMENT('DROP TABLE regress_util_t');
CALL DBMS_UTILITY.EXEC_DDL_STATEMENT('INSERT INTO regress_util_t VALUES (1)');
CALL DBMS_UTILITY.EXEC_DDL_STATEMENT('ALTER SESSION SET NLS_SORT = BINARY');
CALL DBMS_UTILITY.EXEC_DDL_STATEMENT(NULL);

DECLARE
  v varchar2(100);
  c varchar2(100);
BEGIN
  DBMS_UTILITY.DB_VERSION(v, c);
  RAISE NOTICE '% %', v, c;
  RAISE NOTICE '% % % %', DBMS_UTILITY.PORT_STRING IS NOT NULL, DBMS_UTILITY.IS_CLUSTER_DATABASE, DBMS_UTILITY.CURRENT_INSTANCE, DBMS_UTILITY.GET_ENDIANNESS IN (1, 2);
END;
/

-- DBMS_OUTPUT
DECLARE
  l DBMS_OUTPUT.CHARARR;
  v VARCHAR2[];
  t TEXT[];
  n INTEGER := 100;
BEGIN
  DBMS_OUTPUT.ENABLE;
  DBMS_OUTPUT.PUT_LINE('first');
  DBMS_OUTPUT.PUT_LINE(NULL);
  DBMS_OUTPUT.PUT_LINE(1.5);
  DBMS_OUTPUT.PUT_LINE(TIMESTAMP '2026-01-02 10:00:00' - TIMESTAMP '2026-01-01 09:30:00');
  DBMS_OUTPUT.PUT(INTERVAL '2-3' YEAR TO MONTH);
  DBMS_OUTPUT.PUT(' ');
  DBMS_OUTPUT.PUT(INTERVAL '5' MINUTE);
  DBMS_OUTPUT.NEW_LINE;
  DBMS_OUTPUT.GET_LINES(l, n);
  FOR i IN 1 .. n LOOP
    RAISE NOTICE '% <%>', i, l(i);
  END LOOP;
  DBMS_OUTPUT.PUT_LINE('a');
  DBMS_OUTPUT.PUT_LINE('b');
  n := 1;
  DBMS_OUTPUT.GET_LINES(v, n);
  RAISE NOTICE '% %', n, v;
  n := 5;
  DBMS_OUTPUT.GET_LINES(t, n);
  RAISE NOTICE '% %', n, t;
  DBMS_OUTPUT.GET_LINES(l, n);
  RAISE NOTICE '% %', n, l.COUNT;
  DBMS_OUTPUT.DISABLE;
END;
/

-- other packages for everybody
SELECT UTL_RAW.CAST_TO_VARCHAR2(UTL_ENCODE.BASE64_ENCODE(UTL_RAW.CAST_TO_RAW('abc'))) AS base64, UTL_URL.ESCAPE('a b') AS url, UTL_MATCH.EDIT_DISTANCE('shackleford', 'shackelford') AS distance FROM dual;
BEGIN RAISE NOTICE '%', LENGTH(DBMS_UTILITY.FORMAT_CALL_STACK()) > 0; END;
/
-- but not these
BEGIN DBMS_LOCK.SLEEP(0); END;
/
DECLARE f UTL_FILE.FILE_TYPE; BEGIN NULL; END;
/

-- any number is a seed
DECLARE
  a number;
  b number;
BEGIN
  DBMS_RANDOM.SEED(TO_NUMBER('12345678901234567890123'));
  a := DBMS_RANDOM.VALUE;
  DBMS_RANDOM.SEED(TO_NUMBER('12345678901234567890123'));
  b := DBMS_RANDOM.VALUE;
  RAISE NOTICE '%', a = b;
  DBMS_RANDOM.SEED(TO_NUMBER('12345678901234567890124'));
  RAISE NOTICE '%', a = DBMS_RANDOM.VALUE;
END;
/

-- functions of the user don't replace those that a package calls
CREATE FUNCTION public.utl_encode_base64_encode(r bytea) RETURN bytea IS BEGIN RAISE NOTICE 'wrong function'; RETURN r; END;
/
SET search_path = public, sys, pg_catalog;
SELECT UTL_ENCODE.BASE64_ENCODE(HEXTORAW('AB')) AS r FROM dual;
RESET search_path;
DROP FUNCTION public.utl_encode_base64_encode(bytea);

RESET ROLE;
REVOKE CREATE ON SCHEMA public FROM regress_plain_user;
DROP TABLE regress_util_t;
DROP USER regress_plain_user;
