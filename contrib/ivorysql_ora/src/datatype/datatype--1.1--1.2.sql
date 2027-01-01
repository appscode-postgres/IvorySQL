/* CHAR keeps its blanks when it is converted to another string type */

CREATE OR REPLACE FUNCTION sys.text(sys.oracharchar) RETURNS pg_catalog.text
AS 'MODULE_PATHNAME','orachar_text'
LANGUAGE C
PARALLEL SAFE
STRICT
IMMUTABLE;

CREATE OR REPLACE FUNCTION sys.orachar_oravarchar(sys.oracharchar) RETURNS sys.oravarcharchar
AS 'MODULE_PATHNAME','orachar_text'
LANGUAGE C
PARALLEL SAFE
STRICT
IMMUTABLE;

CREATE OR REPLACE FUNCTION sys.orachar_oravarcharbyte(sys.oracharchar) RETURNS sys.oravarcharbyte
AS 'MODULE_PATHNAME','orachar_text'
LANGUAGE C
PARALLEL SAFE
STRICT
IMMUTABLE;

CREATE OR REPLACE FUNCTION sys.text(sys.oracharbyte) RETURNS pg_catalog.text
AS 'MODULE_PATHNAME','orachar_text'
LANGUAGE C
PARALLEL SAFE
STRICT
IMMUTABLE;

CREATE OR REPLACE FUNCTION sys.orachar_oravarchar(sys.oracharbyte) RETURNS sys.oravarcharchar
AS 'MODULE_PATHNAME','orachar_text'
LANGUAGE C
PARALLEL SAFE
STRICT
IMMUTABLE;

CREATE OR REPLACE FUNCTION sys.orachar_oravarcharbyte(sys.oracharbyte) RETURNS sys.oravarcharbyte
AS 'MODULE_PATHNAME','orachar_text'
LANGUAGE C
PARALLEL SAFE
STRICT
IMMUTABLE;

/*
 * Indexes that use these functions contain the values without the blanks.
 * Name other objects whose stored data depends on them.
 */
DO $char_blanks$
DECLARE
	funcs pg_catalog.oid[] := ARRAY[
		'sys.text(sys.oracharchar)'::pg_catalog.regprocedure,
		'sys.orachar_oravarchar(sys.oracharchar)'::pg_catalog.regprocedure,
		'sys.orachar_oravarcharbyte(sys.oracharchar)'::pg_catalog.regprocedure,
		'sys.text(sys.oracharbyte)'::pg_catalog.regprocedure,
		'sys.orachar_oravarchar(sys.oracharbyte)'::pg_catalog.regprocedure,
		'sys.orachar_oravarcharbyte(sys.oracharbyte)'::pg_catalog.regprocedure];
	index_name pg_catalog.text;
	objects pg_catalog.text;
	err_state pg_catalog.text;
	err_message pg_catalog.text;
	err_detail pg_catalog.text;
