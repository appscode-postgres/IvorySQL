/***************************************************************
 *
 * DBMS_APPLICATION_INFO Package
 *
 * The functions behind it are in the script of the dictionary views, because
 * V$SESSION needs them, too.  The package keeps the rights of the caller and
 * only changes the caller's own session, so everybody can use it.
 *
 * contrib/ivorysql_ora/src/builtin_packages/dbms_application_info/dbms_application_info--1.1--1.2.sql
 *
 ***************************************************************/

/* The update can run with ivorysql.compatible_mode = pg */
DO $do$
DECLARE
	old_mode text := pg_catalog.current_setting('ivorysql.compatible_mode');
BEGIN
PERFORM pg_catalog.set_config('ivorysql.compatible_mode', 'oracle', true);

EXECUTE $pkg$
CREATE PACKAGE sys.dbms_application_info AUTHID CURRENT_USER IS
  set_session_longops_nohint CONSTANT BINARY_INTEGER := -1;

  PROCEDURE set_module(module_name VARCHAR2, action_name VARCHAR2);
  PROCEDURE set_action(action_name VARCHAR2);
  PROCEDURE read_module(module_name OUT VARCHAR2, action_name OUT VARCHAR2);
  PROCEDURE set_client_info(client_info VARCHAR2);
  PROCEDURE read_client_info(client_info OUT VARCHAR2);
  PROCEDURE set_session_longops(rindex IN OUT BINARY_INTEGER, slno IN OUT BINARY_INTEGER,
    op_name VARCHAR2 DEFAULT NULL, target BINARY_INTEGER DEFAULT 0,
    context BINARY_INTEGER DEFAULT 0, sofar NUMBER DEFAULT 0, totalwork NUMBER DEFAULT 0,
    target_desc VARCHAR2 DEFAULT 'unknown target', units VARCHAR2 DEFAULT NULL);
END;
$pkg$;

EXECUTE $pkg$
CREATE PACKAGE BODY sys.dbms_application_info IS
  PROCEDURE set_module(module_name VARCHAR2, action_name VARCHAR2) IS
  BEGIN
    PERFORM sys.ora_set_session_info('MODULE', module_name);
    PERFORM sys.ora_set_session_info('ACTION', action_name);
  END;

  PROCEDURE set_action(action_name VARCHAR2) IS
  BEGIN
    PERFORM sys.ora_set_session_info('ACTION', action_name);
  END;

  PROCEDURE read_module(module_name OUT VARCHAR2, action_name OUT VARCHAR2) IS
  BEGIN
    module_name := sys._ora_get_session_info('MODULE');
    action_name := sys._ora_get_session_info('ACTION');
  END;

  PROCEDURE set_client_info(client_info VARCHAR2) IS
  BEGIN
    PERFORM sys.ora_set_session_info('CLIENT_INFO', client_info);
  END;

  PROCEDURE read_client_info(client_info OUT VARCHAR2) IS
  BEGIN
    client_info := sys._ora_get_session_info('CLIENT_INFO');
  END;

  PROCEDURE set_session_longops(rindex IN OUT BINARY_INTEGER, slno IN OUT BINARY_INTEGER,
    op_name VARCHAR2 DEFAULT NULL, target BINARY_INTEGER DEFAULT 0,
    context BINARY_INTEGER DEFAULT 0, sofar NUMBER DEFAULT 0, totalwork NUMBER DEFAULT 0,
    target_desc VARCHAR2 DEFAULT 'unknown target', units VARCHAR2 DEFAULT NULL) IS
    next_rindex BINARY_INTEGER;
    next_slno BINARY_INTEGER;
  BEGIN
    SELECT l.rindex, l.slno INTO next_rindex, next_slno
    FROM sys._ora_set_session_longops(rindex, slno, op_name, target, context,
      sofar, totalwork, target_desc, units) l;
    rindex := next_rindex;
    slno := next_slno;
  END;
END;
$pkg$;

EXECUTE 'GRANT EXECUTE ON PACKAGE sys.dbms_application_info TO PUBLIC';

PERFORM pg_catalog.set_config('ivorysql.compatible_mode', old_mode, true);
END
$do$ LANGUAGE plpgsql;
