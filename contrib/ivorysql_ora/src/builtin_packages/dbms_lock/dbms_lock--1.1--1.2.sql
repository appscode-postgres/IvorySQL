/***************************************************************
 *
 * DBMS_LOCK Package: its body with the schema of the functions that it calls
 *
 * contrib/ivorysql_ora/src/builtin_packages/dbms_lock/dbms_lock--1.1--1.2.sql
 *
 ***************************************************************/

/* The update can run with ivorysql.compatible_mode = pg */
DO $do$
DECLARE
	old_mode text := pg_catalog.current_setting('ivorysql.compatible_mode');
BEGIN
PERFORM pg_catalog.set_config('ivorysql.compatible_mode', 'oracle', true);

EXECUTE $pkg$
CREATE OR REPLACE PACKAGE BODY sys.dbms_lock AS

    PROCEDURE allocate_unique(lockname text, lockname_handle OUT text) IS
       v_handle text;
    BEGIN
       v_handle := sys.dbms_lock_allocate_unique(lockname);
       lockname_handle := v_handle;
    END;

    FUNCTION request(lockname_handle text, mode integer, timeout integer)
    RETURN int IS
    BEGIN
        RETURN sys.dbms_lock_request(lockname_handle, mode, timeout);
    END;

    FUNCTION release(lockname_handle text)
    RETURN int IS
    BEGIN
        RETURN sys.dbms_lock_release(lockname_handle);
    END;

    PROCEDURE sleep(seconds double precision) IS
    BEGIN
        PERFORM sys.dbms_lock_sleep(seconds);
    END;

END;
$pkg$;

PERFORM pg_catalog.set_config('ivorysql.compatible_mode', old_mode, true);
END $do$ LANGUAGE plpgsql;
