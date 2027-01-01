--
-- Methods of XMLTYPE, and the constructor
--
SET ivorysql.identifier_case_switch = normal;
CREATE TABLE xml_methods (id int, x xmltype);
INSERT INTO xml_methods VALUES (1, XMLTYPE('<a><b k="v">7</b><b>8</b></a>'));
INSERT INTO xml_methods VALUES (2, NULL);

-- of a column, and of an expression
SELECT t.x.getClobVal() AS c, x.getStringVal() AS s FROM xml_methods t ORDER BY id;
SELECT t.x.extract('/a/b[1]/text()').getNumberVal() + 1 AS n FROM xml_methods t WHERE id = 1;
SELECT (x).getClobVal() AS c, (SELECT x FROM xml_methods WHERE id = 1).getClobVal() AS s
	FROM xml_methods WHERE id = 1;
SELECT id FROM xml_methods t WHERE t.x.existsNode('/a/b[text()="7"]') = 1;
SELECT XMLTYPE('<a/>').getClobVal() AS a, SYS.XMLTYPE('<b/>').getStringVal() AS b,
	XMLTYPE.createXML('<c/>').getStringVal() AS c, SYS.XMLTYPE.createXML('<d/>').getStringVal() AS d
	FROM dual;
SELECT XMLTYPE('<a><b>1</b></a>').extract('/a').extract('/a/b').getStringVal() AS s FROM dual;
SELECT XMLTYPE('<a/>').getClobVal() AS c, XMLTYPE('<a/>').getStringVal() AS s,
	XMLTYPE('<a/>').existsNode('/a') AS e, XMLTYPE('<a/>').extract('/a') AS x FROM dual \gdesc

-- of what the SQL/XML functions return
SELECT XMLELEMENT("a", 1).getStringVal() AS e, XMLFOREST(1 AS "a", 2 AS "b").getStringVal() AS f FROM dual;
SELECT RTRIM(XMLAGG(XMLELEMENT("e", v || ',') ORDER BY v).extract('//text()').getClobVal(), ',') AS list
	FROM (SELECT 'b' AS v FROM dual UNION ALL SELECT 'a&b' FROM dual UNION ALL SELECT 'c' FROM dual);

-- EXTRACT and EXISTSNODE: no node, and fragments
SELECT XMLTYPE('<a/>').extract('/b') IS NULL AS n1, EXTRACT(XMLTYPE('<a/>'), '/b') IS NULL AS n2,
	XMLTYPE('<a/>').extract('/b').getStringVal() IS NULL AS n3,
	XMLTYPE('<a/>').existsNode('/b') AS e, XMLTYPE('<a/>').existsNode(NULL) AS e2 FROM dual;
SELECT XMLTYPE('<a><b>1</b><b>2</b></a>').extract('/a/b').extract('/b[2]/text()').getStringVal() AS s,
	XMLTYPE('<a><b>1</b><b>2</b></a>').extract('/a/b').existsNode('/b') AS e FROM dual;
SELECT XMLTYPE('<a><b>1</b><b>2</b></a>').extract('/a/b').isFragment() AS f1,
	XMLTYPE('<a/>').isFragment() AS f0, XMLTYPE('<a/>').getRootElement() AS r,
	XMLTYPE('<a><b/><b/></a>').extract('/a/b').getRootElement() IS NULL AS r0 FROM dual;
SELECT XMLTYPE('<n:a xmlns:n="http://x/y">1</n:a>').extract('/n:a/text()', 'xmlns:n="http://x/y"').getStringVal() AS s,
	XMLTYPE('<n:a xmlns:n="http://x/y">1</n:a>').existsNode('/n:a', 'xmlns:n="http://x/y"') AS e FROM dual;
-- the text stays XML, unlike that of EXTRACTVALUE
SELECT XMLTYPE('<a>1 &lt; 2 &amp; 3</a>').extract('/a/text()').getStringVal() AS s,
	EXTRACTVALUE(XMLTYPE('<a>1 &lt; 2 &amp; 3</a>'), '/a') AS v FROM dual;
SELECT EXTRACT(YEAR FROM DATE '2026-03-05') AS y, EXTRACT(XMLTYPE('<a>1</a>'), '/a') AS x FROM dual;

-- GETNUMBERVAL always has a decimal point
ALTER SESSION SET nls_numeric_characters = ',.';
SELECT XMLTYPE('<a>1.5</a>').extract('/a/text()').getNumberVal() AS n FROM dual;
ALTER SESSION SET nls_numeric_characters = '.,';
SELECT XMLTYPE('<a>1.5</a>').getNumberVal() FROM dual;
SELECT XMLTYPE('<a>x</a>').extract('/a/text()').getNumberVal() FROM dual;

