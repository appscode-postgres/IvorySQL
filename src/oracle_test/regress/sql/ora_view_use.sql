--
-- An invalid view is compiled when it is used, by anybody who may use it
--
CREATE USER regress_view_owner;
CREATE USER regress_view_owner2;
CREATE USER regress_view_user;
CREATE USER regress_view_column;
CREATE USER regress_view_none;
CREATE SCHEMA view_use AUTHORIZATION regress_view_owner;
CREATE SCHEMA view_use2 AUTHORIZATION regress_view_owner2;
CREATE SCHEMA view_user AUTHORIZATION regress_view_user;
GRANT USAGE ON SCHEMA view_use, view_use2 TO PUBLIC;
GRANT CREATE ON SCHEMA view_use TO regress_view_owner2;
CREATE VIEW public.invalid_views AS SELECT relname FROM pg_force_view JOIN pg_class c ON c.oid = fvoid
	WHERE relnamespace IN ('view_use'::regnamespace, 'view_use2'::regnamespace);
GRANT SELECT ON public.invalid_views TO PUBLIC;

SET ROLE regress_view_owner;
SET search_path = view_use, public;
CREATE TABLE base (a int, "Mixed Case" int, d date);
INSERT INTO base VALUES (1, 7, DATE '2026-03-05');
CREATE VIEW v1 AS SELECT a, "Mixed Case", d, 1.5 AS n, DATE '2026-01-02' AS d2,
	TIMESTAMP '2026-01-02 03:04:05.678' AS ts, INTERVAL '1' DAY AS i, E'a\\b' AS s FROM base
	WHERE d > TO_DATE('2025-12-31', 'YYYY-MM-DD') AND d <> DATE '2026-02-01';
CREATE VIEW v2 AS SELECT a, "Mixed Case" FROM v1;
CREATE FUNCTION f_type RETURN v2."Mixed Case"%TYPE IS
BEGIN
	RETURN 3;
END;
/
CREATE FUNCTION f_row RETURN int IS r v2%ROWTYPE;
BEGIN
	SELECT * INTO r FROM v2;
	RETURN r.a;
END;
/
GRANT SELECT ON v1, v2 TO regress_view_owner2;
GRANT SELECT, UPDATE ON v1 TO regress_view_user;
GRANT SELECT (a) ON v2 TO regress_view_column;
RESET ROLE;
SET ROLE regress_view_owner2;
SET search_path = view_use2;
CREATE VIEW w1 AS SELECT * FROM view_use.v2;
GRANT SELECT ON w1 TO regress_view_user;

-- Another user, with other objects in his search_path, and other settings
RESET ROLE;
ALTER TABLE view_use.base ALTER COLUMN "Mixed Case" TYPE varchar2(10);
SELECT * FROM public.invalid_views ORDER BY 1;
SET ROLE regress_view_none;
SELECT * FROM view_use.v1;
SELECT a FROM view_use.v2;
SET ROLE regress_view_column;
SELECT * FROM view_use.v2;
SELECT * FROM public.invalid_views ORDER BY 1;
SET ROLE regress_view_user;
CREATE TABLE view_user.base (a int, "Mixed Case" int, d date);
INSERT INTO view_user.base VALUES (99, 99, DATE '2026-03-05');
CREATE VIEW view_user.v1 AS SELECT * FROM view_user.base;
CREATE VIEW view_user.v2 AS SELECT * FROM view_user.base;
CREATE FUNCTION view_user.to_date(text, text) RETURNS date LANGUAGE sql AS 'SELECT NULL::date';
/
SET search_path = view_user, pg_catalog, sys, public;
ALTER SESSION SET nls_date_format = 'DD.MM.YY';
ALTER SESSION SET nls_numeric_characters = ',.';
ALTER SESSION SET nls_date_language = GERMAN;
ALTER SESSION SET nls_timestamp_format = 'DD HH24';
SET extra_float_digits = -5;
SET ivorysql.identifier_case_switch = interchange;
SELECT * FROM view_use2.w1;
SELECT * FROM public.invalid_views ORDER BY 1;
SET ivorysql.identifier_case_switch = normal;
RESET extra_float_digits;
ALTER SESSION SET nls_territory = AMERICA;
ALTER SESSION SET nls_date_language = AMERICAN;
ALTER SESSION SET nls_date_format = 'YYYY-MM-DD HH24:MI:SS';
ALTER SESSION SET nls_timestamp_format = 'YYYY-MM-DD HH24:MI:SS.FF6';
SELECT * FROM view_use.v1;
SELECT pg_get_viewdef('view_use.v1');
-- the right to use the view doesn't give others
SELECT * FROM view_use.base;
SELECT * FROM view_use.v2;
ALTER VIEW view_use.v1 COMPILE;
SELECT CURRENT_USER, current_setting('search_path');
RESET ROLE;

