--
-- Numbers and intervals as strings
--
SET ivorysql.compatible_mode = oracle;

CREATE TABLE numbers (id int, n number);
INSERT INTO numbers VALUES (1, 0), (2, 0.5), (3, -0.5), (4, 1.50), (5, 1e39),
	(6, 1e40), (7, -1e39), (8, 1e-39), (9, 1e-40), (10, 1.5e-38), (11, 1.5e-39),
	(12, 1/3), (13, -1/3), (14, 1/300000), (15, 1/3000000), (16, 2/3e50),
	(17, 1e125), (18, -1e-130), (19, 123456789012345678901234567890.123456789012),
	(20, 99999999999999999999999999999999999999.5),
	(21, 0.9999999999999999999999999999999999999999), (22, NULL);

-- SQL uses at most 40 characters
SELECT id, TO_CHAR(n) AS to_char, n || '' AS concat, LENGTH(n) AS length
FROM numbers ORDER BY id;
-- TM at most 64
SELECT id, TO_CHAR(n, 'TM') AS tm, TO_CHAR(n, 'TME') AS tme FROM numbers ORDER BY id;
-- The values as such are unchanged
SELECT id, n FROM numbers WHERE id IN (2, 3, 12) ORDER BY id;

-- PL/iSQL uses more characters for the same values
DECLARE
	v varchar2(200);
BEGIN
	FOR r IN (SELECT id, n FROM numbers WHERE id > 4 ORDER BY id) LOOP
		v := r.n;
		RAISE INFO '% % %', r.id, v, LENGTH(v);
		IF v <> TO_CHAR(r.n) OR v <> '' || r.n THEN
			RAISE INFO '% %', TO_CHAR(r.n), '' || r.n;
		END IF;
	END LOOP;
	-- but not in SQL statements
	SELECT TO_CHAR(n) INTO v FROM numbers WHERE id = 12;
	RAISE INFO '%', v;
END;
/
DECLARE
	a number := 0.5;
	b binary_double := 0.5;
	c pls_integer := -7;
	v varchar2(10);
	PROCEDURE show(p varchar2) IS
	BEGIN
		RAISE INFO '%', p;
	END;
	FUNCTION text_of(p number) RETURN varchar2 IS
	BEGIN
		RETURN p;
	END;
BEGIN
	show(a);
	show('a' || a || 'b' || -a || 'c' || c);
	show(text_of(.25));
	show(b);
	v := c;
	show(v);
	EXECUTE IMMEDIATE 'SELECT :1 || ''x'' FROM dual' INTO v USING a;
	show(v);
	v := 1/3;					-- error
END;
/

-- All the ways from a number to a string
SELECT 0.5 || 'x' AS a, 'x' || 0.5 AS b, 0.5 || 0.25 AS c, CONCAT(0.5, 0.25) AS d,
	CAST(0.5 AS varchar2(5)) || ']' AS e, CAST(0.5 AS char(5)) || ']' AS f,
	TO_NCHAR(0.5) AS g, TO_CLOB(0.5) AS h FROM dual;
SELECT NVL('a', 0.5) AS a, NVL(NULL, 0.5) || '' AS b, DECODE(1, 1, 'a', 0.5) AS c,
	DECODE(2, 1, 'a', 0.5) AS d, SUBSTR(0.25, 1, 2) AS e, LENGTH(0.25) AS f,
	INSTR(0.25, '.') AS g, REPLACE(0.25, '.', ',') AS h, UPPER(0.25) AS i,
	LPAD(0.25, 5, '*') AS j FROM dual;
SELECT LISTAGG(n, ';') WITHIN GROUP (ORDER BY id) AS list FROM numbers WHERE id < 5;
SELECT id FROM numbers WHERE n LIKE '.%' ORDER BY id;
SELECT id FROM numbers WHERE TO_CHAR(n) = '-.5' ORDER BY id;
-- A cast must have room for the number
SELECT CAST(0.125 AS varchar2(4)) AS a, CAST(1/3 AS varchar2(40)) AS b FROM dual;
SELECT CAST(0.125 AS varchar2(3)) FROM dual;
SELECT CAST(1/3 AS varchar2(10)) FROM dual;

-- Binary types have as many digits as they need, and an exponent
SELECT TO_CHAR(0.5::binary_double) AS a, TO_CHAR(0.1::binary_float) AS b,
	TO_CHAR(0::binary_double) AS c, 1e100::binary_double || '' AS d,
	-12.5::binary_double || '' AS e FROM dual;
