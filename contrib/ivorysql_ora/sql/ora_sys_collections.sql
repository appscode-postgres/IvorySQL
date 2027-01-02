--
-- Collection types in the schema sys
--
CREATE SCHEMA regress_lists;
CREATE USER regress_list_user;
GRANT CREATE, USAGE ON SCHEMA regress_lists TO regress_list_user;
SET search_path = regress_lists, public;
SET ROLE regress_list_user;

-- These use the type in sys, as there is no other one.  It is always shown with
-- its schema.
CREATE TABLE lists (id number, l ora_name_list_t, d varchar2(30) DEFAULT CAST(ora_name_list_t('d') AS varchar2));
INSERT INTO lists (id, l) VALUES (1, ora_name_list_t('a', 'b'));
CREATE VIEW list_view AS SELECT id, l, ora_name_list_t('c') AS c, CAST(NULL AS ora_name_list_t) AS n FROM lists;
CREATE FUNCTION first_name(l ora_name_list_t) RETURN varchar2 IS
  c sys.ora_name_list_t := l;
BEGIN
  RETURN c(1);
END;
/
SELECT pg_get_viewdef('list_view'::regclass);

-- A type of the user with the same name comes first.
CREATE TYPE ora_name_list_t AS TABLE OF number;
SELECT ora_name_list_t(1.5) AS own, sys.ora_name_list_t('x') AS in_sys FROM dual;
SELECT pg_typeof(ora_name_list_t(1.5)) AS own, pg_typeof(sys.ora_name_list_t('x')) AS in_sys FROM dual;
SELECT 'ora_name_list_t'::regtype AS own, 'sys.ora_name_list_t'::regtype AS in_sys;
DECLARE
  l ora_name_list_t := ora_name_list_t(1);
  s sys.ora_name_list_t := sys.ora_name_list_t('x');
BEGIN
  l.EXTEND;
  l(2) := 2.5;
  RAISE NOTICE '% %', l, s;
END;
/
CREATE TABLE own_lists (o ora_name_list_t, s sys.ora_name_list_t);
SELECT attname, format_type(atttypid, atttypmod) FROM pg_attribute
WHERE attrelid = 'own_lists'::regclass AND attnum > 0 ORDER BY attnum;
DROP TABLE own_lists;

-- What was there before keeps its type.
INSERT INTO lists (id, l) VALUES (2, sys.ora_name_list_t('e'));
SELECT * FROM list_view ORDER BY id;
SELECT id, first_name(l) AS name, d FROM lists ORDER BY id;
SELECT pg_get_viewdef('list_view'::regclass);
SELECT pg_get_function_arguments('first_name'::regproc);
SELECT attname, format_type(atttypid, atttypmod), pg_get_expr(adbin, adrelid) AS default_value
FROM pg_attribute LEFT JOIN pg_attrdef ON adrelid = attrelid AND adnum = attnum
WHERE attrelid = 'lists'::regclass AND attname IN ('l', 'd') ORDER BY attnum;

-- With another search path there is only the one in sys.
SET search_path = '';
SELECT ora_name_list_t('x') AS in_sys FROM dual;
SELECT pg_get_viewdef('regress_lists.list_view'::regclass);
SET search_path = sys, regress_lists, public;
SELECT ora_name_list_t(1.5) AS own FROM dual;
SET search_path = regress_lists, public;
DROP TYPE ora_name_list_t;
SELECT ora_name_list_t('x') AS in_sys FROM dual;

-- An object type, a function and a synonym come first, too.
CREATE TYPE ora_name_list_t AS OBJECT (a number);
SELECT ora_name_list_t(5) AS own FROM dual;
DROP TYPE ora_name_list_t;
CREATE FUNCTION ora_name_list_t(a varchar2) RETURN varchar2 IS BEGIN RETURN 'function ' || a; END;
/
SELECT ora_name_list_t('x') AS own, sys.ora_name_list_t('x') AS in_sys FROM dual;
DROP FUNCTION ora_name_list_t;
CREATE TYPE names_t AS TABLE OF varchar2(3);
CREATE SYNONYM ora_name_list_t FOR names_t;
DECLARE
  l ora_name_list_t := ora_name_list_t('abc');
BEGIN
  RAISE NOTICE '%', pg_typeof(l);
END;
/
DROP SYNONYM ora_name_list_t;
DROP TYPE names_t;

-- The types for programs
SELECT typname, typcolllimit, format_type(e.typelem, t.typtypmod) AS element
FROM pg_type t JOIN (SELECT oid AS arr, typelem FROM pg_type) e ON e.arr = t.typbasetype
WHERE typnamespace = 'sys'::regnamespace AND typcollkind = 'v' ORDER BY typname;

