--
-- The XML functions parse all their arguments in the same way, and change
-- documents with any kind of node
--
SET ivorysql.identifier_case_switch = normal;

-- a document can have a declaration, a DOCTYPE and comments
CREATE PROCEDURE regress_xml_new_node(doc varchar2) AS
  PROCEDURE show(name varchar2, query varchar2) IS
    res varchar2(4000);
  BEGIN
    EXECUTE IMMEDIATE 'SELECT ' || query || ' FROM dual' INTO res USING doc;
    RAISE INFO '%: %', name, REPLACE(res, CHR(10));
  EXCEPTION
    WHEN OTHERS THEN RAISE INFO '%: %', name, SQLERRM;
  END;
BEGIN
  show('existsnode', 'existsnode(xmltype(:1), ''/b'')');
  show('extractvalue', 'extractvalue(xmltype(:1), ''/b'')');
  show('deletexml', 'deletexml(xmltype(:1), ''/b/i'')');
  show('appendchildxml', 'appendchildxml(xmltype(''<r><a/><a/></r>''), ''/r/a'', xmltype(:1))');
  show('insertxmlbefore', 'insertxmlbefore(xmltype(''<r><a/><a/></r>''), ''/r/a'', xmltype(:1))');
  show('insertxmlafter', 'insertxmlafter(xmltype(''<r><a/><a/></r>''), ''/r/a'', xmltype(:1))');
  show('insertchildxml', 'insertchildxml(xmltype(''<r><a/><a/></r>''), ''/r/a'', ''b'', xmltype(:1))');
  show('insertchildxml with namespace', 'insertchildxml(xmltype(''<r><a/><a/></r>''), ''/r/a'', ''b'', xmltype(:1), ''xmlns:x="u"'')');
  show('insertchildxmlbefore', 'insertchildxmlbefore(xmltype(''<r><a/><a/></r>''), ''/r'', ''a'', xmltype(:1))');
  show('insertchildxmlafter', 'insertchildxmlafter(xmltype(''<r><a/><a/></r>''), ''/r'', ''a'', xmltype(:1))');
  show('updatexml', 'updatexml(xmltype(''<r><a>1</a><a/></r>''), ''/r/a'', xmltype(:1), ''//b'', ''<c/>'')');
  show('updatexml of a text', 'updatexml(xmltype(''<r><a>1</a><a/></r>''), ''/r/a/text()'', xmltype(:1))');
  show('xmlisvalid', 'xmlisvalid(xmltype(:1))');
END;
/
CALL regress_xml_new_node('<?xml version="1.0" encoding="ISO-8859-1"?><!DOCTYPE b><!--c--><b x="1">t</b>');
-- a value has the encoding of the database, whatever the declaration says
SELECT appendchildxml(xmltype('<?xml version="1.0" encoding="ISO-8859-1"?><ä>größer</ä>'), '/ä', xmltype('<?xml version="1.0" encoding="UTF-16"?><b ö="é">€</b>')) AS a,
  extractvalue(xmltype('<?xml version="1.0" encoding="WINDOWS-1252"?><a>Žluťoučký</a>'), '/a') AS b,
  updatexml('<a>x</a>', '/a/text()', 'größer') AS c FROM dual;
-- its own entities are replaced by their text
CALL regress_xml_new_node('<!DOCTYPE b [<!ENTITY e "<i>v</i>w">]><b>&e;</b>');
-- references to external entities are not resolved
SELECT extractvalue(xmltype('<!DOCTYPE b [<!ENTITY e SYSTEM "missing.xml">]><b>[&e;]</b>'), '/b') AS v FROM dual;
CALL regress_xml_new_node('<!DOCTYPE b SYSTEM "missing.dtd"><b>t</b>');
-- the other document would not know this one
SELECT appendchildxml(xmltype('<a/>'), '/a', xmltype('<!DOCTYPE b SYSTEM "missing.dtd"><b>&e;</b>')) FROM dual;
SELECT updatexml(xmltype('<a/>'), '/a', xmltype('<!DOCTYPE b SYSTEM "missing.dtd"><b>&e;</b>')) FROM dual;
-- entities that grow too much, or contain themselves
SELECT xmlisvalid(xmltype('<!DOCTYPE b [<!ENTITY e "&f;"><!ENTITY f "&e;">]><b>&e;</b>')) AS valid FROM dual;
DECLARE
  s varchar2(4000) := '<!DOCTYPE b [<!ENTITY e0 "' || RPAD('x', 100, 'x') || '">';
