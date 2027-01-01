/***************************************************************
 *
 * UTL_ENCODE Package: its body with the schema of the functions that it calls
 *
 * contrib/ivorysql_ora/src/builtin_packages/utl_encode/utl_encode--1.1--1.2.sql
 *
 ***************************************************************/

/* The update can run with ivorysql.compatible_mode = pg */
DO $do$
DECLARE
	old_mode text := pg_catalog.current_setting('ivorysql.compatible_mode');
BEGIN
PERFORM pg_catalog.set_config('ivorysql.compatible_mode', 'oracle', true);

EXECUTE $pkg$
CREATE OR REPLACE PACKAGE BODY sys.utl_encode AS

    FUNCTION base64_encode(r IN RAW) RETURN RAW IS
    BEGIN
        RETURN sys.utl_encode_base64_encode(r);
    END;

    FUNCTION base64_decode(r IN RAW) RETURN RAW IS
    BEGIN
        RETURN sys.utl_encode_base64_decode(r);
    END;

END utl_encode;
$pkg$;

PERFORM pg_catalog.set_config('ivorysql.compatible_mode', old_mode, true);
END $do$ LANGUAGE plpgsql;
