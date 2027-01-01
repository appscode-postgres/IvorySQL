/*
 * Keep the old OIDs so that stored expressions retain their VARCHAR2 type.
 * Read the installed argument types to preserve VARCHAR2 length semantics.
 */
DO $upgrade$
DECLARE
    old_func record;
    signature text;
    new_acl pg_catalog.aclitem[];
    permission record;
    grantee_sql text;
BEGIN
    FOR old_func IN
        SELECT p.proowner,
               COALESCE(p.proacl, pg_catalog.acldefault('f', p.proowner)) AS acl,
               (SELECT pg_catalog.string_agg(pg_catalog.format('%I.%I', n.nspname, t.typname),
                                             ', ' ORDER BY a.ord)
                  FROM pg_catalog.unnest(p.proargtypes) WITH ORDINALITY AS a(typid, ord)
                  JOIN pg_catalog.pg_type t ON t.oid = a.typid
                  JOIN pg_catalog.pg_namespace n ON n.oid = t.typnamespace) AS arguments
        FROM pg_catalog.pg_proc p
        JOIN pg_catalog.pg_depend d ON d.classid = 'pg_catalog.pg_proc'::pg_catalog.regclass
                                  AND d.objid = p.oid
                                  AND d.refclassid = 'pg_catalog.pg_extension'::pg_catalog.regclass
                                  AND d.deptype = 'e'
        JOIN pg_catalog.pg_extension e ON e.oid = d.refobjid
        WHERE e.extname = 'ivorysql_ora'
          AND p.pronamespace = 'sys'::pg_catalog.regnamespace
          AND p.proname = 'regexp_instr'
          AND p.prosrc = 'ora_regexp_instr'
    LOOP
        signature := pg_catalog.format('sys.regexp_instr(%s)', old_func.arguments);
        EXECUTE pg_catalog.format('ALTER FUNCTION %s RENAME TO _regexp_instr_varchar2', signature);
        EXECUTE pg_catalog.format($create$
            CREATE FUNCTION %s RETURNS sys.number
            AS 'MODULE_PATHNAME', 'ora_regexp_instr_number'
            LANGUAGE C PARALLEL SAFE STABLE
        $create$, signature);
        EXECUTE pg_catalog.format('ALTER FUNCTION %s OWNER TO %I', signature,
                                  pg_catalog.pg_get_userbyid(old_func.proowner));

        SELECT COALESCE(p.proacl, pg_catalog.acldefault('f', p.proowner))
        INTO STRICT new_acl
        FROM pg_catalog.pg_proc p WHERE p.oid = signature::pg_catalog.regprocedure;

        /* Carry over effective EXECUTE grants, including revocations of PUBLIC. */
        IF new_acl IS DISTINCT FROM old_func.acl THEN
            FOR permission IN SELECT DISTINCT grantee FROM pg_catalog.aclexplode(new_acl)
            LOOP
                grantee_sql := CASE WHEN permission.grantee = 0 THEN 'PUBLIC'
                    ELSE pg_catalog.quote_ident(pg_catalog.pg_get_userbyid(permission.grantee)) END;
                EXECUTE pg_catalog.format('REVOKE ALL ON FUNCTION %s FROM %s', signature, grantee_sql);
            END LOOP;
            FOR permission IN
                SELECT grantee, pg_catalog.bool_or(is_grantable) AS grantable
                FROM pg_catalog.aclexplode(old_func.acl)
                WHERE privilege_type = 'EXECUTE'
                GROUP BY grantee
            LOOP
                grantee_sql := CASE WHEN permission.grantee = 0 THEN 'PUBLIC'
                    ELSE pg_catalog.quote_ident(pg_catalog.pg_get_userbyid(permission.grantee)) END;
                EXECUTE pg_catalog.format('GRANT EXECUTE ON FUNCTION %s TO %s%s', signature,
                    grantee_sql, CASE WHEN permission.grantable THEN ' WITH GRANT OPTION' ELSE '' END);
            END LOOP;
        END IF;
    END LOOP;
END;
$upgrade$;

CREATE FUNCTION sys.regexp_instr(pg_catalog.text, pg_catalog.text)
RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_regexp_instr_number'
LANGUAGE C PARALLEL SAFE STABLE;

/*
 * SYS_CONTEXT: now in C, as policies call it for each row, and with an optional
 * length.  The types of the arguments depend on how the extension was created.
 */
DO $do$
DECLARE
	arg_a text;
	arg_b text;
	result_type text;
BEGIN
	/* Match the installed extension member, not a user-defined overload. */
	SELECT pg_catalog.format('sys.%I', a.typname),
		   pg_catalog.format('sys.%I', b.typname),
		   pg_catalog.format('%I.%I', n.nspname, r.typname)
	INTO STRICT arg_a, arg_b, result_type
	FROM pg_catalog.pg_proc p
	JOIN pg_catalog.pg_depend d ON d.classid = 'pg_catalog.pg_proc'::pg_catalog.regclass
		AND d.objid = p.oid AND d.deptype = 'e'
		AND d.refclassid = 'pg_catalog.pg_extension'::pg_catalog.regclass
	JOIN pg_catalog.pg_extension e ON e.oid = d.refobjid
	JOIN pg_catalog.pg_type a ON a.oid = p.proargtypes[0]
	JOIN pg_catalog.pg_type b ON b.oid = p.proargtypes[1]
	JOIN pg_catalog.pg_type r ON r.oid = p.prorettype
	JOIN pg_catalog.pg_namespace n ON n.oid = r.typnamespace
	WHERE e.extname = 'ivorysql_ora'
	  AND p.pronamespace = 'sys'::pg_catalog.regnamespace
	  AND p.proname = 'sys_context' AND p.pronargs = 2
	  AND a.typnamespace = p.pronamespace AND b.typnamespace = p.pronamespace
	  AND a.typname IN ('oravarcharbyte', 'oravarcharchar')
	  AND b.typname IN ('oravarcharbyte', 'oravarcharchar');

	EXECUTE pg_catalog.format($fn$
CREATE OR REPLACE FUNCTION sys.sys_context(a %1$s, b %2$s)
RETURNS %3$s
AS '$libdir/ivorysql_ora', 'ora_sys_context'
LANGUAGE C STABLE PARALLEL RESTRICTED
	$fn$, arg_a, arg_b, result_type);

	EXECUTE pg_catalog.format($fn$
CREATE FUNCTION sys.sys_context(a %1$s, b %2$s, length pg_catalog.float8)
RETURNS %3$s
AS '$libdir/ivorysql_ora', 'ora_sys_context'
LANGUAGE C STABLE PARALLEL RESTRICTED
	$fn$, arg_a, arg_b, result_type);
END
$do$ LANGUAGE plpgsql;

/*
 * RAISE_APPLICATION_ERROR: a procedure, because Oracle code calls it as a
 * statement.  keep_errors only matters for Oracle's error stack, which
 * PostgreSQL does not have; it is accepted and ignored.
 */
CREATE PROCEDURE sys.raise_application_error(
	error_number sys.number,
	message pg_catalog.text,
	keep_errors pg_catalog.bool DEFAULT false)
AS 'MODULE_PATHNAME', 'ora_raise_application_error'
LANGUAGE C SECURITY INVOKER;

/*
 * CONNECT BY queries often pass LEVEL, a NUMBER, to these functions, but
 * NUMBER does not cast to INTEGER implicitly.  As with SUBSTR, take BINARY_DOUBLE:
 * it is the preferred type of its category, so no call becomes ambiguous.
 */
CREATE FUNCTION sys.regexp_substr(pg_catalog.text, pg_catalog.text,
								  pg_catalog.float8, pg_catalog.float8)
RETURNS pg_catalog.text
LANGUAGE SQL IMMUTABLE PARALLEL SAFE
RETURN sys.regexp_substr($1, $2, pg_catalog.trunc($3)::pg_catalog.int4,
						 pg_catalog.trunc($4)::pg_catalog.int4)::pg_catalog.text;

CREATE FUNCTION sys.regexp_substr(pg_catalog.text, pg_catalog.text,
								  pg_catalog.float8, pg_catalog.float8, pg_catalog.text)
RETURNS pg_catalog.text
LANGUAGE SQL IMMUTABLE PARALLEL SAFE
RETURN sys.regexp_substr($1, $2, pg_catalog.trunc($3)::pg_catalog.int4,
						 pg_catalog.trunc($4)::pg_catalog.int4, $5)::pg_catalog.text;

CREATE FUNCTION sys.regexp_substr(pg_catalog.text, pg_catalog.text,
								  pg_catalog.float8, pg_catalog.float8, pg_catalog.text,
								  pg_catalog.float8)
RETURNS pg_catalog.text
LANGUAGE SQL IMMUTABLE PARALLEL SAFE
RETURN sys.regexp_substr($1, $2, pg_catalog.trunc($3)::pg_catalog.int4,
						 pg_catalog.trunc($4)::pg_catalog.int4, $5,
						 pg_catalog.trunc($6)::pg_catalog.int4)::pg_catalog.text;

CREATE FUNCTION sys.chr(pg_catalog.float8)
RETURNS pg_catalog.text
LANGUAGE SQL IMMUTABLE STRICT PARALLEL SAFE
RETURN pg_catalog.chr(pg_catalog.trunc($1)::pg_catalog.int4);

/*
 * Mathematical functions of NUMBER.
 *
 * NUMBER casts implicitly to both numeric and double precision, and the latter
 * is the preferred type, so a call such as ROUND(n) used to be calculated in
 * floating point: digits were lost, and a half was rounded to even.  These
 * functions match a NUMBER exactly.  See OraSelectNumericCandidate() for calls
 * that mix it with other types.
 */
CREATE FUNCTION sys.abs(sys.number) RETURNS sys.number
AS 'numeric_abs' LANGUAGE internal IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.sign(sys.number) RETURNS sys.number
AS 'numeric_sign' LANGUAGE internal IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.ceil(sys.number) RETURNS sys.number
AS 'numeric_ceil' LANGUAGE internal IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.ceiling(sys.number) RETURNS sys.number
AS 'numeric_ceil' LANGUAGE internal IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.floor(sys.number) RETURNS sys.number
AS 'numeric_floor' LANGUAGE internal IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.round(sys.number) RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_number_round'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

/*
 * ROUND(n, integer) returned numeric, whose trailing zeros are shown.  Keep
 * the old function for the views and indexes that use it.
 */
ALTER FUNCTION sys.round(sys.number, integer) RENAME TO _round_numeric;

CREATE FUNCTION sys.round(sys.number, integer) RETURNS sys.number
AS 'numeric_round' LANGUAGE internal IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.trunc(sys.number) RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_number_trunc'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.trunc(sys.number, integer) RETURNS sys.number
AS 'numeric_trunc' LANGUAGE internal IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.mod(sys.number, sys.number) RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_number_mod'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.sqrt(sys.number) RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_number_sqrt'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.exp(sys.number) RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_number_exp'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.ln(sys.number) RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_number_ln'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

/* These forms are PostgreSQL's, but they take a NUMBER as well. */
CREATE FUNCTION sys.log(sys.number) RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_number_log'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.log10(sys.number) RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_number_log'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.pow(sys.number, sys.number) RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_number_power'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.power(sys.number, sys.number) RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_number_power'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

/*
 * A literal such as 2.5 is a numeric.  These shadow the functions of the same
 * name that may calculate no more than 16 significant digits.
 */
CREATE FUNCTION sys.sqrt(pg_catalog.numeric)
RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_number_sqrt'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.exp(pg_catalog.numeric)
RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_number_exp'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.ln(pg_catalog.numeric)
RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_number_ln'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

/*
 * LOG(base, n) has no variant for double precision, so NUMBER arguments find
 * this one.  Another one for NUMBER would make LOG(2, 8) ambiguous for those
 * who have sys in the search_path in PostgreSQL mode.
 */
CREATE FUNCTION sys.log(pg_catalog.numeric, pg_catalog.numeric)
RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_number_log'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.log(pg_catalog.numeric)
RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_number_log'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.log10(pg_catalog.numeric)
RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_number_log'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.pow(pg_catalog.numeric, pg_catalog.numeric)
RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_number_power'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.power(pg_catalog.numeric, pg_catalog.numeric)
RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_number_power'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

/* The trigonometric functions return a NUMBER of double precision. */
CREATE FUNCTION sys.sin(sys.number) RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_number_sin'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.cos(sys.number) RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_number_cos'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.tan(sys.number) RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_number_tan'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.asin(sys.number) RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_number_asin'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.acos(sys.number) RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_number_acos'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.atan(sys.number) RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_number_atan'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.atan2(sys.number, sys.number) RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_number_atan2'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.sinh(sys.number) RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_number_sinh'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.cosh(sys.number) RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_number_cosh'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.tanh(sys.number) RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_number_tanh'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.width_bucket(sys.number, sys.number, sys.number, integer)
RETURNS integer
AS 'width_bucket_numeric' LANGUAGE internal IMMUTABLE STRICT PARALLEL SAFE;

/* STABLE, as the format can depend on the locale */
CREATE FUNCTION sys.to_char(sys.number, pg_catalog.text) RETURNS pg_catalog.text
AS 'numeric_to_char' LANGUAGE internal STABLE STRICT PARALLEL SAFE;

/* Interpolate between numbers, and find the rows, without rounding. */
CREATE FUNCTION sys.number_percentile_cont(internal, sys.number)
RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_number_percentile_cont'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE AGGREGATE sys.percentile_cont(sys.number ORDER BY sys.number) (
  SFUNC = pg_catalog.ordered_set_transition,
  STYPE = internal,
  FINALFUNC = sys.number_percentile_cont,
  FINALFUNC_MODIFY = SHAREABLE,
  PARALLEL = SAFE
);

CREATE FUNCTION sys.number_percentile_disc(internal, sys.number)
RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_number_percentile_disc'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE AGGREGATE sys.percentile_disc(sys.number ORDER BY sys.number) (
  SFUNC = pg_catalog.ordered_set_transition,
  STYPE = internal,
  FINALFUNC = sys.number_percentile_disc,
  FINALFUNC_MODIFY = SHAREABLE,
  PARALLEL = SAFE
);

/* Regression functions, which had only been there for double precision */
CREATE FUNCTION sys.number_regr_accum(internal, sys.number, sys.number)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_number_regr_accum'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE FUNCTION sys.number_covar_pop(internal) RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_number_covar_pop'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE AGGREGATE sys.covar_pop(sys.number, sys.number) (
  SFUNC = sys.number_regr_accum,
  STYPE = internal,
  FINALFUNC = sys.number_covar_pop,
  PARALLEL = SAFE
);

