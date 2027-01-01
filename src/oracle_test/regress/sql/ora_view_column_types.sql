--
-- The columns of a view that is compiled again can have other types
--
CREATE SCHEMA view_types;
SET search_path = view_types, public;
CREATE USER regress_view_types;
GRANT USAGE ON SCHEMA view_types TO regress_view_types;

-- All views that depend on the column become invalid, on all levels
CREATE TABLE base (a int, b int);
INSERT INTO base VALUES (1, 7);
CREATE VIEW v1 AS SELECT * FROM base;
CREATE VIEW v2 AS SELECT a, nvl(a, 0) AS c, b FROM v1;
CREATE VIEW v3 AS SELECT v2.c, v1.b, v2.b || v1.b AS d FROM v2, v1;
CREATE VIEW v_row AS SELECT (v1).b AS b FROM v1;
CREATE VIEW v_other AS SELECT 1 AS one;
ALTER TABLE base ALTER COLUMN b TYPE varchar2(10);
SELECT relname, relnatts, pg_get_viewdef(oid) LIKE 'CREATE FORCE VIEW%' AS invalid FROM pg_class
	WHERE relnamespace = 'view_types'::regnamespace AND relkind = 'v' ORDER BY relname COLLATE "C";
UPDATE base SET b = 'abc';
SELECT * FROM v3;
SELECT * FROM v_row;
\d v3
-- the other order: first the view that the others use
ALTER TABLE base ALTER COLUMN b TYPE int USING 8;
SELECT * FROM v1;
SELECT * FROM v_row;
SELECT * FROM v3;
-- b + 1 isn't possible for a date
CREATE VIEW v_plus AS SELECT a, b + 1 AS c FROM v1;
CREATE VIEW v_plus2 AS SELECT c FROM v_plus;
ALTER TABLE base ALTER COLUMN b TYPE boolean USING true;
SELECT * FROM v_plus2;
ALTER TABLE base ALTER COLUMN b TYPE int USING 9;
SELECT * FROM v_plus2;

-- the same when a view is replaced, and when its table is created again
CREATE OR REPLACE FORCE VIEW v1 AS SELECT * FROM base2;
CREATE TABLE base2 (a int, b varchar2(10));
INSERT INTO base2 VALUES (2, 'base2');
SELECT * FROM v3;
DROP TABLE base2;
CREATE TABLE base2 (a int, b int);
INSERT INTO base2 VALUES (3, 3);
SELECT * FROM v3;
ALTER TABLE base2 DROP COLUMN b;
ALTER TABLE base2 ADD b varchar2(10) DEFAULT 'new';
SELECT * FROM v3;

-- Refuse to change a type that a materialized view uses
CREATE TABLE mbase (a int, b int, g int GENERATED ALWAYS AS (a + 1) STORED);
INSERT INTO mbase VALUES (1, 7);
CREATE MATERIALIZED VIEW m1 AS SELECT b FROM mbase;
ALTER TABLE mbase ALTER COLUMN b TYPE varchar2(10);
DROP MATERIALIZED VIEW m1;
CREATE VIEW mv1 AS SELECT * FROM mbase;
CREATE VIEW mv2 AS SELECT * FROM mv1;
CREATE MATERIALIZED VIEW m2 AS SELECT b, g FROM mv2;
ALTER TABLE mbase ALTER COLUMN b TYPE varchar2(10);
SELECT pg_get_viewdef('mv1') LIKE 'CREATE FORCE VIEW%' AS invalid;
-- a new expression doesn't change the type
ALTER TABLE mbase ALTER COLUMN g SET EXPRESSION AS (a + 2);
REFRESH MATERIALIZED VIEW m2;
SELECT * FROM m2;
SELECT * FROM mv2;
CREATE OR REPLACE FORCE VIEW mv1 AS SELECT * FROM mbase2;
REFRESH MATERIALIZED VIEW m2;
CREATE TABLE mbase2 (a int, b varchar2(10), g int);
INSERT INTO mbase2 VALUES (1, 'x', 1);
SELECT * FROM mv1;
SELECT * FROM mv2;
DROP TABLE mbase2;
CREATE TABLE mbase2 (a int, b int, g int);
INSERT INTO mbase2 VALUES (1, 8, 1);
SELECT * FROM mv1;
SELECT * FROM mv2;
REFRESH MATERIALIZED VIEW m2;
SELECT * FROM m2;

