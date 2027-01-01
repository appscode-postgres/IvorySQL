/***************************************************************
 *
 * DBMS_SESSION Package: the rest of it, with Oracle's arguments
 *
 * It keeps the rights of the caller, as all packages in the schema sys.  The
 * functions behind SET_CONTEXT and CLEAR_CONTEXT check who called them.
 *
 * contrib/ivorysql_ora/src/builtin_packages/dbms_session/dbms_session--1.1--1.2.sql
 *
 ***************************************************************/

CREATE FUNCTION sys._ora_session_role_enabled(rolename pg_catalog.text) RETURNS pg_catalog.bool
AS 'MODULE_PATHNAME', 'ora_session_role_enabled'
LANGUAGE C STABLE STRICT;

CREATE FUNCTION sys._ora_session_unique_id() RETURNS pg_catalog.text
AS 'MODULE_PATHNAME', 'ora_session_unique_id'
LANGUAGE C STABLE PARALLEL RESTRICTED;

CREATE FUNCTION sys._ora_session_is_alive(uniqueid pg_catalog.text) RETURNS pg_catalog.bool
AS 'MODULE_PATHNAME', 'ora_session_is_alive'
LANGUAGE C VOLATILE STRICT;

/* The update can run with ivorysql.compatible_mode = pg */
DO $do$
DECLARE
	old_mode text := pg_catalog.current_setting('ivorysql.compatible_mode');
BEGIN
PERFORM pg_catalog.set_config('ivorysql.compatible_mode', 'oracle', true);

EXECUTE $pkg$
CREATE OR REPLACE PACKAGE sys.dbms_session AUTHID CURRENT_USER IS
  TYPE AppCtxRecTyp IS RECORD (namespace VARCHAR2(128), attribute VARCHAR2(128), value VARCHAR2(4000));
  TYPE AppCtxTabTyp IS TABLE OF AppCtxRecTyp INDEX BY BINARY_INTEGER;

  free_all_resources CONSTANT PLS_INTEGER := 1;
  reinitialize CONSTANT PLS_INTEGER := 2;

  PROCEDURE set_context(namespace VARCHAR2, attribute VARCHAR2, value VARCHAR2,
    username VARCHAR2 DEFAULT NULL, client_id VARCHAR2 DEFAULT NULL);
  PROCEDURE clear_context(namespace VARCHAR2, client_identifier VARCHAR2 DEFAULT NULL,
    attribute VARCHAR2 DEFAULT NULL);
  PROCEDURE clear_all_context(namespace VARCHAR2);
  PROCEDURE list_context(list OUT AppCtxTabTyp, size OUT NUMBER);
  PROCEDURE set_identifier(client_id VARCHAR2);
  PROCEDURE clear_identifier;
  PROCEDURE set_role(role_cmd VARCHAR2);
  PROCEDURE set_nls(param VARCHAR2, value VARCHAR2);
  FUNCTION is_role_enabled(rolename VARCHAR2) RETURN BOOLEAN;
  FUNCTION unique_session_id RETURN VARCHAR2;
  FUNCTION is_session_alive(uniqueid VARCHAR2) RETURN BOOLEAN;
  PROCEDURE reset_package;
  PROCEDURE modify_package_state(action_flags PLS_INTEGER);
  PROCEDURE free_unused_user_memory;
  PROCEDURE sleep(seconds NUMBER);
END;
$pkg$;