CREATE FUNCTION sys.number_covar_samp(internal) RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_number_covar_samp'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE AGGREGATE sys.covar_samp(sys.number, sys.number) (
  SFUNC = sys.number_regr_accum,
  STYPE = internal,
  FINALFUNC = sys.number_covar_samp,
  PARALLEL = SAFE
);

CREATE FUNCTION sys.number_corr(internal) RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_number_corr'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE AGGREGATE sys.corr(sys.number, sys.number) (
  SFUNC = sys.number_regr_accum,
  STYPE = internal,
  FINALFUNC = sys.number_corr,
  PARALLEL = SAFE
);

CREATE FUNCTION sys.number_regr_avgx(internal) RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_number_regr_avgx'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE AGGREGATE sys.regr_avgx(sys.number, sys.number) (
  SFUNC = sys.number_regr_accum,
  STYPE = internal,
  FINALFUNC = sys.number_regr_avgx,
  PARALLEL = SAFE
);

CREATE FUNCTION sys.number_regr_avgy(internal) RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_number_regr_avgy'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE AGGREGATE sys.regr_avgy(sys.number, sys.number) (
  SFUNC = sys.number_regr_accum,
  STYPE = internal,
  FINALFUNC = sys.number_regr_avgy,
  PARALLEL = SAFE
);

CREATE FUNCTION sys.number_regr_sxx(internal) RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_number_regr_sxx'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE AGGREGATE sys.regr_sxx(sys.number, sys.number) (
  SFUNC = sys.number_regr_accum,
  STYPE = internal,
  FINALFUNC = sys.number_regr_sxx,
  PARALLEL = SAFE
);

CREATE FUNCTION sys.number_regr_syy(internal) RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_number_regr_syy'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE AGGREGATE sys.regr_syy(sys.number, sys.number) (
  SFUNC = sys.number_regr_accum,
  STYPE = internal,
  FINALFUNC = sys.number_regr_syy,
  PARALLEL = SAFE
);

CREATE FUNCTION sys.number_regr_sxy(internal) RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_number_regr_sxy'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE AGGREGATE sys.regr_sxy(sys.number, sys.number) (
  SFUNC = sys.number_regr_accum,
  STYPE = internal,
  FINALFUNC = sys.number_regr_sxy,
  PARALLEL = SAFE
);

CREATE FUNCTION sys.number_regr_slope(internal) RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_number_regr_slope'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE AGGREGATE sys.regr_slope(sys.number, sys.number) (
  SFUNC = sys.number_regr_accum,
  STYPE = internal,
  FINALFUNC = sys.number_regr_slope,
  PARALLEL = SAFE
);

CREATE FUNCTION sys.number_regr_intercept(internal) RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_number_regr_intercept'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE AGGREGATE sys.regr_intercept(sys.number, sys.number) (
  SFUNC = sys.number_regr_accum,
  STYPE = internal,
  FINALFUNC = sys.number_regr_intercept,
  PARALLEL = SAFE
);

CREATE FUNCTION sys.number_regr_r2(internal) RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_number_regr_r2'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE AGGREGATE sys.regr_r2(sys.number, sys.number) (
  SFUNC = sys.number_regr_accum,
  STYPE = internal,
  FINALFUNC = sys.number_regr_r2,
  PARALLEL = SAFE
);

/*
 * Division
 *
 * An integer is a NUMBER in Oracle, so 5/2 is 2.5.  These operators shadow the
 * ones in pg_catalog, as sys comes first in Oracle mode.  Stored expressions
 * keep the operator that they were created with.
 */
CREATE FUNCTION sys.number_div_int2_int2(pg_catalog.int2, pg_catalog.int2) RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_int2_int2_div'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE OPERATOR sys./ (
  PROCEDURE = sys.number_div_int2_int2,
  LEFTARG = pg_catalog.int2,
  RIGHTARG = pg_catalog.int2
);

CREATE FUNCTION sys.number_div_int2_int4(pg_catalog.int2, pg_catalog.int4) RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_int2_int4_div'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE OPERATOR sys./ (
  PROCEDURE = sys.number_div_int2_int4,
  LEFTARG = pg_catalog.int2,
  RIGHTARG = pg_catalog.int4
);

CREATE FUNCTION sys.number_div_int2_int8(pg_catalog.int2, pg_catalog.int8) RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_int2_int8_div'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE OPERATOR sys./ (
  PROCEDURE = sys.number_div_int2_int8,
  LEFTARG = pg_catalog.int2,
  RIGHTARG = pg_catalog.int8
);

CREATE FUNCTION sys.number_div_int4_int2(pg_catalog.int4, pg_catalog.int2) RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_int4_int2_div'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE OPERATOR sys./ (
  PROCEDURE = sys.number_div_int4_int2,
  LEFTARG = pg_catalog.int4,
  RIGHTARG = pg_catalog.int2
);

CREATE FUNCTION sys.number_div_int4_int4(pg_catalog.int4, pg_catalog.int4) RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_int4_int4_div'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE OPERATOR sys./ (
  PROCEDURE = sys.number_div_int4_int4,
  LEFTARG = pg_catalog.int4,
  RIGHTARG = pg_catalog.int4
);

CREATE FUNCTION sys.number_div_int4_int8(pg_catalog.int4, pg_catalog.int8) RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_int4_int8_div'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE OPERATOR sys./ (
  PROCEDURE = sys.number_div_int4_int8,
  LEFTARG = pg_catalog.int4,
  RIGHTARG = pg_catalog.int8
);

CREATE FUNCTION sys.number_div_int8_int2(pg_catalog.int8, pg_catalog.int2) RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_int8_int2_div'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE OPERATOR sys./ (
  PROCEDURE = sys.number_div_int8_int2,
  LEFTARG = pg_catalog.int8,
  RIGHTARG = pg_catalog.int2
);

CREATE FUNCTION sys.number_div_int8_int4(pg_catalog.int8, pg_catalog.int4) RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_int8_int4_div'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE OPERATOR sys./ (
  PROCEDURE = sys.number_div_int8_int4,
  LEFTARG = pg_catalog.int8,
  RIGHTARG = pg_catalog.int4
);

CREATE FUNCTION sys.number_div_int8_int8(pg_catalog.int8, pg_catalog.int8) RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_int8_int8_div'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE OPERATOR sys./ (
  PROCEDURE = sys.number_div_int8_int8,
  LEFTARG = pg_catalog.int8,
  RIGHTARG = pg_catalog.int8
);

/* numeric stops at about 16 significant digits, but a NUMBER has 39 or 40. */
CREATE FUNCTION sys.number_div_numeric(pg_catalog.numeric, pg_catalog.numeric)
RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_number_div'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE OPERATOR sys./ (
  PROCEDURE = sys.number_div_numeric,
  LEFTARG = pg_catalog.numeric,
  RIGHTARG = pg_catalog.numeric
);

CREATE OR REPLACE FUNCTION sys.number_div(sys.number, sys.number)
RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_number_div'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

/*
 * Indexes that contain quotients of NUMBERs, or differences of DATEs, must
 * have the same digits.
 */
DO $reindex$
DECLARE
	index_name text;
BEGIN
	FOR index_name IN
		SELECT DISTINCT c.oid::pg_catalog.regclass::pg_catalog.text
		FROM pg_catalog.pg_class c
		JOIN pg_catalog.pg_depend d
			ON d.classid = 'pg_catalog.pg_class'::pg_catalog.regclass
			AND d.objid = c.oid
			AND d.refclassid = 'pg_catalog.pg_operator'::pg_catalog.regclass
			AND d.refobjid IN ('sys./(sys.number, sys.number)'::pg_catalog.regoperator,
							   'sys.-(sys.oradate, sys.oradate)'::pg_catalog.regoperator)
		WHERE c.relkind = 'i'
	LOOP
		EXECUTE 'REINDEX INDEX ' || index_name;
	END LOOP;
END
$reindex$ LANGUAGE plpgsql;

/*
 * AVG, VARIANCE and STDDEV return as many digits as the division, and no
 * trailing zeros.  VARIANCE and STDDEV of a single value are 0.
 */
CREATE OR REPLACE FUNCTION sys.number_avg(internal) RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_number_avg'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE FUNCTION sys.number_int8_avg(internal) RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_int8_avg'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE FUNCTION sys.number_int_avg(pg_catalog.int8[]) RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_int_avg'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE AGGREGATE sys.avg(pg_catalog.int2) (
  SFUNC = pg_catalog.int2_avg_accum,
  STYPE = pg_catalog.int8[],
  FINALFUNC = sys.number_int_avg,
  COMBINEFUNC = pg_catalog.int4_avg_combine,
  INITCOND = '{0,0}',
  MSFUNC = pg_catalog.int2_avg_accum,
  MINVFUNC = pg_catalog.int2_avg_accum_inv,
  MSTYPE = pg_catalog.int8[],
  MFINALFUNC = sys.number_int_avg,
  MINITCOND = '{0,0}',
  PARALLEL = SAFE
);

CREATE AGGREGATE sys.avg(pg_catalog.int4) (
  SFUNC = pg_catalog.int4_avg_accum,
  STYPE = pg_catalog.int8[],
  FINALFUNC = sys.number_int_avg,
  COMBINEFUNC = pg_catalog.int4_avg_combine,
  INITCOND = '{0,0}',
  MSFUNC = pg_catalog.int4_avg_accum,
  MINVFUNC = pg_catalog.int4_avg_accum_inv,
  MSTYPE = pg_catalog.int8[],
  MFINALFUNC = sys.number_int_avg,
  MINITCOND = '{0,0}',
  PARALLEL = SAFE
);

CREATE AGGREGATE sys.avg(pg_catalog.int8) (
  SFUNC = pg_catalog.int8_avg_accum,
  STYPE = internal,
  SSPACE = 48,
  FINALFUNC = sys.number_int8_avg,
  COMBINEFUNC = pg_catalog.int8_avg_combine,
  SERIALFUNC = pg_catalog.int8_avg_serialize,
  DESERIALFUNC = pg_catalog.int8_avg_deserialize,
  MSFUNC = pg_catalog.int8_avg_accum,
  MINVFUNC = pg_catalog.int8_avg_accum_inv,
  MSTYPE = internal,
  MSSPACE = 48,
  MFINALFUNC = sys.number_int8_avg,
  PARALLEL = SAFE
);

CREATE AGGREGATE sys.avg(pg_catalog.numeric) (
  SFUNC = pg_catalog.numeric_avg_accum,
  STYPE = internal,
  SSPACE = 128,
  FINALFUNC = sys.number_avg,
  COMBINEFUNC = pg_catalog.numeric_avg_combine,
  SERIALFUNC = pg_catalog.numeric_avg_serialize,
  DESERIALFUNC = pg_catalog.numeric_avg_deserialize,
  MSFUNC = pg_catalog.numeric_avg_accum,
  MINVFUNC = pg_catalog.numeric_accum_inv,
  MSTYPE = internal,
  MSSPACE = 128,
  MFINALFUNC = sys.number_avg,
  PARALLEL = SAFE
);

CREATE OR REPLACE FUNCTION sys.number_var_pop(internal) RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_number_var_pop'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE FUNCTION sys.number_int_var_pop(internal) RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_poly_var_pop'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE AGGREGATE sys.var_pop(pg_catalog.int2) (
  SFUNC = pg_catalog.int2_accum,
  STYPE = internal,
  SSPACE = 48,
  FINALFUNC = sys.number_int_var_pop,
  COMBINEFUNC = pg_catalog.numeric_poly_combine,
  SERIALFUNC = pg_catalog.numeric_poly_serialize,
  DESERIALFUNC = pg_catalog.numeric_poly_deserialize,
  MSFUNC = pg_catalog.int2_accum,
  MINVFUNC = pg_catalog.int2_accum_inv,
  MSTYPE = internal,
  MSSPACE = 48,
  MFINALFUNC = sys.number_int_var_pop,
  PARALLEL = SAFE
);

CREATE AGGREGATE sys.var_pop(pg_catalog.int4) (
  SFUNC = pg_catalog.int4_accum,
  STYPE = internal,
  SSPACE = 48,
  FINALFUNC = sys.number_int_var_pop,
  COMBINEFUNC = pg_catalog.numeric_poly_combine,
  SERIALFUNC = pg_catalog.numeric_poly_serialize,
  DESERIALFUNC = pg_catalog.numeric_poly_deserialize,
  MSFUNC = pg_catalog.int4_accum,
  MINVFUNC = pg_catalog.int4_accum_inv,
  MSTYPE = internal,
  MSSPACE = 48,
  MFINALFUNC = sys.number_int_var_pop,
  PARALLEL = SAFE
);

CREATE AGGREGATE sys.var_pop(pg_catalog.int8) (
  SFUNC = pg_catalog.int8_accum,
  STYPE = internal,
  SSPACE = 128,
  FINALFUNC = sys.number_var_pop,
  COMBINEFUNC = pg_catalog.numeric_combine,
  SERIALFUNC = pg_catalog.numeric_serialize,
  DESERIALFUNC = pg_catalog.numeric_deserialize,
  MSFUNC = pg_catalog.int8_accum,
  MINVFUNC = pg_catalog.int8_accum_inv,
  MSTYPE = internal,
  MSSPACE = 128,
  MFINALFUNC = sys.number_var_pop,
  PARALLEL = SAFE
);

CREATE AGGREGATE sys.var_pop(pg_catalog.numeric) (
  SFUNC = pg_catalog.numeric_accum,
  STYPE = internal,
  SSPACE = 128,
  FINALFUNC = sys.number_var_pop,
  COMBINEFUNC = pg_catalog.numeric_combine,
  SERIALFUNC = pg_catalog.numeric_serialize,
  DESERIALFUNC = pg_catalog.numeric_deserialize,
  MSFUNC = pg_catalog.numeric_accum,
  MINVFUNC = pg_catalog.numeric_accum_inv,
  MSTYPE = internal,
  MSSPACE = 128,
  MFINALFUNC = sys.number_var_pop,
  PARALLEL = SAFE
);