-- Other objects that depend on the columns
CREATE TABLE obase (a int, b int);
INSERT INTO obase VALUES (1, 7);
CREATE TABLE log (x int);
CREATE VIEW o1 AS SELECT * FROM obase;
CREATE RULE o1_upd AS ON UPDATE TO o1 DO INSTEAD INSERT INTO log VALUES (NEW.b + 1);
CREATE RULE o1_del AS ON DELETE TO o1 DO INSTEAD INSERT INTO log VALUES (OLD.a);
ALTER TABLE obase ALTER COLUMN b TYPE varchar2(10);
SELECT * FROM o1;
DROP RULE o1_upd ON o1;
SELECT * FROM o1;
DELETE FROM o1;
SELECT * FROM log;
-- the same types again are fine
CREATE RULE o1_upd AS ON UPDATE TO o1 DO INSTEAD INSERT INTO log VALUES (length(NEW.b));
DROP TABLE obase;
CREATE TABLE obase (a int, b varchar2(10));
INSERT INTO obase VALUES (1, 'abc');
UPDATE o1 SET b = 'abcd';
SELECT * FROM log;
-- a table that has the row type of the view
CREATE TABLE otab (r o1);
ALTER TABLE obase ALTER COLUMN b TYPE int USING 7;
SELECT * FROM o1;
DROP TABLE otab;
DROP RULE o1_upd ON o1;
SELECT * FROM o1;
-- the whole row in a policy
CREATE TABLE secured (x int);
INSERT INTO secured VALUES (1);
CREATE POLICY p ON secured USING (EXISTS (SELECT 1 FROM o1 WHERE (o1).b = 7));
ALTER TABLE secured ENABLE ROW LEVEL SECURITY;
GRANT SELECT ON secured, o1 TO regress_view_types;
SET ROLE regress_view_types;
SELECT * FROM secured;
RESET ROLE;
ALTER TABLE obase ALTER COLUMN b TYPE varchar2(10);
SET ROLE regress_view_types;
SELECT * FROM secured;
RESET ROLE;
SELECT * FROM o1;
SET ROLE regress_view_types;
SELECT * FROM secured;
SET ivorysql.compatible_mode = pg;
SELECT * FROM secured;
RESET ROLE;
SET ivorysql.compatible_mode = oracle;
ALTER TABLE obase ALTER COLUMN b TYPE int USING 7;
SELECT * FROM o1;
SET ROLE regress_view_types;
SELECT * FROM secured;
RESET ROLE;

-- Objects that were not invalidated, as in databases of earlier versions: the
-- types are checked when the view is used
CREATE TABLE gbase (a int, b int);
INSERT INTO gbase VALUES (1, 7);
CREATE VIEW g1 AS SELECT * FROM gbase;
CREATE VIEW g2 AS SELECT a, b + 1 AS c FROM g1;
CREATE VIEW g3 AS SELECT (g1).b AS b FROM g1;
CREATE VIEW g4 AS SELECT a FROM g1;
CREATE VIEW g5 AS SELECT 1 AS one WHERE EXISTS (SELECT 1 FROM gbase x WHERE EXISTS (SELECT 1 FROM g1 WHERE g1.b = x.a AND x.a IN (SELECT g1.b)));
CREATE RULE g1_upd AS ON UPDATE TO g1 DO INSTEAD INSERT INTO log VALUES (NEW.b + 1);
CREATE FUNCTION g1_ins() RETURNS void LANGUAGE sql BEGIN ATOMIC UPDATE g4 SET a = 2; INSERT INTO g1 (b) VALUES (1); DELETE FROM g1 WHERE b = 1; END;
/
DELETE FROM pg_depend WHERE refobjid = 'g1'::regclass AND deptype = 'n';
ALTER TABLE gbase ALTER COLUMN b TYPE varchar2(10);
SELECT * FROM g1;
SELECT * FROM g2;
SELECT * FROM g3;
SELECT * FROM g4;
SELECT * FROM g5;
UPDATE g1 SET a = 1;
SELECT g1_ins();
SET ivorysql.compatible_mode = pg;
SELECT * FROM g2;
SELECT * FROM g3;
UPDATE g1 SET a = 1;
SET ivorysql.compatible_mode = oracle;
CREATE OR REPLACE VIEW g2 AS SELECT a, length(b) + 0 AS c FROM g1;
SELECT * FROM g2;