SELECT column_value FROM TABLE(odcivarchar2list('b', 'a')) ORDER BY 1;
SELECT SUM(column_value) AS total FROM TABLE(SYS.ODCINUMBERLIST(1, 2.5, NULL));
SELECT TO_CHAR(column_value, 'YYYY-MM-DD') AS day FROM TABLE(odcidatelist(DATE '2026-01-02'));
SELECT RAWTOHEX(column_value) AS hex FROM TABLE(odcirawlist(HEXTORAW('BEEF')));
SELECT COUNT(*) AS n FROM dual WHERE 2 IN (SELECT column_value FROM TABLE(odcinumberlist(1, 2)));

CREATE TABLE more_lists (id number, v odcivarchar2list, n sys.odcinumberlist, d odcidatelist, r odcirawlist,
	l dbmsoutput_linesarray);
INSERT INTO more_lists VALUES (1, odcivarchar2list('x', NULL), odcinumberlist(), NULL, odcirawlist('FF'),
	dbmsoutput_linesarray('y'));
SELECT * FROM more_lists;

-- limits of the elements and of their number
INSERT INTO more_lists (id, v) VALUES (2, odcivarchar2list(RPAD('x', 4000, 'x')));
INSERT INTO more_lists (id, v) VALUES (3, odcivarchar2list(RPAD('x', 4000, 'x') || 'y'));
DECLARE
  l odcinumberlist := odcinumberlist();
BEGIN
  l.EXTEND(32767);
  RAISE NOTICE '% of %', l.COUNT, l.LIMIT;
  l.EXTEND;
END;
/

-- as the type of parameters and with BULK COLLECT
CREATE FUNCTION total(l odcinumberlist) RETURN number IS
  t number := 0;
BEGIN
  FOR i IN 1 .. l.COUNT LOOP t := t + l(i); END LOOP;
  RETURN t;
END;
/
SELECT total(odcinumberlist(1, 2, 3)) AS total FROM dual;
DECLARE
  names odcivarchar2list;
BEGIN
  SELECT 'n' || LEVEL BULK COLLECT INTO names FROM dual CONNECT BY LEVEL <= 3;
  RAISE NOTICE '% %', names.COUNT, names(3);
END;
/

-- GET_LINES
DECLARE
  lines dbmsoutput_linesarray;
  numlines INTEGER := 2;
BEGIN
  DBMS_OUTPUT.ENABLE;
  DBMS_OUTPUT.PUT_LINE('one');
  DBMS_OUTPUT.PUT_LINE('');
  DBMS_OUTPUT.PUT_LINE('three');
  DBMS_OUTPUT.GET_LINES(lines, numlines);
  RAISE NOTICE '% lines: % %', numlines, lines(1), lines(2);
  numlines := 10;
  DBMS_OUTPUT.GET_LINES(lines, numlines);
  RAISE NOTICE '% line: %', numlines, lines(1);
  numlines := 10;
  DBMS_OUTPUT.GET_LINES(lines, numlines);
  RAISE NOTICE '% lines: %', numlines, lines.COUNT;
END;
/
-- the overload for the collection, also if the count isn't an integer
DECLARE
  l1 DBMS_OUTPUT.CHARARR;
  l2 dbmsoutput_linesarray;
  n NUMBER := 5;
BEGIN
  DBMS_OUTPUT.ENABLE;
  DBMS_OUTPUT.PUT_LINE('one');
  DBMS_OUTPUT.GET_LINES(l1, n);
  RAISE NOTICE '% %', n, l1(1);
  n := 5;
  DBMS_OUTPUT.PUT_LINE('two');
  DBMS_OUTPUT.GET_LINES(l2, n);
  RAISE NOTICE '% %', n, l2(1);
END;
/
DECLARE
  l1 DBMS_OUTPUT.CHARARR;
  l2 dbmsoutput_linesarray;
  l3 text[];
  i INTEGER := 5;
  n NUMBER;
BEGIN
  DBMS_OUTPUT.PUT_LINE('three');
  DBMS_OUTPUT.GET_LINES(l3, i);
  RAISE NOTICE '% %', i, l3;
  -- NULL is no line
  DBMS_OUTPUT.GET_LINES(l1, n);
  RAISE NOTICE '%', n;
  n := NULL;
  DBMS_OUTPUT.GET_LINES(l2, n);
  RAISE NOTICE '%', n;
END;
/
CALL DBMS_OUTPUT.PUT_LINE('four');
-- a parameter without a type
CALL DBMS_OUTPUT.GET_LINES($1::dbmsoutput_linesarray, $2) \bind '{}' 5 \g

CREATE TYPE dbmsoutput_linesarray AS TABLE OF number;
SELECT dbmsoutput_linesarray(1.5) AS own, sys.dbmsoutput_linesarray('x') AS in_sys FROM dual;
DROP TYPE dbmsoutput_linesarray;

RESET ROLE;
DROP SCHEMA regress_lists CASCADE;
DROP USER regress_list_user;