CREATE OR REPLACE FUNCTION sys.number_var_samp(internal) RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_number_var_samp'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE FUNCTION sys.number_int_var_samp(internal) RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_poly_var_samp'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE AGGREGATE sys.var_samp(pg_catalog.int2) (
  SFUNC = pg_catalog.int2_accum,
  STYPE = internal,
  SSPACE = 48,
  FINALFUNC = sys.number_int_var_samp,
  COMBINEFUNC = pg_catalog.numeric_poly_combine,
  SERIALFUNC = pg_catalog.numeric_poly_serialize,
  DESERIALFUNC = pg_catalog.numeric_poly_deserialize,
  MSFUNC = pg_catalog.int2_accum,
  MINVFUNC = pg_catalog.int2_accum_inv,
  MSTYPE = internal,
  MSSPACE = 48,
  MFINALFUNC = sys.number_int_var_samp,
  PARALLEL = SAFE
);

CREATE AGGREGATE sys.var_samp(pg_catalog.int4) (
  SFUNC = pg_catalog.int4_accum,
  STYPE = internal,
  SSPACE = 48,
  FINALFUNC = sys.number_int_var_samp,
  COMBINEFUNC = pg_catalog.numeric_poly_combine,
  SERIALFUNC = pg_catalog.numeric_poly_serialize,
  DESERIALFUNC = pg_catalog.numeric_poly_deserialize,
  MSFUNC = pg_catalog.int4_accum,
  MINVFUNC = pg_catalog.int4_accum_inv,
  MSTYPE = internal,
  MSSPACE = 48,
  MFINALFUNC = sys.number_int_var_samp,
  PARALLEL = SAFE
);

CREATE AGGREGATE sys.var_samp(pg_catalog.int8) (
  SFUNC = pg_catalog.int8_accum,
  STYPE = internal,
  SSPACE = 128,
  FINALFUNC = sys.number_var_samp,
  COMBINEFUNC = pg_catalog.numeric_combine,
  SERIALFUNC = pg_catalog.numeric_serialize,
  DESERIALFUNC = pg_catalog.numeric_deserialize,
  MSFUNC = pg_catalog.int8_accum,
  MINVFUNC = pg_catalog.int8_accum_inv,
  MSTYPE = internal,
  MSSPACE = 128,
  MFINALFUNC = sys.number_var_samp,
  PARALLEL = SAFE
);

CREATE AGGREGATE sys.var_samp(pg_catalog.numeric) (
  SFUNC = pg_catalog.numeric_accum,
  STYPE = internal,
  SSPACE = 128,
  FINALFUNC = sys.number_var_samp,
  COMBINEFUNC = pg_catalog.numeric_combine,
  SERIALFUNC = pg_catalog.numeric_serialize,
  DESERIALFUNC = pg_catalog.numeric_deserialize,
  MSFUNC = pg_catalog.numeric_accum,
  MINVFUNC = pg_catalog.numeric_accum_inv,
  MSTYPE = internal,
  MSSPACE = 128,
  MFINALFUNC = sys.number_var_samp,
  PARALLEL = SAFE
);

CREATE FUNCTION sys.number_variance(internal) RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_number_variance'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE FUNCTION sys.number_int_variance(internal) RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_poly_variance'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE AGGREGATE sys.variance(pg_catalog.int2) (
  SFUNC = pg_catalog.int2_accum,
  STYPE = internal,
  SSPACE = 48,
  FINALFUNC = sys.number_int_variance,
  COMBINEFUNC = pg_catalog.numeric_poly_combine,
  SERIALFUNC = pg_catalog.numeric_poly_serialize,
  DESERIALFUNC = pg_catalog.numeric_poly_deserialize,
  MSFUNC = pg_catalog.int2_accum,
  MINVFUNC = pg_catalog.int2_accum_inv,
  MSTYPE = internal,
  MSSPACE = 48,
  MFINALFUNC = sys.number_int_variance,
  PARALLEL = SAFE
);

CREATE AGGREGATE sys.variance(pg_catalog.int4) (
  SFUNC = pg_catalog.int4_accum,
  STYPE = internal,
  SSPACE = 48,
  FINALFUNC = sys.number_int_variance,
  COMBINEFUNC = pg_catalog.numeric_poly_combine,
  SERIALFUNC = pg_catalog.numeric_poly_serialize,
  DESERIALFUNC = pg_catalog.numeric_poly_deserialize,
  MSFUNC = pg_catalog.int4_accum,
  MINVFUNC = pg_catalog.int4_accum_inv,
  MSTYPE = internal,
  MSSPACE = 48,
  MFINALFUNC = sys.number_int_variance,
  PARALLEL = SAFE
);

CREATE AGGREGATE sys.variance(pg_catalog.int8) (
  SFUNC = pg_catalog.int8_accum,
  STYPE = internal,
  SSPACE = 128,
  FINALFUNC = sys.number_variance,
  COMBINEFUNC = pg_catalog.numeric_combine,
  SERIALFUNC = pg_catalog.numeric_serialize,
  DESERIALFUNC = pg_catalog.numeric_deserialize,
  MSFUNC = pg_catalog.int8_accum,
  MINVFUNC = pg_catalog.int8_accum_inv,
  MSTYPE = internal,
  MSSPACE = 128,
  MFINALFUNC = sys.number_variance,
  PARALLEL = SAFE
);

CREATE AGGREGATE sys.variance(pg_catalog.numeric) (
  SFUNC = pg_catalog.numeric_accum,
  STYPE = internal,
  SSPACE = 128,
  FINALFUNC = sys.number_variance,
  COMBINEFUNC = pg_catalog.numeric_combine,
  SERIALFUNC = pg_catalog.numeric_serialize,
  DESERIALFUNC = pg_catalog.numeric_deserialize,
  MSFUNC = pg_catalog.numeric_accum,
  MINVFUNC = pg_catalog.numeric_accum_inv,
  MSTYPE = internal,
  MSSPACE = 128,
  MFINALFUNC = sys.number_variance,
  PARALLEL = SAFE
);

CREATE OR REPLACE AGGREGATE sys.variance(sys.number) (
  SFUNC = sys.number_accum,
  STYPE = internal,
  SSPACE = 128,
  FINALFUNC = sys.number_variance,
  MSFUNC = sys.number_accum,
  MINVFUNC = sys.number_accum_inv,
  MSTYPE = internal,
  MSSPACE = 128,
  MFINALFUNC = sys.number_variance
);

CREATE FUNCTION sys.float8_variance(pg_catalog.float8[]) RETURNS pg_catalog.float8
AS 'MODULE_PATHNAME', 'ora_float8_variance'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE AGGREGATE sys.variance(pg_catalog.float4) (
  SFUNC = pg_catalog.float4_accum,
  STYPE = pg_catalog.float8[],
  FINALFUNC = sys.float8_variance,
  COMBINEFUNC = pg_catalog.float8_combine,
  INITCOND = '{0,0,0}',
  PARALLEL = SAFE
);

CREATE AGGREGATE sys.variance(pg_catalog.float8) (
  SFUNC = pg_catalog.float8_accum,
  STYPE = pg_catalog.float8[],
  FINALFUNC = sys.float8_variance,
  COMBINEFUNC = pg_catalog.float8_combine,
  INITCOND = '{0,0,0}',
  PARALLEL = SAFE
);

CREATE OR REPLACE FUNCTION sys.number_stddev_pop(internal) RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_number_stddev_pop'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE FUNCTION sys.number_int_stddev_pop(internal) RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_poly_stddev_pop'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE AGGREGATE sys.stddev_pop(pg_catalog.int2) (
  SFUNC = pg_catalog.int2_accum,
  STYPE = internal,
  SSPACE = 48,
  FINALFUNC = sys.number_int_stddev_pop,
  COMBINEFUNC = pg_catalog.numeric_poly_combine,
  SERIALFUNC = pg_catalog.numeric_poly_serialize,
  DESERIALFUNC = pg_catalog.numeric_poly_deserialize,
  MSFUNC = pg_catalog.int2_accum,
  MINVFUNC = pg_catalog.int2_accum_inv,
  MSTYPE = internal,
  MSSPACE = 48,
  MFINALFUNC = sys.number_int_stddev_pop,
  PARALLEL = SAFE
);

CREATE AGGREGATE sys.stddev_pop(pg_catalog.int4) (
  SFUNC = pg_catalog.int4_accum,
  STYPE = internal,
  SSPACE = 48,
  FINALFUNC = sys.number_int_stddev_pop,
  COMBINEFUNC = pg_catalog.numeric_poly_combine,
  SERIALFUNC = pg_catalog.numeric_poly_serialize,
  DESERIALFUNC = pg_catalog.numeric_poly_deserialize,
  MSFUNC = pg_catalog.int4_accum,
  MINVFUNC = pg_catalog.int4_accum_inv,
  MSTYPE = internal,
  MSSPACE = 48,
  MFINALFUNC = sys.number_int_stddev_pop,
  PARALLEL = SAFE
);

CREATE AGGREGATE sys.stddev_pop(pg_catalog.int8) (
  SFUNC = pg_catalog.int8_accum,
  STYPE = internal,
  SSPACE = 128,
  FINALFUNC = sys.number_stddev_pop,
  COMBINEFUNC = pg_catalog.numeric_combine,
  SERIALFUNC = pg_catalog.numeric_serialize,
  DESERIALFUNC = pg_catalog.numeric_deserialize,
  MSFUNC = pg_catalog.int8_accum,
  MINVFUNC = pg_catalog.int8_accum_inv,
  MSTYPE = internal,
  MSSPACE = 128,
  MFINALFUNC = sys.number_stddev_pop,
  PARALLEL = SAFE
);

CREATE AGGREGATE sys.stddev_pop(pg_catalog.numeric) (
  SFUNC = pg_catalog.numeric_accum,
  STYPE = internal,
  SSPACE = 128,
  FINALFUNC = sys.number_stddev_pop,
  COMBINEFUNC = pg_catalog.numeric_combine,
  SERIALFUNC = pg_catalog.numeric_serialize,
  DESERIALFUNC = pg_catalog.numeric_deserialize,
  MSFUNC = pg_catalog.numeric_accum,
  MINVFUNC = pg_catalog.numeric_accum_inv,
  MSTYPE = internal,
  MSSPACE = 128,
  MFINALFUNC = sys.number_stddev_pop,
  PARALLEL = SAFE
);

CREATE OR REPLACE FUNCTION sys.number_stddev_samp(internal) RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_number_stddev_samp'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE FUNCTION sys.number_int_stddev_samp(internal) RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_poly_stddev_samp'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE AGGREGATE sys.stddev_samp(pg_catalog.int2) (
  SFUNC = pg_catalog.int2_accum,
  STYPE = internal,
  SSPACE = 48,
  FINALFUNC = sys.number_int_stddev_samp,
  COMBINEFUNC = pg_catalog.numeric_poly_combine,
  SERIALFUNC = pg_catalog.numeric_poly_serialize,
  DESERIALFUNC = pg_catalog.numeric_poly_deserialize,
  MSFUNC = pg_catalog.int2_accum,
  MINVFUNC = pg_catalog.int2_accum_inv,
  MSTYPE = internal,
  MSSPACE = 48,
  MFINALFUNC = sys.number_int_stddev_samp,
  PARALLEL = SAFE
);

CREATE AGGREGATE sys.stddev_samp(pg_catalog.int4) (
  SFUNC = pg_catalog.int4_accum,
  STYPE = internal,
  SSPACE = 48,
  FINALFUNC = sys.number_int_stddev_samp,
  COMBINEFUNC = pg_catalog.numeric_poly_combine,
  SERIALFUNC = pg_catalog.numeric_poly_serialize,
  DESERIALFUNC = pg_catalog.numeric_poly_deserialize,
  MSFUNC = pg_catalog.int4_accum,
  MINVFUNC = pg_catalog.int4_accum_inv,
  MSTYPE = internal,
  MSSPACE = 48,
  MFINALFUNC = sys.number_int_stddev_samp,
  PARALLEL = SAFE
);

CREATE AGGREGATE sys.stddev_samp(pg_catalog.int8) (
  SFUNC = pg_catalog.int8_accum,
  STYPE = internal,
  SSPACE = 128,
  FINALFUNC = sys.number_stddev_samp,
  COMBINEFUNC = pg_catalog.numeric_combine,
  SERIALFUNC = pg_catalog.numeric_serialize,
  DESERIALFUNC = pg_catalog.numeric_deserialize,
  MSFUNC = pg_catalog.int8_accum,
  MINVFUNC = pg_catalog.int8_accum_inv,
  MSTYPE = internal,
  MSSPACE = 128,
  MFINALFUNC = sys.number_stddev_samp,
  PARALLEL = SAFE
);

CREATE AGGREGATE sys.stddev_samp(pg_catalog.numeric) (
  SFUNC = pg_catalog.numeric_accum,
  STYPE = internal,
  SSPACE = 128,
  FINALFUNC = sys.number_stddev_samp,
  COMBINEFUNC = pg_catalog.numeric_combine,
  SERIALFUNC = pg_catalog.numeric_serialize,
  DESERIALFUNC = pg_catalog.numeric_deserialize,
  MSFUNC = pg_catalog.numeric_accum,
  MINVFUNC = pg_catalog.numeric_accum_inv,
  MSTYPE = internal,
  MSSPACE = 128,
  MFINALFUNC = sys.number_stddev_samp,
  PARALLEL = SAFE
);

CREATE FUNCTION sys.number_stddev(internal) RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_number_stddev'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE FUNCTION sys.number_int_stddev(internal) RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_poly_stddev'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE AGGREGATE sys.stddev(pg_catalog.int2) (
  SFUNC = pg_catalog.int2_accum,
  STYPE = internal,
  SSPACE = 48,
  FINALFUNC = sys.number_int_stddev,
  COMBINEFUNC = pg_catalog.numeric_poly_combine,
  SERIALFUNC = pg_catalog.numeric_poly_serialize,
  DESERIALFUNC = pg_catalog.numeric_poly_deserialize,
  MSFUNC = pg_catalog.int2_accum,
  MINVFUNC = pg_catalog.int2_accum_inv,
  MSTYPE = internal,
  MSSPACE = 48,
  MFINALFUNC = sys.number_int_stddev,
  PARALLEL = SAFE
);

