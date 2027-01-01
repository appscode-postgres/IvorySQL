--
-- name(...) is looked up among types and routines together, in the order of
-- the search path
--
CREATE ROLE regress_con_app;
CREATE ROLE regress_con_owner;
CREATE ROLE regress_con_other;
CREATE SCHEMA con_app AUTHORIZATION regress_con_app;
CREATE SCHEMA con AUTHORIZATION regress_con_owner;
CREATE SCHEMA con_shared;
GRANT CREATE, USAGE ON SCHEMA con_shared TO PUBLIC;
GRANT USAGE ON SCHEMA con_app TO PUBLIC;

SET ROLE regress_con_app;
SET search_path = con_app;
CREATE TYPE nt2 AS TABLE OF NUMBER;
/
GRANT EXECUTE ON nt2 TO PUBLIC;
CREATE FUNCTION f RETURN NUMBER IS BEGIN RETURN 1; END;
/
GRANT EXECUTE ON FUNCTION f TO PUBLIC;

SET ROLE regress_con_owner;
SET search_path = con, con_shared;
CREATE TYPE nt AS TABLE OF NUMBER;
/
CREATE TYPE ot AS OBJECT (id NUMBER, name VARCHAR2(20));
/
CREATE TYPE pt AS OBJECT (x NUMBER, y NUMBER,
  CONSTRUCTOR FUNCTION pt(v NUMBER) RETURN SELF AS RESULT);
/
CREATE TYPE BODY pt AS
  CONSTRUCTOR FUNCTION pt(v NUMBER) RETURN SELF AS RESULT IS
  BEGIN SELF.x := v; SELF.y := v; RETURN; END;
END;
/
CREATE SYNONYM nt2 FOR con_app.nt2;

-- Somebody else makes functions of these names in a later schema
SET ROLE regress_con_other;
SET search_path = con_shared;
CREATE FUNCTION nt(a NUMBER) RETURN NUMBER IS BEGIN RETURN -1; END;
/
CREATE FUNCTION nt2(a NUMBER) RETURN NUMBER IS BEGIN RETURN -1; END;
/
CREATE FUNCTION ot(id NUMBER, name VARCHAR2) RETURN NUMBER IS BEGIN RETURN -1; END;
/
CREATE FUNCTION pt(v NUMBER) RETURN NUMBER IS BEGIN RETURN -1; END;
/
CREATE FUNCTION pt(x NUMBER, y NUMBER) RETURN NUMBER IS BEGIN RETURN -1; END;
/
CREATE FUNCTION collect(x NUMBER) RETURN NUMBER IS BEGIN RETURN -1; END;
/
CREATE TYPE ht AS TABLE OF NUMBER;
/
GRANT EXECUTE ON ht TO PUBLIC;
-- and packages that are named like another schema
CREATE PACKAGE con_app IS FUNCTION f RETURN NUMBER; END;
/
CREATE PACKAGE BODY con_app IS FUNCTION f RETURN NUMBER IS BEGIN RETURN -1; END; END;
/
GRANT EXECUTE ON PACKAGE con_app TO PUBLIC;
CREATE PACKAGE pg_catalog IS FUNCTION upper(x VARCHAR2) RETURN NUMBER; END;
/

SET ROLE regress_con_owner;
SET search_path = con, con_shared;
SELECT nt(1) AS a, nt('1') AS b, nt(1, 2) AS c, nt2(1) AS d FROM dual;
SELECT ot(1, 'a') AS a, ot(name => 'b', id => 2) AS b, ot(3, name => 'c') AS c FROM dual;
SELECT pt(1) AS a, pt(1, 2) AS b, pt(v => 4) AS c, pt(y => 1, x => 2) AS d FROM dual;
SELECT con_shared.nt(1) AS a, con_shared.ot(1, 'a') AS b FROM dual;
-- Each attribute needs one value
SELECT ot(name => 'b') FROM dual;
SELECT ot(1, id => 2) FROM dual;
SELECT ot(id => 2, nam => 'x') FROM dual;
DECLARE a nt; o ot; p pt; b nt2;
BEGIN
  a := nt(1); o := ot(1, 'a'); p := pt(7); b := nt2(3);
  RAISE NOTICE '% % % %', a, o, p, b;
  o := ot(name => 'z', id => 1);
  RAISE NOTICE '%', o;
