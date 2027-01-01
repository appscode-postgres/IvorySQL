--
-- Names of result columns that are expressions without an alias: the text of
-- the expression in capital letters and without white space, as in Oracle
--
SET ivorysql.expression_names = oracle;
CREATE TABLE cn_t (id int, a int, b varchar2(20), "Mixed" int);
INSERT INTO cn_t VALUES (1, 2, 'x', 3);
SELECT count(*), Count( * ), max(a), a+1, a  ||  'x  Y', -a, 1, 'ABC', null, 1.50, .5 FROM cn_t GROUP BY a;
SELECT t.a, "Mixed", "Mixed" + 1, (a), ((a)), (a+1), ((a) + 1), t.a + 1 FROM cn_t t;
SELECT nvl(a, 0), nvl2(a, 1, 2), decode(a, 1, 2), (SELECT max(a) FROM cn_t) FROM cn_t;
SELECT CASE WHEN id = 1 THEN 9 ELSE id END, CAST(a AS number(5)), count(*) OVER (PARTITION BY id ORDER BY a) FROM cn_t;
SELECT '', 'it''s', q'[a'b]', N'x' FROM dual;
SELECT /* c */ a /* inner */ + 1 -- tail
  FROM cn_t;
SELECT DISTINCT a
	+1 /* d */, /* e */ a + 2, /* f */ a /* g */ FROM cn_t;
SELECT rownum, level, level + 1, PRIOR a FROM cn_t CONNECT BY level < 2;
CREATE SEQUENCE cn_s;
SELECT cn_s.nextval, cn_s.currval, cn_s.nextval + 1 FROM dual;
CREATE FUNCTION cn_f0 RETURN int IS BEGIN RETURN 1; END;
/
SELECT cn_f0, cn_f0(), t.id FROM cn_t t;
UPDATE cn_t SET a = a RETURNING a + 1;

-- These names can be used
SELECT "COUNT(*)", x."MAX(A)" FROM (SELECT count( * ), max( a ) FROM cn_t) x;
WITH w AS (SELECT a+1 FROM cn_t) SELECT "A+1", "A+1" + 1 FROM w;
SELECT * FROM (SELECT a+1 FROM cn_t);
SELECT a+1 FROM cn_t UNION SELECT 1 FROM dual ORDER BY "A+1";
SELECT count(*), a FROM cn_t GROUP BY a ORDER BY "COUNT(*)";
SELECT id, CASE id WHEN 2 THEN null ELSE id END FROM cn_t ORDER BY id;

-- Tables and views need an alias
CREATE TABLE cn_c AS SELECT a, a+1 FROM cn_t;
CREATE TABLE cn_c AS SELECT sysdate FROM dual;
CREATE TABLE cn_c AS SELECT rownum FROM dual;
CREATE TABLE cn_c AS SELECT level FROM dual CONNECT BY level < 3;
CREATE TABLE cn_c AS SELECT (a), cn_f0, cn_s.nextval FROM cn_t UNION ALL SELECT a+1, 1, 2 FROM cn_t;
SELECT * FROM cn_c ORDER BY a;
DROP TABLE cn_c;
CREATE VIEW cn_v AS SELECT a, count(*) FROM cn_t GROUP BY a;
CREATE OR REPLACE VIEW cn_v AS SELECT nvl(a, 0) FROM cn_t;
CREATE FORCE VIEW cn_f AS SELECT a+1 FROM cn_t;
SELECT * FROM cn_f;
DROP VIEW cn_f;
CREATE VIEW cn_v (x) AS SELECT a+1 FROM cn_t;
CREATE VIEW cn_v2 AS SELECT * FROM (SELECT a+1 FROM cn_t);
CREATE MATERIALIZED VIEW cn_m AS SELECT count(*) FROM cn_t;
CREATE TABLE cn_c2 (x) AS SELECT a+1 FROM cn_t;
SELECT attrelid::regclass AS rel, attname FROM pg_attribute
	WHERE attrelid IN ('cn_v'::regclass, 'cn_v2'::regclass, 'cn_m'::regclass, 'cn_c2'::regclass) AND attnum > 0 ORDER BY 1;
SELECT pg_get_viewdef('cn_v2'::regclass);

