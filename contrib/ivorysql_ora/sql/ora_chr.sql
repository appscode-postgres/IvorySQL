--
-- CHR, NCHR, ASCII, UNISTR and ASCIISTR
--
-- The number of a character is its bytes in the encoding of the database
--
SELECT CHR(65) AS a, CHR(65.7) AS cut, CHR('65') AS str, CHR(NULL) IS NULL AS null, CHR(50089) AS e_acute, CHR(14844588) AS euro, CHR(4036991104) AS emoji FROM dual;
SELECT LENGTH(CHR(50089)) AS len, LENGTHB(CHR(50089)) AS lenb, RAWTOHEX(UTL_RAW.CAST_TO_RAW(CHR(321))) AS two FROM dual;
SELECT ASCII('A') AS a, ASCII('é') AS e_acute, ASCII('€uro') AS euro, ASCII('😀') AS emoji, ASCII('') IS NULL AS null, ASCII(321) AS num FROM dual;
-- these bytes are no character
SELECT CHR(233) FROM dual;
SELECT CHR(8364) FROM dual;
SELECT CHR(50000) FROM dual;
SELECT CHR(4294967295) FROM dual;
SELECT CHR(0) FROM dual;
SELECT CHR(256) FROM dual;
-- and these no number of a character
SELECT CHR(-1) FROM dual;
SELECT CHR(4294967296) FROM dual;
SELECT CHR(0d/0) FROM dual;

-- NCHR has the code in UTF-16
SELECT NCHR(65) AS a, NCHR(233) AS e_acute, NCHR(8364) AS euro, CHR(233 USING NCHAR_CS) AS chr_using, NCHR(65601) AS modulo, NCHR(NULL) IS NULL AS null FROM dual;
SELECT NCHR(55357) FROM dual;
SELECT NCHR(65536) FROM dual;
SELECT NCHR(-1) FROM dual;
SELECT CHR(65 USING CHAR_CS) FROM dual;

SELECT UNISTR('\00e9\20AC') AS a, UNISTR('a\\b') AS b, UNISTR('\D83D\DE00') AS pair, UNISTR('é') AS c, UNISTR(NULL) IS NULL AS null FROM dual;
SELECT UNISTR('\D83D') FROM dual;
SELECT UNISTR('\00g1') FROM dual;
SELECT UNISTR('\12') FROM dual;
SELECT ASCIISTR('aé€') AS a, ASCIISTR('😀') AS pair, ASCIISTR('a\b') AS b, ASCIISTR(NULL) IS NULL AS null, UNISTR(ASCIISTR('a\é😀')) AS back FROM dual;

-- Columns, parameters and views
CREATE TABLE ct (id integer, v varchar2(10), c char(5), l clob, n number);
INSERT INTO ct VALUES (1, 'é', '€', 'é', 50089), (2, 'Az', 'B', 'C', 66);
CREATE VIEW ct_v AS SELECT id, ASCII(v) AS v, ASCII(c) AS c, ASCII(l) AS l, CHR(n) AS chr, CHR(id + 64) AS chr_int,
  CHR(n USING NCHAR_CS) AS chr_using FROM ct;
\d+ ct_v
SELECT * FROM ct_v ORDER BY id;
SELECT CHR($1) AS a, ASCII($2) AS b \bind 50089 é \g
-- there and back
SELECT COUNT(*) AS n FROM (SELECT NCHR(LEVEL + 31) AS c FROM dual CONNECT BY LEVEL <= 2000) WHERE CHR(ASCII(c)) <> c;
DECLARE
  c varchar2(10) := CHR(50089) || CHR(10);
BEGIN
  RAISE NOTICE '% % %', LENGTH(c), ASCII(c), ASCII(SUBSTR(c, 2));
  c := CHR(128);
EXCEPTION WHEN OTHERS THEN
  RAISE NOTICE '% %', SQLCODE, SQLERRM;
END;
/

-- PostgreSQL mode has the code in Unicode
SET ivorysql.compatible_mode TO pg;
SELECT chr(233), ascii('é'), chr(8364), ascii('€');
RESET ivorysql.compatible_mode;

DROP VIEW ct_v;
DROP TABLE ct;
