--
-- Conditional compilation: $IF, $ERROR and the inquiry directives
--
CREATE SCHEMA plisql_condcomp;
SET search_path = plisql_condcomp, public;

CREATE PACKAGE cfg IS
  debug CONSTANT boolean := true;
  lvl CONSTANT int := 3;
  lvl2 CONSTANT pls_integer := (lvl + 1) * 2 - 1;
  nm CONSTANT varchar2(20) := 'it''s';
  nul CONSTANT boolean := NULL;
  v int := 5;
  dbl CONSTANT number := 1.5;
  today CONSTANT date := sysdate;
END;
/

-- Text that is not selected can be anything that has the right tokens.
CREATE FUNCTION f(a int) RETURN varchar2 IS
  $IF cfg.debug $THEN x int := 1; $ELSE x int := 2; $END
BEGIN
  $IF cfg.lvl2 = 8 $THEN
    nothing valid BEGIN '$END' "$END" /* $END */ -- $END
  $ELSIF cfg.lvl2 = 7 AND cfg.nm = 'it''s' $THEN
    x := x + 10;
    $IF cfg.debug $THEN $IF cfg.nul $THEN x := 0; $ELSE x := x + 1; $END $ELSE $IF $$x $THEN $END $END
  $ELSIF cfg.lvl2 = 7 $THEN
    nor this is
  $ELSE
    ( [
  $END
  RETURN x || '$IF' || q'[$IF true ' $THEN]' /* $IF */ || $q$ $IF $q$; -- $IF
END;
/
SELECT f(1) FROM dual;
-- The source remains as it is.
SELECT prosrc FROM pg_proc WHERE proname = 'f' AND pronamespace = 'plisql_condcomp'::regnamespace;

-- static expressions
CREATE PROCEDURE cond IS BEGIN
  $IF true $THEN RAISE NOTICE '1'; $END
  $IF NULL $THEN RAISE NOTICE '2'; $END
  $IF NOT cfg.nul $THEN RAISE NOTICE '3'; $END
  $IF cfg.nul IS NULL $THEN RAISE NOTICE '4'; $END
  $IF cfg.nul OR cfg.debug $THEN RAISE NOTICE '5'; $END
  $IF cfg.nul AND cfg.debug $THEN RAISE NOTICE '6'; $END
  $IF (cfg.nul AND NOT cfg.debug) IS NOT NULL $THEN RAISE NOTICE '7'; $END
  $IF 1 < 2 AND 2 <= 2 AND 3 > 2 AND 2 >= 2 AND 1 <> 2 AND 1 != 2 AND 1 ^= 2 AND 1 ~= 2 $THEN RAISE NOTICE '8'; $END
  $IF -2 * 3 + 7 = 1 AND 'b' > 'a' AND 'a' || 1 || 'b' = 'a1b' AND TO_CHAR(12) = '12' $THEN RAISE NOTICE '9'; $END
  $IF '' IS NULL AND true = true AND NOT true = false $THEN RAISE NOTICE '10'; $END
  $IF true OR false AND false $THEN RAISE NOTICE '11'; $END
  $IF $$no_such_flag $THEN RAISE NOTICE '12'; $ELSIF $$no_such_flag IS NULL $THEN RAISE NOTICE '13'; $END
  $IF DBMS_DB_VERSION.VER_LE_12 $THEN RAISE NOTICE '14'; $ELSIF sys.dbms_db_version.version >= 19 $THEN RAISE NOTICE '15'; $END
  $IF plisql_condcomp.cfg.lvl = 3 AND "cfg"."lvl" = 3 $THEN RAISE NOTICE '16'; $END
END;
/
CALL cond();

-- inquiry directives
CREATE PACKAGE p IS
  $IF cfg.debug $THEN TYPE t IS TABLE OF int; $ELSE SUBTYPE t IS int; $END
  c CONSTANT varchar2(30) := $$PLSQL_UNIT || ' ' || $$PLSQL_UNIT_TYPE;
  FUNCTION a RETURN varchar2;
  FUNCTION d(x varchar2 DEFAULT $$PLSQL_UNIT) RETURN varchar2;
END;
/
CREATE PACKAGE BODY p IS
  $IF cfg.debug $THEN
  FUNCTION a RETURN varchar2 IS
  BEGIN
    RETURN $$PLSQL_UNIT_OWNER || '.' || $$PLSQL_UNIT || ' ' || $$PLSQL_UNIT_TYPE || ' ' || $$PLSQL_LINE;
  END;
  $ELSE
  FUNCTION a RETURN varchar2 IS BEGIN RETURN 'not debug ' || $$PLSQL_LINE; END;
  $END
  FUNCTION d(x varchar2 DEFAULT $$PLSQL_UNIT) RETURN varchar2 IS BEGIN RETURN x || ' ' || c; END;
END;
/
SELECT p.a(), p.d() FROM dual;
CREATE FUNCTION a_function_with_a_long_name RETURN varchar2 IS
  PROCEDURE nested IS BEGIN RAISE NOTICE '% % line %', $$PLSQL_UNIT, $$plsql_unit_type, $$Plsql_Line; END;
BEGIN
  nested;
  RETURN CASE WHEN $$PLSQL_DEBUG THEN 'debug' END || $$PLSQL_CODE_TYPE || $$NLS_LENGTH_SEMANTICS || $$PLSQL_OPTIMIZE_LEVEL;
END;
/
SELECT a_function_with_a_long_name FROM dual;
CREATE PROCEDURE "Mixed" IS BEGIN RAISE NOTICE '% % %', $$PLSQL_UNIT, $$PLSQL_UNIT_TYPE, $$PLSQL_CCFLAGS; END;
/
CALL "Mixed"();
BEGIN
  RAISE NOTICE '% % %', $$PLSQL_UNIT, $$PLSQL_UNIT_OWNER, $$PLSQL_UNIT_TYPE;
  $IF $$PLSQL_LINE = 3 $THEN RAISE NOTICE 'line 3'; $END
  EXECUTE IMMEDIATE 'BEGIN $IF cfg.debug $THEN RAISE NOTICE ''dynamic %'', $$PLSQL_LINE; $END END;';
END;
/
CREATE TABLE tab(a int);
CREATE TRIGGER trg BEFORE INSERT ON tab FOR EACH ROW
BEGIN
  $IF cfg.debug $THEN RAISE NOTICE '% % %', $$PLSQL_UNIT, $$PLSQL_UNIT_TYPE, $$PLSQL_LINE; $END
  :new.a := :new.a + $$PLSQL_LINE;
END;
/
INSERT INTO tab VALUES (10);
SELECT * FROM tab;
CREATE TYPE ob AS OBJECT (a int $IF DBMS_DB_VERSION.VERSION > 12 $THEN , b int $END, MEMBER FUNCTION m RETURN varchar2);
/
CREATE TYPE BODY ob AS
  MEMBER FUNCTION m RETURN varchar2 IS BEGIN RETURN $$PLSQL_UNIT || ' ' || $$PLSQL_UNIT_TYPE $IF cfg.debug $THEN || ' ' || self.b $END; END;
END;
/
DECLARE o ob := ob(1, 2); BEGIN RAISE NOTICE '%', o.m(); END;
/
WITH FUNCTION w RETURN varchar2 IS BEGIN $IF cfg.debug $THEN RETURN 'debug'; $ELSE RETURN 'no'; $END END; SELECT w() FROM dual;
/
-- a dollar-quoted body; $$ is a quote there, unless it is a directive
DO $do$ BEGIN $IF cfg.debug $THEN RAISE NOTICE '% %', $$PLSQL_LINE, $$plsql$$; $END END $do$;

-- A change of the constants has an effect at once.
CREATE PACKAGE cfg2 IS dbg CONSTANT boolean := NOT cfg.debug; END;
/
CREATE FUNCTION g RETURN varchar2 IS BEGIN $IF cfg2.dbg $THEN RETURN 'yes'; $ELSE RETURN 'no'; $END END;
/
SELECT g(), p.a(), f(1) FROM dual;
CREATE OR REPLACE PACKAGE cfg IS
  debug CONSTANT boolean := false; lvl2 CONSTANT int := 7; nm CONSTANT varchar2(9) := 'it''s';
END;
/
SELECT g(), f(1) FROM dual;
INSERT INTO tab VALUES (20);
\c
SET search_path = plisql_condcomp, public;
SELECT g(), p.a(), f(1) FROM dual;

-- The parameters are resolved when the unit is created.
CREATE FUNCTION hdr(a int $IF DBMS_DB_VERSION.VER_LE_12 $THEN , b int $END) RETURN int IS BEGIN RETURN a; END;
/
SELECT hdr(1) FROM dual;
CREATE FUNCTION hdr2(a int $IF cfg.debug $THEN , b int $END) RETURN int IS BEGIN RETURN a; END;
/

-- errors
BEGIN
  $IF cfg.debug $THEN $ERROR 'not this one' $END $END
  $IF NOT cfg.debug $THEN $ERROR 'line ' || $$PLSQL_LINE || ' needs debug' $END $END
  NULL;
END;
/
CREATE PROCEDURE err IS BEGIN
  $ERROR 'é' || cfg.nm $END
END;
/
BEGIN $IF cfg.nope $THEN $END NULL; END;
/
BEGIN $IF nope $THEN $END NULL; END;
/
CREATE PACKAGE vars IS v int := 1; c CONSTANT number := 1.5; d CONSTANT date := sysdate; f CONSTANT int := abs(-1); END;
/
BEGIN $IF vars.v = 1 $THEN $END NULL; END;
/
BEGIN $IF vars.c = 1 $THEN $END NULL; END;
/
BEGIN $IF vars.d IS NULL $THEN $END NULL; END;
/
BEGIN $IF vars.f = 1 $THEN $END NULL; END;
/
BEGIN $IF 1 $THEN $END NULL; END;
/
BEGIN $IF 1 = 'a' $THEN $END NULL; END;
/
BEGIN $IF 'é' = 'é' AND 1 + true = 2 $THEN $END NULL; END;
/
BEGIN $IF 2000000000 + 2000000000 > 1 $THEN $END NULL; END;
/
BEGIN $IF true $THEN NULL; END;
/
BEGIN $IF true NULL; $END END;
/
BEGIN $IF true $THEN NULL; $ELSE $ELSE $END END;
/
BEGIN $IF true $THEN NULL; $ELSE $ELSIF true $THEN $END END;
/
BEGIN $IF true $THEN NULL; $END $END END;
/
BEGIN $ELSE NULL; END;
/
BEGIN $IF (true $THEN NULL; $END END;
/
-- the position and the line are those in the source
DO $do$
BEGIN
  $IF cfg.debug $THEN é $ELSE RAISE NOTICE '%', $$PLSQL_UNIT_TYPE || $$PLSQL_UNIT_TYPE; syntax error; $END
END $do$;
CREATE PACKAGE selfp IS a CONSTANT int := 1; $IF selfp.a = 1 $THEN b int; $END END;
/

-- rights, and the schema where names are looked up
CREATE USER condcomp_joe;
CREATE SCHEMA condcomp_other;
CREATE PACKAGE condcomp_other.cfg IS debug CONSTANT boolean := true; END;
/
CREATE PACKAGE condcomp_other.cfg3 IS dbg CONSTANT boolean := cfg.debug; END;
/
GRANT USAGE ON SCHEMA plisql_condcomp, condcomp_other TO condcomp_joe;
GRANT EXECUTE ON PACKAGE condcomp_other.cfg3 TO condcomp_joe;
REVOKE EXECUTE ON PACKAGE cfg FROM PUBLIC;
REVOKE EXECUTE ON PACKAGE condcomp_other.cfg FROM PUBLIC;
SET ROLE condcomp_joe;
BEGIN $IF cfg.debug $THEN $END NULL; END;
/
BEGIN $IF condcomp_other.cfg3.dbg $THEN RAISE NOTICE 'the other cfg'; $ELSE RAISE NOTICE 'the wrong cfg'; $END END;
/
SELECT g() FROM dual;
RESET ROLE;
DROP SCHEMA condcomp_other CASCADE;
SET client_min_messages = warning;
DROP SCHEMA plisql_condcomp CASCADE;
DROP USER condcomp_joe;