BEGIN
	FOR index_name IN
		SELECT DISTINCT c.oid::pg_catalog.regclass::pg_catalog.text
		FROM pg_catalog.pg_class c
		JOIN pg_catalog.pg_index i ON i.indexrelid = c.oid AND i.indisvalid
		JOIN pg_catalog.pg_depend d
			ON d.classid = 'pg_catalog.pg_class'::pg_catalog.regclass
			AND d.objid = c.oid
			AND d.refclassid = 'pg_catalog.pg_proc'::pg_catalog.regclass
			AND d.refobjid = ANY (funcs)
		WHERE c.relkind = 'i' AND NOT pg_catalog.pg_is_other_temp_schema(c.relnamespace)
	LOOP
		BEGIN
			EXECUTE 'REINDEX INDEX ' || index_name;
		EXCEPTION WHEN OTHERS THEN
			GET STACKED DIAGNOSTICS err_state = RETURNED_SQLSTATE,
				err_message = MESSAGE_TEXT, err_detail = PG_EXCEPTION_DETAIL;
			RAISE EXCEPTION USING
				ERRCODE = err_state,
				MESSAGE = pg_catalog.format('could not rebuild index %s: %s', index_name, err_message),
				DETAIL = err_detail,
				HINT = 'CHAR values now keep their trailing blanks when they are converted to another string type, which changes the keys of this index. Drop the index, update the extension, and create an index that suits the new values.';
		END;
	END LOOP;

	SELECT pg_catalog.string_agg(DISTINCT pg_catalog.pg_describe_object(o.classid, o.objid, o.objsubid), E'\n')
	INTO objects
	FROM (
		SELECT d.classid, d.objid, d.objsubid, d.refobjid
		FROM pg_catalog.pg_depend d
		JOIN pg_catalog.pg_constraint c ON c.oid = d.objid AND c.contype = 'c'
		WHERE d.classid = 'pg_catalog.pg_constraint'::pg_catalog.regclass
			AND d.refclassid = 'pg_catalog.pg_proc'::pg_catalog.regclass
		UNION ALL
		SELECT 'pg_catalog.pg_class'::pg_catalog.regclass, a.attrelid, a.attnum, d.refobjid
		FROM pg_catalog.pg_depend d
		JOIN pg_catalog.pg_attrdef ad ON ad.oid = d.objid
		JOIN pg_catalog.pg_attribute a
			ON a.attrelid = ad.adrelid AND a.attnum = ad.adnum AND a.attgenerated = 's'
		WHERE d.classid = 'pg_catalog.pg_attrdef'::pg_catalog.regclass
			AND d.refclassid = 'pg_catalog.pg_proc'::pg_catalog.regclass
		UNION ALL
		SELECT 'pg_catalog.pg_class'::pg_catalog.regclass, c.oid, 0, d.refobjid
		FROM pg_catalog.pg_depend d
		JOIN pg_catalog.pg_rewrite r ON r.oid = d.objid
		JOIN pg_catalog.pg_class c ON c.oid = r.ev_class AND c.relkind = 'm'
		WHERE d.classid = 'pg_catalog.pg_rewrite'::pg_catalog.regclass
			AND d.refclassid = 'pg_catalog.pg_proc'::pg_catalog.regclass
		UNION ALL
		SELECT d.classid, d.objid, 0, d.refobjid
		FROM pg_catalog.pg_depend d
		JOIN pg_catalog.pg_class c ON c.oid = d.objid AND c.relkind = 'p'
		WHERE d.classid = 'pg_catalog.pg_class'::pg_catalog.regclass
			AND d.refclassid = 'pg_catalog.pg_proc'::pg_catalog.regclass
	) o
	WHERE o.refobjid = ANY (funcs);

	IF objects IS NOT NULL THEN
		RAISE WARNING USING
			MESSAGE = 'some objects were made when CHAR values lost their trailing blanks in string operations',
			DETAIL = objects,
			HINT = 'The blanks are kept now. Set the expressions of generated columns again with ALTER TABLE ... ALTER COLUMN ... SET EXPRESSION, refresh materialized views, and check that existing rows satisfy the check constraints and are in the right partitions.';
	END IF;
END
$char_blanks$ LANGUAGE plpgsql;

/*
 * RAW is converted to and from strings in hexadecimal now.  pg_upgrade reads
 * the expressions of all objects with the new rules, but keeps stored data.
 * Rebuild the indexes, and name other objects whose data can be out of date.
 */
DO $raw_hex$
DECLARE
	pattern CONSTANT pg_catalog.text := '\mora_(raw_to_char|char_to_raw)\(';
	index_name pg_catalog.text;
	objects pg_catalog.text;
BEGIN
	FOR index_name IN
		SELECT c.oid::pg_catalog.regclass::pg_catalog.text
		FROM pg_catalog.pg_class c
		JOIN pg_catalog.pg_index i ON i.indexrelid = c.oid AND i.indisvalid
		WHERE c.relkind = 'i' AND NOT pg_catalog.pg_is_other_temp_schema(c.relnamespace)
			AND (i.indexprs IS NOT NULL OR i.indpred IS NOT NULL)
			AND pg_catalog.pg_get_indexdef(c.oid) ~ pattern
	LOOP
		EXECUTE 'REINDEX INDEX ' || index_name;
	END LOOP;

	SELECT pg_catalog.string_agg(o.name, E'\n' ORDER BY o.name)
	INTO objects
	FROM (
		SELECT pg_catalog.pg_describe_object('pg_catalog.pg_class'::pg_catalog.regclass, a.attrelid, a.attnum) AS name
		FROM pg_catalog.pg_attrdef ad
		JOIN pg_catalog.pg_attribute a
			ON a.attrelid = ad.adrelid AND a.attnum = ad.adnum AND a.attgenerated = 's'
		WHERE pg_catalog.pg_get_expr(ad.adbin, ad.adrelid) ~ pattern
		UNION ALL
		SELECT pg_catalog.pg_describe_object('pg_catalog.pg_class'::pg_catalog.regclass, c.oid, 0)
		FROM pg_catalog.pg_class c
		WHERE c.relkind = 'm' AND pg_catalog.pg_get_viewdef(c.oid) ~ pattern
		UNION ALL
		SELECT pg_catalog.pg_describe_object('pg_catalog.pg_constraint'::pg_catalog.regclass, c.oid, 0)
		FROM pg_catalog.pg_constraint c
		WHERE c.contype = 'c' AND pg_catalog.pg_get_constraintdef(c.oid) ~ pattern
		UNION ALL
		SELECT pg_catalog.pg_describe_object('pg_catalog.pg_class'::pg_catalog.regclass, p.partrelid, 0)
		FROM pg_catalog.pg_partitioned_table p
		WHERE p.partexprs IS NOT NULL AND pg_catalog.pg_get_partkeydef(p.partrelid) ~ pattern
	) o;

	IF objects IS NOT NULL THEN
		RAISE WARNING USING
			MESSAGE = 'some objects convert between RAW and strings, which is done in hexadecimal now',
			DETAIL = objects,
			HINT = 'Their stored data can still have the old values. Set the expressions of generated columns again with ALTER TABLE ... ALTER COLUMN ... SET EXPRESSION, refresh materialized views, and check that existing rows satisfy the check constraints and are in the right partitions.';
	END IF;