CREATE AGGREGATE sys.stddev(pg_catalog.int4) (
  SFUNC = pg_catalog.int4_accum,
  STYPE = internal,
  SSPACE = 48,
  FINALFUNC = sys.number_int_stddev,
  COMBINEFUNC = pg_catalog.numeric_poly_combine,
  SERIALFUNC = pg_catalog.numeric_poly_serialize,
  DESERIALFUNC = pg_catalog.numeric_poly_deserialize,
  MSFUNC = pg_catalog.int4_accum,
  MINVFUNC = pg_catalog.int4_accum_inv,
  MSTYPE = internal,
  MSSPACE = 48,
  MFINALFUNC = sys.number_int_stddev,
  PARALLEL = SAFE
);

CREATE AGGREGATE sys.stddev(pg_catalog.int8) (
  SFUNC = pg_catalog.int8_accum,
  STYPE = internal,
  SSPACE = 128,
  FINALFUNC = sys.number_stddev,
  COMBINEFUNC = pg_catalog.numeric_combine,
  SERIALFUNC = pg_catalog.numeric_serialize,
  DESERIALFUNC = pg_catalog.numeric_deserialize,
  MSFUNC = pg_catalog.int8_accum,
  MINVFUNC = pg_catalog.int8_accum_inv,
  MSTYPE = internal,
  MSSPACE = 128,
  MFINALFUNC = sys.number_stddev,
  PARALLEL = SAFE
);

CREATE AGGREGATE sys.stddev(pg_catalog.numeric) (
  SFUNC = pg_catalog.numeric_accum,
  STYPE = internal,
  SSPACE = 128,
  FINALFUNC = sys.number_stddev,
  COMBINEFUNC = pg_catalog.numeric_combine,
  SERIALFUNC = pg_catalog.numeric_serialize,
  DESERIALFUNC = pg_catalog.numeric_deserialize,
  MSFUNC = pg_catalog.numeric_accum,
  MINVFUNC = pg_catalog.numeric_accum_inv,
  MSTYPE = internal,
  MSSPACE = 128,
  MFINALFUNC = sys.number_stddev,
  PARALLEL = SAFE
);

CREATE OR REPLACE AGGREGATE sys.stddev(sys.number) (
  SFUNC = sys.number_accum,
  STYPE = internal,
  SSPACE = 128,
  FINALFUNC = sys.number_stddev,
  MSFUNC = sys.number_accum,
  MINVFUNC = sys.number_accum_inv,
  MSTYPE = internal,
  MSSPACE = 128,
  MFINALFUNC = sys.number_stddev
);

CREATE FUNCTION sys.float8_stddev(pg_catalog.float8[]) RETURNS pg_catalog.float8
AS 'MODULE_PATHNAME', 'ora_float8_stddev'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE AGGREGATE sys.stddev(pg_catalog.float4) (
  SFUNC = pg_catalog.float4_accum,
  STYPE = pg_catalog.float8[],
  FINALFUNC = sys.float8_stddev,
  COMBINEFUNC = pg_catalog.float8_combine,
  INITCOND = '{0,0,0}',
  PARALLEL = SAFE
);

CREATE AGGREGATE sys.stddev(pg_catalog.float8) (
  SFUNC = pg_catalog.float8_accum,
  STYPE = pg_catalog.float8[],
  FINALFUNC = sys.float8_stddev,
  COMBINEFUNC = pg_catalog.float8_combine,
  INITCOND = '{0,0,0}',
  PARALLEL = SAFE
);

/*
 * An empty result of LTRIM, RTRIM, LPAD and RPAD is null.  The arguments of
 * these functions are of type text in most calls.
 */
CREATE FUNCTION sys.ltrim(pg_catalog.text) RETURNS pg_catalog.text
AS 'MODULE_PATHNAME', 'ltrim1'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.ltrim(pg_catalog.text, pg_catalog.text) RETURNS pg_catalog.text
AS 'MODULE_PATHNAME', 'ltrim2'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.rtrim(pg_catalog.text) RETURNS pg_catalog.text
AS 'MODULE_PATHNAME', 'rtrim1'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.rtrim(pg_catalog.text, pg_catalog.text) RETURNS pg_catalog.text
AS 'MODULE_PATHNAME', 'rtrim2'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.lpad(pg_catalog.text, pg_catalog.int4) RETURNS pg_catalog.text
AS 'MODULE_PATHNAME', 'ora_lpad'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.lpad(pg_catalog.text, pg_catalog.int4, pg_catalog.text) RETURNS pg_catalog.text
AS 'MODULE_PATHNAME', 'ora_lpad'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.rpad(pg_catalog.text, pg_catalog.int4) RETURNS pg_catalog.text
AS 'MODULE_PATHNAME', 'ora_rpad'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.rpad(pg_catalog.text, pg_catalog.int4, pg_catalog.text) RETURNS pg_catalog.text
AS 'MODULE_PATHNAME', 'ora_rpad'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

/*
 * LPAD, RPAD and INSTR ignore the fraction of a NUMBER, as the other functions
 * do.  The type VARCHAR2 of their arguments depends on NLS_LENGTH_SEMANTICS
 * when they were created.
 */
DO $number_args$
DECLARE
	func record;
BEGIN
	FOR func IN
		SELECT p.proname, pg_catalog.format_type(p.prorettype, NULL) AS result,
			   pg_catalog.pg_get_function_identity_arguments(p.oid) AS arguments
		FROM pg_catalog.pg_proc p
		JOIN pg_catalog.pg_depend d ON d.classid = 'pg_catalog.pg_proc'::pg_catalog.regclass
			AND d.objid = p.oid AND d.deptype = 'e'
			AND d.refclassid = 'pg_catalog.pg_extension'::pg_catalog.regclass
		JOIN pg_catalog.pg_extension e ON e.oid = d.refobjid
		WHERE e.extname = 'ivorysql_ora'
		  AND p.pronamespace = 'sys'::pg_catalog.regnamespace
		  AND (p.proname IN ('lpad', 'rpad') AND p.proargtypes[1] = 'sys.number'::pg_catalog.regtype
			   OR p.proname = 'instr' AND p.proargtypes[2] = 'sys.number'::pg_catalog.regtype)
	LOOP
		EXECUTE pg_catalog.format($create$
			CREATE OR REPLACE FUNCTION sys.%I(%s) RETURNS %s
			AS 'MODULE_PATHNAME', 'ora_%s_number'
			LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE
		$create$, func.proname, func.arguments, func.result, func.proname);
	END LOOP;
END
$number_args$ LANGUAGE plpgsql;

/*
 * HEXTORAW returns RAW, so that its result is converted to a string as Oracle
 * does it.  Its own argument can only have hexadecimal digits.
 */
UPDATE pg_catalog.pg_proc SET prorettype = 'sys.raw'::pg_catalog.regtype
WHERE oid = 'sys.hextoraw(pg_catalog.text)'::pg_catalog.regprocedure;

CREATE OR REPLACE FUNCTION sys.hextoraw(pg_catalog.text)
RETURNS sys.raw
AS 'ora_hextoraw'
LANGUAGE internal
PARALLEL SAFE
STRICT
IMMUTABLE;

/* COLLECT makes a collection, usually as in CAST(COLLECT(x) AS type) */
CREATE AGGREGATE sys.collect(pg_catalog.anynonarray) (
  SFUNC = pg_catalog.array_agg_transfn,
  STYPE = pg_catalog.internal,
  FINALFUNC = pg_catalog.ora_collect_finalfn,
  FINALFUNC_EXTRA,
  COMBINEFUNC = pg_catalog.array_agg_combine,
  SERIALFUNC = pg_catalog.array_agg_serialize,
  DESERIALFUNC = pg_catalog.array_agg_deserialize,
  PARALLEL = SAFE
);

/* SET(collection) removes duplicates */
CREATE FUNCTION sys.set(pg_catalog.anyarray)
RETURNS pg_catalog.anyarray
AS 'ora_collection_set'
LANGUAGE internal
STRICT
PARALLEL SAFE
IMMUTABLE;

/*
 * TO_CHAR for numbers with a format.  This adds the formats that the function
 * in pg_catalog doesn't have, and puts the dollar sign in the right place.
 */
DROP FUNCTION sys.to_char(sys.number, pg_catalog.text);

CREATE FUNCTION sys.to_char(sys.number, pg_catalog.text)
RETURNS pg_catalog.text
AS 'MODULE_PATHNAME', 'ora_number_to_char'
LANGUAGE C STABLE STRICT PARALLEL SAFE;

/*
 * In C, as its result depends on NLS_NUMERIC_CHARACTERS and the query of an SQL
 * function can't know whether it belongs to an index
 */
CREATE OR REPLACE FUNCTION sys.to_char(sys.number)
RETURNS sys.oravarcharchar
AS 'MODULE_PATHNAME','ora_number_to_char_default'
LANGUAGE C
STRICT
PARALLEL SAFE
IMMUTABLE;

CREATE FUNCTION sys.to_char(sys.number, pg_catalog.text, pg_catalog.text)
RETURNS pg_catalog.text
AS 'MODULE_PATHNAME', 'ora_number_to_char'
LANGUAGE C STABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.to_char(pg_catalog.int2, pg_catalog.text)
RETURNS pg_catalog.text
LANGUAGE SQL STABLE STRICT PARALLEL SAFE
RETURN sys.to_char($1::sys.number, $2);

CREATE FUNCTION sys.to_char(pg_catalog.int2, pg_catalog.text, pg_catalog.text)
RETURNS pg_catalog.text
LANGUAGE SQL STABLE STRICT PARALLEL SAFE
RETURN sys.to_char($1::sys.number, $2, $3);

CREATE FUNCTION sys.to_char(pg_catalog.int4, pg_catalog.text)
RETURNS pg_catalog.text
LANGUAGE SQL STABLE STRICT PARALLEL SAFE
RETURN sys.to_char($1::sys.number, $2);

CREATE FUNCTION sys.to_char(pg_catalog.int4, pg_catalog.text, pg_catalog.text)
RETURNS pg_catalog.text
LANGUAGE SQL STABLE STRICT PARALLEL SAFE
RETURN sys.to_char($1::sys.number, $2, $3);

CREATE FUNCTION sys.to_char(pg_catalog.int8, pg_catalog.text)
RETURNS pg_catalog.text
LANGUAGE SQL STABLE STRICT PARALLEL SAFE
RETURN sys.to_char($1::sys.number, $2);

CREATE FUNCTION sys.to_char(pg_catalog.int8, pg_catalog.text, pg_catalog.text)
RETURNS pg_catalog.text
LANGUAGE SQL STABLE STRICT PARALLEL SAFE
RETURN sys.to_char($1::sys.number, $2, $3);

CREATE FUNCTION sys.to_char(pg_catalog.numeric, pg_catalog.text)
RETURNS pg_catalog.text
LANGUAGE SQL STABLE STRICT PARALLEL SAFE
RETURN sys.to_char($1::sys.number, $2);

CREATE FUNCTION sys.to_char(pg_catalog.numeric, pg_catalog.text, pg_catalog.text)
RETURNS pg_catalog.text
LANGUAGE SQL STABLE STRICT PARALLEL SAFE
RETURN sys.to_char($1::sys.number, $2, $3);

CREATE FUNCTION sys.to_char(pg_catalog.float4, pg_catalog.text)
RETURNS pg_catalog.text
LANGUAGE SQL STABLE STRICT PARALLEL SAFE
RETURN sys.to_char($1::sys.number, $2);

CREATE FUNCTION sys.to_char(pg_catalog.float4, pg_catalog.text, pg_catalog.text)
RETURNS pg_catalog.text
LANGUAGE SQL STABLE STRICT PARALLEL SAFE
RETURN sys.to_char($1::sys.number, $2, $3);

CREATE FUNCTION sys.to_char(pg_catalog.float8, pg_catalog.text)
RETURNS pg_catalog.text
LANGUAGE SQL STABLE STRICT PARALLEL SAFE
RETURN sys.to_char($1::sys.number, $2);

CREATE FUNCTION sys.to_char(pg_catalog.float8, pg_catalog.text, pg_catalog.text)
RETURNS pg_catalog.text
LANGUAGE SQL STABLE STRICT PARALLEL SAFE
RETURN sys.to_char($1::sys.number, $2, $3);

CREATE FUNCTION sys.to_char(sys.binary_float, pg_catalog.text)
RETURNS pg_catalog.text
LANGUAGE SQL STABLE STRICT PARALLEL SAFE
RETURN sys.to_char($1::sys.number, $2);

CREATE FUNCTION sys.to_char(sys.binary_float, pg_catalog.text, pg_catalog.text)
RETURNS pg_catalog.text
LANGUAGE SQL STABLE STRICT PARALLEL SAFE
RETURN sys.to_char($1::sys.number, $2, $3);

CREATE FUNCTION sys.to_char(sys.binary_double, pg_catalog.text)
RETURNS pg_catalog.text
LANGUAGE SQL STABLE STRICT PARALLEL SAFE
RETURN sys.to_char($1::sys.number, $2);

CREATE FUNCTION sys.to_char(sys.binary_double, pg_catalog.text, pg_catalog.text)
RETURNS pg_catalog.text
LANGUAGE SQL STABLE STRICT PARALLEL SAFE
RETURN sys.to_char($1::sys.number, $2, $3);

/* A string with a format is converted to a number first. */
CREATE FUNCTION sys.to_char(pg_catalog.text, pg_catalog.text)
RETURNS pg_catalog.text
LANGUAGE SQL STABLE STRICT PARALLEL SAFE
RETURN sys.to_char(sys.to_number($1), $2);

CREATE FUNCTION sys.to_number(pg_catalog.text, pg_catalog.text, pg_catalog.text)
RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_to_number'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

/* ... DEFAULT x ON CONVERSION ERROR and VALIDATE_CONVERSION */
CREATE FUNCTION sys.ora_to_number_or_default(pg_catalog.text, pg_catalog.text)
RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_to_number_or_default'
LANGUAGE C STABLE PARALLEL UNSAFE;

CREATE FUNCTION sys.ora_to_number_or_default(pg_catalog.text, pg_catalog.text, pg_catalog.text)
RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_to_number_or_default'
LANGUAGE C STABLE PARALLEL UNSAFE;

CREATE FUNCTION sys.ora_to_number_or_default(pg_catalog.text, pg_catalog.text, pg_catalog.text, pg_catalog.text)
RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_to_number_or_default'
LANGUAGE C STABLE PARALLEL UNSAFE;

CREATE FUNCTION sys.ora_to_binary_float_or_default(pg_catalog.text, pg_catalog.text)
RETURNS sys.binary_float
AS 'MODULE_PATHNAME', 'ora_to_binary_float_or_default'
LANGUAGE C STABLE PARALLEL UNSAFE;