-- a privilege on a column, UPDATE, functions
ALTER TABLE view_use.base ALTER COLUMN "Mixed Case" TYPE int USING 5;
SET ROLE regress_view_column;
SELECT a FROM view_use.v2;
SET ROLE regress_view_owner;
SELECT view_use.f_type(), view_use.f_row();
RESET ROLE;
ALTER TABLE view_use.base ALTER COLUMN "Mixed Case" TYPE varchar2(10);
SET ROLE regress_view_user;
UPDATE view_use.v1 SET "Mixed Case" = 'new' WHERE a = 1;
RESET ROLE;
ALTER TABLE view_use.base ALTER COLUMN "Mixed Case" TYPE int USING 6;
SET ROLE regress_view_user;
SELECT view_use.f_type();
SET ROLE regress_view_owner;
SELECT view_use.f_type(), pg_typeof(view_use.f_type());
SELECT * FROM public.invalid_views;

-- stored queries: a materialized view, a rule and a policy
SET search_path = view_use, public;
CREATE TABLE base2 (a int, b int);
INSERT INTO base2 VALUES (1, 1), (2, 2);
CREATE VIEW s1 AS SELECT * FROM base2;
CREATE VIEW s2 AS SELECT a FROM s1;
CREATE MATERIALIZED VIEW m AS SELECT a FROM s2;
CREATE TABLE log (x int);
CREATE RULE log_ins AS ON INSERT TO log DO ALSO UPDATE base2 SET b = b + 1 WHERE a IN (SELECT a FROM s2);
CREATE TABLE secured (x int);
INSERT INTO secured VALUES (1), (3);
CREATE POLICY p ON secured USING (EXISTS (SELECT 1 FROM s2 WHERE a = x));
ALTER TABLE secured ENABLE ROW LEVEL SECURITY;
GRANT SELECT ON secured TO regress_view_user, regress_view_column;
GRANT SELECT (a) ON s2 TO regress_view_column;
CREATE OR REPLACE FORCE VIEW s1 AS SELECT * FROM base3;
REFRESH MATERIALIZED VIEW m;
CREATE TABLE base3 (a int, b int);
INSERT INTO base3 VALUES (1, 1), (3, 3);
REFRESH MATERIALIZED VIEW m;
SELECT * FROM m ORDER BY a;
SELECT * FROM public.invalid_views ORDER BY 1;
CREATE OR REPLACE FORCE VIEW s1 AS SELECT * FROM base4;
CREATE TABLE base4 (a int, b int);
INSERT INTO base4 VALUES (1, 1);
INSERT INTO log VALUES (1);
SELECT * FROM base2 ORDER BY a;
SELECT * FROM public.invalid_views ORDER BY 1;
CREATE OR REPLACE FORCE VIEW s1 AS SELECT * FROM base5;
CREATE TABLE base5 (a int, b int);
INSERT INTO base5 VALUES (3, 1);
SET ROLE regress_view_user;
SELECT * FROM secured;
SELECT * FROM public.invalid_views ORDER BY 1;
SET ROLE regress_view_column;
SELECT * FROM secured;
SELECT * FROM public.invalid_views ORDER BY 1;

