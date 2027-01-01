--
-- DBMS_ASSERT
--
SET ivorysql.identifier_case_switch = normal;

-- Show the result of a function for each string, or the error
CREATE FUNCTION assert_result(func varchar2, str varchar2) RETURN varchar2
AUTHID CURRENT_USER IS
	r varchar2(32767);
BEGIN
	CASE func
		WHEN 'simple' THEN r := sys.dbms_assert.simple_sql_name(str);
		WHEN 'qualified' THEN r := dbms_assert.qualified_sql_name(str);
		WHEN 'schema' THEN r := dbms_assert.schema_name(str);
		WHEN 'object' THEN r := dbms_assert.sql_object_name(str);
		WHEN 'name' THEN r := dbms_assert.enquote_name(str);
		WHEN 'name as is' THEN r := dbms_assert.enquote_name(str, FALSE);
		WHEN 'literal' THEN r := dbms_assert.enquote_literal(str);
		WHEN 'noop' THEN r := dbms_assert.noop(str);
	END CASE;
	RETURN '[' || replace(r, chr(10), '\n') || ']';
EXCEPTION
	WHEN OTHERS THEN RETURN sqlerrm;
END;
/

CREATE TABLE assert_names (n int, str varchar2(100));
INSERT INTO assert_names VALUES (1, 'emp');
INSERT INTO assert_names VALUES (2, 'Emp_1$#');
INSERT INTO assert_names VALUES (3, '  emp  ');
INSERT INTO assert_names VALUES (4, chr(9) || 'emp' || chr(10));
INSERT INTO assert_names VALUES (5, NULL);
INSERT INTO assert_names VALUES (6, ' ');
INSERT INTO assert_names VALUES (7, '1emp');
INSERT INTO assert_names VALUES (8, '_emp');
INSERT INTO assert_names VALUES (9, '$emp');
INSERT INTO assert_names VALUES (10, 'select');
INSERT INTO assert_names VALUES (11, 'a b');
INSERT INTO assert_names VALUES (12, 'a;b');
INSERT INTO assert_names VALUES (13, 'a--b');
INSERT INTO assert_names VALUES (14, 'a/**/');
INSERT INTO assert_names VALUES (15, 'a''b');
INSERT INTO assert_names VALUES (16, '"a b"');
INSERT INTO assert_names VALUES (17, '"a' || chr(10) || 'b"');
INSERT INTO assert_names VALUES (18, '"a""b"');
INSERT INTO assert_names VALUES (19, '"a"b"');
INSERT INTO assert_names VALUES (20, '"a');
INSERT INTO assert_names VALUES (21, 'a"');
INSERT INTO assert_names VALUES (22, '"');
INSERT INTO assert_names VALUES (23, '""');
INSERT INTO assert_names VALUES (24, '"a" OR "b"');
INSERT INTO assert_names VALUES (25, 'a.b');
INSERT INTO assert_names VALUES (26, '"a b".c."d.e"');
INSERT INTO assert_names VALUES (27, 'a.b.c.d.e');
INSERT INTO assert_names VALUES (28, 'a . b');
INSERT INTO assert_names VALUES (29, '.a');
INSERT INTO assert_names VALUES (30, 'a.');
INSERT INTO assert_names VALUES (31, 'a..b');
INSERT INTO assert_names VALUES (32, 'a@b');
INSERT INTO assert_names VALUES (33, 'a.b@c.d@e');
INSERT INTO assert_names VALUES (34, 'a@b@c@d');
INSERT INTO assert_names VALUES (35, 'a@');
INSERT INTO assert_names VALUES (36, '@a');
INSERT INTO assert_names VALUES (37, 'a.b(1)');

SELECT n, assert_result('simple', str) AS simple_sql_name,
	assert_result('qualified', str) AS qualified_sql_name
FROM assert_names ORDER BY n;
SELECT n, assert_result('name', str) AS enquote_name,
	assert_result('name as is', str) AS not_capitalized
