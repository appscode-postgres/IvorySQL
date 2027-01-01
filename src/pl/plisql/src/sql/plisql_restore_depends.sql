--
-- With check_function_bodies off, as in a restore, routines and packages are
-- stored without checks, but still record what they depend on as far as
-- possible.  pg_dump needs that to put them into the right order.
--
CREATE SCHEMA restoredep;
SET search_path = restoredep;
CREATE VIEW refs AS
  SELECT DISTINCT pg_describe_object(classid, objid, 0) AS object,
         pg_describe_object(refclassid, refobjid, 0) AS needs
  FROM pg_depend
  WHERE refclassid IN ('pg_class'::regclass, 'pg_package'::regclass)
    AND classid IN ('pg_proc'::regclass, 'pg_package'::regclass, 'pg_package_body'::regclass)
    AND pg_describe_object(refclassid, refobjid, 0) LIKE '%rd_%';
CREATE TABLE rd_tab (id NUMBER, name VARCHAR2(20));
SET check_function_bodies = off;
-- in the signature, and in the body
CREATE FUNCTION rd_f1(x rd_tab.id%TYPE) RETURN rd_tab%ROWTYPE IS
  r rd_tab%ROWTYPE;
BEGIN
  RETURN r;
END;
/
CREATE FUNCTION rd_f2 RETURN int IS
  v rd_tab.name%TYPE;
BEGIN
  RETURN 1;
END;
/
CREATE PACKAGE rd_pkg IS
  v rd_tab.name%TYPE;
  FUNCTION g(x rd_tab.id%TYPE) RETURN int;
END;
/
CREATE PACKAGE BODY rd_pkg IS
  FUNCTION g(x rd_tab.id%TYPE) RETURN int IS r rd_tab%ROWTYPE; BEGIN RETURN 1; END;
END;
/
CREATE FUNCTION rd_f3(x rd_pkg.v%TYPE) RETURN int IS
BEGIN
  RETURN 1;
END;
/
-- a body that can't be compiled is accepted, and the signature still counts
CREATE FUNCTION rd_f4(x rd_tab.id%TYPE) RETURN int IS
  v rd_missing.id%TYPE;
BEGIN
  RETURN 1;
END;
/
CREATE PACKAGE rd_bad IS
  v rd_missing.id%TYPE;
END;
/
SELECT * FROM refs ORDER BY object COLLATE "C", needs COLLATE "C";
-- the search_path of a restore is empty; packages find their own schema
SET ivorysql.enable_emptystring_to_NULL = off;
SET search_path = '';
CREATE PACKAGE restoredep.rd_pkg2 IS
  v rd_tab.name%TYPE;
END;
/
RESET ivorysql.enable_emptystring_to_NULL;
SET search_path = restoredep;
SELECT * FROM refs WHERE object LIKE '%rd_pkg2%';
-- an error that is swallowed must not leave anything behind
SELECT rd_f4(1) FROM dual;
SELECT rd_f2() FROM dual;
RESET check_function_bodies;
-- signatures keep the schema of the table, but show it only when needed
SELECT 'rd_f1'::regproc::regprocedure;
SET search_path = public;
SELECT pg_get_function_arguments('restoredep.rd_f1'::regproc);
SET search_path = restoredep;
SELECT pg_get_function_arguments('rd_f1'::regproc);

RESET search_path;
DROP SCHEMA restoredep CASCADE;