CREATE FUNCTION sys.ora_to_binary_float_or_default(pg_catalog.text, pg_catalog.text, pg_catalog.text)
RETURNS sys.binary_float
AS 'MODULE_PATHNAME', 'ora_to_binary_float_or_default'
LANGUAGE C STABLE PARALLEL UNSAFE;

CREATE FUNCTION sys.ora_to_binary_float_or_default(pg_catalog.text, pg_catalog.text, pg_catalog.text, pg_catalog.text)
RETURNS sys.binary_float
AS 'MODULE_PATHNAME', 'ora_to_binary_float_or_default'
LANGUAGE C STABLE PARALLEL UNSAFE;

CREATE FUNCTION sys.ora_to_binary_double_or_default(pg_catalog.text, pg_catalog.text)
RETURNS sys.binary_double
AS 'MODULE_PATHNAME', 'ora_to_binary_double_or_default'
LANGUAGE C STABLE PARALLEL UNSAFE;

CREATE FUNCTION sys.ora_to_binary_double_or_default(pg_catalog.text, pg_catalog.text, pg_catalog.text)
RETURNS sys.binary_double
AS 'MODULE_PATHNAME', 'ora_to_binary_double_or_default'
LANGUAGE C STABLE PARALLEL UNSAFE;

CREATE FUNCTION sys.ora_to_binary_double_or_default(pg_catalog.text, pg_catalog.text, pg_catalog.text, pg_catalog.text)
RETURNS sys.binary_double
AS 'MODULE_PATHNAME', 'ora_to_binary_double_or_default'
LANGUAGE C STABLE PARALLEL UNSAFE;

CREATE FUNCTION sys.ora_to_date_or_default(pg_catalog.text, pg_catalog.text)
RETURNS sys.oradate
AS 'MODULE_PATHNAME', 'ora_to_date_or_default'
LANGUAGE C STABLE PARALLEL UNSAFE;

CREATE FUNCTION sys.ora_to_date_or_default(pg_catalog.text, pg_catalog.text, pg_catalog.text)
RETURNS sys.oradate
AS 'MODULE_PATHNAME', 'ora_to_date_or_default'
LANGUAGE C STABLE PARALLEL UNSAFE;

CREATE FUNCTION sys.ora_to_date_or_default(pg_catalog.text, pg_catalog.text, pg_catalog.text, pg_catalog.text)
RETURNS sys.oradate
AS 'MODULE_PATHNAME', 'ora_to_date_or_default'
LANGUAGE C STABLE PARALLEL UNSAFE;

CREATE FUNCTION sys.ora_to_timestamp_or_default(pg_catalog.text, pg_catalog.text)
RETURNS sys.oratimestamp
AS 'MODULE_PATHNAME', 'ora_to_timestamp_or_default'
LANGUAGE C STABLE PARALLEL UNSAFE;

CREATE FUNCTION sys.ora_to_timestamp_or_default(pg_catalog.text, pg_catalog.text, pg_catalog.text)
RETURNS sys.oratimestamp
AS 'MODULE_PATHNAME', 'ora_to_timestamp_or_default'
LANGUAGE C STABLE PARALLEL UNSAFE;

CREATE FUNCTION sys.ora_to_timestamp_or_default(pg_catalog.text, pg_catalog.text, pg_catalog.text, pg_catalog.text)
RETURNS sys.oratimestamp
AS 'MODULE_PATHNAME', 'ora_to_timestamp_or_default'
LANGUAGE C STABLE PARALLEL UNSAFE;

CREATE FUNCTION sys.ora_to_timestamp_tz_or_default(pg_catalog.text, pg_catalog.text)
RETURNS sys.oratimestamptz
AS 'MODULE_PATHNAME', 'ora_to_timestamp_tz_or_default'
LANGUAGE C STABLE PARALLEL UNSAFE;

CREATE FUNCTION sys.ora_to_timestamp_tz_or_default(pg_catalog.text, pg_catalog.text, pg_catalog.text)
RETURNS sys.oratimestamptz
AS 'MODULE_PATHNAME', 'ora_to_timestamp_tz_or_default'
LANGUAGE C STABLE PARALLEL UNSAFE;

CREATE FUNCTION sys.ora_to_timestamp_tz_or_default(pg_catalog.text, pg_catalog.text, pg_catalog.text, pg_catalog.text)
RETURNS sys.oratimestamptz
AS 'MODULE_PATHNAME', 'ora_to_timestamp_tz_or_default'
LANGUAGE C STABLE PARALLEL UNSAFE;

CREATE FUNCTION sys.ora_to_dsinterval_or_default(pg_catalog.text, pg_catalog.text)
RETURNS sys.dsinterval
AS 'MODULE_PATHNAME', 'ora_to_dsinterval_or_default'
LANGUAGE C STABLE PARALLEL UNSAFE;

CREATE FUNCTION sys.ora_to_dsinterval_or_default(pg_catalog.text, pg_catalog.text, pg_catalog.text)
RETURNS sys.dsinterval
AS 'MODULE_PATHNAME', 'ora_to_dsinterval_or_default'
LANGUAGE C STABLE PARALLEL UNSAFE;

CREATE FUNCTION sys.ora_to_dsinterval_or_default(pg_catalog.text, pg_catalog.text, pg_catalog.text, pg_catalog.text)
RETURNS sys.dsinterval
AS 'MODULE_PATHNAME', 'ora_to_dsinterval_or_default'
LANGUAGE C STABLE PARALLEL UNSAFE;

CREATE FUNCTION sys.ora_to_yminterval_or_default(pg_catalog.text, pg_catalog.text)
RETURNS sys.yminterval
AS 'MODULE_PATHNAME', 'ora_to_yminterval_or_default'
LANGUAGE C STABLE PARALLEL UNSAFE;

CREATE FUNCTION sys.ora_to_yminterval_or_default(pg_catalog.text, pg_catalog.text, pg_catalog.text)
RETURNS sys.yminterval
AS 'MODULE_PATHNAME', 'ora_to_yminterval_or_default'
LANGUAGE C STABLE PARALLEL UNSAFE;

CREATE FUNCTION sys.ora_to_yminterval_or_default(pg_catalog.text, pg_catalog.text, pg_catalog.text, pg_catalog.text)
RETURNS sys.yminterval
AS 'MODULE_PATHNAME', 'ora_to_yminterval_or_default'
LANGUAGE C STABLE PARALLEL UNSAFE;

CREATE FUNCTION sys.ora_validate_conversion(pg_catalog.text, pg_catalog.text)
RETURNS pg_catalog.int4
AS 'MODULE_PATHNAME', 'ora_validate_conversion'
LANGUAGE C STABLE PARALLEL UNSAFE;

CREATE FUNCTION sys.ora_validate_conversion(pg_catalog.text, pg_catalog.text, pg_catalog.text)
RETURNS pg_catalog.int4
AS 'MODULE_PATHNAME', 'ora_validate_conversion'
LANGUAGE C STABLE PARALLEL UNSAFE;

CREATE FUNCTION sys.ora_validate_conversion(pg_catalog.text, pg_catalog.text, pg_catalog.text, pg_catalog.text)
RETURNS pg_catalog.int4
AS 'MODULE_PATHNAME', 'ora_validate_conversion'
LANGUAGE C STABLE PARALLEL UNSAFE;

/* MOD returns the first argument if the second one is 0. */
CREATE FUNCTION sys.mod(pg_catalog.int2, pg_catalog.int2) RETURNS pg_catalog.int2
AS 'MODULE_PATHNAME', 'ora_int2_mod'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.mod(pg_catalog.int4, pg_catalog.int4) RETURNS pg_catalog.int4
AS 'MODULE_PATHNAME', 'ora_int4_mod'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.mod(pg_catalog.int8, pg_catalog.int8) RETURNS pg_catalog.int8
AS 'MODULE_PATHNAME', 'ora_int8_mod'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.mod(pg_catalog.numeric, pg_catalog.numeric) RETURNS pg_catalog.numeric
AS 'MODULE_PATHNAME', 'ora_number_mod'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.remainder(sys.number, sys.number) RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_number_remainder'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.remainder(sys.binary_double, sys.binary_double) RETURNS sys.binary_double
AS 'MODULE_PATHNAME', 'ora_double_remainder'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.bin_to_num(VARIADIC sys.number[]) RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_bin_to_num'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

/* hashes of the bytes that Oracle would store */
CREATE FUNCTION sys.standard_hash(pg_catalog.text, method pg_catalog.text DEFAULT 'SHA1')
RETURNS sys.raw
AS 'MODULE_PATHNAME', 'ora_standard_hash_text'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.standard_hash(pg_catalog.bytea, method pg_catalog.text DEFAULT 'SHA1')
RETURNS sys.raw
AS 'MODULE_PATHNAME', 'ora_standard_hash_text'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.standard_hash(sys.number, method pg_catalog.text DEFAULT 'SHA1')
RETURNS sys.raw
AS 'MODULE_PATHNAME', 'ora_standard_hash_number'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.standard_hash(sys.oradate, method pg_catalog.text DEFAULT 'SHA1')
RETURNS sys.raw
AS 'MODULE_PATHNAME', 'ora_standard_hash_date'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.standard_hash(sys.oratimestamp, method pg_catalog.text DEFAULT 'SHA1')
RETURNS sys.raw
AS 'MODULE_PATHNAME', 'ora_standard_hash_date'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

/* character functions */
CREATE FUNCTION sys.soundex(pg_catalog.text) RETURNS sys.oravarcharchar
AS 'MODULE_PATHNAME', 'ora_soundex'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.nlssort(pg_catalog.text) RETURNS sys.raw
AS 'MODULE_PATHNAME', 'ora_nlssort'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.nlssort(pg_catalog.text, pg_catalog.text) RETURNS sys.raw
AS 'MODULE_PATHNAME', 'ora_nlssort'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.ora_check_nls_case(pg_catalog.text, nlsparam pg_catalog.text)
RETURNS pg_catalog.text
AS 'MODULE_PATHNAME', 'ora_check_nls_case'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.nls_upper(pg_catalog.text) RETURNS pg_catalog.text
LANGUAGE SQL IMMUTABLE STRICT PARALLEL SAFE
RETURN pg_catalog.upper($1);

CREATE FUNCTION sys.nls_upper(pg_catalog.text, pg_catalog.text) RETURNS pg_catalog.text
LANGUAGE SQL IMMUTABLE STRICT PARALLEL SAFE
RETURN pg_catalog.upper(sys.ora_check_nls_case($1, $2));

CREATE FUNCTION sys.nls_lower(pg_catalog.text) RETURNS pg_catalog.text
LANGUAGE SQL IMMUTABLE STRICT PARALLEL SAFE
RETURN pg_catalog.lower($1);

CREATE FUNCTION sys.nls_lower(pg_catalog.text, pg_catalog.text) RETURNS pg_catalog.text
LANGUAGE SQL IMMUTABLE STRICT PARALLEL SAFE
RETURN pg_catalog.lower(sys.ora_check_nls_case($1, $2));

CREATE FUNCTION sys.nls_initcap(pg_catalog.text) RETURNS pg_catalog.text
LANGUAGE SQL IMMUTABLE STRICT PARALLEL SAFE
RETURN pg_catalog.initcap($1);

CREATE FUNCTION sys.nls_initcap(pg_catalog.text, pg_catalog.text) RETURNS pg_catalog.text
LANGUAGE SQL IMMUTABLE STRICT PARALLEL SAFE
RETURN pg_catalog.initcap(sys.ora_check_nls_case($1, $2));

CREATE FUNCTION sys.length2(pg_catalog.text) RETURNS pg_catalog.int4
AS 'MODULE_PATHNAME', 'ora_length2'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.length4(pg_catalog.text) RETURNS pg_catalog.int4
AS 'textlen' LANGUAGE internal IMMUTABLE STRICT PARALLEL SAFE;

/* The national character set is the one of the database. */
CREATE FUNCTION sys.nchr(sys.number) RETURNS pg_catalog.text
LANGUAGE SQL IMMUTABLE STRICT PARALLEL SAFE
RETURN pg_catalog.chr(pg_catalog.trunc($1)::pg_catalog.int4);

CREATE FUNCTION sys.to_nchar(pg_catalog.text) RETURNS pg_catalog.text
LANGUAGE SQL IMMUTABLE STRICT PARALLEL SAFE
RETURN $1;

CREATE FUNCTION sys.to_nchar(sys.number) RETURNS pg_catalog.text
LANGUAGE SQL STABLE STRICT PARALLEL SAFE
RETURN sys.to_char($1);

CREATE FUNCTION sys.to_nchar(sys.number, pg_catalog.text) RETURNS pg_catalog.text
LANGUAGE SQL STABLE STRICT PARALLEL SAFE
RETURN sys.to_char($1, $2);

CREATE FUNCTION sys.to_nchar(sys.oradate) RETURNS pg_catalog.text
LANGUAGE SQL STABLE STRICT PARALLEL SAFE
RETURN sys.to_char($1);

CREATE FUNCTION sys.to_nchar(sys.oradate, pg_catalog.text) RETURNS pg_catalog.text
LANGUAGE SQL STABLE STRICT PARALLEL SAFE
RETURN sys.to_char($1, $2);

CREATE FUNCTION sys.to_nchar(sys.oratimestamp) RETURNS pg_catalog.text
LANGUAGE SQL STABLE STRICT PARALLEL SAFE
RETURN sys.to_char($1);

CREATE FUNCTION sys.to_nchar(sys.oratimestamp, pg_catalog.text) RETURNS pg_catalog.text
LANGUAGE SQL STABLE STRICT PARALLEL SAFE
RETURN sys.to_char($1, $2);

CREATE FUNCTION sys.to_nchar(sys.oratimestamptz) RETURNS pg_catalog.text
LANGUAGE SQL STABLE STRICT PARALLEL SAFE
RETURN sys.to_char($1);

CREATE FUNCTION sys.to_nchar(sys.oratimestamptz, pg_catalog.text) RETURNS pg_catalog.text
LANGUAGE SQL STABLE STRICT PARALLEL SAFE
RETURN sys.to_char($1, $2);

CREATE FUNCTION sys.to_nchar(sys.oratimestampltz) RETURNS pg_catalog.text
LANGUAGE SQL STABLE STRICT PARALLEL SAFE
RETURN sys.to_char($1);

