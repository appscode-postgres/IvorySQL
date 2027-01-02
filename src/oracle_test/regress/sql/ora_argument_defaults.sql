--
-- Defaults of arguments if arguments without a default follow, also OUT
-- arguments: what the server prints must be what was created.
--
CREATE SCHEMA ad;
SET search_path = ad;
CREATE PROCEDURE ad1 (a IN NUMBER, d VARCHAR2 DEFAULT 'x, y) DEFAULT 1', e OUT NUMBER) IS BEGIN e := a * 100 + LENGTH(d); END;
/
CREATE PROCEDURE ad2 (a IN NUMBER, b OUT VARCHAR2, c IN OUT NUMBER, d NUMBER DEFAULT 5, e OUT NUMBER) IS BEGIN b := 'b'; c := c + 1; e := a * 10 + d; END;
/
CREATE PROCEDURE ad3 (a IN NUMBER, c NUMBER DEFAULT 1, d NUMBER DEFAULT 2, e OUT NUMBER) IS BEGIN e := a * 100 + c * 10 + d; END;
/
CREATE PROCEDURE ad4 (d NUMBER DEFAULT 1, e OUT NUMBER, o1 OUT NUMBER, o2 OUT NUMBER, f NUMBER DEFAULT 7, g OUT NUMBER) IS BEGIN e := d; o1 := f; o2 := 0; g := 0; END;
/
CREATE FUNCTION ad5 (a IN NUMBER, d NUMBER DEFAULT 5, e OUT NUMBER, f NUMBER DEFAULT 7) RETURN NUMBER IS BEGIN e := a; RETURN a * 100 + d * 10 + f; END;
/
CREATE PROCEDURE ad6 (o OUT NUMBER, a IN NUMBER, d NUMBER DEFAULT 5) IS BEGIN o := a * 10 + d; END;
/
CREATE PROCEDURE ad7 (d NUMBER DEFAULT 5, a IN NUMBER) IS BEGIN RAISE NOTICE '% %', d, a; END;
/
CREATE PROCEDURE ad8 (a IN NUMBER, e OUT NUMBER) IS BEGIN e := a; END;
/
CREATE PACKAGE adp IS
  PROCEDURE p (a IN NUMBER, d NUMBER DEFAULT 5, e OUT NUMBER, f NUMBER DEFAULT 7, g OUT NUMBER);
END;
/
CREATE PACKAGE BODY adp IS
  PROCEDURE p (a IN NUMBER, d NUMBER DEFAULT 5, e OUT NUMBER, f NUMBER DEFAULT 7, g OUT NUMBER) IS BEGIN e := a * 10 + d; g := f; END;
END;
/

SELECT proname, pg_get_function_arguments(oid) FROM pg_proc WHERE pronamespace = 'ad'::regnamespace ORDER BY proname COLLATE "C";
SELECT proname, pg_get_function_identity_arguments(oid) FROM pg_proc WHERE pronamespace = 'ad'::regnamespace AND proname IN ('ad3', 'ad4') ORDER BY proname;
SELECT p.proname, n, pg_get_function_arg_default(p.oid, n) FROM pg_proc p, generate_series(1, 6) n
  WHERE p.pronamespace = 'ad'::regnamespace AND pg_get_function_arg_default(p.oid, n) IS NOT NULL ORDER BY p.proname COLLATE "C", n;
SELECT specific_name::text ~ 'ad4' AS ad4, ordinal_position, parameter_mode, parameter_name, parameter_default FROM information_schema.parameters
  WHERE specific_schema = 'ad' AND (specific_name LIKE 'ad3%' OR specific_name LIKE 'ad4%') ORDER BY 1, 2;
SELECT object_name, package_name, argument_name, in_out, defaulted FROM user_arguments
  WHERE object_name IN ('AD1', 'AD2', 'AD3', 'AD4', 'AD5', 'AD6', 'AD7') OR package_name = 'ADP' ORDER BY object_name, sequence;
SELECT text FROM user_source WHERE name = 'AD4' AND line = 1;
SELECT pg_get_functiondef('ad.ad1'::regproc);
\df ad.ad3

-- calls by position and by name, from PL/iSQL, SQL and dynamic SQL
DECLARE
  n NUMBER; m NUMBER; c NUMBER := 1; b VARCHAR2(10);
BEGIN
  ad1(1, e => n); RAISE NOTICE 'ad1: 115 = %', n;
  ad1(e => n, a => 2, d => 'z'); RAISE NOTICE 'ad1: 201 = %', n;
  ad2(1, b, c, e => n); RAISE NOTICE 'ad2: 15 = %, 2 = %', n, c;
  ad3(5, d => 9, e => n); RAISE NOTICE 'ad3: 519 = %', n;
  ad3(5, 8, e => n); RAISE NOTICE 'ad3: 582 = %', n;
  ad3(5, e => n); RAISE NOTICE 'ad3: 512 = %', n;
  ad4(e => n, o1 => m, o2 => c, g => c); RAISE NOTICE 'ad4: 1 = %, 7 = %', n, m;
  n := ad5(1, e => m); RAISE NOTICE 'ad5: 157 = %', n;
  ad6(n, 1); RAISE NOTICE 'ad6: 15 = %', n;
  ad7(a => 1);
  adp.p(1, e => n, g => m); RAISE NOTICE 'adp: 15 = %, 7 = %', n, m;
  EXECUTE IMMEDIATE 'BEGIN ad3(5, d => 9, e => :1); END;' USING OUT n; RAISE NOTICE 'dynamic: 519 = %', n;
