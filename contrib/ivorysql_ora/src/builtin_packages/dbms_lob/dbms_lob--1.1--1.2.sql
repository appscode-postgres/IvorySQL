/***************************************************************
 *
 * DBMS_LOB Package, EMPTY_CLOB and EMPTY_BLOB
 *
 * A LOB is a value here and not a locator.  Procedures that change a LOB
 * assign the new value to their IN OUT parameter.
 *
 * contrib/ivorysql_ora/src/builtin_packages/dbms_lob/dbms_lob--1.1--1.2.sql
 *
 ***************************************************************/

/* These are not NULL, although an empty string is. */
CREATE FUNCTION sys.empty_clob() RETURNS sys.clob
AS 'MODULE_PATHNAME', 'ora_empty_lob'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE FUNCTION sys.empty_blob() RETURNS sys.blob
AS 'MODULE_PATHNAME', 'ora_empty_lob'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE FUNCTION sys._ora_charset_id(pg_catalog.text) RETURNS pg_catalog.int4
AS 'MODULE_PATHNAME', 'ora_nls_charset_id'
LANGUAGE C STABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.nls_charset_id(pg_catalog.text) RETURNS sys.number
AS $$ SELECT sys._ora_charset_id($1)::sys.number $$
LANGUAGE SQL STABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.nls_charset_name(sys.number) RETURNS sys.oravarcharbyte
AS 'MODULE_PATHNAME', 'ora_nls_charset_name'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

/* CONVERT(string, destination [, source]).  The parser keeps the type CLOB. */
CREATE FUNCTION sys.convert(pg_catalog.text, pg_catalog.text) RETURNS sys.oravarcharbyte
AS 'MODULE_PATHNAME', 'ora_convert'
LANGUAGE C STABLE PARALLEL SAFE;

CREATE FUNCTION sys.convert(pg_catalog.text, pg_catalog.text, pg_catalog.text) RETURNS sys.oravarcharbyte
AS 'MODULE_PATHNAME', 'ora_convert'
LANGUAGE C STABLE PARALLEL SAFE;

/* The functions behind the package.  Amounts and offsets start with 1. */
CREATE FUNCTION sys._ora_lob_substr(pg_catalog.bytea, sys.number, sys.number) RETURNS pg_catalog.bytea
AS 'MODULE_PATHNAME', 'ora_lob_substr'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE FUNCTION sys._ora_lob_instr(pg_catalog.bytea, pg_catalog.bytea, sys.number, sys.number) RETURNS pg_catalog.int8
AS 'MODULE_PATHNAME', 'ora_lob_instr'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE FUNCTION sys._ora_lob_compare(pg_catalog.bytea, pg_catalog.bytea, sys.number, sys.number, sys.number) RETURNS pg_catalog.int4
AS 'MODULE_PATHNAME', 'ora_lob_compare'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE FUNCTION sys._ora_lob_read(pg_catalog.bytea, sys.number, sys.number) RETURNS pg_catalog.bytea
AS 'MODULE_PATHNAME', 'ora_lob_read'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE FUNCTION sys._ora_lob_write(pg_catalog.bytea, sys.number, sys.number, pg_catalog.bytea) RETURNS pg_catalog.bytea
AS 'MODULE_PATHNAME', 'ora_lob_write'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE FUNCTION sys._ora_lob_writeappend(pg_catalog.bytea, sys.number, pg_catalog.bytea) RETURNS pg_catalog.bytea
AS 'MODULE_PATHNAME', 'ora_lob_writeappend'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE FUNCTION sys._ora_lob_append(pg_catalog.bytea, pg_catalog.bytea) RETURNS pg_catalog.bytea
AS 'MODULE_PATHNAME', 'ora_lob_append'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE FUNCTION sys._ora_lob_copy(pg_catalog.bytea, pg_catalog.bytea, sys.number, sys.number, sys.number) RETURNS pg_catalog.bytea
AS 'MODULE_PATHNAME', 'ora_lob_copy'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE FUNCTION sys._ora_lob_trim(pg_catalog.bytea, sys.number) RETURNS pg_catalog.bytea
AS 'MODULE_PATHNAME', 'ora_lob_trim'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE FUNCTION sys._ora_lob_erase(pg_catalog.bytea, sys.number, sys.number) RETURNS pg_catalog.bytea
AS 'MODULE_PATHNAME', 'ora_lob_erase'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE FUNCTION sys._ora_lob_erased(pg_catalog.bytea, sys.number, sys.number) RETURNS pg_catalog.int4
AS 'MODULE_PATHNAME', 'ora_lob_erased'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE FUNCTION sys._ora_lob_convert(src pg_catalog.bytea, amount sys.number, src_offset sys.number, csid sys.number,
  OUT data pg_catalog.text, OUT used pg_catalog.int4, OUT warning pg_catalog.int4)