-- GETBLOBVAL, and a BLOB for the constructor
SELECT XMLTYPE('<a/>').getBlobVal(NLS_CHARSET_ID('AL32UTF8')) AS b,
	XMLTYPE(XMLTYPE('<a/>').getBlobVal(873), 873).getStringVal() AS c FROM dual;

-- the constructor checks the document
SELECT XMLTYPE('<a>') FROM dual;
SELECT XMLTYPE.createXML('<a/><b/>') FROM dual;
SELECT XMLTYPE('') IS NULL AS n, XMLTYPE(TO_CLOB('<a/>')) AS c FROM dual;
SELECT XMLTYPE('<!DOCTYPE a [<!ENTITY x SYSTEM "file:///dev/null">]><a>1&x;</a>').extract('/a/text()').getStringVal() AS s FROM dual;
SELECT XMLISVALID(XMLTYPE('<a/>')) AS v, XMLISVALID(x) AS x,
	XMLISVALID(CAST('<a>' AS XMLTYPE)) AS n FROM xml_methods WHERE id = 1;

-- methods that don't exist
SELECT XMLTYPE('<a/>').transform(XMLTYPE('<a/>')) FROM dual;
SELECT t.x.nothing() FROM xml_methods t;
SELECT XMLTYPE('<a/>').getClobVal(1) FROM dual;
SELECT (1 + 1).getClobVal() FROM dual;
SELECT UPPER('a').foo('b') FROM dual;
SELECT (x)('a') FROM xml_methods;

-- XML and XMLTYPE
INSERT INTO xml_methods VALUES (3, XMLELEMENT("c", XMLELEMENT("d", 5)));
SELECT XMLELEMENT("w", x, XMLELEMENT("e")) AS w, XMLFOREST(x AS "f") AS f, XMLCONCAT(x, x) AS c
	FROM xml_methods WHERE id = 3;
SELECT XMLAGG(x ORDER BY id) AS a FROM xml_methods;
SELECT XMLSERIALIZE(CONTENT x AS CLOB) AS s, x IS DOCUMENT AS d FROM xml_methods WHERE id = 3;

-- the names of elements have the case that they have in Oracle
SET ivorysql.identifier_case_switch = interchange;
SELECT XMLELEMENT("a", XMLATTRIBUTES(1 AS "b", 2 AS c)) AS a1, XMLELEMENT(e, 1) AS a2,
	XMLELEMENT("Mix", 1) AS a3, XMLFOREST(1 AS "f", id) AS a4, XMLPI(NAME "php", 'x') AS a5
	FROM xml_methods WHERE id = 1;
CREATE VIEW xml_methods_names AS
	SELECT XMLELEMENT("a", XMLATTRIBUTES(1 AS "b", 2 AS c)) AS a1, XMLELEMENT(e, 1) AS a2,
	XMLFOREST(1 AS "f", id) AS a4 FROM xml_methods WHERE id = 1;
SELECT pg_get_viewdef('xml_methods_names');
SET ivorysql.identifier_case_switch = normal;
SELECT pg_get_viewdef('xml_methods_names');
SELECT * FROM xml_methods_names;

-- in a view
CREATE VIEW xml_methods_view AS
	SELECT t.x.getClobVal() AS c, t.x.extract('/a/b').getStringVal() AS s, EXTRACT(t.x, '/a/b[2]') AS e,
	XMLTYPE('<q/>').getRootElement() AS r FROM xml_methods t;
SELECT pg_get_viewdef('xml_methods_view');
SELECT * FROM xml_methods_view WHERE r = 'q';

-- in PL/iSQL
DECLARE
	TYPE tt IS TABLE OF XMLTYPE;
	t tt := tt(XMLTYPE('<a>1</a>'), XMLTYPE('<b>1</b>'));
	v XMLTYPE := XMLTYPE('<a><b>5</b></a>');
	c CLOB;
	n NUMBER;
BEGIN
	c := v.getClobVal();
	n := v.extract('/a/b/text()').getNumberVal() + 1;
	RAISE INFO '% %', c, n;
	IF XMLTYPE('<a/>').existsNode('/a') = 1 THEN
		RAISE INFO '% % %', t(2).getStringVal(), t(1).extract('/a/text()').getNumberVal(), t.COUNT();
	END IF;
	SELECT x.getClobVal() INTO c FROM xml_methods WHERE id = 3;
	RAISE INFO '% %', c, v.getRootElement();
	v := XMLTYPE('<a>');
EXCEPTION
	WHEN OTHERS THEN
		RAISE INFO '% %', SQLCODE, SQLERRM;
END;
/

-- not with the syntax of PostgreSQL
SET ivorysql.compatible_mode = pg;
SELECT '<a>'::sys.xmltype;
SELECT xmlelement(name "A", 1);
SET ivorysql.compatible_mode = oracle;

DROP VIEW xml_methods_view;
DROP VIEW xml_methods_names;
DROP TABLE xml_methods;
RESET ivorysql.identifier_case_switch;