FROM assert_names WHERE n <= 25 ORDER BY n;

-- literals
SELECT assert_result('literal', 'a') AS a, assert_result('literal', NULL) AS b,
	assert_result('literal', 'it''s') AS c, assert_result('literal', 'it''''s') AS d,
	assert_result('literal', '''a''') AS e FROM dual;
SELECT assert_result('literal', '''') AS a, assert_result('literal', '''''') AS b,
	assert_result('literal', '''''''') AS c, assert_result('literal', '''a'' or ''b''') AS d,
	assert_result('literal', 'a''') AS e FROM dual;
DECLARE
	r varchar2(32767);
BEGIN
	r := dbms_assert.enquote_literal(rpad('a', 32765, 'a'));
	RAISE NOTICE '%', length(r);
	r := dbms_assert.enquote_literal(rpad('a', 32766, 'a'));
EXCEPTION
	WHEN VALUE_ERROR THEN RAISE NOTICE '%', sqlerrm;
END;
/

-- the numbers of the errors
DECLARE
	PROCEDURE try(what varchar2) IS
		r varchar2(100);
	BEGIN
		EXECUTE IMMEDIATE 'BEGIN :r := dbms_assert.' || what || '(''no such''); END;' USING OUT r;
	EXCEPTION
		WHEN OTHERS THEN RAISE NOTICE '% %', what, sqlcode;
	END;
BEGIN
	try('schema_name');
	try('sql_object_name');
	try('simple_sql_name');
	try('qualified_sql_name');
END;
/

-- NOOP takes both types
SELECT dbms_assert.noop('a; b') AS a, dbms_assert.noop(to_clob('c')) AS b,
	dbms_assert.noop(str => 'd') AS c FROM dual;

-- a quoted name is the one that the name stands for without quotes
SET ivorysql.identifier_case_switch = interchange;
SELECT dbms_assert.enquote_name('Emp') AS a, dbms_assert.enquote_name('Emp', FALSE) AS b;
SET ivorysql.identifier_case_switch = lowercase;
SELECT dbms_assert.enquote_name('Emp') AS a, dbms_assert.enquote_name('Emp', FALSE) AS b;
SET ivorysql.identifier_case_switch = normal;
SELECT dbms_assert.enquote_name('Emp') AS a, dbms_assert.enquote_name('Emp', FALSE) AS b;

-- schemas and objects
CREATE USER regress_assert_a;
CREATE USER regress_assert_b;
CREATE ROLE regress_assert_role;
CREATE SCHEMA assert_s;
GRANT USAGE ON SCHEMA assert_s TO regress_assert_a;
CREATE TABLE assert_s.open_t (a int, b int);
CREATE INDEX open_i ON assert_s.open_t (a);
CREATE TABLE assert_s.col_t (a int, b int);
CREATE TABLE assert_s.secret_t (a int);
CREATE INDEX secret_i ON assert_s.secret_t (a);
CREATE SEQUENCE assert_s.seq;
CREATE SEQUENCE assert_s.secret_seq;
CREATE VIEW assert_s.v AS SELECT * FROM assert_s.open_t;
CREATE TYPE assert_s.obj AS OBJECT (a int);
/
CREATE PROCEDURE assert_s.proc IS BEGIN NULL; END;
/
CREATE PROCEDURE assert_s.secret_proc IS BEGIN NULL; END;
/
CREATE PACKAGE assert_s.pack IS PROCEDURE p; END;
/
CREATE PACKAGE assert_s.secret_pack IS PROCEDURE p; END;
/
CREATE SYNONYM assert_s.syn FOR assert_s.open_t;
CREATE SYNONYM assert_s.secret_syn FOR assert_s.secret_t;
CREATE SYNONYM assert_s.broken_syn FOR assert_s.no_such_table;
GRANT SELECT ON assert_s.open_t, assert_s.v TO regress_assert_a;
GRANT UPDATE (b) ON assert_s.col_t TO regress_assert_a;
GRANT USAGE ON SEQUENCE assert_s.seq TO regress_assert_a;
REVOKE EXECUTE ON PROCEDURE assert_s.secret_proc() FROM PUBLIC;
GRANT EXECUTE ON PROCEDURE assert_s.proc() TO regress_assert_a;
GRANT EXECUTE ON PACKAGE assert_s.pack TO regress_assert_a;
GRANT SELECT ON assert_names TO regress_assert_a, regress_assert_b;
GRANT EXECUTE ON FUNCTION assert_result(varchar2, varchar2) TO regress_assert_a, regress_assert_b;