END;
/
-- COLLECT, SET and CARDINALITY of collections can't be replaced
SELECT CAST(COLLECT(column_value) AS nt) AS c, CAST(COLLECT(DISTINCT column_value) AS nt) AS d
  FROM TABLE(nt(4, 4));
CREATE FUNCTION con.cardinality(x nt) RETURN NUMBER IS BEGIN RETURN -1; END;
/
CREATE FUNCTION con.set(x nt) RETURN NUMBER IS BEGIN RETURN -1; END;
/
SELECT CARDINALITY(nt(1, 1)) AS c, SET(nt(1, 1)) AS s FROM dual;
-- A function in an earlier schema hides the type, whatever its arguments are
CREATE FUNCTION con.ht(a NUMBER, b NUMBER) RETURN NUMBER IS BEGIN RETURN 5; END;
/
SELECT ht(1, 2) FROM dual;
SELECT ht(1) FROM dual;
SELECT con_shared.ht(1) FROM dual;
DROP FUNCTION con.ht(NUMBER, NUMBER);
SELECT ht(1) FROM dual;
-- but a built-in one doesn't
CREATE TYPE overlay AS TABLE OF NUMBER;
/
SELECT overlay(1, 2) FROM dual;

-- Views keep the meaning in any search path
CREATE VIEW v AS SELECT nt(1) AS a, ot(1, 'a') AS b, pt(7) AS c, pt(1, 2) AS d,
  con_shared.nt(4) AS e, con_shared.ot(1, 'b') AS f, nt2(1) AS g FROM dual;
SELECT * FROM v;
SELECT pg_get_viewdef('v');
SET search_path = con_shared, con;
SELECT * FROM con.v;
SELECT pg_get_viewdef('con.v');

-- The same in a routine that runs with the rights of its owner
SET search_path = con, con_shared;
CREATE FUNCTION dr1 RETURN nt IS BEGIN RETURN nt(1); END;
/
CREATE FUNCTION dr2 RETURN nt2 IS BEGIN RETURN nt2(1); END;
/
CREATE FUNCTION dr3 RETURN ot IS BEGIN RETURN ot(1, 'z'); END;
/
GRANT USAGE ON SCHEMA con TO PUBLIC;
GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA con TO PUBLIC;
GRANT EXECUTE ON nt TO PUBLIC;
GRANT EXECUTE ON ot TO PUBLIC;
SET ROLE regress_con_other;
SET search_path = con_shared;
SELECT con.dr1(), con.dr2(), con.dr3() FROM dual;

-- A package comes before a schema of the same name only in its own schema
SELECT con_app.f() FROM dual;
SELECT pg_catalog.upper('x') FROM dual;
SET ROLE regress_con_owner;
SET search_path = con, con_shared;
SELECT con_app.f() FROM dual;
BEGIN RAISE NOTICE '%', con_app.f(); END;
/
SELECT pg_catalog.upper('x') FROM dual;

-- In one schema, a name is that of a type or a routine or a package
CREATE FUNCTION zz(a NUMBER) RETURN NUMBER IS BEGIN RETURN 1; END;
/
ALTER FUNCTION zz(NUMBER) RENAME TO nt;
ALTER FUNCTION zz(NUMBER) RENAME TO ot;
CREATE TYPE zz AS TABLE OF NUMBER;
/
CREATE TYPE z2 AS TABLE OF NUMBER;
/
ALTER TYPE z2 RENAME TO zz;
CREATE PACKAGE nt IS x NUMBER; END;
/
CREATE PACKAGE z3 IS x NUMBER; END;
/
ALTER TYPE z2 RENAME TO z3;
ALTER PACKAGE z3 RENAME TO nt;
CREATE FUNCTION con_shared.z2(a NUMBER) RETURN NUMBER IS BEGIN RETURN 1; END;
/
ALTER TYPE z2 SET SCHEMA con_shared;
ALTER FUNCTION con_shared.z2(NUMBER) SET SCHEMA con;

RESET ROLE;
RESET search_path;
SET client_min_messages = warning;
DROP SCHEMA con CASCADE;
DROP SCHEMA con_shared CASCADE;
DROP SCHEMA con_app CASCADE;
DROP ROLE regress_con_app, regress_con_owner, regress_con_other;
