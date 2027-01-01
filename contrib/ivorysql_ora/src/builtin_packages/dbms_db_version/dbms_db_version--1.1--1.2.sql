/***************************************************************
 *
 * DBMS_DB_VERSION Package
 *
 * The constants must agree with V$VERSION, and with
 * src/backend/parser/parse_ora_condcomp.c, which knows them for conditional
 * compilation.
 *
 * contrib/ivorysql_ora/src/builtin_packages/dbms_db_version/dbms_db_version--1.1--1.2.sql
 *
 ***************************************************************/

/* Packages can only be made in Oracle mode, but this can run in either one. */
DO $do$
DECLARE
  old_mode pg_catalog.text := pg_catalog.current_setting('ivorysql.compatible_mode');
BEGIN
PERFORM pg_catalog.set_config('ivorysql.compatible_mode', 'oracle', true);

EXECUTE $pkg$CREATE PACKAGE sys.dbms_db_version IS
  version CONSTANT PLS_INTEGER := 19;
  release CONSTANT PLS_INTEGER := 0;
  ver_le_9 CONSTANT BOOLEAN := FALSE;
  ver_le_9_1 CONSTANT BOOLEAN := FALSE;
  ver_le_9_2 CONSTANT BOOLEAN := FALSE;
  ver_le_10 CONSTANT BOOLEAN := FALSE;
  ver_le_10_1 CONSTANT BOOLEAN := FALSE;
  ver_le_10_2 CONSTANT BOOLEAN := FALSE;
  ver_le_11 CONSTANT BOOLEAN := FALSE;
  ver_le_11_1 CONSTANT BOOLEAN := FALSE;
  ver_le_11_2 CONSTANT BOOLEAN := FALSE;
  ver_le_12 CONSTANT BOOLEAN := FALSE;
  ver_le_12_1 CONSTANT BOOLEAN := FALSE;
  ver_le_12_2 CONSTANT BOOLEAN := FALSE;
  ver_le_18 CONSTANT BOOLEAN := FALSE;
  ver_le_19 CONSTANT BOOLEAN := TRUE;
END;
$pkg$;

EXECUTE 'GRANT EXECUTE ON PACKAGE sys.dbms_db_version TO PUBLIC';

PERFORM pg_catalog.set_config('ivorysql.compatible_mode', old_mode, true);
END $do$ LANGUAGE plpgsql;
