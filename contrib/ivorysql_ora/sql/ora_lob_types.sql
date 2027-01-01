--
-- The types of expressions with LOBs, and how clients see them
--
SET ivorysql.report_domain_types = on;
CREATE TABLE lob_types (c clob, n nclob, b blob, v varchar2(20), t text, r raw(10), l long);
INSERT INTO lob_types VALUES ('abc', 'def', HEXTORAW('01'), 'ghi', 'jkl', HEXTORAW('02'), 'mno');

-- columns
SELECT * FROM lob_types \gdesc

-- these keep the type of the string
SELECT SUBSTR(c, 1, 2) AS substr, REPLACE(c, 'a', 'b') AS replace, UPPER(c) AS upper,
	LOWER(n) AS lower, TRIM(c) AS trim, TRIM(BOTH 'a' FROM c) AS trim2, LTRIM(c) AS ltrim,
	RTRIM(c, 'c') AS rtrim, LPAD(c, 5) AS lpad, RPAD(n, 5, 'x') AS rpad,
	REGEXP_REPLACE(c, 'a', 'b') AS regexp_replace, REGEXP_SUBSTR(c, 'a') AS regexp_substr,
	NLS_UPPER(c) AS nls_upper, NLS_LOWER(c) AS nls_lower FROM lob_types \gdesc
-- and with other strings they don't return a LOB
SELECT SUBSTR(v, 1, 2) AS substr, SUBSTR(t, 1, 2) AS substr2, REPLACE(v, 'a', c) AS replace,
	UPPER(v) AS upper, LPAD('x', 5, c) AS lpad, REGEXP_REPLACE(v, 'a', 'b') AS regexp_replace,
	INITCAP(c) AS initcap, TRANSLATE(c, 'a', 'b') AS translate, TO_CHAR(c) AS to_char,
	LISTAGG(c, ',') AS listagg FROM lob_types GROUP BY c, v, t \gdesc

-- concatenation
SELECT c || 'x' AS a, 'x' || c AS b, c || n AS c, n || 'x' AS d, c || NULL AS e, c || 1 AS f,
	v || 'x' AS g, 'a' || v || c || 'b' AS h, CONCAT(c, 'x') AS i, CONCAT('x', c) AS j,
	CONCAT(v, v) AS k FROM lob_types \gdesc
SELECT c || 'x' AS a, 'x' || c AS b, c || n AS c, c || NULL AS e, c || 1 AS f,
	'a' || v || c || 'b' AS h, CONCAT('x', c) AS j FROM lob_types;

-- functions that make LOBs, and expressions
SELECT TO_CLOB('x') AS a, TO_NCLOB('x') AS b, TO_BLOB(r) AS c, EMPTY_CLOB() AS d, EMPTY_BLOB() AS e,
	TO_LOB(l) AS f, NVL(c, 'x') AS g, COALESCE(c, c) AS h, CASE WHEN v = 'x' THEN c END AS i,
	DECODE(v, 'x', c) AS j, MAX(r) OVER () AS k, (SELECT c || 'x' FROM dual) AS l
FROM lob_types \gdesc
SELECT TO_CLOB('x') AS x FROM dual UNION ALL SELECT c || 'x' FROM lob_types \gdesc

-- cursors and parameters
BEGIN;
DECLARE cur CURSOR FOR SELECT c || 'x' AS x, r FROM lob_types;
FETCH cur \gdesc
FETCH cur;
COMMIT;
SELECT UPPER(c) AS x FROM lob_types WHERE v = $1 \bind 'ghi' \gdesc

-- without the setting
SET ivorysql.report_domain_types = off;
SELECT c, TO_CLOB('x') AS x, b, r FROM lob_types \gdesc
ALTER SYSTEM SET ivorysql.report_domain_types = on;
ALTER USER current_user SET ivorysql.report_domain_types = on;