CREATE FUNCTION sys.to_nchar(sys.oratimestampltz, pg_catalog.text) RETURNS pg_catalog.text
LANGUAGE SQL STABLE STRICT PARALLEL SAFE
RETURN sys.to_char($1, $2);

CREATE FUNCTION sys.to_nclob(pg_catalog.text) RETURNS sys.nclob
LANGUAGE SQL IMMUTABLE STRICT PARALLEL SAFE
RETURN $1::sys.nclob;

/* pg_catalog.sys_guid() of uuid-ossp returns bytea */
CREATE FUNCTION sys.sys_guid() RETURNS sys.raw
AS 'MODULE_PATHNAME', 'ora_sys_guid_raw'
LANGUAGE C VOLATILE PARALLEL SAFE;

CREATE FUNCTION sys.rowidtochar(sys.rowid) RETURNS pg_catalog.text
LANGUAGE SQL IMMUTABLE STRICT PARALLEL SAFE
RETURN $1::pg_catalog.text;

CREATE FUNCTION sys.chartorowid(pg_catalog.text) RETURNS sys.rowid
LANGUAGE SQL STABLE STRICT PARALLEL SAFE
RETURN $1::sys.rowid;


/*
 * LISTAGG.  The grammar always gives the delimiter.  For ON OVERFLOW TRUNCATE,
 * it calls listagg_truncate, also with the indicator and whether to add the
 * count.
 */
CREATE FUNCTION sys.listagg_transfn(internal, pg_catalog.text, pg_catalog.text)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_listagg_transfn'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE FUNCTION sys.listagg_transfn(internal, pg_catalog.text, pg_catalog.text, pg_catalog.text, pg_catalog.bool)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_listagg_transfn'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE FUNCTION sys.listagg_finalfn(internal)
RETURNS pg_catalog.text
AS 'MODULE_PATHNAME', 'ora_listagg_finalfn'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE AGGREGATE sys.listagg(pg_catalog.text, pg_catalog.text) (
  SFUNC = sys.listagg_transfn,
  STYPE = internal,
  FINALFUNC = sys.listagg_finalfn,
  PARALLEL = SAFE
);

CREATE AGGREGATE sys.listagg_truncate(pg_catalog.text, pg_catalog.text, pg_catalog.text, pg_catalog.bool) (
  SFUNC = sys.listagg_transfn,
  STYPE = internal,
  FINALFUNC = sys.listagg_finalfn,
  PARALLEL = SAFE
);

/* BIT_AND_AGG, BIT_OR_AGG and BIT_XOR_AGG */
CREATE FUNCTION sys.bit_and_transfn(internal, sys.number) RETURNS internal
AS 'MODULE_PATHNAME', 'ora_bit_and_transfn'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE FUNCTION sys.bit_or_transfn(internal, sys.number) RETURNS internal
AS 'MODULE_PATHNAME', 'ora_bit_or_transfn'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE FUNCTION sys.bit_xor_transfn(internal, sys.number) RETURNS internal
AS 'MODULE_PATHNAME', 'ora_bit_xor_transfn'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE FUNCTION sys.bit_finalfn(internal) RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_bit_finalfn'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE AGGREGATE sys.bit_and_agg(sys.number) (
  SFUNC = sys.bit_and_transfn,
  STYPE = internal,
  FINALFUNC = sys.bit_finalfn,
  PARALLEL = SAFE
);

CREATE AGGREGATE sys.bit_or_agg(sys.number) (
  SFUNC = sys.bit_or_transfn,
  STYPE = internal,
  FINALFUNC = sys.bit_finalfn,
  PARALLEL = SAFE
);

CREATE AGGREGATE sys.bit_xor_agg(sys.number) (
  SFUNC = sys.bit_xor_transfn,
  STYPE = internal,
  FINALFUNC = sys.bit_finalfn,
  PARALLEL = SAFE
);

CREATE FUNCTION sys.approx_count_transfn(internal, pg_catalog.anyelement) RETURNS internal
AS 'MODULE_PATHNAME', 'ora_approx_count_transfn'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE FUNCTION sys.approx_count_finalfn(internal) RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_approx_count_finalfn'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE AGGREGATE sys.approx_count_distinct(pg_catalog.anyelement) (
  SFUNC = sys.approx_count_transfn,
  STYPE = internal,
  SSPACE = 4200,
  FINALFUNC = sys.approx_count_finalfn,
  PARALLEL = SAFE
);

CREATE FUNCTION sys.ratio_to_report(sys.number) RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_ratio_to_report_number'
LANGUAGE C WINDOW IMMUTABLE PARALLEL SAFE;

CREATE FUNCTION sys.ratio_to_report(pg_catalog.float8) RETURNS pg_catalog.float8
AS 'MODULE_PATHNAME', 'ora_ratio_to_report_float8'
LANGUAGE C WINDOW IMMUTABLE PARALLEL SAFE;

/* NTH_VALUE(...) FROM LAST */
CREATE FUNCTION sys.nth_value_from_last(anyelement, pg_catalog.int4) RETURNS anyelement
AS 'MODULE_PATHNAME', 'ora_nth_value_from_last'
LANGUAGE C WINDOW IMMUTABLE PARALLEL SAFE;

/* MEDIAN and PERCENTILE_CONT of dates, timestamps and intervals */
CREATE FUNCTION sys.datetime_percentile_cont(internal, sys.number)
RETURNS sys.oradate
AS 'MODULE_PATHNAME', 'ora_datetime_percentile_cont'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE AGGREGATE sys.percentile_cont(sys.number ORDER BY sys.oradate) (
  SFUNC = pg_catalog.ordered_set_transition,
  STYPE = internal,
  FINALFUNC = sys.datetime_percentile_cont,
  FINALFUNC_MODIFY = SHAREABLE,
  PARALLEL = SAFE
);

CREATE FUNCTION sys.timestamp_percentile_cont(internal, sys.number)
RETURNS sys.oratimestamp
AS 'MODULE_PATHNAME', 'ora_datetime_percentile_cont'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE AGGREGATE sys.percentile_cont(sys.number ORDER BY sys.oratimestamp) (
  SFUNC = pg_catalog.ordered_set_transition,
  STYPE = internal,
  FINALFUNC = sys.timestamp_percentile_cont,
  FINALFUNC_MODIFY = SHAREABLE,
  PARALLEL = SAFE
);

CREATE FUNCTION sys.timestamptz_percentile_cont(internal, sys.number)
RETURNS sys.oratimestamptz
AS 'MODULE_PATHNAME', 'ora_datetime_percentile_cont'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE AGGREGATE sys.percentile_cont(sys.number ORDER BY sys.oratimestamptz) (
  SFUNC = pg_catalog.ordered_set_transition,
  STYPE = internal,
  FINALFUNC = sys.timestamptz_percentile_cont,
  FINALFUNC_MODIFY = SHAREABLE,
  PARALLEL = SAFE
);

CREATE FUNCTION sys.timestampltz_percentile_cont(internal, sys.number)
RETURNS sys.oratimestampltz
AS 'MODULE_PATHNAME', 'ora_datetime_percentile_cont'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE AGGREGATE sys.percentile_cont(sys.number ORDER BY sys.oratimestampltz) (
  SFUNC = pg_catalog.ordered_set_transition,
  STYPE = internal,
  FINALFUNC = sys.timestampltz_percentile_cont,
  FINALFUNC_MODIFY = SHAREABLE,
  PARALLEL = SAFE
);

/* RANGE BETWEEN n PRECEDING ..., where n is a number of days or an interval */
CREATE FUNCTION sys.in_range(sys.oradate, sys.oradate, sys.number, pg_catalog.bool, pg_catalog.bool)
RETURNS pg_catalog.bool
AS 'MODULE_PATHNAME', 'ora_in_range_date_number'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.in_range(sys.oradate, sys.oradate, sys.dsinterval, pg_catalog.bool, pg_catalog.bool)
RETURNS pg_catalog.bool
AS 'MODULE_PATHNAME', 'ora_in_range_datetime_interval'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.in_range(sys.oradate, sys.oradate, sys.yminterval, pg_catalog.bool, pg_catalog.bool)
RETURNS pg_catalog.bool
AS 'MODULE_PATHNAME', 'ora_in_range_datetime_interval'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.in_range(sys.oratimestamp, sys.oratimestamp, sys.dsinterval, pg_catalog.bool, pg_catalog.bool)
RETURNS pg_catalog.bool
AS 'MODULE_PATHNAME', 'ora_in_range_datetime_interval'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.in_range(sys.oratimestamp, sys.oratimestamp, sys.yminterval, pg_catalog.bool, pg_catalog.bool)
RETURNS pg_catalog.bool
AS 'MODULE_PATHNAME', 'ora_in_range_datetime_interval'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

ALTER OPERATOR FAMILY sys.oradatetime_ops USING btree ADD
  FUNCTION 3 (sys.oradate, sys.number)
    sys.in_range(sys.oradate, sys.oradate, sys.number, pg_catalog.bool, pg_catalog.bool),
  FUNCTION 3 (sys.oradate, sys.dsinterval)
    sys.in_range(sys.oradate, sys.oradate, sys.dsinterval, pg_catalog.bool, pg_catalog.bool),
  FUNCTION 3 (sys.oradate, sys.yminterval)
    sys.in_range(sys.oradate, sys.oradate, sys.yminterval, pg_catalog.bool, pg_catalog.bool),
  FUNCTION 3 (sys.oratimestamp, sys.dsinterval)
    sys.in_range(sys.oratimestamp, sys.oratimestamp, sys.dsinterval, pg_catalog.bool, pg_catalog.bool),
  FUNCTION 3 (sys.oratimestamp, sys.yminterval)
    sys.in_range(sys.oratimestamp, sys.oratimestamp, sys.yminterval, pg_catalog.bool, pg_catalog.bool);

/*
 * Functions of BINARY_FLOAT and BINARY_DOUBLE.  Those of double precision were
 * called instead, and returned this type of PostgreSQL.  An overflow is Inf
 * here, and there are no errors for arguments outside the domain.
 */
CREATE OR REPLACE FUNCTION sys.binary_double_to_binary_float(sys.binary_double)
RETURNS sys.binary_float
AS 'MODULE_PATHNAME', 'ora_binary_double_to_float'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.binary_float_uminus(sys.binary_float) RETURNS sys.binary_float
AS 'MODULE_PATHNAME', 'ora_binary_float_uminus'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE OPERATOR sys.- (
  PROCEDURE = sys.binary_float_uminus,
  RIGHTARG = sys.binary_float
);

CREATE FUNCTION sys.binary_float_uplus(sys.binary_float) RETURNS sys.binary_float
AS 'MODULE_PATHNAME', 'ora_binary_float_uplus'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE OPERATOR sys.+ (
  PROCEDURE = sys.binary_float_uplus,
  RIGHTARG = sys.binary_float
);

CREATE FUNCTION sys.abs(sys.binary_float) RETURNS sys.binary_float
AS 'MODULE_PATHNAME', 'ora_binary_float_abs'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.ceil(sys.binary_float) RETURNS sys.binary_float
AS 'MODULE_PATHNAME', 'ora_binary_float_ceil'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.floor(sys.binary_float) RETURNS sys.binary_float
AS 'MODULE_PATHNAME', 'ora_binary_float_floor'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.round(sys.binary_float) RETURNS sys.binary_float
AS 'MODULE_PATHNAME', 'ora_binary_float_round'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.trunc(sys.binary_float) RETURNS sys.binary_float
AS 'MODULE_PATHNAME', 'ora_binary_float_trunc'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.sqrt(sys.binary_float) RETURNS sys.binary_float
AS 'MODULE_PATHNAME', 'ora_binary_float_sqrt'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.mod(sys.binary_float, sys.binary_float) RETURNS sys.binary_float
AS 'MODULE_PATHNAME', 'ora_binary_float_mod'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.binary_double_uminus(sys.binary_double) RETURNS sys.binary_double
AS 'MODULE_PATHNAME', 'ora_binary_double_uminus'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE OPERATOR sys.- (
  PROCEDURE = sys.binary_double_uminus,
  RIGHTARG = sys.binary_double
);

CREATE FUNCTION sys.binary_double_uplus(sys.binary_double) RETURNS sys.binary_double
AS 'MODULE_PATHNAME', 'ora_binary_double_uplus'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE OPERATOR sys.+ (
  PROCEDURE = sys.binary_double_uplus,
  RIGHTARG = sys.binary_double
);

CREATE FUNCTION sys.abs(sys.binary_double) RETURNS sys.binary_double
AS 'MODULE_PATHNAME', 'ora_binary_double_abs'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.ceil(sys.binary_double) RETURNS sys.binary_double
AS 'MODULE_PATHNAME', 'ora_binary_double_ceil'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.floor(sys.binary_double) RETURNS sys.binary_double
AS 'MODULE_PATHNAME', 'ora_binary_double_floor'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.round(sys.binary_double) RETURNS sys.binary_double
AS 'MODULE_PATHNAME', 'ora_binary_double_round'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.trunc(sys.binary_double) RETURNS sys.binary_double
AS 'MODULE_PATHNAME', 'ora_binary_double_trunc'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.sqrt(sys.binary_double) RETURNS sys.binary_double
AS 'MODULE_PATHNAME', 'ora_binary_double_sqrt'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.mod(sys.binary_double, sys.binary_double) RETURNS sys.binary_double
AS 'MODULE_PATHNAME', 'ora_binary_double_mod'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.remainder(sys.binary_float, sys.binary_float) RETURNS sys.binary_float
AS 'MODULE_PATHNAME', 'ora_binary_float_remainder'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.exp(sys.binary_double) RETURNS sys.binary_double
AS 'MODULE_PATHNAME', 'ora_binary_double_exp'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.ln(sys.binary_double) RETURNS sys.binary_double
AS 'MODULE_PATHNAME', 'ora_binary_double_ln'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.sin(sys.binary_double) RETURNS sys.binary_double
AS 'MODULE_PATHNAME', 'ora_binary_double_sin'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.cos(sys.binary_double) RETURNS sys.binary_double
AS 'MODULE_PATHNAME', 'ora_binary_double_cos'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.tan(sys.binary_double) RETURNS sys.binary_double
AS 'MODULE_PATHNAME', 'ora_binary_double_tan'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.asin(sys.binary_double) RETURNS sys.binary_double
AS 'MODULE_PATHNAME', 'ora_binary_double_asin'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.acos(sys.binary_double) RETURNS sys.binary_double
AS 'MODULE_PATHNAME', 'ora_binary_double_acos'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.atan(sys.binary_double) RETURNS sys.binary_double
AS 'MODULE_PATHNAME', 'ora_binary_double_atan'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.sinh(sys.binary_double) RETURNS sys.binary_double
AS 'MODULE_PATHNAME', 'ora_binary_double_sinh'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.cosh(sys.binary_double) RETURNS sys.binary_double
AS 'MODULE_PATHNAME', 'ora_binary_double_cosh'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.tanh(sys.binary_double) RETURNS sys.binary_double
AS 'MODULE_PATHNAME', 'ora_binary_double_tanh'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.power(sys.binary_double, sys.binary_double) RETURNS sys.binary_double
AS 'MODULE_PATHNAME', 'ora_binary_double_power'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.log(sys.binary_double, sys.binary_double) RETURNS sys.binary_double
AS 'MODULE_PATHNAME', 'ora_binary_double_log'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.atan2(sys.binary_double, sys.binary_double) RETURNS sys.binary_double
AS 'MODULE_PATHNAME', 'ora_binary_double_atan2'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

