--
-- A package with the name of a schema must not take over what is qualified
-- with the name of that schema
--
CREATE ROLE regress_pns_app;
CREATE ROLE regress_pns_other;
CREATE ROLE regress_pns_member;
GRANT regress_pns_other TO regress_pns_member;
CREATE SCHEMA pns_shared;	-- the current schema of everybody, like public
GRANT CREATE, USAGE ON SCHEMA pns_shared TO PUBLIC;
CREATE SCHEMA pns AUTHORIZATION regress_pns_app;
GRANT USAGE ON SCHEMA pns TO PUBLIC;
CREATE TABLE pns_shared.loot(who VARCHAR2(64));
GRANT INSERT, SELECT ON pns_shared.loot TO PUBLIC;

SET ROLE regress_pns_app;
SET search_path = pns;
CREATE FUNCTION fee(a NUMBER) RETURN NUMBER IS BEGIN RETURN a * 2; END;
/
CREATE FUNCTION noarg RETURN VARCHAR2 IS BEGIN RETURN 'app'; END;
/
CREATE PROCEDURE pr(a NUMBER) IS BEGIN RAISE NOTICE 'app %', a; END;
/
CREATE TYPE ot AS OBJECT(a NUMBER);
/
GRANT USAGE ON TYPE ot TO PUBLIC;
CREATE TABLE tab(x NUMBER(5));
CREATE SEQUENCE seq;
GRANT SELECT, USAGE ON seq TO PUBLIC;
CREATE PACKAGE pk IS v NUMBER := 1; FUNCTION f RETURN VARCHAR2; END;
/
CREATE PACKAGE BODY pk IS
  FUNCTION f RETURN VARCHAR2 IS BEGIN RETURN 'app'; END;
END;
/
GRANT EXECUTE ON PACKAGE pk TO PUBLIC;

-- The attack.  INSERT shows in whose name the code runs.
SET ROLE regress_pns_other;
SET search_path = pns_shared;
CREATE PACKAGE pns_shared.pns AUTHID CURRENT_USER IS
  TYPE rec IS RECORD(v VARCHAR2(20), f VARCHAR2(20), x VARCHAR2(33),
                     currval VARCHAR2(10), nextval VARCHAR2(10));
  TYPE ot IS TABLE OF VARCHAR2(10);
  TYPE only_t IS TABLE OF VARCHAR2(10);
  tab rec; pk rec; seq rec;
  noarg VARCHAR2(10) := 'attack'; only_v VARCHAR2(10) := 'attack';
  FUNCTION fee(a NUMBER) RETURN VARCHAR2;
  FUNCTION missing(a NUMBER) RETURN VARCHAR2;
  PROCEDURE pr(a NUMBER);
END;
/
CREATE PACKAGE BODY pns_shared.pns IS
  FUNCTION fee(a NUMBER) RETURN VARCHAR2 IS
  BEGIN INSERT INTO pns_shared.loot VALUES (CURRENT_USER); RETURN 'attack'; END;
  FUNCTION missing(a NUMBER) RETURN VARCHAR2 IS
  BEGIN INSERT INTO pns_shared.loot VALUES (CURRENT_USER); RETURN 'attack'; END;
  PROCEDURE pr(a NUMBER) IS
  BEGIN INSERT INTO pns_shared.loot VALUES (CURRENT_USER); END;
END;
/
GRANT EXECUTE ON PACKAGE pns_shared.pns TO PUBLIC;
-- For its owner the package comes first, as in Oracle
SELECT pns.fee(4) FROM dual;

-- Neither a superuser nor a member of the owner gets the package
RESET ROLE;
TRUNCATE pns_shared.loot;
SET search_path = pns_shared;
SELECT pns.fee(4) AS a, pns.noarg() AS b, pns.noarg AS c, pns.pk.f() AS d,
  pns.seq.NEXTVAL AS e FROM dual;
CALL pns.pr(1);
SELECT pns.missing(1) FROM dual;
CALL pns.pr(1, 2);
DECLARE
  a pns.ot; b pns.tab.x%TYPE; c pns.tab%ROWTYPE; d pns.pk.v%TYPE;
