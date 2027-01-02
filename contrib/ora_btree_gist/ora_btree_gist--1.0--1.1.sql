/* contrib/ora_btree_gist/ora_btree_gist--1.0--1.1.sql */

-- complain if script is sourced in psql, rather than via ALTER EXTENSION
\echo Use "ALTER EXTENSION ora_btree_gist UPDATE TO '1.1'" to load this file. \quit

/*
 * The values of TIMESTAMP WITH TIME ZONE have a time zone, which isn't in the
 * keys of the index.  So they need a function of their own that makes the keys,
 * and can't be read from the index.
 */
CREATE FUNCTION sys.gbt_oratimestamptz_compress(internal)
RETURNS internal
AS 'MODULE_PATHNAME'
LANGUAGE C IMMUTABLE STRICT;

ALTER OPERATOR FAMILY sys.gist_oratimestamptz_ops USING gist DROP
	FUNCTION	3 (sys.oratimestamptz, sys.oratimestamptz) ,
	FUNCTION	9 (sys.oratimestamptz, sys.oratimestamptz) ;

ALTER OPERATOR FAMILY sys.gist_oratimestamptz_ops USING gist ADD
	FUNCTION	3 (sys.oratimestamptz, sys.oratimestamptz) sys.gbt_oratimestamptz_compress (internal) ;