-- errors: only the owner gets to know them
SET ROLE regress_view_owner;
SET search_path = view_use;
CREATE TABLE base6 (a int);
CREATE FORCE VIEW bad AS SELECT nix FROM base;
CREATE FORCE VIEW bad_cycle1 AS SELECT * FROM bad_cycle2;
CREATE FORCE VIEW bad_cycle2 AS SELECT * FROM bad_cycle1;
CREATE VIEW bad_type AS SELECT a FROM base6;
CREATE RULE bad_rule AS ON UPDATE TO bad_type DO INSTEAD INSERT INTO log VALUES (NEW.a);
GRANT SELECT ON bad, bad_cycle1, bad_type TO regress_view_user;
ALTER TABLE base6 ALTER COLUMN a TYPE varchar2(10);
SET ROLE regress_view_user;
SELECT * FROM view_use.bad;
SELECT * FROM view_use.bad_cycle1;
SELECT * FROM view_use.bad_type;
SET ROLE regress_view_owner;
SELECT * FROM bad;
ALTER VIEW bad COMPILE;
SELECT * FROM bad_type;
-- the transaction goes on
CREATE PROCEDURE handled IS n int;
BEGIN
	INSERT INTO log VALUES (2);
	EXECUTE IMMEDIATE 'SELECT count(*) FROM bad' INTO n;
EXCEPTION WHEN OTHERS THEN
	RAISE INFO '%', SQLERRM;
END;
/
CALL handled();

-- a view that is created with FORCE, by the owner of another schema
SET ROLE regress_view_owner2;
SET search_path = view_use2;
SET ivorysql.identifier_case_switch = interchange;
CREATE FORCE VIEW "own" AS SELECT "q", "Q", "Mixed" FROM "t 1";
SET ivorysql.identifier_case_switch = normal;
CREATE FORCE VIEW "Own2" AS SELECT "q", "Q", "Mixed" FROM "t 1";
CREATE FORCE VIEW view_use.own3 AS SELECT count(*) AS n FROM only_there;
GRANT SELECT ON "OWN", "Own2", view_use.own3 TO regress_view_user;
SET ROLE regress_view_user;
SET search_path = view_user;
CREATE TABLE "t 1" ("q" int, "Q" int, "Mixed" int);
CREATE TABLE only_there (a int);
SELECT * FROM view_use2."Own2";
RESET ROLE;
CREATE TABLE view_use2."t 1" ("q" int, "Q" int, "Mixed" int);
CREATE TABLE view_use2."T 1" ("q" int, "Q" int, "Mixed" int);
ALTER TABLE view_use2."t 1" OWNER TO regress_view_owner2;
ALTER TABLE view_use2."T 1" OWNER TO regress_view_owner2;
SET ROLE regress_view_user;
SELECT * FROM view_use2."Own2";
SET ivorysql.identifier_case_switch = interchange;
SELECT * FROM view_use2."own";
SET ivorysql.identifier_case_switch = normal;
SELECT pg_get_viewdef('view_use2."Own2"');
SELECT pg_get_viewdef('view_use2."OWN"');
-- names are looked up in the schema of the view, not in that of the user
SELECT * FROM view_use.own3;
-- temporary objects of the user don't count
CREATE TEMPORARY TABLE only_there (a int);
SELECT * FROM view_use.own3;
RESET ROLE;
CREATE TABLE view_use.only_there (a int);
GRANT SELECT ON view_use.only_there TO regress_view_owner2;
SET ROLE regress_view_user;
SELECT * FROM view_use.own3;
RESET ROLE;

\set VERBOSITY terse
SET client_min_messages = warning;
RESET search_path;
DROP VIEW public.invalid_views;
DROP TABLE pg_temp.only_there;
DROP SCHEMA view_use, view_use2, view_user CASCADE;
DROP USER regress_view_owner, regress_view_owner2, regress_view_user, regress_view_column, regress_view_none;