-- PL/iSQL routines are compiled again
CREATE TABLE pbase (a int, b int);
INSERT INTO pbase VALUES (1, 7);
CREATE VIEW p1 AS SELECT * FROM pbase;
CREATE VIEW p2 AS SELECT * FROM p1;
CREATE FUNCTION f_row RETURN varchar2 IS r p2%ROWTYPE;
BEGIN
	SELECT * INTO r FROM p2;
	RETURN r.b || '!';
END;
/
CREATE FUNCTION f_type RETURN p2.b%TYPE IS r p2.b%TYPE;
BEGIN
	SELECT b INTO r FROM p2;
	RETURN r;
END;
/
CREATE FUNCTION f_arg(x p2.b%TYPE) RETURN varchar2 IS
BEGIN
	RETURN 'got ' || x;
END;
/
CREATE PACKAGE pkg IS
	FUNCTION g RETURN p2.b%TYPE;
END;
/
CREATE PACKAGE BODY pkg IS
	FUNCTION g RETURN p2.b%TYPE IS r p2.b%TYPE;
	BEGIN
		SELECT b INTO r FROM p2;
		RETURN r;
	END;
END;
/
CREATE VIEW p_calls AS SELECT f_type() AS t, f_arg(7) AS a FROM dual;
CREATE VIEW p_pkg AS SELECT pkg.g() AS t FROM dual;
CREATE VIEW p_self AS SELECT p2.b, f_type() AS t FROM p2;
CREATE MATERIALIZED VIEW p_mat AS SELECT f_type() AS t FROM dual;
CREATE TABLE p_def (x int DEFAULT f_type(), y int);
INSERT INTO p_def (y) VALUES (1);
SELECT f_row(), f_type(), f_arg(7);
SELECT * FROM p_calls;
ALTER TABLE pbase ALTER COLUMN b TYPE varchar2(10) USING 'abc';
SELECT * FROM p2;
SELECT f_row(), f_type(), f_arg('abc');
SELECT * FROM p_calls;
SELECT * FROM p_pkg;
SELECT * FROM p_self;
REFRESH MATERIALIZED VIEW p_mat;
INSERT INTO p_def (y) VALUES (2);
SET ivorysql.compatible_mode = pg;
SELECT * FROM p_calls;
REFRESH MATERIALIZED VIEW p_mat;
INSERT INTO p_def (y) VALUES (2);
SET ivorysql.compatible_mode = oracle;
ALTER TABLE p_def ALTER COLUMN x SET DEFAULT length(f_type());
INSERT INTO p_def (y) VALUES (2);
SELECT * FROM p_def;
SELECT * FROM p_mat;

-- Functions with the type of a variable of a package
CREATE PACKAGE types_pkg IS
	v1 int;
	v2 int;
END;
/
CREATE FUNCTION f_pkg1(x types_pkg.v1%TYPE) RETURN types_pkg.v1%TYPE IS
BEGIN
	RETURN x;
END;
/
CREATE FUNCTION f_pkg2 RETURN types_pkg.v2%TYPE IS
BEGIN
	RETURN 2;
END;
/
CREATE VIEW t1 AS SELECT f_pkg1(23) AS a FROM dual;
CREATE VIEW t2 AS SELECT a, a || '!' AS b FROM t1;
CREATE VIEW t3 AS SELECT f_pkg2() AS a FROM dual;
CREATE VIEW t4 AS SELECT f_pkg1(24) AS a FROM dual;
CREATE MATERIALIZED VIEW t5 AS SELECT a FROM t4;
-- the same types
CREATE OR REPLACE PACKAGE types_pkg IS
	v0 int;
	v1 int;
	v2 int;
END;
/
SELECT relname FROM pg_force_view JOIN pg_class c ON c.oid = fvoid WHERE relname IN ('t1', 't2', 't3', 't4');
CREATE OR REPLACE PACKAGE types_pkg IS
	v1 varchar2(10);
END;
/
SELECT relname FROM pg_force_view JOIN pg_class c ON c.oid = fvoid WHERE relname IN ('t1', 't2', 't3', 't4') ORDER BY relname COLLATE "C";
SELECT * FROM t2;
SELECT * FROM t3;
SELECT * FROM t4;
REFRESH MATERIALIZED VIEW t5;

