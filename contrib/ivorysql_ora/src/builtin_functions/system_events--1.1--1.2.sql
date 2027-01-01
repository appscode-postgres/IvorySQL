/***************************************************************
 *
 * The event functions of triggers ON SCHEMA and ON DATABASE
 *
 * contrib/ivorysql_ora/src/builtin_functions/system_events--1.1--1.2.sql
 *
 ***************************************************************/

CREATE FUNCTION sys._ora_event_attribute(which pg_catalog.text) RETURNS sys.oravarcharbyte
AS 'MODULE_PATHNAME', 'ora_event_attribute'
LANGUAGE C STABLE STRICT;

CREATE FUNCTION sys._ora_event_list_item(kind pg_catalog.text, n pg_catalog.int4) RETURNS sys.oravarcharbyte
AS 'MODULE_PATHNAME', 'ora_event_list_item'
LANGUAGE C STABLE STRICT;

CREATE FUNCTION sys._ora_event_column(colname pg_catalog.text, dropped pg_catalog.bool) RETURNS pg_catalog.bool
AS 'MODULE_PATHNAME', 'ora_event_column'
LANGUAGE C STABLE STRICT;

CREATE FUNCTION sys.ora_sysevent() RETURNS sys.oravarcharbyte
LANGUAGE sql STABLE RETURN sys._ora_event_attribute('sysevent');

CREATE FUNCTION sys.ora_login_user() RETURNS sys.oravarcharbyte
LANGUAGE sql STABLE RETURN sys._ora_event_attribute('login_user');

CREATE FUNCTION sys.ora_database_name() RETURNS sys.oravarcharbyte
LANGUAGE sql STABLE RETURN sys._ora_event_attribute('database_name');

CREATE FUNCTION sys.ora_instance_num() RETURNS sys.number
LANGUAGE sql IMMUTABLE RETURN 1::sys.number;

CREATE FUNCTION sys.ora_client_ip_address() RETURNS sys.oravarcharbyte
LANGUAGE sql STABLE PARALLEL RESTRICTED
RETURN pg_catalog.host(pg_catalog.inet_client_addr())::sys.oravarcharbyte;

CREATE FUNCTION sys.ora_dict_obj_type() RETURNS sys.oravarcharbyte
LANGUAGE sql STABLE RETURN sys._ora_event_attribute('dict_obj_type');

CREATE FUNCTION sys.ora_dict_obj_name() RETURNS sys.oravarcharbyte
LANGUAGE sql STABLE RETURN sys._ora_event_attribute('dict_obj_name');

CREATE FUNCTION sys.ora_dict_obj_owner() RETURNS sys.oravarcharbyte
LANGUAGE sql STABLE RETURN sys._ora_event_attribute('dict_obj_owner');

CREATE FUNCTION sys.ora_is_alter_column(column_name pg_catalog.text) RETURNS pg_catalog.bool
LANGUAGE sql STABLE RETURN sys._ora_event_column(column_name, false);

CREATE FUNCTION sys.ora_is_drop_column(column_name pg_catalog.text) RETURNS pg_catalog.bool
LANGUAGE sql STABLE RETURN sys._ora_event_column(column_name, true);

CREATE FUNCTION sys.ora_with_grant_option() RETURNS pg_catalog.bool
AS 'MODULE_PATHNAME', 'ora_event_with_grant_option'
LANGUAGE C STABLE;

/*
 * These return a list as an OUT argument, and how many elements it has.  The
 * update can run with ivorysql.compatible_mode = pg.
 */
DO $do$
DECLARE
	old_mode text := pg_catalog.current_setting('ivorysql.compatible_mode');
	kind text;
BEGIN
PERFORM pg_catalog.set_config('ivorysql.compatible_mode', 'oracle', true);

EXECUTE 'CREATE TYPE sys.ora_name_list_t AS TABLE OF VARCHAR2(64)';

FOREACH kind IN ARRAY ARRAY['sql_txt', 'grantee', 'revokee', 'privilege_list'] LOOP
	EXECUTE pg_catalog.format($func$
CREATE FUNCTION sys.ora_%1$s(%2$s OUT sys.ora_name_list_t) RETURN PLS_INTEGER AUTHID CURRENT_USER IS
  item VARCHAR2(4000);
  n PLS_INTEGER := 0;
BEGIN
  LOOP
    item := sys._ora_event_list_item('%1$s', n + 1);
    EXIT WHEN item IS NULL;
    n := n + 1;
    IF n = 1 THEN
      %2$s := sys.ora_name_list_t();
    END IF;
    %2$s.EXTEND;
    %2$s(n) := item;
  END LOOP;
  IF n > 0 THEN
    RETURN n;
  END IF;
  RETURN NULL;
END;
$func$, kind, CASE kind WHEN 'sql_txt' THEN 'sql_text' WHEN 'privilege_list' THEN 'privilege_list' ELSE 'user_list' END);
END LOOP;

PERFORM pg_catalog.set_config('ivorysql.compatible_mode', old_mode, true);
EXECUTE 'GRANT USAGE ON TYPE sys.ora_name_list_t TO PUBLIC';
END;
$do$ LANGUAGE plpgsql;