-- A view doesn't change with the setting, nor when it is compiled again
SET ivorysql.expression_names = postgres;
SELECT * FROM cn_v2;
SELECT count(*), a+1 FROM cn_t GROUP BY a;
DROP VIEW cn_v;
DROP MATERIALIZED VIEW cn_m;
DROP TABLE cn_t;
SELECT * FROM cn_v2;
CREATE TABLE cn_t (id int, a int);
INSERT INTO cn_t VALUES (1, 5);
SELECT * FROM cn_v2;
CREATE TABLE cn_c AS SELECT count(*) FROM cn_t;
SELECT * FROM cn_c;

-- PL/iSQL always has Oracle's names
CREATE PACKAGE cn_p IS
	CURSOR c IS SELECT max(a), a+1 FROM cn_t GROUP BY a;
	r c%ROWTYPE;
	FUNCTION f RETURN SYS_REFCURSOR;
	PROCEDURE p;
END;
/
CREATE PACKAGE BODY cn_p IS
	FUNCTION f RETURN SYS_REFCURSOR IS
		c SYS_REFCURSOR;
	BEGIN
		OPEN c FOR 'SELECT count(*), a || ''x'' FROM cn_t GROUP BY a';
		RETURN c;
	END;
	PROCEDURE p IS
		c2 SYS_REFCURSOR := f();
		r2 RECORD;
	BEGIN
		OPEN c;
		FETCH c INTO r;
		CLOSE c;
		RAISE NOTICE '% %', r."MAX(A)", r."A+1";
		FETCH c2 INTO r2;
		RAISE NOTICE '% %', r2."COUNT(*)", r2."A||'X'";
		FOR i IN (SELECT count(*), sum(a) s FROM cn_t) LOOP
			RAISE NOTICE '% %', i."COUNT(*)", i.s;
		END LOOP;
	END;
END;
/
CALL cn_p.p();
SET ivorysql.expression_names = oracle;
CALL cn_p.p();

-- Functions in other languages always have PostgreSQL's
CREATE FUNCTION cn_sql() RETURNS int LANGUAGE sql AS 'SELECT count::int FROM (SELECT count(*) FROM cn_t) x';
/
CREATE FUNCTION cn_plpgsql() RETURNS int LANGUAGE plpgsql AS $$
DECLARE
	r record;
BEGIN
	SELECT count(*), max(a) INTO r FROM cn_t;
	RETURN r.count + r.max;
END $$;
/
SELECT cn_sql(), cn_plpgsql() FROM dual;

-- The name of a result can have any length, but elsewhere it is cut
SELECT a + 1000000001 - 1000000001 + 1000000002 - 1000000002 + 1000000003 - 1000000003 + 1000000004 FROM cn_t;
SELECT * FROM (SELECT a + 1000000001 - 1000000001 + 1000000002 - 1000000002 + 1000000003 - 1000000003 + 1000000004 FROM cn_t);
SELECT a + 1000000001 - 1000000001 + 1000000002 - 1000000002 + 1000000003 - 1000000003 + 1000000004 FROM cn_t
	ORDER BY "A+1000000001-1000000001+1000000002-1000000002+1000000003-1000000003+1000000004";
BEGIN;
DECLARE c CURSOR FOR SELECT a + 1000000001 - 1000000001 + 1000000002 - 1000000002 + 1000000003 - 1000000003 + 1000000004 FROM cn_t;
FETCH c;
COMMIT;

-- The case of the letters follows the setting for names in double quotes
SET ivorysql.identifier_case_switch = interchange;
SELECT count(*), "COUNT(*)", a || 'Bc' FROM (SELECT count(*), a FROM cn_t GROUP BY a) GROUP BY "COUNT(*)", a;
SET ivorysql.identifier_case_switch = lowercase;
SELECT count(*), "COUNT(*)", a || 'Bc' FROM (SELECT count(*), a FROM cn_t GROUP BY a) GROUP BY "COUNT(*)", a;
RESET ivorysql.identifier_case_switch;

DROP PACKAGE cn_p;
DROP FUNCTION cn_sql(), cn_plpgsql(), cn_f0();
DROP VIEW cn_v2;
DROP TABLE cn_t, cn_c, cn_c2;
DROP SEQUENCE cn_s;
RESET ivorysql.expression_names;