SELECT TO_CHAR('Inf'::binary_double) AS a, TO_CHAR('-Inf'::binary_float) AS b,
	TO_CHAR('NaN'::binary_double) AS c FROM dual;

-- Formats
SELECT id, TO_CHAR(n, '9.99EEEE') AS a, TO_CHAR(n, 'FM9.9EEEE') AS b,
	TO_CHAR(n, 'S9.9EEEE') AS c, TO_CHAR(n, '9EEEE') AS d
FROM numbers WHERE id IN (1, 2, 3, 7, 9, 17, 18, 21) ORDER BY id;
SELECT id, TO_CHAR(n, '.99') AS a, TO_CHAR(n, 'S.99') AS b, TO_CHAR(n, 'FM.99') AS c,
	TO_CHAR(n, '$.99') AS d, TO_CHAR(n, 'FM990.99') AS e
FROM numbers WHERE id < 5 ORDER BY id;

-- Another decimal separator
ALTER SESSION SET NLS_NUMERIC_CHARACTERS = ',.';
SELECT TO_CHAR(0.5) AS a, -0.5 || '' AS b, TO_CHAR(0.5, 'TM') AS c, TO_CHAR(0.5, '9D9EEEE') AS d,
	TO_CHAR(0.5::binary_double) AS e, CAST(0.5 AS varchar2(5)) AS f FROM dual;
DECLARE
	v varchar2(10);
BEGIN
	v := 0.5;
	RAISE INFO '% %', v, -0.5 || '';
END;
/
ALTER SESSION SET NLS_NUMERIC_CHARACTERS = '.,';

-- Intervals are written with the precision of the expression
CREATE TABLE intervals (a interval day to second, b interval day(3) to second(2), c interval year to month);
INSERT INTO intervals VALUES (INTERVAL '1 02:03:04.5' DAY TO SECOND, INTERVAL '5' HOUR, INTERVAL '2-3' YEAR TO MONTH);
SELECT TO_CHAR(a) AS a, b || '' AS b, CAST(c AS varchar2(20)) AS c, TO_CHAR(a * 2) AS d FROM intervals;
SELECT TO_CHAR(INTERVAL '90' MINUTE) AS a, TO_CHAR(INTERVAL '123' YEAR(3)) AS b,
	TO_CHAR(NUMTODSINTERVAL(1.5, 'DAY')) AS c FROM dual;
DROP TABLE intervals;

-- Views keep what they do on the other port, and indexes are used
CREATE VIEW number_view AS SELECT id, n || 'x' AS a, TO_CHAR(n) AS b, CAST(n AS varchar2(40)) AS c FROM numbers;
SELECT pg_get_viewdef('number_view'::regclass);
SET ivorysql.compatible_mode = pg;
SELECT * FROM number_view WHERE id = 2;
-- PostgreSQL mode writes numbers as before
SELECT 0.5::pg_catalog.numeric || 'x' AS a, 0.5::pg_catalog.numeric::pg_catalog.text AS b,
	0.5::pg_catalog.float8 || '' AS c;
SET ivorysql.compatible_mode = oracle;
DROP VIEW number_view;
-- A view that was made in PostgreSQL mode keeps PostgreSQL's strings, also after
-- it was displayed in Oracle mode and created again
SET ivorysql.compatible_mode = pg;
CREATE VIEW number_view AS
  SELECT n || 'x' AS a, 'x' || n AS b, n::text AS c, n::varchar(3) AS d, n::pg_catalog.text || n AS e
  FROM numbers WHERE id = 2;
SELECT pg_get_viewdef('number_view'::regclass) AS definition \gset pg_
SET ivorysql.compatible_mode = oracle;
SELECT pg_get_viewdef('number_view'::regclass) AS definition \gset ora_
\echo :pg_definition
\echo :ora_definition
SELECT * FROM number_view;
CREATE VIEW number_view2 AS :ora_definition
SELECT * FROM number_view2;
SELECT pg_get_viewdef('number_view2'::regclass) = pg_get_viewdef('number_view'::regclass) AS same FROM dual;
DROP VIEW number_view, number_view2;
CREATE INDEX numbers_text ON numbers (TO_CHAR(n));
SET enable_seqscan = off;
EXPLAIN (COSTS OFF) SELECT id FROM numbers WHERE TO_CHAR(n) = '.5';
SELECT id FROM numbers WHERE TO_CHAR(n) = '.5';
RESET enable_seqscan;
DROP TABLE numbers;
RESET ivorysql.compatible_mode;