EXECUTE $pkg$
CREATE OR REPLACE PACKAGE BODY sys.dbms_session IS
  PROCEDURE set_context(namespace VARCHAR2, attribute VARCHAR2, value VARCHAR2,
    username VARCHAR2 DEFAULT NULL, client_id VARCHAR2 DEFAULT NULL) IS
  BEGIN
    IF username IS NOT NULL OR client_id IS NOT NULL THEN
      RAISE EXCEPTION USING ERRCODE = 'feature_not_supported',
        MESSAGE = 'USERNAME and CLIENT_ID of DBMS_SESSION.SET_CONTEXT are not supported',
        DETAIL = 'They are for contexts that are accessed globally.';
    END IF;
    PERFORM sys.ora_dbms_session_set_context(namespace, attribute, value);
  END;

  PROCEDURE clear_context(namespace VARCHAR2, client_identifier VARCHAR2 DEFAULT NULL,
    attribute VARCHAR2 DEFAULT NULL) IS
  BEGIN
    IF client_identifier IS NOT NULL THEN
      RAISE EXCEPTION USING ERRCODE = 'feature_not_supported',
        MESSAGE = 'CLIENT_IDENTIFIER of DBMS_SESSION.CLEAR_CONTEXT is not supported',
        DETAIL = 'It is for contexts that are accessed globally.',
        HINT = 'The attribute is the third argument.';
    END IF;
    PERFORM sys.ora_dbms_session_clear_context(namespace, attribute);
  END;

  PROCEDURE clear_all_context(namespace VARCHAR2) IS
  BEGIN
    PERFORM sys.ora_dbms_session_clear_all_context(namespace);
  END;

  PROCEDURE list_context(list OUT AppCtxTabTyp, size OUT NUMBER) IS
    n PLS_INTEGER := 0;
  BEGIN
    FOR r IN (SELECT c.namespace, c.attribute, c.value FROM sys.ora_dbms_session_list_context() c
        ORDER BY convert_to(c.namespace, 'UTF8'), convert_to(c.attribute, 'UTF8')) LOOP
      n := n + 1;
      list(n).namespace := r.namespace;
      list(n).attribute := r.attribute;
      list(n).value := r.value;
    END LOOP;
    size := n;
  END;

  PROCEDURE set_identifier(client_id VARCHAR2) IS
  BEGIN
    PERFORM sys.ora_set_session_info('CLIENT_IDENTIFIER', client_id);
  END;

  PROCEDURE clear_identifier IS
  BEGIN
    PERFORM sys.ora_set_session_info('CLIENT_IDENTIFIER', NULL);
  END;

  -- Nothing but one SET ROLE may get through
  PROCEDURE set_role(role_cmd VARCHAR2) IS
  BEGIN
    IF role_cmd IS NULL OR pg_catalog.strpos(role_cmd, ';') > 0 THEN
      RAISE EXCEPTION USING ERRCODE = 'invalid_parameter_value',
        MESSAGE = 'invalid argument of DBMS_SESSION.SET_ROLE';
    END IF;
    EXECUTE IMMEDIATE 'SET ROLE ' || role_cmd;
  END;

  -- As in Oracle, a string comes with its quotes: '''DD.MM.YYYY'''
  PROCEDURE set_nls(param VARCHAR2, value VARCHAR2) IS
    v pg_catalog.text := value;
  BEGIN
    IF param IS NULL OR v IS NULL OR NOT pg_catalog.regexp_like(param, '^nls_[a-z_]+$', 'i') OR
        NOT pg_catalog.regexp_like(v, '^(''([^'']|'''')*''|[a-z0-9_]+)$', 'i') THEN
      RAISE EXCEPTION USING ERRCODE = 'invalid_parameter_value',
        MESSAGE = 'invalid argument of DBMS_SESSION.SET_NLS',
        HINT = 'A string needs quotes that are part of the value, such as ''''''DD.MM.YYYY''''''.';
    END IF;
    IF pg_catalog.left(v, 1) = '''' THEN
      v := pg_catalog.replace(pg_catalog.substr(v, 2, pg_catalog.length(v) - 2), '''''', '''');
    END IF;
    EXECUTE IMMEDIATE 'ALTER SESSION SET ' || param || ' = ' || pg_catalog.quote_literal(v);
  END;

  FUNCTION is_role_enabled(rolename VARCHAR2) RETURN BOOLEAN IS
  BEGIN
    RETURN NVL(sys._ora_session_role_enabled(rolename), FALSE);
  END;

  FUNCTION unique_session_id RETURN VARCHAR2 IS
  BEGIN
    RETURN sys._ora_session_unique_id();
  END;

  FUNCTION is_session_alive(uniqueid VARCHAR2) RETURN BOOLEAN IS
  BEGIN
    RETURN NVL(sys._ora_session_is_alive(uniqueid), FALSE);
  END;

  PROCEDURE reset_package IS
  BEGIN
    PERFORM sys.ora_dbms_session_reset_package();
  END;

  PROCEDURE modify_package_state(action_flags PLS_INTEGER) IS
  BEGIN
    IF action_flags IS NULL OR action_flags NOT IN (1, 2) THEN
      RAISE EXCEPTION USING ERRCODE = 'invalid_parameter_value',
        MESSAGE = 'invalid argument of DBMS_SESSION.MODIFY_PACKAGE_STATE';
    END IF;
    PERFORM sys.ora_dbms_session_reset_package();
  END;

  -- The server gives memory back by itself
  PROCEDURE free_unused_user_memory IS
  BEGIN
    NULL;
  END;

  PROCEDURE sleep(seconds NUMBER) IS
  BEGIN
    PERFORM sys.dbms_lock_sleep(seconds::pg_catalog.float8);
  END;
END;
$pkg$;

/* As in Oracle, everybody can use it.  It does nothing that SQL doesn't allow. */
EXECUTE 'GRANT EXECUTE ON PACKAGE sys.dbms_session TO PUBLIC';

PERFORM pg_catalog.set_config('ivorysql.compatible_mode', old_mode, true);
END $do$ LANGUAGE plpgsql;