SELECT s, assert_result('schema', s) AS schema_name
FROM (SELECT unnest(ARRAY['assert_s', ' assert_s', '"assert_s"', 'regress_assert_a',
	'regress_assert_role', 'no_such', 'sys', NULL]) AS s) x;

-- every user sees the objects that it has a privilege on
CREATE TABLE assert_objects (n int, str varchar2(100));
INSERT INTO assert_objects SELECT row_number() OVER (), s FROM unnest(ARRAY[
	'assert_s.open_t', 'assert_s.open_t.a', 'assert_s.col_t', 'assert_s.open_i',
	'assert_s.seq', 'assert_s.v', 'assert_s.proc', 'assert_s.pack', 'assert_s.pack.p',
	'assert_s.syn', 'assert_s.secret_t', 'assert_s.secret_i', 'assert_s.secret_seq',
	'assert_s.secret_proc', 'assert_s.secret_pack', 'assert_s.secret_pack.p',
	'assert_s.secret_syn', 'assert_s.broken_syn', 'assert_s.no_such', 'assert_s',
	'open_t', ' assert_s."open_t" ', 'assert_s."no such"', 'no_such@link', 'a b',
	'dual', 'sys.dual', 'dbms_lob', 'dbms_lob.substr', 'sys.dbms_lob.substr',
	'sysdate', 'varchar2', 'number']) AS s;
GRANT SELECT ON assert_objects TO regress_assert_a, regress_assert_b;
SELECT n, str, assert_result('object', str) AS sql_object_name FROM assert_objects ORDER BY n;
SET ROLE regress_assert_a;
SELECT n, str, assert_result('object', str) AS sql_object_name FROM assert_objects ORDER BY n;
SET ROLE regress_assert_b;
SELECT n, str, assert_result('object', str) AS sql_object_name FROM assert_objects ORDER BY n;
RESET ROLE;

-- with a search path
SET search_path = assert_s, public;
SELECT dbms_assert.sql_object_name('open_t') AS a, dbms_assert.sql_object_name('OPEN_T') AS b,
	dbms_assert.sql_object_name('pack.p') AS c, dbms_assert.sql_object_name('syn') AS d;
SELECT dbms_assert.sql_object_name('"OPEN_T"');
RESET search_path;

-- the package has the rights of the caller
SELECT define_invok FROM pg_package
WHERE pkgname = 'dbms_assert' AND pkgnamespace = 'sys'::regnamespace;

-- the purpose of it all
DECLARE
	FUNCTION count_rows(tab varchar2) RETURN int IS
		n int;
	BEGIN
		EXECUTE IMMEDIATE 'SELECT count(*) FROM ' || dbms_assert.sql_object_name(tab) INTO n;
		RETURN n;
	END;
BEGIN
	RAISE NOTICE '%', count_rows('assert_s.open_t');
	RAISE NOTICE '%', count_rows('assert_s.open_t, assert_s.secret_t');
END;
/

\set VERBOSITY terse
SET client_min_messages = warning;
DROP SCHEMA assert_s CASCADE;
DROP TABLE assert_objects;
DROP TABLE assert_names;
DROP FUNCTION assert_result(varchar2, varchar2);
DROP USER regress_assert_a;
DROP USER regress_assert_b;
DROP ROLE regress_assert_role;