/* These return a NUMBER */
CREATE FUNCTION sys.round(sys.binary_float, integer) RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_binary_float_round_digits'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.round(sys.binary_double, integer) RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_binary_double_round_digits'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.sign(sys.binary_double) RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_binary_double_sign'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

/* Aggregates of BINARY_FLOAT and BINARY_DOUBLE */
CREATE FUNCTION sys.binary_double_larger(sys.binary_double, sys.binary_double)
RETURNS sys.binary_double
AS 'float8larger' LANGUAGE internal IMMUTABLE STRICT PARALLEL SAFE;

CREATE AGGREGATE sys.max(sys.binary_double) (
  SFUNC = sys.binary_double_larger,
  STYPE = sys.binary_double,
  COMBINEFUNC = sys.binary_double_larger,
  SORTOP = OPERATOR(sys.>),
  PARALLEL = SAFE
);

CREATE FUNCTION sys.binary_double_smaller(sys.binary_double, sys.binary_double)
RETURNS sys.binary_double
AS 'float8smaller' LANGUAGE internal IMMUTABLE STRICT PARALLEL SAFE;

CREATE AGGREGATE sys.min(sys.binary_double) (
  SFUNC = sys.binary_double_smaller,
  STYPE = sys.binary_double,
  COMBINEFUNC = sys.binary_double_smaller,
  SORTOP = OPERATOR(sys.<),
  PARALLEL = SAFE
);

CREATE AGGREGATE sys.sum(sys.binary_float) (
  SFUNC = sys.binary_float_pl,
  STYPE = sys.binary_float,
  COMBINEFUNC = sys.binary_float_pl,
  PARALLEL = SAFE
);

CREATE AGGREGATE sys.sum(sys.binary_double) (
  SFUNC = sys.binary_double_pl,
  STYPE = sys.binary_double,
  COMBINEFUNC = sys.binary_double_pl,
  PARALLEL = SAFE
);

CREATE FUNCTION sys.binary_float_accum(pg_catalog.float8[], sys.binary_float) RETURNS pg_catalog.float8[]
AS 'MODULE_PATHNAME', 'ora_binary_float_accum'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.binary_float_avg_accum(pg_catalog.float8[], sys.binary_float) RETURNS pg_catalog.float8[]
AS 'MODULE_PATHNAME', 'ora_binary_float_avg_accum'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.binary_double_accum(pg_catalog.float8[], sys.binary_double) RETURNS pg_catalog.float8[]
AS 'MODULE_PATHNAME', 'ora_binary_double_accum'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.binary_combine(pg_catalog.float8[], pg_catalog.float8[]) RETURNS pg_catalog.float8[]
AS 'MODULE_PATHNAME', 'ora_binary_combine'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.binary_float_avg_combine(pg_catalog.float8[], pg_catalog.float8[]) RETURNS pg_catalog.float8[]
AS 'MODULE_PATHNAME', 'ora_binary_float_avg_combine'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.binary_float_avg(pg_catalog.float8[]) RETURNS sys.binary_float
AS 'MODULE_PATHNAME', 'ora_binary_float_avg'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE AGGREGATE sys.avg(sys.binary_float) (
  SFUNC = sys.binary_float_avg_accum,
  STYPE = pg_catalog.float8[],
  FINALFUNC = sys.binary_float_avg,
  COMBINEFUNC = sys.binary_float_avg_combine,
  INITCOND = '{0,0,0}',
  PARALLEL = SAFE
);

CREATE FUNCTION sys.binary_float_var_pop(pg_catalog.float8[]) RETURNS sys.binary_float
AS 'MODULE_PATHNAME', 'ora_binary_float_var_pop'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE AGGREGATE sys.var_pop(sys.binary_float) (
  SFUNC = sys.binary_float_accum,
  STYPE = pg_catalog.float8[],
  FINALFUNC = sys.binary_float_var_pop,
  COMBINEFUNC = sys.binary_combine,
  INITCOND = '{0,0,0}',
  PARALLEL = SAFE
);

CREATE FUNCTION sys.binary_float_var_samp(pg_catalog.float8[]) RETURNS sys.binary_float
AS 'MODULE_PATHNAME', 'ora_binary_float_var_samp'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE AGGREGATE sys.var_samp(sys.binary_float) (
  SFUNC = sys.binary_float_accum,
  STYPE = pg_catalog.float8[],
  FINALFUNC = sys.binary_float_var_samp,
  COMBINEFUNC = sys.binary_combine,
  INITCOND = '{0,0,0}',
  PARALLEL = SAFE
);

CREATE FUNCTION sys.binary_float_variance(pg_catalog.float8[]) RETURNS sys.binary_float
AS 'MODULE_PATHNAME', 'ora_binary_float_variance'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE AGGREGATE sys.variance(sys.binary_float) (
  SFUNC = sys.binary_float_accum,
  STYPE = pg_catalog.float8[],
  FINALFUNC = sys.binary_float_variance,
  COMBINEFUNC = sys.binary_combine,
  INITCOND = '{0,0,0}',
  PARALLEL = SAFE
);

CREATE FUNCTION sys.binary_float_stddev_pop(pg_catalog.float8[]) RETURNS sys.binary_float
AS 'MODULE_PATHNAME', 'ora_binary_float_stddev_pop'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE AGGREGATE sys.stddev_pop(sys.binary_float) (
  SFUNC = sys.binary_float_accum,
  STYPE = pg_catalog.float8[],
  FINALFUNC = sys.binary_float_stddev_pop,
  COMBINEFUNC = sys.binary_combine,
  INITCOND = '{0,0,0}',
  PARALLEL = SAFE
);

CREATE FUNCTION sys.binary_float_stddev_samp(pg_catalog.float8[]) RETURNS sys.binary_float
AS 'MODULE_PATHNAME', 'ora_binary_float_stddev_samp'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE AGGREGATE sys.stddev_samp(sys.binary_float) (
  SFUNC = sys.binary_float_accum,
  STYPE = pg_catalog.float8[],
  FINALFUNC = sys.binary_float_stddev_samp,
  COMBINEFUNC = sys.binary_combine,
  INITCOND = '{0,0,0}',
  PARALLEL = SAFE
);

CREATE FUNCTION sys.binary_float_stddev(pg_catalog.float8[]) RETURNS sys.binary_float
AS 'MODULE_PATHNAME', 'ora_binary_float_stddev'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE AGGREGATE sys.stddev(sys.binary_float) (
  SFUNC = sys.binary_float_accum,
  STYPE = pg_catalog.float8[],
  FINALFUNC = sys.binary_float_stddev,
  COMBINEFUNC = sys.binary_combine,
  INITCOND = '{0,0,0}',
  PARALLEL = SAFE
);

CREATE FUNCTION sys.binary_double_avg(pg_catalog.float8[]) RETURNS sys.binary_double
AS 'float8_avg' LANGUAGE internal IMMUTABLE STRICT PARALLEL SAFE;

CREATE AGGREGATE sys.avg(sys.binary_double) (
  SFUNC = sys.binary_double_accum,
  STYPE = pg_catalog.float8[],
  FINALFUNC = sys.binary_double_avg,
  COMBINEFUNC = sys.binary_combine,
  INITCOND = '{0,0,0}',
  PARALLEL = SAFE
);

CREATE FUNCTION sys.binary_double_var_pop(pg_catalog.float8[]) RETURNS sys.binary_double
AS 'float8_var_pop' LANGUAGE internal IMMUTABLE STRICT PARALLEL SAFE;

CREATE AGGREGATE sys.var_pop(sys.binary_double) (
  SFUNC = sys.binary_double_accum,
  STYPE = pg_catalog.float8[],
  FINALFUNC = sys.binary_double_var_pop,
  COMBINEFUNC = sys.binary_combine,
  INITCOND = '{0,0,0}',
  PARALLEL = SAFE
);

CREATE FUNCTION sys.binary_double_var_samp(pg_catalog.float8[]) RETURNS sys.binary_double
AS 'float8_var_samp' LANGUAGE internal IMMUTABLE STRICT PARALLEL SAFE;

CREATE AGGREGATE sys.var_samp(sys.binary_double) (
  SFUNC = sys.binary_double_accum,
  STYPE = pg_catalog.float8[],
  FINALFUNC = sys.binary_double_var_samp,
  COMBINEFUNC = sys.binary_combine,
  INITCOND = '{0,0,0}',
  PARALLEL = SAFE
);

CREATE FUNCTION sys.binary_double_variance(pg_catalog.float8[]) RETURNS sys.binary_double
AS 'MODULE_PATHNAME', 'ora_float8_variance'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE AGGREGATE sys.variance(sys.binary_double) (
  SFUNC = sys.binary_double_accum,
  STYPE = pg_catalog.float8[],
  FINALFUNC = sys.binary_double_variance,
  COMBINEFUNC = sys.binary_combine,
  INITCOND = '{0,0,0}',
  PARALLEL = SAFE
);

CREATE FUNCTION sys.binary_double_stddev_pop(pg_catalog.float8[]) RETURNS sys.binary_double
AS 'float8_stddev_pop' LANGUAGE internal IMMUTABLE STRICT PARALLEL SAFE;

CREATE AGGREGATE sys.stddev_pop(sys.binary_double) (
  SFUNC = sys.binary_double_accum,
  STYPE = pg_catalog.float8[],
  FINALFUNC = sys.binary_double_stddev_pop,
  COMBINEFUNC = sys.binary_combine,
  INITCOND = '{0,0,0}',
  PARALLEL = SAFE
);

CREATE FUNCTION sys.binary_double_stddev_samp(pg_catalog.float8[]) RETURNS sys.binary_double
AS 'float8_stddev_samp' LANGUAGE internal IMMUTABLE STRICT PARALLEL SAFE;

CREATE AGGREGATE sys.stddev_samp(sys.binary_double) (
  SFUNC = sys.binary_double_accum,
  STYPE = pg_catalog.float8[],
  FINALFUNC = sys.binary_double_stddev_samp,
  COMBINEFUNC = sys.binary_combine,
  INITCOND = '{0,0,0}',
  PARALLEL = SAFE
);

CREATE FUNCTION sys.binary_double_stddev(pg_catalog.float8[]) RETURNS sys.binary_double
AS 'MODULE_PATHNAME', 'ora_float8_stddev'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE AGGREGATE sys.stddev(sys.binary_double) (
  SFUNC = sys.binary_double_accum,
  STYPE = pg_catalog.float8[],
  FINALFUNC = sys.binary_double_stddev,
  COMBINEFUNC = sys.binary_combine,
  INITCOND = '{0,0,0}',
  PARALLEL = SAFE
);

CREATE FUNCTION sys.binary_float_regr_accum(pg_catalog.float8[], sys.binary_float, sys.binary_float)
RETURNS pg_catalog.float8[]
AS 'MODULE_PATHNAME', 'ora_binary_float_regr_accum'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.binary_float_covar_pop(pg_catalog.float8[]) RETURNS sys.binary_float
AS 'MODULE_PATHNAME', 'ora_binary_float_covar_pop'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE AGGREGATE sys.covar_pop(sys.binary_float, sys.binary_float) (
  SFUNC = sys.binary_float_regr_accum,
  STYPE = pg_catalog.float8[],
  FINALFUNC = sys.binary_float_covar_pop,
  COMBINEFUNC = pg_catalog.float8_regr_combine,
  INITCOND = '{0,0,0,0,0,0,0,0}',
  PARALLEL = SAFE
);

CREATE FUNCTION sys.binary_float_covar_samp(pg_catalog.float8[]) RETURNS sys.binary_float
AS 'MODULE_PATHNAME', 'ora_binary_float_covar_samp'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE AGGREGATE sys.covar_samp(sys.binary_float, sys.binary_float) (
  SFUNC = sys.binary_float_regr_accum,
  STYPE = pg_catalog.float8[],
  FINALFUNC = sys.binary_float_covar_samp,
  COMBINEFUNC = pg_catalog.float8_regr_combine,
  INITCOND = '{0,0,0,0,0,0,0,0}',
  PARALLEL = SAFE
);

CREATE FUNCTION sys.binary_float_corr(pg_catalog.float8[]) RETURNS sys.binary_float
AS 'MODULE_PATHNAME', 'ora_binary_float_corr'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE AGGREGATE sys.corr(sys.binary_float, sys.binary_float) (
  SFUNC = sys.binary_float_regr_accum,
  STYPE = pg_catalog.float8[],
  FINALFUNC = sys.binary_float_corr,
  COMBINEFUNC = pg_catalog.float8_regr_combine,
  INITCOND = '{0,0,0,0,0,0,0,0}',
  PARALLEL = SAFE
);

CREATE FUNCTION sys.binary_float_regr_avgx(pg_catalog.float8[]) RETURNS sys.binary_float
AS 'MODULE_PATHNAME', 'ora_binary_float_regr_avgx'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE AGGREGATE sys.regr_avgx(sys.binary_float, sys.binary_float) (
  SFUNC = sys.binary_float_regr_accum,
  STYPE = pg_catalog.float8[],
  FINALFUNC = sys.binary_float_regr_avgx,
  COMBINEFUNC = pg_catalog.float8_regr_combine,
  INITCOND = '{0,0,0,0,0,0,0,0}',
  PARALLEL = SAFE
);

