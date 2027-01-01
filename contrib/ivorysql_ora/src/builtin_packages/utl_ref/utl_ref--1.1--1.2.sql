/***************************************************************
 *
 * UTL_REF Package
 *
 * contrib/ivorysql_ora/src/builtin_packages/utl_ref/utl_ref--1.1--1.2.sql
 *
 ***************************************************************/

/*
 * Only Oracle mode has the syntax of packages, and the update can run in the
 * other mode.  As in Oracle, everybody can use the package.  It runs with the
 * rights of the caller.
 */
DO $$
DECLARE
	mode pg_catalog.text := pg_catalog.current_setting('ivorysql.compatible_mode');
BEGIN
	PERFORM pg_catalog.set_config('ivorysql.compatible_mode', 'oracle', true);
	EXECUTE $pkg$
CREATE OR REPLACE PACKAGE sys.utl_ref AUTHID CURRENT_USER IS
    PROCEDURE SELECT_OBJECT(reference IN sys.object_ref, object IN OUT anyelement);
    PROCEDURE LOCK_OBJECT(reference IN sys.object_ref);
    PROCEDURE LOCK_OBJECT(reference IN sys.object_ref, object IN OUT anyelement);
    PROCEDURE UPDATE_OBJECT(reference IN sys.object_ref, object IN anyelement);
    PROCEDURE DELETE_OBJECT(reference IN sys.object_ref);
END;
$pkg$;
	EXECUTE $pkg$
CREATE OR REPLACE PACKAGE BODY sys.utl_ref IS
    PROCEDURE SELECT_OBJECT(reference IN sys.object_ref, object IN OUT anyelement) IS
    BEGIN
        object := sys.ora_ref_select(reference, object, false);
    END;

    PROCEDURE LOCK_OBJECT(reference IN sys.object_ref) IS
    BEGIN
        PERFORM sys.ora_ref_lock(reference);
    END;

    PROCEDURE LOCK_OBJECT(reference IN sys.object_ref, object IN OUT anyelement) IS
    BEGIN
        object := sys.ora_ref_select(reference, object, true);
    END;

    PROCEDURE UPDATE_OBJECT(reference IN sys.object_ref, object IN anyelement) IS
    BEGIN
        PERFORM sys.ora_ref_update(reference, object);
    END;

    PROCEDURE DELETE_OBJECT(reference IN sys.object_ref) IS
    BEGIN
        PERFORM sys.ora_ref_delete(reference);
    END;
END;
$pkg$;
	EXECUTE 'GRANT EXECUTE ON PACKAGE sys.utl_ref TO PUBLIC';
	PERFORM pg_catalog.set_config('ivorysql.compatible_mode', mode, true);
END
$$;