--
-- schema.package.function, also if the schema, the package and a table have
-- the same name, and if that is the name of the database
--
SELECT current_database() AS db \gset
CREATE SCHEMA names;
CREATE SCHEMA :"db";
CREATE PACKAGE names.names IS
	FUNCTION f(a int) RETURN varchar2;
	PROCEDURE p(a int);
END;
/
CREATE PACKAGE BODY names.names IS
	FUNCTION f(a int) RETURN varchar2 IS BEGIN RETURN 'names.names.f ' || a; END;
	PROCEDURE p(a int) IS BEGIN RAISE NOTICE 'names.names.p %', a; END;
END;
/
CREATE PACKAGE names.pack IS
	FUNCTION f(a int DEFAULT 1) RETURN varchar2;
	PROCEDURE p(a int);
END;
/
CREATE PACKAGE BODY names.pack IS
	FUNCTION f(a int DEFAULT 1) RETURN varchar2 IS BEGIN RETURN 'names.pack.f ' || a; END;
	PROCEDURE p(a int) IS BEGIN RAISE NOTICE 'names.pack.p %', a; END;
END;
/
CREATE PACKAGE :"db".:"db" IS
	FUNCTION f(a int) RETURN varchar2;
	PROCEDURE p(a int);
END;
/
CREATE PACKAGE BODY :"db".:"db" IS
	FUNCTION f(a int) RETURN varchar2 IS BEGIN RETURN 'db.db.f ' || a; END;
	PROCEDURE p(a int) IS BEGIN RAISE NOTICE 'db.db.p %', a; END;
END;
/
CREATE TABLE names.names (names int, f int);
INSERT INTO names.names VALUES (1, 2);
CREATE TABLE :"db".:"db" (f int);
INSERT INTO :"db".:"db" VALUES (3);
CREATE FUNCTION names.f(a int) RETURN varchar2 IS BEGIN RETURN 'names.f ' || a; END;
/

SET client_min_messages = notice;
SELECT names.names.f(1) AS a, names.names.f(a => 2) AS b, names.pack.f AS c,
	names.pack.f(a => 3) AS d, names.f(4) AS e FROM dual;
SELECT names.names.f AS a, names.names.names AS b, names.names.f(5) AS c FROM names.names;
SELECT :"db".:"db".f(1) AS a, :"db".:"db".f(a => 2) AS b FROM dual;
SELECT :"db".:"db".f AS a, :"db".:"db".f(4) AS b FROM :"db".:"db";
CALL names.names.p(1);
CALL names.pack.p(a => 2);
CALL :"db".:"db".p(3);
DECLARE
	r varchar2(100);
BEGIN
	r := names.names.f(1);
	RAISE NOTICE '%', r;
	r := names.pack.f(a => 2);
	RAISE NOTICE '%', r;
	names.names.p(3);
	names.pack.p(a => 4);
	r := sys.dbms_assert.enquote_name(capitalize => FALSE, str => 'a');
	RAISE NOTICE '%', r;
	SELECT names.pack.f(5) INTO r FROM dual;
	RAISE NOTICE '%', r;
END;
/

-- in the schema of the search path, the package goes before the schema
SET search_path = names, public;
SELECT names.f(1) AS a, names.names.f(2) AS b, names.pack.f(3) AS c FROM dual;
RESET search_path;

-- nothing has this name
SELECT names.no_such.f(1) FROM dual;
SELECT no_such.pack.f(1) FROM dual;
SELECT names.pack.no_such(1) FROM dual;
CALL names.no_such.p(1);
BEGIN
	names.no_such.p(1);
END;
/

SET client_min_messages = warning;
DROP SCHEMA names CASCADE;
DROP SCHEMA :"db" CASCADE;