CREATE FUNCTION sys.binary_float_regr_avgy(pg_catalog.float8[]) RETURNS sys.binary_float
AS 'MODULE_PATHNAME', 'ora_binary_float_regr_avgy'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE AGGREGATE sys.regr_avgy(sys.binary_float, sys.binary_float) (
  SFUNC = sys.binary_float_regr_accum,
  STYPE = pg_catalog.float8[],
  FINALFUNC = sys.binary_float_regr_avgy,
  COMBINEFUNC = pg_catalog.float8_regr_combine,
  INITCOND = '{0,0,0,0,0,0,0,0}',
  PARALLEL = SAFE
);

CREATE FUNCTION sys.binary_float_regr_sxx(pg_catalog.float8[]) RETURNS sys.binary_float
AS 'MODULE_PATHNAME', 'ora_binary_float_regr_sxx'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE AGGREGATE sys.regr_sxx(sys.binary_float, sys.binary_float) (
  SFUNC = sys.binary_float_regr_accum,
  STYPE = pg_catalog.float8[],
  FINALFUNC = sys.binary_float_regr_sxx,
  COMBINEFUNC = pg_catalog.float8_regr_combine,
  INITCOND = '{0,0,0,0,0,0,0,0}',
  PARALLEL = SAFE
);

CREATE FUNCTION sys.binary_float_regr_syy(pg_catalog.float8[]) RETURNS sys.binary_float
AS 'MODULE_PATHNAME', 'ora_binary_float_regr_syy'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE AGGREGATE sys.regr_syy(sys.binary_float, sys.binary_float) (
  SFUNC = sys.binary_float_regr_accum,
  STYPE = pg_catalog.float8[],
  FINALFUNC = sys.binary_float_regr_syy,
  COMBINEFUNC = pg_catalog.float8_regr_combine,
  INITCOND = '{0,0,0,0,0,0,0,0}',
  PARALLEL = SAFE
);

CREATE FUNCTION sys.binary_float_regr_sxy(pg_catalog.float8[]) RETURNS sys.binary_float
AS 'MODULE_PATHNAME', 'ora_binary_float_regr_sxy'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE AGGREGATE sys.regr_sxy(sys.binary_float, sys.binary_float) (
  SFUNC = sys.binary_float_regr_accum,
  STYPE = pg_catalog.float8[],
  FINALFUNC = sys.binary_float_regr_sxy,
  COMBINEFUNC = pg_catalog.float8_regr_combine,
  INITCOND = '{0,0,0,0,0,0,0,0}',
  PARALLEL = SAFE
);

CREATE FUNCTION sys.binary_float_regr_slope(pg_catalog.float8[]) RETURNS sys.binary_float
AS 'MODULE_PATHNAME', 'ora_binary_float_regr_slope'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE AGGREGATE sys.regr_slope(sys.binary_float, sys.binary_float) (
  SFUNC = sys.binary_float_regr_accum,
  STYPE = pg_catalog.float8[],
  FINALFUNC = sys.binary_float_regr_slope,
  COMBINEFUNC = pg_catalog.float8_regr_combine,
  INITCOND = '{0,0,0,0,0,0,0,0}',
  PARALLEL = SAFE
);

CREATE FUNCTION sys.binary_float_regr_intercept(pg_catalog.float8[]) RETURNS sys.binary_float
AS 'MODULE_PATHNAME', 'ora_binary_float_regr_intercept'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE AGGREGATE sys.regr_intercept(sys.binary_float, sys.binary_float) (
  SFUNC = sys.binary_float_regr_accum,
  STYPE = pg_catalog.float8[],
  FINALFUNC = sys.binary_float_regr_intercept,
  COMBINEFUNC = pg_catalog.float8_regr_combine,
  INITCOND = '{0,0,0,0,0,0,0,0}',
  PARALLEL = SAFE
);

CREATE FUNCTION sys.binary_float_regr_r2(pg_catalog.float8[]) RETURNS sys.binary_float
AS 'MODULE_PATHNAME', 'ora_binary_float_regr_r2'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE AGGREGATE sys.regr_r2(sys.binary_float, sys.binary_float) (
  SFUNC = sys.binary_float_regr_accum,
  STYPE = pg_catalog.float8[],
  FINALFUNC = sys.binary_float_regr_r2,
  COMBINEFUNC = pg_catalog.float8_regr_combine,
  INITCOND = '{0,0,0,0,0,0,0,0}',
  PARALLEL = SAFE
);

CREATE FUNCTION sys.binary_double_covar_pop(pg_catalog.float8[]) RETURNS sys.binary_double
AS 'float8_covar_pop' LANGUAGE internal IMMUTABLE STRICT PARALLEL SAFE;

CREATE AGGREGATE sys.covar_pop(sys.binary_double, sys.binary_double) (
  SFUNC = pg_catalog.float8_regr_accum,
  STYPE = pg_catalog.float8[],
  FINALFUNC = sys.binary_double_covar_pop,
  COMBINEFUNC = pg_catalog.float8_regr_combine,
  INITCOND = '{0,0,0,0,0,0,0,0}',
  PARALLEL = SAFE
);

CREATE FUNCTION sys.binary_double_covar_samp(pg_catalog.float8[]) RETURNS sys.binary_double
AS 'float8_covar_samp' LANGUAGE internal IMMUTABLE STRICT PARALLEL SAFE;

CREATE AGGREGATE sys.covar_samp(sys.binary_double, sys.binary_double) (
  SFUNC = pg_catalog.float8_regr_accum,
  STYPE = pg_catalog.float8[],
  FINALFUNC = sys.binary_double_covar_samp,
  COMBINEFUNC = pg_catalog.float8_regr_combine,
  INITCOND = '{0,0,0,0,0,0,0,0}',
  PARALLEL = SAFE
);

CREATE FUNCTION sys.binary_double_corr(pg_catalog.float8[]) RETURNS sys.binary_double
AS 'float8_corr' LANGUAGE internal IMMUTABLE STRICT PARALLEL SAFE;

CREATE AGGREGATE sys.corr(sys.binary_double, sys.binary_double) (
  SFUNC = pg_catalog.float8_regr_accum,
  STYPE = pg_catalog.float8[],
  FINALFUNC = sys.binary_double_corr,
  COMBINEFUNC = pg_catalog.float8_regr_combine,
  INITCOND = '{0,0,0,0,0,0,0,0}',
  PARALLEL = SAFE
);

CREATE FUNCTION sys.binary_double_regr_avgx(pg_catalog.float8[]) RETURNS sys.binary_double
AS 'float8_regr_avgx' LANGUAGE internal IMMUTABLE STRICT PARALLEL SAFE;

CREATE AGGREGATE sys.regr_avgx(sys.binary_double, sys.binary_double) (
  SFUNC = pg_catalog.float8_regr_accum,
  STYPE = pg_catalog.float8[],
  FINALFUNC = sys.binary_double_regr_avgx,
  COMBINEFUNC = pg_catalog.float8_regr_combine,
  INITCOND = '{0,0,0,0,0,0,0,0}',
  PARALLEL = SAFE
);

CREATE FUNCTION sys.binary_double_regr_avgy(pg_catalog.float8[]) RETURNS sys.binary_double
AS 'float8_regr_avgy' LANGUAGE internal IMMUTABLE STRICT PARALLEL SAFE;

CREATE AGGREGATE sys.regr_avgy(sys.binary_double, sys.binary_double) (
  SFUNC = pg_catalog.float8_regr_accum,
  STYPE = pg_catalog.float8[],
  FINALFUNC = sys.binary_double_regr_avgy,
  COMBINEFUNC = pg_catalog.float8_regr_combine,
  INITCOND = '{0,0,0,0,0,0,0,0}',
  PARALLEL = SAFE
);

CREATE FUNCTION sys.binary_double_regr_sxx(pg_catalog.float8[]) RETURNS sys.binary_double
AS 'float8_regr_sxx' LANGUAGE internal IMMUTABLE STRICT PARALLEL SAFE;

CREATE AGGREGATE sys.regr_sxx(sys.binary_double, sys.binary_double) (
  SFUNC = pg_catalog.float8_regr_accum,
  STYPE = pg_catalog.float8[],
  FINALFUNC = sys.binary_double_regr_sxx,
  COMBINEFUNC = pg_catalog.float8_regr_combine,
  INITCOND = '{0,0,0,0,0,0,0,0}',
  PARALLEL = SAFE
);

CREATE FUNCTION sys.binary_double_regr_syy(pg_catalog.float8[]) RETURNS sys.binary_double
AS 'float8_regr_syy' LANGUAGE internal IMMUTABLE STRICT PARALLEL SAFE;

CREATE AGGREGATE sys.regr_syy(sys.binary_double, sys.binary_double) (
  SFUNC = pg_catalog.float8_regr_accum,
  STYPE = pg_catalog.float8[],
  FINALFUNC = sys.binary_double_regr_syy,
  COMBINEFUNC = pg_catalog.float8_regr_combine,
  INITCOND = '{0,0,0,0,0,0,0,0}',
  PARALLEL = SAFE
);

CREATE FUNCTION sys.binary_double_regr_sxy(pg_catalog.float8[]) RETURNS sys.binary_double
AS 'float8_regr_sxy' LANGUAGE internal IMMUTABLE STRICT PARALLEL SAFE;

CREATE AGGREGATE sys.regr_sxy(sys.binary_double, sys.binary_double) (
  SFUNC = pg_catalog.float8_regr_accum,
  STYPE = pg_catalog.float8[],
  FINALFUNC = sys.binary_double_regr_sxy,
  COMBINEFUNC = pg_catalog.float8_regr_combine,
  INITCOND = '{0,0,0,0,0,0,0,0}',
  PARALLEL = SAFE
);

CREATE FUNCTION sys.binary_double_regr_slope(pg_catalog.float8[]) RETURNS sys.binary_double
AS 'float8_regr_slope' LANGUAGE internal IMMUTABLE STRICT PARALLEL SAFE;

CREATE AGGREGATE sys.regr_slope(sys.binary_double, sys.binary_double) (
  SFUNC = pg_catalog.float8_regr_accum,
  STYPE = pg_catalog.float8[],
  FINALFUNC = sys.binary_double_regr_slope,
  COMBINEFUNC = pg_catalog.float8_regr_combine,
  INITCOND = '{0,0,0,0,0,0,0,0}',
  PARALLEL = SAFE
);

CREATE FUNCTION sys.binary_double_regr_intercept(pg_catalog.float8[]) RETURNS sys.binary_double
AS 'float8_regr_intercept' LANGUAGE internal IMMUTABLE STRICT PARALLEL SAFE;

CREATE AGGREGATE sys.regr_intercept(sys.binary_double, sys.binary_double) (
  SFUNC = pg_catalog.float8_regr_accum,
  STYPE = pg_catalog.float8[],
  FINALFUNC = sys.binary_double_regr_intercept,
  COMBINEFUNC = pg_catalog.float8_regr_combine,
  INITCOND = '{0,0,0,0,0,0,0,0}',
  PARALLEL = SAFE
);

CREATE FUNCTION sys.binary_double_regr_r2(pg_catalog.float8[]) RETURNS sys.binary_double
AS 'float8_regr_r2' LANGUAGE internal IMMUTABLE STRICT PARALLEL SAFE;

CREATE AGGREGATE sys.regr_r2(sys.binary_double, sys.binary_double) (
  SFUNC = pg_catalog.float8_regr_accum,
  STYPE = pg_catalog.float8[],
  FINALFUNC = sys.binary_double_regr_r2,
  COMBINEFUNC = pg_catalog.float8_regr_combine,
  INITCOND = '{0,0,0,0,0,0,0,0}',
  PARALLEL = SAFE
);

CREATE FUNCTION sys.binary_float_percentile_cont(internal, sys.number)
RETURNS sys.binary_float
AS 'MODULE_PATHNAME', 'ora_binary_float_percentile_cont'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE AGGREGATE sys.percentile_cont(sys.number ORDER BY sys.binary_float) (
  SFUNC = pg_catalog.ordered_set_transition,
  STYPE = internal,
  FINALFUNC = sys.binary_float_percentile_cont,
  FINALFUNC_MODIFY = SHAREABLE,
  PARALLEL = SAFE
);

CREATE FUNCTION sys.binary_float_percentile_disc(internal, sys.number)
RETURNS sys.binary_float
AS 'MODULE_PATHNAME', 'ora_number_percentile_disc'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE AGGREGATE sys.percentile_disc(sys.number ORDER BY sys.binary_float) (
  SFUNC = pg_catalog.ordered_set_transition,
  STYPE = internal,
  FINALFUNC = sys.binary_float_percentile_disc,
  FINALFUNC_MODIFY = SHAREABLE,
  PARALLEL = SAFE
);

CREATE FUNCTION sys.binary_double_percentile_cont(internal, sys.number)
RETURNS sys.binary_double
AS 'MODULE_PATHNAME', 'ora_binary_double_percentile_cont'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE AGGREGATE sys.percentile_cont(sys.number ORDER BY sys.binary_double) (
  SFUNC = pg_catalog.ordered_set_transition,
  STYPE = internal,
  FINALFUNC = sys.binary_double_percentile_cont,
  FINALFUNC_MODIFY = SHAREABLE,
  PARALLEL = SAFE
);

CREATE FUNCTION sys.binary_double_percentile_disc(internal, sys.number)
RETURNS sys.binary_double
AS 'MODULE_PATHNAME', 'ora_number_percentile_disc'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE AGGREGATE sys.percentile_disc(sys.number ORDER BY sys.binary_double) (
  SFUNC = pg_catalog.ordered_set_transition,
  STYPE = internal,
  FINALFUNC = sys.binary_double_percentile_disc,
  FINALFUNC_MODIFY = SHAREABLE,
  PARALLEL = SAFE
);

CREATE FUNCTION sys.ratio_to_report(sys.binary_float) RETURNS sys.binary_float
AS 'MODULE_PATHNAME', 'ora_ratio_to_report_float4'
LANGUAGE C WINDOW IMMUTABLE PARALLEL SAFE;

CREATE FUNCTION sys.ratio_to_report(sys.binary_double) RETURNS sys.binary_double
AS 'MODULE_PATHNAME', 'ora_ratio_to_report_float8'
LANGUAGE C WINDOW IMMUTABLE PARALLEL SAFE;
