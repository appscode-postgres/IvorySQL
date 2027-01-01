/***************************************************************
 *
 * The methods of XMLTYPE
 *
 * The parser turns x.GETCLOBVAL() into sys.xmltype_getclobval(x), and
 * XMLTYPE('...') into sys.xmltype_createxml('...').
 *
 * contrib/ivorysql_ora/src/xml_functions/xml_functions--1.1--1.2.sql
 *
 ***************************************************************/

/* XMLELEMENT and its relatives return XMLTYPE in Oracle, and take it, too. */
CREATE CAST (pg_catalog.xml AS sys.xmltype) WITHOUT FUNCTION AS IMPLICIT;
CREATE CAST (sys.xmltype AS pg_catalog.xml) WITHOUT FUNCTION AS IMPLICIT;

CREATE FUNCTION sys.xmltype_createxml(pg_catalog.text) RETURNS sys.xmltype
AS 'MODULE_PATHNAME', 'ivy_xmltype_createxml'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.xmltype_createxml(sys.blob, sys.number) RETURNS sys.xmltype
AS $$ SELECT sys.xmltype_createxml((sys._ora_lob_convert($1::pg_catalog.bytea, 18446744073709551615, 1, $2)).data::pg_catalog.text) $$
LANGUAGE SQL STABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.xmltype_getclobval(sys.xmltype) RETURNS sys.clob
AS 'MODULE_PATHNAME', 'ivy_xmltype_getstringval'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.xmltype_getstringval(sys.xmltype) RETURNS sys.oravarcharbyte
AS 'MODULE_PATHNAME', 'ivy_xmltype_getstringval'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.xmltype_getblobval(sys.xmltype, sys.number) RETURNS sys.blob
AS $$ SELECT (sys._ora_lob_convert(sys.xmltype_getclobval($1)::pg_catalog.text, 18446744073709551615, 1, $2)).data::sys.blob $$
LANGUAGE SQL STABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.xmltype_getnumberval(sys.xmltype) RETURNS sys.number
AS 'MODULE_PATHNAME', 'ivy_xmltype_getnumberval'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.xmltype_existsnode(sys.xmltype, pg_catalog.text) RETURNS sys.number
AS $$ SELECT COALESCE(sys.existsnode($1, $2), 0)::sys.number $$
LANGUAGE SQL IMMUTABLE PARALLEL SAFE;

CREATE FUNCTION sys.xmltype_existsnode(sys.xmltype, pg_catalog.text, pg_catalog.text) RETURNS sys.number
AS $$ SELECT COALESCE(sys.existsnode($1, $2, $3), 0)::sys.number $$
LANGUAGE SQL IMMUTABLE PARALLEL SAFE;

CREATE FUNCTION sys.xmltype_extract(sys.xmltype, pg_catalog.text) RETURNS sys.xmltype
AS 'MODULE_PATHNAME', 'ivy_extract'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE FUNCTION sys.xmltype_extract(sys.xmltype, pg_catalog.text, pg_catalog.text) RETURNS sys.xmltype
AS 'MODULE_PATHNAME', 'ivy_extract2'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE FUNCTION sys._ora_xml_isfragment(sys.xmltype) RETURNS pg_catalog.int4
AS 'MODULE_PATHNAME', 'ivy_xmltype_isfragment'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.xmltype_isfragment(sys.xmltype) RETURNS sys.number
AS $$ SELECT sys._ora_xml_isfragment($1)::sys.number $$
LANGUAGE SQL IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION sys.xmltype_getrootelement(sys.xmltype) RETURNS sys.oravarcharbyte
AS 'MODULE_PATHNAME', 'ivy_xmltype_getrootelement'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;
