/***************************************************************
 *
 * DBMS_UTILITY Package: more of its subprograms
 *
 * contrib/ivorysql_ora/src/builtin_packages/dbms_utility/dbms_utility--1.1--1.2.sql
 *
 ***************************************************************/

CREATE FUNCTION sys._ora_get_time() RETURNS pg_catalog.int4
AS 'MODULE_PATHNAME', 'ora_get_time'
LANGUAGE C VOLATILE;

CREATE FUNCTION sys._ora_get_cpu_time() RETURNS pg_catalog.int4
AS 'MODULE_PATHNAME', 'ora_get_cpu_time'
LANGUAGE C VOLATILE PARALLEL RESTRICTED;

CREATE FUNCTION sys._ora_get_endianness() RETURNS pg_catalog.int4
AS 'MODULE_PATHNAME', 'ora_get_endianness'
LANGUAGE C STABLE PARALLEL SAFE;

CREATE FUNCTION sys._ora_get_hash_value(name pg_catalog.text, base sys.number, hash_size sys.number) RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_get_hash_value'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys._ora_comma_to_table(list pg_catalog.text) RETURNS pg_catalog.text[]
AS 'MODULE_PATHNAME', 'ora_comma_to_table'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

/* The update can run with ivorysql.compatible_mode = pg */
DO $do$
DECLARE
	old_mode text := pg_catalog.current_setting('ivorysql.compatible_mode');
BEGIN
PERFORM pg_catalog.set_config('ivorysql.compatible_mode', 'oracle', true);

EXECUTE $pkg$
CREATE OR REPLACE PACKAGE sys.dbms_utility AUTHID CURRENT_USER IS
  TYPE uncl_array IS TABLE OF VARCHAR2(227) INDEX BY BINARY_INTEGER;
  TYPE name_array IS TABLE OF VARCHAR2(30) INDEX BY BINARY_INTEGER;
  TYPE lname_array IS TABLE OF VARCHAR2(4000) INDEX BY BINARY_INTEGER;
  TYPE maxname_array IS TABLE OF VARCHAR2(32767) INDEX BY BINARY_INTEGER;
  TYPE dblink_array IS TABLE OF VARCHAR2(128) INDEX BY BINARY_INTEGER;
  TYPE index_table_type IS TABLE OF BINARY_INTEGER INDEX BY BINARY_INTEGER;
  TYPE number_array IS TABLE OF NUMBER INDEX BY BINARY_INTEGER;

  FUNCTION format_error_backtrace RETURN TEXT;
  FUNCTION format_error_stack RETURN TEXT;
  FUNCTION format_call_stack RETURN TEXT;

  FUNCTION get_time RETURN NUMBER;
  FUNCTION get_cpu_time RETURN NUMBER;
  FUNCTION get_hash_value(name VARCHAR2, base NUMBER, hash_size NUMBER) RETURN NUMBER;
  FUNCTION get_endianness RETURN NUMBER;

  PROCEDURE comma_to_table(list IN VARCHAR2, tablen OUT BINARY_INTEGER, tab OUT uncl_array);
  PROCEDURE table_to_comma(tab IN uncl_array, tablen OUT BINARY_INTEGER, list OUT VARCHAR2);

  PROCEDURE exec_ddl_statement(parse_string IN VARCHAR2);

  PROCEDURE db_version(version OUT VARCHAR2, compatibility OUT VARCHAR2);
  FUNCTION port_string RETURN VARCHAR2;
  FUNCTION is_cluster_database RETURN BOOLEAN;
  FUNCTION current_instance RETURN NUMBER;
END;
$pkg$;

EXECUTE $pkg$
CREATE OR REPLACE PACKAGE BODY sys.dbms_utility IS
  FUNCTION format_error_backtrace RETURN TEXT IS
  BEGIN
    RETURN sys.ora_format_error_backtrace();
  END;

  FUNCTION format_error_stack RETURN TEXT IS
  BEGIN
    RETURN sys.ora_format_error_stack();
  END;

  FUNCTION format_call_stack RETURN TEXT IS
  BEGIN
    RETURN sys.ora_format_call_stack();
  END;

  FUNCTION get_time RETURN NUMBER IS
  BEGIN
    RETURN sys._ora_get_time();
  END;

  FUNCTION get_cpu_time RETURN NUMBER IS
  BEGIN
    RETURN sys._ora_get_cpu_time();
  END;

  FUNCTION get_hash_value(name VARCHAR2, base NUMBER, hash_size NUMBER) RETURN NUMBER IS
  BEGIN
    RETURN sys._ora_get_hash_value(name, base, hash_size);
  END;

  FUNCTION get_endianness RETURN NUMBER IS
  BEGIN
    RETURN sys._ora_get_endianness();
  END;

  PROCEDURE comma_to_table(list IN VARCHAR2, tablen OUT BINARY_INTEGER, tab OUT uncl_array) IS
    names pg_catalog.text[] := sys._ora_comma_to_table(list);
  BEGIN
    tablen := pg_catalog.cardinality(names);
    FOR i IN 1 .. tablen LOOP
      tab(i) := names[i];
    END LOOP;
    tab(tablen + 1) := NULL;
  END;

  -- The list ends at the first element that is NULL or doesn't exist
  PROCEDURE table_to_comma(tab IN uncl_array, tablen OUT BINARY_INTEGER, list OUT VARCHAR2) IS
    i BINARY_INTEGER := 1;
  BEGIN
    WHILE tab.EXISTS(i) AND tab(i) IS NOT NULL LOOP
      list := list || CASE WHEN i > 1 THEN ',' END || tab(i);
      i := i + 1;
    END LOOP;
    tablen := i - 1;
  END;

  -- Oracle only parses other statements, and doesn't execute them
  PROCEDURE exec_ddl_statement(parse_string IN VARCHAR2) IS
  BEGIN
    IF parse_string !~* '^\s*(create|alter|drop|grant|revoke|comment|truncate|rename|analyze|purge)\y'
       OR parse_string ~* '^\s*alter\s+(session|system)\y' THEN
      RAISE EXCEPTION USING ERRCODE = 'feature_not_supported',
        MESSAGE = 'DBMS_UTILITY.EXEC_DDL_STATEMENT only supports DDL statements';
    END IF;
    EXECUTE IMMEDIATE parse_string;
  END;

  PROCEDURE db_version(version OUT VARCHAR2, compatibility OUT VARCHAR2) IS
  BEGIN
    SELECT p.version INTO version FROM sys.product_component_version p;
    compatibility := version;
  END;

  FUNCTION port_string RETURN VARCHAR2 IS
  BEGIN
    RETURN pg_catalog.substring(pg_catalog.version(), ' on ([^ ,]+),');
  END;

  FUNCTION is_cluster_database RETURN BOOLEAN IS
  BEGIN
    RETURN FALSE;
  END;

  FUNCTION current_instance RETURN NUMBER IS
  BEGIN
    RETURN 1;
  END;
END;
$pkg$;

PERFORM pg_catalog.set_config('ivorysql.compatible_mode', old_mode, true);
END $do$ LANGUAGE plpgsql;