END
$raw_hex$ LANGUAGE plpgsql;

/* ROWID and UROWID are converted to and from strings, as in Oracle */

CREATE CAST (sys.rowid AS sys.oravarcharchar) WITH INOUT AS IMPLICIT;
CREATE CAST (sys.rowid AS sys.oravarcharbyte) WITH INOUT AS IMPLICIT;
CREATE CAST (sys.urowid AS sys.oravarcharchar) WITH INOUT AS IMPLICIT;
CREATE CAST (sys.urowid AS sys.oravarcharbyte) WITH INOUT AS IMPLICIT;

CREATE CAST (sys.oravarcharchar AS sys.rowid) WITH INOUT AS ASSIGNMENT;
CREATE CAST (sys.oravarcharbyte AS sys.rowid) WITH INOUT AS ASSIGNMENT;
CREATE CAST (sys.oracharchar AS sys.rowid) WITH INOUT AS ASSIGNMENT;
CREATE CAST (sys.oracharbyte AS sys.rowid) WITH INOUT AS ASSIGNMENT;
CREATE CAST (pg_catalog.text AS sys.rowid) WITH INOUT AS ASSIGNMENT;
CREATE CAST (sys.oravarcharchar AS sys.urowid) WITH INOUT AS ASSIGNMENT;
CREATE CAST (sys.oravarcharbyte AS sys.urowid) WITH INOUT AS ASSIGNMENT;
CREATE CAST (sys.oracharchar AS sys.urowid) WITH INOUT AS ASSIGNMENT;
CREATE CAST (sys.oracharbyte AS sys.urowid) WITH INOUT AS ASSIGNMENT;
CREATE CAST (pg_catalog.text AS sys.urowid) WITH INOUT AS ASSIGNMENT;

/* A scale of -127 makes the NUMBER a FLOAT, whose precision is in bits. */
CREATE OR REPLACE FUNCTION sys.numbertypmodin(cstring[])
RETURNS integer
AS 'MODULE_PATHNAME', 'ora_number_typmod_in'
LANGUAGE C
PARALLEL SAFE
STRICT
IMMUTABLE;

/*
 * Compare a NUMBER with an integer column without converting the column, so that
 * an index can be used.
 */
CREATE FUNCTION sys.number_int8_floor(sys.number) RETURNS pg_catalog.int8
AS 'MODULE_PATHNAME','number_int8_floor'
LANGUAGE C
PARALLEL SAFE
STRICT
IMMUTABLE;

CREATE FUNCTION sys.number_int8_ceil(sys.number) RETURNS pg_catalog.int8
AS 'MODULE_PATHNAME','number_int8_ceil'
LANGUAGE C
PARALLEL SAFE
STRICT
IMMUTABLE;

CREATE FUNCTION sys.number_int8_exact(sys.number) RETURNS pg_catalog.int8
AS 'MODULE_PATHNAME','number_int8_exact'
LANGUAGE C
PARALLEL SAFE
STRICT
IMMUTABLE;

CREATE FUNCTION sys.number_compare_support(pg_catalog.internal) RETURNS pg_catalog.internal
AS 'MODULE_PATHNAME','number_compare_support'
LANGUAGE C
PARALLEL SAFE
STRICT
IMMUTABLE;

ALTER FUNCTION sys.number_eq(sys.number, sys.number) SUPPORT sys.number_compare_support;
ALTER FUNCTION sys.number_ne(sys.number, sys.number) SUPPORT sys.number_compare_support;
ALTER FUNCTION sys.number_lt(sys.number, sys.number) SUPPORT sys.number_compare_support;
ALTER FUNCTION sys.number_le(sys.number, sys.number) SUPPORT sys.number_compare_support;
ALTER FUNCTION sys.number_gt(sys.number, sys.number) SUPPORT sys.number_compare_support;
ALTER FUNCTION sys.number_ge(sys.number, sys.number) SUPPORT sys.number_compare_support;