BEGIN
  FOR i IN 1 .. 8 LOOP
    s := s || '<!ENTITY e' || i || ' "' || REPLACE(RPAD('e', 10, 'e'), 'e', '&e' || (i - 1) || ';') || '">';
  END LOOP;
  RAISE INFO 'valid: %', xmlisvalid(xmltype(s || ']><b>&e8;</b>'));
END;
/
-- no document
CALL regress_xml_new_node('<b/><b/>');
CALL regress_xml_new_node('abc');
DROP PROCEDURE regress_xml_new_node(varchar2);

-- all kinds of nodes, also some that contain others of the result
CREATE PROCEDURE regress_xml_nodes(path varchar2) AS
  doc varchar2(200) := '<!--0--><r xmlns:n="u" id="1" k="2"><a at="x">one<b>1</b><!--c-->two<a><b>3</b></a></a><n:z n:q="5"/></r>';
  PROCEDURE show(name varchar2, query varchar2) IS
    res varchar2(4000);
  BEGIN
    EXECUTE IMMEDIATE 'SELECT ' || query || ' FROM dual' INTO res USING doc, path;
    RAISE INFO '% %: %', path, name, REPLACE(res, CHR(10));
  EXCEPTION
    WHEN OTHERS THEN RAISE INFO '% %: %', path, name, SQLERRM;
  END;
BEGIN
  show('existsnode', 'existsnode(xmltype(:1), :2)');
  show('extractvalue', 'extractvalue(xmltype(:1), :2)');
  show('deletexml', 'deletexml(xmltype(:1), :2)');
  show('appendchildxml', 'appendchildxml(xmltype(:1), :2, xmltype(''<new/>''))');
  show('insertxmlbefore', 'insertxmlbefore(xmltype(:1), :2, xmltype(''<new/>''))');
  show('insertxmlafter', 'insertxmlafter(xmltype(:1), :2, xmltype(''<new/>''))');
  show('insertchildxml', 'insertchildxml(xmltype(:1), :2, ''new'', xmltype(''<new/>''))');
  show('updatexml with XML', 'updatexml(xmltype(:1), :2, ''<new/>'')');
  show('updatexml with text', 'updatexml(xmltype(:1), :2, ''x<"&'')');
  show('updatexml with null', 'updatexml(xmltype(:1), :2, NULL)');
END;
/
CALL regress_xml_nodes('/');
CALL regress_xml_nodes('/r');
CALL regress_xml_nodes('/r/@id');
CALL regress_xml_nodes('//a');
CALL regress_xml_nodes('//node()');
CALL regress_xml_nodes('//a/text()');
CALL regress_xml_nodes('//comment()');
CALL regress_xml_nodes('/r/namespace::n');
CALL regress_xml_nodes('/r/none');
CALL regress_xml_nodes('count(//a)');
DROP PROCEDURE regress_xml_nodes(varchar2);

-- lists of namespaces
SELECT extractvalue(xmltype('<p:a xmlns:p="u">1</p:a>'), '/q:a', ' xmlns:z="v"  xmlns:q="u" ') AS v FROM dual;
SELECT existsnode(xmltype('<a/>'), '/a', 'xmlns:') FROM dual;
SELECT existsnode(xmltype('<a/>'), '/a', 'xmlns:a=') FROM dual;
SELECT existsnode(xmltype('<a/>'), '/a', 'xmlns:a="u') FROM dual;
SELECT existsnode(xmltype('<a/>'), '/a', 'xmlns:a="u"b') FROM dual;

