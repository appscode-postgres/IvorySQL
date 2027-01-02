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

RESET ROLE;
DROP SCHEMA regress_lists CASCADE;
DROP USER regress_list_user;