-- new tables and views have the type
CREATE TABLE lob_types_copy AS SELECT SUBSTR(c, 1, 2) AS a, c || 'x' AS b, TO_LOB(l) AS d FROM lob_types;
\d lob_types_copy
CREATE VIEW lob_types_view AS SELECT UPPER(c) AS a, c || v || 1 AS b, TRIM(c) AS d FROM lob_types;
\d+ lob_types_view
SELECT * FROM lob_types_view;

-- an index that was made before, without the cast, is still used
SET ivorysql.compatible_mode = pg;
CREATE INDEX lob_types_old ON lob_types (upper(c));
SET ivorysql.compatible_mode = oracle;
CREATE INDEX lob_types_new ON lob_types (LOWER(c));
SET enable_seqscan = off;
EXPLAIN (COSTS OFF) SELECT v FROM lob_types WHERE UPPER(c) = 'ABC';
EXPLAIN (COSTS OFF) SELECT v FROM lob_types WHERE LOWER(c) = 'abc';
SELECT v FROM lob_types WHERE UPPER(c) = 'ABC';
RESET enable_seqscan;

-- JSON and XML
SELECT JSON_OBJECT('a' VALUE 1 RETURNING CLOB) AS a, JSON_ARRAY(1 RETURNING BLOB) AS b,
	JSON_SERIALIZE('{"a":1}' RETURNING BLOB) AS c, JSON_QUERY('{"a":1}', '$' RETURNING CLOB) AS d;
SELECT UTL_RAW.CAST_TO_VARCHAR2(JSON_SERIALIZE('{"a":"\\x41\n"}' RETURNING BLOB)) AS a,
	UTL_RAW.CAST_TO_VARCHAR2(JSON_QUERY('{"a":"\\x41\n"}', '$' RETURNING BLOB)) AS b,
	UTL_RAW.CAST_TO_VARCHAR2(JSON_QUERY('"\\x41"', '$' RETURNING BLOB)) AS c,
	JSON_QUERY('{"a":1}', '$.b' RETURNING BLOB) IS NULL AS d;
CREATE VIEW lob_types_xml AS
SELECT XMLSERIALIZE(CONTENT XMLTYPE('<a>x</a>')) AS a, XMLSERIALIZE(CONTENT XMLTYPE('<a>x</a>') AS BLOB) AS b,
	XMLSERIALIZE(DOCUMENT XMLTYPE('<a>x</a>') AS VARCHAR2(20)) AS c;
\d+ lob_types_xml
SELECT * FROM lob_types_xml;
SELECT XMLSERIALIZE(CONTENT XMLTYPE(NULL) AS BLOB) IS NULL AS a;

-- as in a dump, the definitions of the views can be read again in each mode
SET search_path = '';
SELECT pg_get_viewdef('public.lob_types_view'::regclass) AS d1, pg_get_viewdef('public.lob_types_xml'::regclass) AS d2 \gset
CREATE OR REPLACE VIEW public.lob_types_view AS :d1
CREATE OR REPLACE VIEW public.lob_types_xml AS :d2
SET ivorysql.compatible_mode = pg;
SELECT pg_get_viewdef('public.lob_types_view'::regclass) AS d1, pg_get_viewdef('public.lob_types_xml'::regclass) AS d2 \gset
CREATE OR REPLACE VIEW public.lob_types_view AS :d1
CREATE OR REPLACE VIEW public.lob_types_xml AS :d2
SELECT * FROM public.lob_types_view, public.lob_types_xml;
SET ivorysql.compatible_mode = oracle;
RESET search_path;

-- PL/iSQL
DECLARE
	v clob := 'a';
	s varchar2(10);
BEGIN
	FOR i IN 1 .. 3 LOOP
		v := v || i;
	END LOOP;
	s := SUBSTR(v, 2, 2);
	v := UPPER(v) || 'b';
	RAISE NOTICE '% % %', v, s, DBMS_LOB.GETLENGTH(v || v);
END;
/

DROP VIEW lob_types_view, lob_types_xml;
DROP TABLE lob_types, lob_types_copy;