END;
/
CALL ad7(a => 2);
-- the argument without a default is necessary
DECLARE n NUMBER; BEGIN ad1(d => 'x', e => n); END;
/
DECLARE n NUMBER; BEGIN ad3(d => 9, e => n); END;
/

-- CREATE OR REPLACE can add and change defaults, but not remove them
CREATE OR REPLACE PROCEDURE ad3 (a IN NUMBER, c NUMBER DEFAULT 1, d NUMBER DEFAULT 3, e OUT NUMBER) IS BEGIN e := a * 100 + c * 10 + d; END;
/
CREATE OR REPLACE PROCEDURE ad7 (d NUMBER DEFAULT 5, a IN NUMBER DEFAULT 6) IS BEGIN RAISE NOTICE '% %', d, a; END;
/
CREATE OR REPLACE PROCEDURE ad3 (a IN NUMBER, c NUMBER DEFAULT 1, d NUMBER, e OUT NUMBER) IS BEGIN e := 0; END;
/
CREATE OR REPLACE PROCEDURE ad3 (a IN NUMBER, c NUMBER, d NUMBER DEFAULT 2, e OUT NUMBER) IS BEGIN e := 0; END;
/
SELECT proname, pg_get_function_arguments(oid) FROM pg_proc WHERE pronamespace = 'ad'::regnamespace AND proname IN ('ad3', 'ad7') ORDER BY proname;

-- what is printed can be created again, with the same result
CREATE TABLE ad_before AS SELECT proname, pg_get_functiondef(oid) AS def FROM pg_proc WHERE pronamespace = 'ad'::regnamespace AND prolang = (SELECT oid FROM pg_language WHERE lanname = 'plisql');
DECLARE
  r RECORD;
BEGIN
  FOR r IN SELECT p.proname, p.prokind, pg_get_functiondef(p.oid) AS def FROM pg_proc p JOIN ad_before b ON b.proname = p.proname WHERE p.pronamespace = 'ad'::regnamespace LOOP
    EXECUTE 'DROP ' || CASE r.prokind WHEN 'p' THEN 'PROCEDURE ' ELSE 'FUNCTION ' END || 'ad.' || r.proname;
    EXECUTE r.def;
  END LOOP;
END;
/
SELECT b.proname FROM ad_before b LEFT JOIN pg_proc p ON p.proname = b.proname AND p.pronamespace = 'ad'::regnamespace WHERE b.def <> COALESCE(pg_get_functiondef(p.oid), 'none');
SELECT count(*) FROM ad_before;

-- other languages, and PL/iSQL in PostgreSQL mode, have no elements for OUT arguments
SET ivorysql.compatible_mode = pg;
CREATE FUNCTION ad_sql (a int, b int DEFAULT 2, OUT c int, INOUT d int DEFAULT 4) LANGUAGE sql AS $$SELECT a + b, d$$;
CREATE PROCEDURE ad_sqlp (OUT c int, a int, b int DEFAULT 2) LANGUAGE sql AS $$SELECT a + b$$;
CREATE FUNCTION ad_table (a int, b int DEFAULT 2) RETURNS TABLE (c int, d int) LANGUAGE sql AS $$SELECT a, b$$;
CREATE FUNCTION ad_plisql (a int DEFAULT 1, OUT c int) LANGUAGE plisql AS $$BEGIN c := a; END;$$;
SET ivorysql.compatible_mode = oracle;
SELECT proname, pg_get_function_arguments(oid), pg_get_function_arg_default(oid, 1) AS d1, pg_get_function_arg_default(oid, 2) AS d2,
  pg_get_function_arg_default(oid, 3) AS d3, pg_get_function_arg_default(oid, 4) AS d4
  FROM pg_proc WHERE proname LIKE 'ad\_%' AND pronamespace = 'ad'::regnamespace ORDER BY proname COLLATE "C";

-- the query of the documentation for the procedures concerned
SELECT p.oid::regprocedure FROM pg_proc p
  WHERE p.prokind = 'p'
    AND 'o' = ANY (p.proargmodes[cardinality(p.proargmodes) - p.pronargdefaults + 2 : ])
    AND p.proargdefaults::text LIKE '%{NONDEFVALNODE}%'
  ORDER BY p.proname COLLATE "C";

SET client_min_messages = warning;
DROP SCHEMA ad CASCADE;
RESET client_min_messages;
RESET search_path;
