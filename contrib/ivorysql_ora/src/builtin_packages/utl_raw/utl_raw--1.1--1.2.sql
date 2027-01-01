
/***************************************************************
 *
 * UTL_RAW Package: the functions besides CAST_TO_RAW
 *
 * contrib/ivorysql_ora/src/builtin_packages/utl_raw/utl_raw--1.1--1.2.sql
 *
 ***************************************************************/

CREATE FUNCTION sys.ora_utl_raw_bit_and(pg_catalog.bytea, pg_catalog.bytea) RETURNS sys.raw
AS 'MODULE_PATHNAME', 'ora_utl_raw_bit_and'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.ora_utl_raw_bit_or(pg_catalog.bytea, pg_catalog.bytea) RETURNS sys.raw
AS 'MODULE_PATHNAME', 'ora_utl_raw_bit_or'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.ora_utl_raw_bit_xor(pg_catalog.bytea, pg_catalog.bytea) RETURNS sys.raw
AS 'MODULE_PATHNAME', 'ora_utl_raw_bit_xor'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.ora_utl_raw_bit_complement(pg_catalog.bytea) RETURNS sys.raw
AS 'MODULE_PATHNAME', 'ora_utl_raw_bit_complement'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.ora_utl_raw_reverse(pg_catalog.bytea) RETURNS sys.raw
AS 'MODULE_PATHNAME', 'ora_utl_raw_reverse'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.ora_utl_raw_compare(pg_catalog.bytea, pg_catalog.bytea, pg_catalog.bytea) RETURNS pg_catalog.int4
AS 'MODULE_PATHNAME', 'ora_utl_raw_compare'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE FUNCTION sys.ora_utl_raw_from_integer(pg_catalog.int4, pg_catalog.int4) RETURNS sys.raw
AS 'MODULE_PATHNAME', 'ora_utl_raw_from_integer'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.ora_utl_raw_to_integer(pg_catalog.bytea, pg_catalog.int4) RETURNS pg_catalog.int4
AS 'MODULE_PATHNAME', 'ora_utl_raw_to_integer'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.ora_cast_from_number(sys.number) RETURNS sys.raw
AS 'MODULE_PATHNAME', 'ora_cast_from_number'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.ora_cast_to_number(pg_catalog.bytea) RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_cast_to_number'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

/*
 * Only Oracle mode has the syntax of packages, and the update can run in the
 * other mode.  As in Oracle, everybody can use the package.
 */
DO $$
DECLARE
	mode pg_catalog.text := pg_catalog.current_setting('ivorysql.compatible_mode');
BEGIN
	PERFORM pg_catalog.set_config('ivorysql.compatible_mode', 'oracle', true);
	EXECUTE $pkg$
CREATE OR REPLACE PACKAGE UTL_RAW IS
    big_endian      CONSTANT INTEGER := 1;
    little_endian   CONSTANT INTEGER := 2;
    machine_endian  CONSTANT INTEGER := 3;

    FUNCTION CAST_TO_RAW(c IN VARCHAR2) RETURN RAW;
    FUNCTION CAST_TO_VARCHAR2(r IN RAW) RETURN VARCHAR2;
    FUNCTION LENGTH(r IN RAW) RETURN NUMBER;
    FUNCTION CONCAT(r1 IN RAW DEFAULT NULL, r2 IN RAW DEFAULT NULL, r3 IN RAW DEFAULT NULL, r4 IN RAW
        DEFAULT NULL, r5 IN RAW DEFAULT NULL, r6 IN RAW DEFAULT NULL, r7 IN RAW DEFAULT NULL, r8
        IN RAW DEFAULT NULL, r9 IN RAW DEFAULT NULL, r10 IN RAW DEFAULT NULL, r11 IN RAW DEFAULT
        NULL, r12 IN RAW DEFAULT NULL) RETURN RAW;
    FUNCTION SUBSTR(r IN RAW, pos IN BINARY_INTEGER, len IN BINARY_INTEGER DEFAULT NULL) RETURN RAW;
    FUNCTION COMPARE(r1 IN RAW, r2 IN RAW, pad IN RAW DEFAULT NULL) RETURN NUMBER;
    FUNCTION REVERSE(r IN RAW) RETURN RAW;
    FUNCTION COPIES(r IN RAW, n IN NUMBER) RETURN RAW;
    FUNCTION BIT_AND(r1 IN RAW, r2 IN RAW) RETURN RAW;
    FUNCTION BIT_OR(r1 IN RAW, r2 IN RAW) RETURN RAW;
    FUNCTION BIT_XOR(r1 IN RAW, r2 IN RAW) RETURN RAW;
    FUNCTION BIT_COMPLEMENT(r IN RAW) RETURN RAW;
    FUNCTION CAST_FROM_NUMBER(n IN NUMBER) RETURN RAW;
    FUNCTION CAST_TO_NUMBER(r IN RAW) RETURN NUMBER;
    FUNCTION CAST_FROM_BINARY_INTEGER(n IN BINARY_INTEGER, endianess IN BINARY_INTEGER DEFAULT 1)
        RETURN RAW;
    FUNCTION CAST_TO_BINARY_INTEGER(r IN RAW, endianess IN BINARY_INTEGER DEFAULT 1) RETURN
        BINARY_INTEGER;