AS 'MODULE_PATHNAME', 'ora_lob_convert'
LANGUAGE C STABLE PARALLEL SAFE;

CREATE FUNCTION sys._ora_lob_substr(pg_catalog.text, sys.number, sys.number) RETURNS pg_catalog.text
AS 'MODULE_PATHNAME', 'ora_lob_substr'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE FUNCTION sys._ora_lob_instr(pg_catalog.text, pg_catalog.text, sys.number, sys.number) RETURNS pg_catalog.int8
AS 'MODULE_PATHNAME', 'ora_lob_instr'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE FUNCTION sys._ora_lob_compare(pg_catalog.text, pg_catalog.text, sys.number, sys.number, sys.number) RETURNS pg_catalog.int4
AS 'MODULE_PATHNAME', 'ora_lob_compare'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE FUNCTION sys._ora_lob_read(pg_catalog.text, sys.number, sys.number) RETURNS pg_catalog.text
AS 'MODULE_PATHNAME', 'ora_lob_read'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE FUNCTION sys._ora_lob_write(pg_catalog.text, sys.number, sys.number, pg_catalog.text) RETURNS pg_catalog.text
AS 'MODULE_PATHNAME', 'ora_lob_write'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE FUNCTION sys._ora_lob_writeappend(pg_catalog.text, sys.number, pg_catalog.text) RETURNS pg_catalog.text
AS 'MODULE_PATHNAME', 'ora_lob_writeappend'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE FUNCTION sys._ora_lob_append(pg_catalog.text, pg_catalog.text) RETURNS pg_catalog.text
AS 'MODULE_PATHNAME', 'ora_lob_append'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE FUNCTION sys._ora_lob_copy(pg_catalog.text, pg_catalog.text, sys.number, sys.number, sys.number) RETURNS pg_catalog.text
AS 'MODULE_PATHNAME', 'ora_lob_copy'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE FUNCTION sys._ora_lob_trim(pg_catalog.text, sys.number) RETURNS pg_catalog.text
AS 'MODULE_PATHNAME', 'ora_lob_trim'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE FUNCTION sys._ora_lob_erase(pg_catalog.text, sys.number, sys.number) RETURNS pg_catalog.text
AS 'MODULE_PATHNAME', 'ora_lob_erase'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE FUNCTION sys._ora_lob_erased(pg_catalog.text, sys.number, sys.number) RETURNS pg_catalog.int4
AS 'MODULE_PATHNAME', 'ora_lob_erased'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE FUNCTION sys._ora_lob_convert(src pg_catalog.text, amount sys.number, src_offset sys.number, csid sys.number,
  OUT data pg_catalog.bytea, OUT used pg_catalog.int4, OUT warning pg_catalog.int4)
AS 'MODULE_PATHNAME', 'ora_lob_convert'
LANGUAGE C STABLE PARALLEL SAFE;

CREATE FUNCTION sys._ora_lob_put(lob pg_catalog.bytea, dest_offset sys.number, data pg_catalog.bytea) RETURNS pg_catalog.bytea
AS 'MODULE_PATHNAME', 'ora_lob_put'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE FUNCTION sys._ora_lob_put(lob pg_catalog.text, dest_offset sys.number, data pg_catalog.text) RETURNS pg_catalog.text
AS 'MODULE_PATHNAME', 'ora_lob_put'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

