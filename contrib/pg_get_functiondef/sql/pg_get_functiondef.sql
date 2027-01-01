CREATE EXTENSION pg_get_functiondef;
SELECT pg_get_functiondef();
SELECT pg_get_functiondef(1, 2, 3);
SELECT * FROM pg_get_functiondef(1, 2, 3);
SELECT pg_get_functiondef('char_length', 'substring');
-- null arrays, and arrays from variables
SELECT * FROM pg_get_functiondef(1, VARIADIC NULL);
SELECT * FROM pg_get_functiondef(VARIADIC NULL::text[]);
DO LANGUAGE plpgsql $$
DECLARE
  a oid[] := '{2}';
  r record;
BEGIN
  a[2] := 4294967295;
  -- the rest of the rows isn't fetched
  SELECT pg_get_functiondef(1, VARIADIC a) INTO r;
  RAISE NOTICE '%', r;
  FOR r IN SELECT oid, pg_get_functiondef::pg_catalog.text AS def FROM pg_get_functiondef(1, VARIADIC a) LOOP
    RAISE NOTICE '%', r;
  END LOOP;
END $$;
DROP EXTENSION pg_get_functiondef;
