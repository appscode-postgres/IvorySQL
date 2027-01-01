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