END;
$pkg$;
	EXECUTE $pkg$
CREATE OR REPLACE PACKAGE BODY UTL_RAW IS
    FUNCTION CAST_TO_RAW(c IN VARCHAR2) RETURN RAW IS
    BEGIN
        RETURN pg_catalog.convert_to(c::text, pg_catalog.getdatabaseencoding());
    END;

    FUNCTION CAST_TO_VARCHAR2(r IN RAW) RETURN VARCHAR2 IS
    BEGIN
        RETURN pg_catalog.convert_from(r::pg_catalog.bytea, pg_catalog.getdatabaseencoding());
    END;

    FUNCTION LENGTH(r IN RAW) RETURN NUMBER IS
    BEGIN
        RETURN pg_catalog.octet_length(r::pg_catalog.bytea);
    END;

    FUNCTION CONCAT(r1 IN RAW DEFAULT NULL, r2 IN RAW DEFAULT NULL, r3 IN RAW DEFAULT NULL, r4 IN RAW
        DEFAULT NULL, r5 IN RAW DEFAULT NULL, r6 IN RAW DEFAULT NULL, r7 IN RAW DEFAULT NULL, r8
        IN RAW DEFAULT NULL, r9 IN RAW DEFAULT NULL, r10 IN RAW DEFAULT NULL, r11 IN RAW DEFAULT
        NULL, r12 IN RAW DEFAULT NULL) RETURN RAW IS
        result pg_catalog.bytea;
    BEGIN
        -- an empty value is NULL
        IF r1 IS NOT NULL THEN
            result := CASE WHEN result IS NULL THEN r1::pg_catalog.bytea
                ELSE pg_catalog.byteacat(result, r1::pg_catalog.bytea) END;
        END IF;
        IF r2 IS NOT NULL THEN
            result := CASE WHEN result IS NULL THEN r2::pg_catalog.bytea
                ELSE pg_catalog.byteacat(result, r2::pg_catalog.bytea) END;
        END IF;
        IF r3 IS NOT NULL THEN
            result := CASE WHEN result IS NULL THEN r3::pg_catalog.bytea
                ELSE pg_catalog.byteacat(result, r3::pg_catalog.bytea) END;
        END IF;
        IF r4 IS NOT NULL THEN
            result := CASE WHEN result IS NULL THEN r4::pg_catalog.bytea
                ELSE pg_catalog.byteacat(result, r4::pg_catalog.bytea) END;
        END IF;
        IF r5 IS NOT NULL THEN
            result := CASE WHEN result IS NULL THEN r5::pg_catalog.bytea
                ELSE pg_catalog.byteacat(result, r5::pg_catalog.bytea) END;
        END IF;
        IF r6 IS NOT NULL THEN
            result := CASE WHEN result IS NULL THEN r6::pg_catalog.bytea
                ELSE pg_catalog.byteacat(result, r6::pg_catalog.bytea) END;
        END IF;
        IF r7 IS NOT NULL THEN
            result := CASE WHEN result IS NULL THEN r7::pg_catalog.bytea
                ELSE pg_catalog.byteacat(result, r7::pg_catalog.bytea) END;
        END IF;
        IF r8 IS NOT NULL THEN
            result := CASE WHEN result IS NULL THEN r8::pg_catalog.bytea
                ELSE pg_catalog.byteacat(result, r8::pg_catalog.bytea) END;
        END IF;
        IF r9 IS NOT NULL THEN
            result := CASE WHEN result IS NULL THEN r9::pg_catalog.bytea
                ELSE pg_catalog.byteacat(result, r9::pg_catalog.bytea) END;
        END IF;
        IF r10 IS NOT NULL THEN
            result := CASE WHEN result IS NULL THEN r10::pg_catalog.bytea
                ELSE pg_catalog.byteacat(result, r10::pg_catalog.bytea) END;
        END IF;
        IF r11 IS NOT NULL THEN
            result := CASE WHEN result IS NULL THEN r11::pg_catalog.bytea
                ELSE pg_catalog.byteacat(result, r11::pg_catalog.bytea) END;
        END IF;
        IF r12 IS NOT NULL THEN
            result := CASE WHEN result IS NULL THEN r12::pg_catalog.bytea
                ELSE pg_catalog.byteacat(result, r12::pg_catalog.bytea) END;
        END IF;
        IF pg_catalog.octet_length(result) > 32767 THEN
            RAISE VALUE_ERROR;
        END IF;
        RETURN result;
    END;

    FUNCTION SUBSTR(r IN RAW, pos IN BINARY_INTEGER, len IN BINARY_INTEGER DEFAULT NULL) RETURN RAW IS
        total BINARY_INTEGER;
        first BINARY_INTEGER;
    BEGIN
        IF r IS NULL OR pos IS NULL THEN
            RETURN NULL;
        END IF;
        total := pg_catalog.octet_length(r::pg_catalog.bytea);
        first := CASE WHEN pos < 0 THEN total + pos + 1 ELSE pos END;
        IF pos = 0 OR first < 1 OR first > total OR
            len < 1 OR len > total - first + 1 THEN
            RAISE VALUE_ERROR;
        END IF;
        RETURN pg_catalog.substring(r::pg_catalog.bytea, first,
            COALESCE(len, total - first + 1));
    END;

    FUNCTION COMPARE(r1 IN RAW, r2 IN RAW, pad IN RAW DEFAULT NULL) RETURN NUMBER IS
    BEGIN
        RETURN sys.ora_utl_raw_compare(r1, r2, pad);
    END;

    FUNCTION REVERSE(r IN RAW) RETURN RAW IS
    BEGIN
        IF r IS NULL OR pg_catalog.octet_length(r::pg_catalog.bytea) = 0 THEN
            RAISE VALUE_ERROR;
        END IF;
        RETURN sys.ora_utl_raw_reverse(r);
    END;

    FUNCTION COPIES(r IN RAW, n IN NUMBER) RETURN RAW IS
        result pg_catalog.bytea;
    BEGIN
        IF r IS NULL OR n IS NULL OR n < 1 OR
            pg_catalog.octet_length(r::pg_catalog.bytea) = 0 OR
            pg_catalog.octet_length(r::pg_catalog.bytea) * pg_catalog.trunc(n) > 32767 THEN
            RAISE VALUE_ERROR;
        END IF;
        result := r;
        FOR i IN 2 .. pg_catalog.trunc(n) LOOP
            result := pg_catalog.byteacat(result, r::pg_catalog.bytea);
        END LOOP;
        RETURN result;
    END;

    FUNCTION BIT_AND(r1 IN RAW, r2 IN RAW) RETURN RAW IS
    BEGIN
        RETURN sys.ora_utl_raw_bit_and(r1, r2);
    END;

    FUNCTION BIT_OR(r1 IN RAW, r2 IN RAW) RETURN RAW IS
    BEGIN
        RETURN sys.ora_utl_raw_bit_or(r1, r2);
    END;

    FUNCTION BIT_XOR(r1 IN RAW, r2 IN RAW) RETURN RAW IS
    BEGIN
        RETURN sys.ora_utl_raw_bit_xor(r1, r2);
    END;

    FUNCTION BIT_COMPLEMENT(r IN RAW) RETURN RAW IS
    BEGIN
        RETURN sys.ora_utl_raw_bit_complement(r);
    END;

    FUNCTION CAST_FROM_NUMBER(n IN NUMBER) RETURN RAW IS
    BEGIN
        RETURN sys.ora_cast_from_number(n);
    END;

    FUNCTION CAST_TO_NUMBER(r IN RAW) RETURN NUMBER IS
    BEGIN
        RETURN sys.ora_cast_to_number(r);
    END;

    FUNCTION CAST_FROM_BINARY_INTEGER(n IN BINARY_INTEGER, endianess IN BINARY_INTEGER DEFAULT 1)
        RETURN RAW IS
    BEGIN
        RETURN sys.ora_utl_raw_from_integer(n, endianess);
    END;

    FUNCTION CAST_TO_BINARY_INTEGER(r IN RAW, endianess IN BINARY_INTEGER DEFAULT 1) RETURN
        BINARY_INTEGER IS
    BEGIN
        RETURN sys.ora_utl_raw_to_integer(r, endianess);
    END;
END;
$pkg$;
	EXECUTE 'GRANT EXECUTE ON PACKAGE utl_raw TO PUBLIC';
	PERFORM pg_catalog.set_config('ivorysql.compatible_mode', mode, true);
END
$$;
