/***************************************************************
 *
 * Collection types in the schema sys that programs use
 *
 * contrib/ivorysql_ora/src/datatype/collection_types--1.1--1.2.sql
 *
 * Types of the same name in other schemas of the search path come first, see
 * TypeComesLast() in namespace.c.  Their OIDs are in GetInitdbTypeOid().
 *
 ***************************************************************/

/* The update can run with ivorysql.compatible_mode = pg */
DO $do$
DECLARE
	old_mode text := pg_catalog.current_setting('ivorysql.compatible_mode');
	name text;
BEGIN
PERFORM pg_catalog.set_config('ivorysql.compatible_mode', 'oracle', true);

EXECUTE 'CREATE TYPE sys.odcivarchar2list AS VARRAY(32767) OF VARCHAR2(4000)';
EXECUTE 'CREATE TYPE sys.odcinumberlist AS VARRAY(32767) OF NUMBER';
EXECUTE 'CREATE TYPE sys.odcidatelist AS VARRAY(32767) OF DATE';
EXECUTE 'CREATE TYPE sys.odcirawlist AS VARRAY(32767) OF RAW(2000)';
EXECUTE 'CREATE TYPE sys.dbmsoutput_linesarray AS VARRAY(2147483647) OF VARCHAR2(32767)';

PERFORM pg_catalog.set_config('ivorysql.compatible_mode', old_mode, true);

FOREACH name IN ARRAY ARRAY['odcivarchar2list', 'odcinumberlist', 'odcidatelist', 'odcirawlist', 'dbmsoutput_linesarray'] LOOP
	EXECUTE pg_catalog.format('GRANT USAGE ON TYPE sys.%I TO PUBLIC', name);
END LOOP;
END $do$ LANGUAGE plpgsql;