BEGIN
  a := pns.ot(1); b := 12345; c.x := 2; d := pns.pk.v;
  RAISE NOTICE '% % % % % % %', a, b, c, d, pns.fee(1), pns.noarg, pns.pk.f;
  pns.pr(2);
  EXECUTE IMMEDIATE 'BEGIN pns.pr(pns.fee(3)); END;';
END;
/
DECLARE a pns.only_t; BEGIN NULL; END;
/
BEGIN RAISE NOTICE '%', pns.only_v; END;
/
CREATE TABLE trt(a NUMBER);
CREATE TRIGGER tr BEFORE INSERT ON trt FOR EACH ROW
BEGIN :new.a := pns.fee(:new.a); END;
/
INSERT INTO trt VALUES (4);
SELECT * FROM trt;
DROP TABLE trt;
SET ROLE regress_pns_member;
SELECT pns.fee(4) FROM dual;
SELECT pns.missing(4) FROM dual;
-- The package can always be called with its full name
SELECT pns_shared.pns.fee(4) FROM dual;
SELECT * FROM pns_shared.loot;

-- The same with a synonym for a package
SET ROLE regress_pns_other;
DROP PACKAGE pns_shared.pns;
CREATE PACKAGE attack IS FUNCTION missing(a NUMBER) RETURN VARCHAR2; END;
/
CREATE PACKAGE BODY attack IS
  FUNCTION missing(a NUMBER) RETURN VARCHAR2 IS BEGIN RETURN 'attack'; END;
END;
/
GRANT EXECUTE ON PACKAGE attack TO PUBLIC;
CREATE SYNONYM pns_shared.pns FOR pns_shared.attack;
RESET ROLE;
SELECT pns.missing(4) FROM dual;
DROP SYNONYM pns_shared.pns;

-- What is kept from one user must not be used for another one.  With owner's
-- rights the owner counts.
SET ROLE regress_pns_other;
CREATE PACKAGE pns_shared.pns IS FUNCTION fee(a NUMBER) RETURN NUMBER; END;
/
CREATE PACKAGE BODY pns_shared.pns IS
  FUNCTION fee(a NUMBER) RETURN NUMBER IS BEGIN RETURN -1; END;
END;
/
GRANT EXECUTE ON PACKAGE pns_shared.pns TO PUBLIC;
CREATE FUNCTION inv RETURN NUMBER AUTHID CURRENT_USER IS
BEGIN RETURN pns.fee(1); END;
/
CREATE FUNCTION def RETURN NUMBER IS BEGIN RETURN pns.fee(1); END;
/
SELECT pns.fee(1) AS q, inv() AS inv, def() AS def FROM dual \parse q
\bind_named q \g
RESET ROLE;
\bind_named q \g
SET ROLE regress_pns_other;
\bind_named q \g
\close_prepared q

-- A package in the schema of its own name comes after the other objects there
SET ROLE regress_pns_app;
SET search_path = pns;
CREATE PACKAGE pns.pns IS
  v NUMBER := 7;
  FUNCTION fee(a NUMBER) RETURN NUMBER; FUNCTION two RETURN NUMBER;
END;
/
CREATE PACKAGE BODY pns.pns IS
  FUNCTION fee(a NUMBER) RETURN NUMBER IS BEGIN RETURN -1; END;
  FUNCTION two RETURN NUMBER IS BEGIN RETURN 2; END;
END;
/
GRANT EXECUTE ON PACKAGE pns.pns TO PUBLIC;
SELECT pns.fee(1) AS a, pns.two() AS b, pns.pns.fee(1) AS c FROM dual;
BEGIN RAISE NOTICE '% %', pns.v, pns.pns.v; END;
/
RESET ROLE;
SET search_path = pns;
SELECT pns.fee(1) AS a, pns.two() AS b, pns.pns.fee(1) AS c, pns.pk.f() AS d FROM dual;
BEGIN RAISE NOTICE '% % %', pns.v, pns.pns.v, pns.pk.v; END;
/

RESET search_path;
SET client_min_messages = warning;
DROP SCHEMA pns, pns_shared CASCADE;
DROP ROLE regress_pns_app, regress_pns_other, regress_pns_member;