-- An invalid view in PostgreSQL mode
CREATE FORCE VIEW inv (a, b) AS SELECT x, y FROM missing;
CREATE VIEW inv2 AS SELECT * FROM v_other;
SET ivorysql.compatible_mode = pg;
SELECT * FROM inv;
SELECT count(*) FROM inv;
INSERT INTO inv DEFAULT VALUES;
UPDATE inv SET a = 1;
DELETE FROM inv;
ALTER VIEW inv SET (security_barrier = true);
BEGIN;
LOCK TABLE inv;
ROLLBACK;
SELECT table_name, is_updatable, is_insertable_into FROM information_schema.views
	WHERE table_schema = 'view_types' AND substr(table_name, 1, 3) = 'inv' ORDER BY 1;
SELECT pg_get_viewdef('inv');
ALTER TABLE base ALTER COLUMN b TYPE numeric;
ALTER TABLE mbase ALTER COLUMN b TYPE numeric;
SET ivorysql.compatible_mode = oracle;
SELECT * FROM inv;
-- options can only be set while the view is valid
ALTER VIEW inv SET (security_barrier = true);
CREATE FORCE VIEW inv3 WITH (security_invoker = true) AS SELECT x FROM missing;
CREATE TABLE missing (x int, y int);
ALTER VIEW inv3 COMPILE;
ALTER VIEW inv COMPILE;
ALTER VIEW inv SET (security_barrier = true);
ALTER VIEW inv3 RESET (security_invoker);
ALTER TABLE missing ALTER COLUMN x TYPE varchar2(10);
SELECT * FROM inv;
SELECT * FROM inv3;
SELECT relname, reloptions FROM pg_class WHERE relnamespace = 'view_types'::regnamespace
	AND substr(relname, 1, 3) = 'inv' ORDER BY 1;

-- The definition of an invalid view that gets another name or schema
CREATE SCHEMA view_types2;
CREATE SCHEMA "View ""3";
CREATE FORCE VIEW n1 AS SELECT * FROM view_types.missing2;
CREATE OR REPLACE FORCE VIEW view_types . /* a comment */ "N ""2" /* another */ (x, "Y") AS SELECT * FROM view_types.missing2;
CREATE FORCE VIEW n3 AS SELECT 'n3' AS n3 FROM view_types.missing2 n3;
CREATE VIEW n4 AS SELECT n4.* FROM missing n4;
ALTER TABLE missing ALTER COLUMN y TYPE varchar2(10);
SELECT pg_get_viewdef('n3');
ALTER VIEW n1 RENAME TO "N1 new";
ALTER VIEW "N ""2" SET SCHEMA view_types2;
ALTER VIEW n3 RENAME TO n3b;
ALTER VIEW n3b SET SCHEMA "View ""3";
ALTER VIEW n4 RENAME TO n4b;
ALTER SCHEMA view_types2 RENAME TO view_types4;
SELECT pg_get_viewdef('"N1 new"');
SELECT pg_get_viewdef('view_types4."N ""2"');
SELECT pg_get_viewdef('"View ""3".n3b');
SELECT pg_get_viewdef('n4b');
SET ivorysql.identifier_case_switch = interchange;
CREATE FORCE VIEW view_types."case1" AS SELECT * FROM view_types.missing2;
SET ivorysql.identifier_case_switch = lowercase;
CREATE FORCE VIEW view_types."CASE2" AS SELECT * FROM view_types.missing2;
SET ivorysql.identifier_case_switch = normal;
ALTER VIEW "CASE1" RENAME TO "Case1b";
ALTER VIEW case2 RENAME TO case2b;
SELECT pg_get_viewdef('"Case1b"');
SELECT pg_get_viewdef('case2b');
CREATE TABLE missing2 (x int, y int);
INSERT INTO missing2 VALUES (1, 2);
SELECT * FROM "N1 new";
SELECT * FROM view_types4."N ""2";
SELECT * FROM "View ""3".n3b;
SELECT * FROM n4b;
SELECT * FROM "Case1b";
SELECT * FROM case2b;

\set VERBOSITY terse
SET client_min_messages = warning;
DROP SCHEMA view_types, view_types4, "View ""3" CASCADE;
DROP USER regress_view_types;