/*
 * The update can run with ivorysql.compatible_mode = pg, where there is no
 * CREATE PACKAGE.
 */
DO $do$
DECLARE
	old_mode text := pg_catalog.current_setting('ivorysql.compatible_mode');
BEGIN
PERFORM pg_catalog.set_config('ivorysql.compatible_mode', 'oracle', true);

EXECUTE $pkg$
CREATE PACKAGE sys.dbms_lob AUTHID CURRENT_USER IS
  call CONSTANT PLS_INTEGER := 12;
  session CONSTANT PLS_INTEGER := 10;
  file_readonly CONSTANT BINARY_INTEGER := 0;
  lob_readonly CONSTANT BINARY_INTEGER := 0;
  lob_readwrite CONSTANT BINARY_INTEGER := 1;
  lobmaxsize CONSTANT NUMBER := 18446744073709551615;
  default_csid CONSTANT INTEGER := 0;
  default_lang_ctx CONSTANT INTEGER := 0;
  no_warning CONSTANT INTEGER := 0;
  warn_inconvertible_char CONSTANT INTEGER := 1;

  invalid_argval EXCEPTION;
  PRAGMA EXCEPTION_INIT(invalid_argval, -21560);
  access_error EXCEPTION;
  PRAGMA EXCEPTION_INIT(access_error, -22925);

  FUNCTION getlength(lob_loc IN BLOB) RETURN NUMBER;
  FUNCTION getchunksize(lob_loc IN BLOB) RETURN NUMBER;
  FUNCTION substr(lob_loc IN BLOB, amount IN NUMBER := 32767, "OFFSET" IN NUMBER := 1) RETURN RAW;
  FUNCTION instr(lob_loc IN BLOB, pattern IN RAW, "OFFSET" IN NUMBER := 1, nth IN NUMBER := 1) RETURN NUMBER;
  FUNCTION compare(lob_1 IN BLOB, lob_2 IN BLOB, amount IN NUMBER := 18446744073709551615, offset_1 IN NUMBER := 1, offset_2 IN NUMBER := 1) RETURN NUMBER;
  FUNCTION istemporary(lob_loc IN BLOB) RETURN NUMBER;
  FUNCTION isopen(lob_loc IN BLOB) RETURN NUMBER;
  PROCEDURE createtemporary(lob_loc IN OUT NOCOPY BLOB, cache IN BOOLEAN, dur IN PLS_INTEGER := 10);
  PROCEDURE freetemporary(lob_loc IN OUT NOCOPY BLOB);
  PROCEDURE open(lob_loc IN OUT NOCOPY BLOB, open_mode IN BINARY_INTEGER);
  PROCEDURE close(lob_loc IN OUT NOCOPY BLOB);
  PROCEDURE read(lob_loc IN BLOB, amount IN OUT NOCOPY NUMBER, "OFFSET" IN NUMBER, buffer OUT RAW);
  PROCEDURE write(lob_loc IN OUT NOCOPY BLOB, amount IN NUMBER, "OFFSET" IN NUMBER, buffer IN RAW);
  PROCEDURE writeappend(lob_loc IN OUT NOCOPY BLOB, amount IN NUMBER, buffer IN RAW);
  PROCEDURE append(dest_lob IN OUT NOCOPY BLOB, src_lob IN BLOB);
  PROCEDURE copy(dest_lob IN OUT NOCOPY BLOB, src_lob IN BLOB, amount IN NUMBER, dest_offset IN NUMBER := 1, src_offset IN NUMBER := 1);
  PROCEDURE trim(lob_loc IN OUT NOCOPY BLOB, newlen IN NUMBER);
  PROCEDURE erase(lob_loc IN OUT NOCOPY BLOB, amount IN OUT NOCOPY NUMBER, "OFFSET" IN NUMBER := 1);
  FUNCTION getlength(lob_loc IN CLOB) RETURN NUMBER;
  FUNCTION getchunksize(lob_loc IN CLOB) RETURN NUMBER;
  FUNCTION substr(lob_loc IN CLOB, amount IN NUMBER := 32767, "OFFSET" IN NUMBER := 1) RETURN VARCHAR2;
  FUNCTION instr(lob_loc IN CLOB, pattern IN VARCHAR2, "OFFSET" IN NUMBER := 1, nth IN NUMBER := 1) RETURN NUMBER;
  FUNCTION compare(lob_1 IN CLOB, lob_2 IN CLOB, amount IN NUMBER := 18446744073709551615, offset_1 IN NUMBER := 1, offset_2 IN NUMBER := 1) RETURN NUMBER;
  FUNCTION istemporary(lob_loc IN CLOB) RETURN NUMBER;
  FUNCTION isopen(lob_loc IN CLOB) RETURN NUMBER;
  PROCEDURE createtemporary(lob_loc IN OUT NOCOPY CLOB, cache IN BOOLEAN, dur IN PLS_INTEGER := 10);
  PROCEDURE freetemporary(lob_loc IN OUT NOCOPY CLOB);
  PROCEDURE open(lob_loc IN OUT NOCOPY CLOB, open_mode IN BINARY_INTEGER);
  PROCEDURE close(lob_loc IN OUT NOCOPY CLOB);
  PROCEDURE read(lob_loc IN CLOB, amount IN OUT NOCOPY NUMBER, "OFFSET" IN NUMBER, buffer OUT VARCHAR2);
  PROCEDURE write(lob_loc IN OUT NOCOPY CLOB, amount IN NUMBER, "OFFSET" IN NUMBER, buffer IN VARCHAR2);
  PROCEDURE writeappend(lob_loc IN OUT NOCOPY CLOB, amount IN NUMBER, buffer IN VARCHAR2);
  PROCEDURE append(dest_lob IN OUT NOCOPY CLOB, src_lob IN CLOB);
  PROCEDURE copy(dest_lob IN OUT NOCOPY CLOB, src_lob IN CLOB, amount IN NUMBER, dest_offset IN NUMBER := 1, src_offset IN NUMBER := 1);
  PROCEDURE trim(lob_loc IN OUT NOCOPY CLOB, newlen IN NUMBER);
  PROCEDURE erase(lob_loc IN OUT NOCOPY CLOB, amount IN OUT NOCOPY NUMBER, "OFFSET" IN NUMBER := 1);
  PROCEDURE converttoblob(dest_lob IN OUT NOCOPY BLOB, src_clob IN CLOB, amount IN NUMBER, dest_offset IN OUT NUMBER, src_offset IN OUT NUMBER, blob_csid IN NUMBER, lang_context IN OUT NUMBER, warning OUT NUMBER);
  PROCEDURE converttoclob(dest_lob IN OUT NOCOPY CLOB, src_blob IN BLOB, amount IN NUMBER, dest_offset IN OUT NUMBER, src_offset IN OUT NUMBER, blob_csid IN NUMBER, lang_context IN OUT NUMBER, warning OUT NUMBER);
