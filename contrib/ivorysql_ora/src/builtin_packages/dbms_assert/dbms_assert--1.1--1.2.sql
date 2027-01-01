/***************************************************************
 *
 * DBMS_ASSERT Package
 *
 * contrib/ivorysql_ora/src/builtin_packages/dbms_assert/dbms_assert--1.1--1.2.sql
 *
 ***************************************************************/

CREATE FUNCTION sys.ora_assert_simple_sql_name(pg_catalog.text) RETURNS pg_catalog.text
AS 'MODULE_PATHNAME', 'ora_assert_simple_sql_name'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE FUNCTION sys.ora_assert_qualified_sql_name(pg_catalog.text) RETURNS pg_catalog.text
AS 'MODULE_PATHNAME', 'ora_assert_qualified_sql_name'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE FUNCTION sys.ora_assert_enquote_name(pg_catalog.text, pg_catalog.bool) RETURNS pg_catalog.text
AS 'MODULE_PATHNAME', 'ora_assert_enquote_name'
LANGUAGE C STABLE PARALLEL SAFE;

CREATE FUNCTION sys.ora_assert_enquote_literal(pg_catalog.text) RETURNS pg_catalog.text
AS 'MODULE_PATHNAME', 'ora_assert_enquote_literal'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE FUNCTION sys.ora_assert_schema_name(pg_catalog.text) RETURNS pg_catalog.text
AS 'MODULE_PATHNAME', 'ora_assert_schema_name'
LANGUAGE C STABLE PARALLEL SAFE;

CREATE FUNCTION sys.ora_assert_sql_object_name(pg_catalog.text) RETURNS pg_catalog.text
AS 'MODULE_PATHNAME', 'ora_assert_sql_object_name'
LANGUAGE C STABLE PARALLEL SAFE;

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
CREATE OR REPLACE PACKAGE sys.dbms_assert AUTHID CURRENT_USER IS
    FUNCTION NOOP(str IN VARCHAR2) RETURN VARCHAR2;
    FUNCTION NOOP(str IN CLOB) RETURN CLOB;
    FUNCTION SIMPLE_SQL_NAME(str IN VARCHAR2) RETURN VARCHAR2;
    FUNCTION QUALIFIED_SQL_NAME(str IN VARCHAR2) RETURN VARCHAR2;
    FUNCTION SCHEMA_NAME(str IN VARCHAR2) RETURN VARCHAR2;
    FUNCTION SQL_OBJECT_NAME(str IN VARCHAR2) RETURN VARCHAR2;
    FUNCTION ENQUOTE_NAME(str IN VARCHAR2, capitalize IN BOOLEAN DEFAULT TRUE) RETURN VARCHAR2;
    FUNCTION ENQUOTE_LITERAL(str IN VARCHAR2) RETURN VARCHAR2;
END;
$pkg$;
	EXECUTE $pkg$
CREATE OR REPLACE PACKAGE BODY sys.dbms_assert IS
    FUNCTION NOOP(str IN VARCHAR2) RETURN VARCHAR2 IS
    BEGIN
        RETURN str;
    END;

    FUNCTION NOOP(str IN CLOB) RETURN CLOB IS
    BEGIN
        RETURN str;
    END;

    FUNCTION SIMPLE_SQL_NAME(str IN VARCHAR2) RETURN VARCHAR2 IS
    BEGIN
        RETURN sys.ora_assert_simple_sql_name(str);
    END;

    FUNCTION QUALIFIED_SQL_NAME(str IN VARCHAR2) RETURN VARCHAR2 IS
    BEGIN
        RETURN sys.ora_assert_qualified_sql_name(str);
    END;

    FUNCTION SCHEMA_NAME(str IN VARCHAR2) RETURN VARCHAR2 IS
    BEGIN
        RETURN sys.ora_assert_schema_name(str);
    END;

    FUNCTION SQL_OBJECT_NAME(str IN VARCHAR2) RETURN VARCHAR2 IS
    BEGIN
        RETURN sys.ora_assert_sql_object_name(str);
    END;

    FUNCTION ENQUOTE_NAME(str IN VARCHAR2, capitalize IN BOOLEAN DEFAULT TRUE) RETURN VARCHAR2 IS
    BEGIN
        RETURN sys.ora_assert_enquote_name(str, capitalize);
    END;

    FUNCTION ENQUOTE_LITERAL(str IN VARCHAR2) RETURN VARCHAR2 IS
    BEGIN
        RETURN sys.ora_assert_enquote_literal(str);
    END;
END;
$pkg$;
	EXECUTE 'GRANT EXECUTE ON PACKAGE sys.dbms_assert TO PUBLIC';
	PERFORM pg_catalog.set_config('ivorysql.compatible_mode', mode, true);
END
$$;