-- short and long values from a table, and nulls after other values
CREATE TABLE regress_xml (id int, x xmltype, y clob, p varchar2(20));
INSERT INTO regress_xml VALUES (1, '<a/>', '<b/>', '/a');
INSERT INTO regress_xml VALUES (2, '<a><b>2</b></a>', '<c>' || RPAD('x', 3000, 'x') || '</c>', '/a/b');
INSERT INTO regress_xml VALUES (3, NULL, '<b/>', '/a');
INSERT INTO regress_xml VALUES (4, '<a><b/>x<b/></a>', NULL, '/a');
INSERT INTO regress_xml VALUES (5, '<a>', NULL, NULL);
SELECT id, xmlisvalid(x) AS v, existsnode(x, p) AS e, LENGTH(appendchildxml(x, p, xmltype(y))::text) AS a,
  LENGTH(insertchildxmlafter(x, '/a', 'b', xmltype(y))::text) AS i, LENGTH(updatexml(x, p, y)::text) AS u
  FROM regress_xml WHERE id < 5 ORDER BY id;
SELECT updatexml(xmltype('<a>1</a>'), '/a', '<b/>', NULL) AS a, updatexml(NULL, '/a', '<b/>') IS NULL AS b FROM dual;
SELECT updatexml(xmltype('<a>1</a>'), NULL, '<b/>') FROM dual;

-- the same in a session of PostgreSQL, whatever types it has
CREATE VIEW regress_xml_view AS SELECT id, updatexml(x, '/a', '<b/>') AS u FROM regress_xml WHERE id < 4;
SELECT * FROM regress_xml_view ORDER BY id;
SET ivorysql.compatible_mode = pg;
CREATE SCHEMA regress_xml_schema;
CREATE DOMAIN regress_xml_schema.xmltype AS bigint;
SET search_path = regress_xml_schema, public;
SELECT id, u, pg_typeof(u) FROM regress_xml_view ORDER BY id;
RESET search_path;
SET ivorysql.compatible_mode = oracle;
DROP VIEW regress_xml_view;
DROP TABLE regress_xml;
DROP DOMAIN regress_xml_schema.xmltype;
DROP SCHEMA regress_xml_schema;
-- UPDATEXML with null, and with a text
SELECT updatexml(xmltype('<r x="1"><a k="1" l="2">t<b>1</b>u</a></r>'), '/r/a', NULL) AS element,
  updatexml(xmltype('<r><n:a xmlns:n="u" k="1" n:l="2"><n:b/></n:a></r>'), '/r/n:a', NULL, 'xmlns:n="u"') AS namespace,
  updatexml(xmltype('<r><a k="1">t</a></r>'), '/r/a/text()', NULL) AS text,
  updatexml(xmltype('<r><a k="1">t</a></r>'), '/r/a/@k', NULL) AS attribute FROM dual;
SELECT updatexml(xmltype('<r><a k="1"/>x<a>y</a></r>'), '/r/a', 'p<&') AS element,
  updatexml(xmltype('<r><a k="1">t</a></r>'), '/r/a/@k', 'x<"&') AS attribute FROM dual;
SELECT updatexml(xmltype('<r/>'), '/r', 'text') FROM dual;
-- INSERTCHILDXML needs the name with its prefix, and cannot insert attributes
SELECT insertchildxml(xmltype('<r/>'), '/r', 'n:b', xmltype('<n:b xmlns:n="u"/>')) FROM dual;
SELECT insertchildxml(xmltype('<r/>'), '/r', 'b', xmltype('<n:b xmlns:n="u"/>')) FROM dual;
SELECT insertchildxml(xmltype('<r/>'), '/r', '@k', '1') FROM dual;