END;
$pkg$;

EXECUTE $pkg$
CREATE PACKAGE BODY sys.dbms_lob IS
  FUNCTION getlength(lob_loc IN BLOB) RETURN NUMBER IS
  BEGIN
    RETURN pg_catalog.octet_length(lob_loc::pg_catalog.bytea);
  END;

  FUNCTION getchunksize(lob_loc IN BLOB) RETURN NUMBER IS
  BEGIN
    RETURN CASE WHEN lob_loc IS NOT NULL THEN 8132 END;
  END;

  FUNCTION substr(lob_loc IN BLOB, amount IN NUMBER := 32767, "OFFSET" IN NUMBER := 1) RETURN RAW IS
  BEGIN
    RETURN sys._ora_lob_substr(lob_loc::pg_catalog.bytea, amount, "OFFSET");
  END;

  FUNCTION instr(lob_loc IN BLOB, pattern IN RAW, "OFFSET" IN NUMBER := 1, nth IN NUMBER := 1) RETURN NUMBER IS
  BEGIN
    RETURN sys._ora_lob_instr(lob_loc::pg_catalog.bytea, pattern::pg_catalog.bytea, "OFFSET", nth);
  END;

  FUNCTION compare(lob_1 IN BLOB, lob_2 IN BLOB, amount IN NUMBER := 18446744073709551615, offset_1 IN NUMBER := 1, offset_2 IN NUMBER := 1) RETURN NUMBER IS
  BEGIN
    RETURN sys._ora_lob_compare(lob_1::pg_catalog.bytea, lob_2::pg_catalog.bytea, amount, offset_1, offset_2);
  END;

  FUNCTION istemporary(lob_loc IN BLOB) RETURN NUMBER IS
  BEGIN
    RETURN CASE WHEN lob_loc IS NOT NULL THEN 1 END;
  END;

  FUNCTION isopen(lob_loc IN BLOB) RETURN NUMBER IS
  BEGIN
    RETURN CASE WHEN lob_loc IS NOT NULL THEN 0 END;
  END;

  PROCEDURE createtemporary(lob_loc IN OUT NOCOPY BLOB, cache IN BOOLEAN, dur IN PLS_INTEGER := 10) IS
  BEGIN
    lob_loc := sys.empty_blob();
  END;

  PROCEDURE freetemporary(lob_loc IN OUT NOCOPY BLOB) IS
  BEGIN
    lob_loc := NULL;
  END;

  PROCEDURE open(lob_loc IN OUT NOCOPY BLOB, open_mode IN BINARY_INTEGER) IS
  BEGIN
    IF lob_loc IS NULL THEN
      RAISE value_error;
    ELSIF open_mode IS NULL OR open_mode NOT IN (0, 1) THEN
      RAISE invalid_argval;
    END IF;
  END;

  PROCEDURE close(lob_loc IN OUT NOCOPY BLOB) IS
  BEGIN
    IF lob_loc IS NULL THEN
      RAISE value_error;
    END IF;
  END;

  PROCEDURE read(lob_loc IN BLOB, amount IN OUT NOCOPY NUMBER, "OFFSET" IN NUMBER, buffer OUT RAW) IS
  BEGIN
    buffer := sys._ora_lob_read(lob_loc::pg_catalog.bytea, amount, "OFFSET");
    amount := pg_catalog.octet_length(buffer::pg_catalog.bytea);
  END;

  PROCEDURE write(lob_loc IN OUT NOCOPY BLOB, amount IN NUMBER, "OFFSET" IN NUMBER, buffer IN RAW) IS
  BEGIN
    lob_loc := sys._ora_lob_write(lob_loc::pg_catalog.bytea, amount, "OFFSET", buffer::pg_catalog.bytea);
  END;

  PROCEDURE writeappend(lob_loc IN OUT NOCOPY BLOB, amount IN NUMBER, buffer IN RAW) IS
  BEGIN
    lob_loc := sys._ora_lob_writeappend(lob_loc::pg_catalog.bytea, amount, buffer::pg_catalog.bytea);
  END;

  PROCEDURE append(dest_lob IN OUT NOCOPY BLOB, src_lob IN BLOB) IS
  BEGIN
    dest_lob := sys._ora_lob_append(dest_lob::pg_catalog.bytea, src_lob::pg_catalog.bytea);
  END;

  PROCEDURE copy(dest_lob IN OUT NOCOPY BLOB, src_lob IN BLOB, amount IN NUMBER, dest_offset IN NUMBER := 1, src_offset IN NUMBER := 1) IS
  BEGIN
    dest_lob := sys._ora_lob_copy(dest_lob::pg_catalog.bytea, src_lob::pg_catalog.bytea, amount, dest_offset, src_offset);
  END;

  PROCEDURE trim(lob_loc IN OUT NOCOPY BLOB, newlen IN NUMBER) IS
  BEGIN
    lob_loc := sys._ora_lob_trim(lob_loc::pg_catalog.bytea, newlen);
  END;

  PROCEDURE erase(lob_loc IN OUT NOCOPY BLOB, amount IN OUT NOCOPY NUMBER, "OFFSET" IN NUMBER := 1) IS
    erased NUMBER;
  BEGIN
    erased := sys._ora_lob_erased(lob_loc::pg_catalog.bytea, amount, "OFFSET");
    lob_loc := sys._ora_lob_erase(lob_loc::pg_catalog.bytea, amount, "OFFSET");
    amount := erased;
  END;

  FUNCTION getlength(lob_loc IN CLOB) RETURN NUMBER IS
  BEGIN
    RETURN pg_catalog.char_length(lob_loc::pg_catalog.text);
  END;

  FUNCTION getchunksize(lob_loc IN CLOB) RETURN NUMBER IS
  BEGIN
    RETURN CASE WHEN lob_loc IS NOT NULL THEN 8132 END;
  END;

  FUNCTION substr(lob_loc IN CLOB, amount IN NUMBER := 32767, "OFFSET" IN NUMBER := 1) RETURN VARCHAR2 IS
  BEGIN
    RETURN sys._ora_lob_substr(lob_loc::pg_catalog.text, amount, "OFFSET");
  END;

  FUNCTION instr(lob_loc IN CLOB, pattern IN VARCHAR2, "OFFSET" IN NUMBER := 1, nth IN NUMBER := 1) RETURN NUMBER IS
  BEGIN
    RETURN sys._ora_lob_instr(lob_loc::pg_catalog.text, pattern::pg_catalog.text, "OFFSET", nth);
  END;

  FUNCTION compare(lob_1 IN CLOB, lob_2 IN CLOB, amount IN NUMBER := 18446744073709551615, offset_1 IN NUMBER := 1, offset_2 IN NUMBER := 1) RETURN NUMBER IS
  BEGIN
    RETURN sys._ora_lob_compare(lob_1::pg_catalog.text, lob_2::pg_catalog.text, amount, offset_1, offset_2);
  END;

  FUNCTION istemporary(lob_loc IN CLOB) RETURN NUMBER IS
  BEGIN
    RETURN CASE WHEN lob_loc IS NOT NULL THEN 1 END;
  END;

  FUNCTION isopen(lob_loc IN CLOB) RETURN NUMBER IS
  BEGIN
    RETURN CASE WHEN lob_loc IS NOT NULL THEN 0 END;
  END;

  PROCEDURE createtemporary(lob_loc IN OUT NOCOPY CLOB, cache IN BOOLEAN, dur IN PLS_INTEGER := 10) IS
  BEGIN
    lob_loc := sys.empty_clob();
  END;

  PROCEDURE freetemporary(lob_loc IN OUT NOCOPY CLOB) IS
  BEGIN
    lob_loc := NULL;
  END;

  PROCEDURE open(lob_loc IN OUT NOCOPY CLOB, open_mode IN BINARY_INTEGER) IS
  BEGIN
    IF lob_loc IS NULL THEN
      RAISE value_error;
    ELSIF open_mode IS NULL OR open_mode NOT IN (0, 1) THEN
      RAISE invalid_argval;
    END IF;
  END;

  PROCEDURE close(lob_loc IN OUT NOCOPY CLOB) IS
  BEGIN
    IF lob_loc IS NULL THEN
      RAISE value_error;
    END IF;
  END;

  PROCEDURE read(lob_loc IN CLOB, amount IN OUT NOCOPY NUMBER, "OFFSET" IN NUMBER, buffer OUT VARCHAR2) IS
  BEGIN
    buffer := sys._ora_lob_read(lob_loc::pg_catalog.text, amount, "OFFSET");
    amount := pg_catalog.char_length(buffer::pg_catalog.text);
  END;

  PROCEDURE write(lob_loc IN OUT NOCOPY CLOB, amount IN NUMBER, "OFFSET" IN NUMBER, buffer IN VARCHAR2) IS
  BEGIN
    lob_loc := sys._ora_lob_write(lob_loc::pg_catalog.text, amount, "OFFSET", buffer::pg_catalog.text);
  END;

  PROCEDURE writeappend(lob_loc IN OUT NOCOPY CLOB, amount IN NUMBER, buffer IN VARCHAR2) IS
  BEGIN
    lob_loc := sys._ora_lob_writeappend(lob_loc::pg_catalog.text, amount, buffer::pg_catalog.text);
  END;

  PROCEDURE append(dest_lob IN OUT NOCOPY CLOB, src_lob IN CLOB) IS
  BEGIN
    dest_lob := sys._ora_lob_append(dest_lob::pg_catalog.text, src_lob::pg_catalog.text);
  END;

  PROCEDURE copy(dest_lob IN OUT NOCOPY CLOB, src_lob IN CLOB, amount IN NUMBER, dest_offset IN NUMBER := 1, src_offset IN NUMBER := 1) IS
  BEGIN
    dest_lob := sys._ora_lob_copy(dest_lob::pg_catalog.text, src_lob::pg_catalog.text, amount, dest_offset, src_offset);
  END;

  PROCEDURE trim(lob_loc IN OUT NOCOPY CLOB, newlen IN NUMBER) IS
  BEGIN
    lob_loc := sys._ora_lob_trim(lob_loc::pg_catalog.text, newlen);
  END;

  PROCEDURE erase(lob_loc IN OUT NOCOPY CLOB, amount IN OUT NOCOPY NUMBER, "OFFSET" IN NUMBER := 1) IS
    erased NUMBER;
  BEGIN
    erased := sys._ora_lob_erased(lob_loc::pg_catalog.text, amount, "OFFSET");
    lob_loc := sys._ora_lob_erase(lob_loc::pg_catalog.text, amount, "OFFSET");
    amount := erased;
  END;

  PROCEDURE converttoblob(dest_lob IN OUT NOCOPY BLOB, src_clob IN CLOB, amount IN NUMBER, dest_offset IN OUT NUMBER, src_offset IN OUT NUMBER, blob_csid IN NUMBER, lang_context IN OUT NUMBER, warning OUT NUMBER) IS
    piece pg_catalog.bytea;
    used NUMBER;
  BEGIN
    SELECT c.data, c.used, c.warning INTO piece, used, warning
    FROM sys._ora_lob_convert(src_clob::pg_catalog.text, amount, src_offset, blob_csid) c;
    dest_lob := sys._ora_lob_put(dest_lob::pg_catalog.bytea, dest_offset, piece);
    dest_offset := dest_offset + pg_catalog.octet_length(piece);
    src_offset := src_offset + used;
  END;

  PROCEDURE converttoclob(dest_lob IN OUT NOCOPY CLOB, src_blob IN BLOB, amount IN NUMBER, dest_offset IN OUT NUMBER, src_offset IN OUT NUMBER, blob_csid IN NUMBER, lang_context IN OUT NUMBER, warning OUT NUMBER) IS
    piece pg_catalog.text;
    used NUMBER;
  BEGIN
    SELECT c.data, c.used, c.warning INTO piece, used, warning
    FROM sys._ora_lob_convert(src_blob::pg_catalog.bytea, amount, src_offset, blob_csid) c;
    dest_lob := sys._ora_lob_put(dest_lob::pg_catalog.text, dest_offset, piece);
    dest_offset := dest_offset + pg_catalog.char_length(piece);
    src_offset := src_offset + used;
  END;
END;
$pkg$;

-- It only works with its arguments, and with the rights of the caller.
EXECUTE 'GRANT EXECUTE ON PACKAGE sys.dbms_lob TO PUBLIC';

PERFORM pg_catalog.set_config('ivorysql.compatible_mode', old_mode, true);
END $do$ LANGUAGE plpgsql;
