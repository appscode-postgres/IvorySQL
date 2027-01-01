--
-- Character strings and RAW, LONG RAW and BLOB are converted to each other in
-- hexadecimal, see parse_ora_raw.c
--
\pset format unaligned
CREATE TABLE rx (id int, r raw(10), l long raw, b blob, v varchar2(20), c char(4));

-- string to RAW: literals, variables of all string types, queries
INSERT INTO rx (id, r, l, b) VALUES (1, 'AB', 'ab', 'aB');
INSERT INTO rx (id, r) VALUES (2, 'FF01'), (3, CAST('0a' AS varchar2(10)));
INSERT INTO rx (id, r, b) SELECT 4, x, x FROM (SELECT '4142' x FROM dual);
INSERT INTO rx (id, r) VALUES (5, hextoraw('00'));
INSERT INTO rx (id, r) VALUES (6, CAST('12' AS char(2)));
INSERT INTO rx (id, r, l) VALUES (7, TO_CLOB('34'), CAST('56' AS long));
INSERT INTO rx (id, r) VALUES (8, '');
INSERT INTO rx (id, r) VALUES (9, utl_raw.cast_to_raw('abc'));
SELECT id, r, l, b FROM rx ORDER BY id;

-- the format of bytea is still understood
SELECT CAST('\xabcd' AS raw(4)), CAST(CAST('\xabcd' AS varchar2(10)) AS raw(4)), '\x01'::blob;

-- an odd number of digits gets a zero in front
SELECT hextoraw('ABC'), hextoraw('1'), hextoraw('00102'), CAST('abc' AS raw(4)), CAST(CAST('abc' AS varchar2(10)) AS raw(2)), CAST('1' AS blob) FROM dual;
SELECT utl_raw.length('abc') AS length, utl_raw.concat('abc', '1') AS concat FROM dual;
INSERT INTO rx (id, r, b) VALUES (20, 'ABC', 'D');
INSERT INTO rx (id, r) SELECT 21, '1' || id FROM rx WHERE id = 20;
DECLARE
  a raw(4) := 'abc';
  b raw(4);
BEGIN
  b := '1' || 'ff';
  INSERT INTO rx (id, r, l) VALUES (22, a, b);
  b := hextoraw('12345');
  INSERT INTO rx (id, r, l) VALUES (23, b, rawtohex(b));
END;
/
SELECT id, r, l, b FROM rx WHERE id >= 20 ORDER BY id;
DELETE FROM rx WHERE id >= 20;
CREATE TABLE rx_odd AS SELECT hextoraw('ABC') AS r FROM dual;
SELECT data_length FROM user_tab_columns WHERE table_name = 'RX_ODD';
DROP TABLE rx_odd;

-- errors
CREATE TABLE rx_short (r raw(1));
INSERT INTO rx_short VALUES ('ABC');
DROP TABLE rx_short;
SELECT CAST('\xABC' AS raw(4)) FROM dual;
SELECT CAST(CAST('\xABC' AS varchar2(10)) AS raw(4)) FROM dual;
INSERT INTO rx (r) VALUES ('A ');
INSERT INTO rx (r) VALUES ('xyz');
INSERT INTO rx (b) VALUES ('hello');
INSERT INTO rx (r) SELECT 'G' || id FROM rx;
INSERT INTO rx (r) VALUES ('0102030405060708090A0B');
SELECT hextoraw('A C');
SELECT hextoraw('\xAB');
SELECT CAST(CAST('AB' AS char(4)) AS raw(4));

-- RAW to string
INSERT INTO rx (id, v, c) SELECT 10, r, r FROM rx WHERE id = 1;
SELECT v, '<' || c || '>' FROM rx WHERE id = 10;
SELECT r || '', 'x' || r, r || 1, r || NULL, r || v, l || '' FROM rx WHERE id = 1;
SELECT r || r, pg_typeof(r || r), r || r || '' FROM rx WHERE id = 1;
SELECT TO_CHAR(r), CAST(r AS varchar2(10)), CAST(r AS char(3)) || '.', CAST(r AS varchar2(3)), CAST(r AS clob), r::text FROM rx WHERE id = 4;
SELECT TO_CHAR(hextoraw('ab')), hextoraw('ab') || '', rawtohex(hextoraw('ab')), rawtohex('ab');
UPDATE rx SET v = r WHERE id = 2;
SELECT v FROM rx WHERE id = 2;

-- character functions
SELECT LENGTH(r), LENGTHB(r), LENGTHC(r), SUBSTR(r, 3), SUBSTR(r, 2, 2), INSTR(r, '4', 2), LOWER(r) FROM rx WHERE id = 4;
SELECT UPPER(r), REPLACE(r, 'A', 'x'), LPAD(r, 4, '*'), TRIM('A' FROM r), LTRIM(r, 'A'), RTRIM(r, 'B'), CONCAT(r, r) FROM rx WHERE id = 1;
SELECT LISTAGG(r, ',') WITHIN GROUP (ORDER BY id) FROM rx WHERE id < 5;
SELECT LENGTH(b), LENGTH('AB'::bytea) FROM rx WHERE id = 1;
SELECT JSON_OBJECT('r' VALUE r) FROM rx WHERE id = 1;

-- comparisons convert the string to RAW
SELECT id FROM rx WHERE r = 'ab';
SELECT id FROM rx WHERE 'AB' = r;
SELECT id FROM rx WHERE r = CAST('ab' AS varchar2(10));
SELECT id FROM rx WHERE r IN ('ab', '4142', v) ORDER BY id;
SELECT id FROM rx WHERE r NOT IN ('ab', '4142') ORDER BY id;
SELECT id FROM rx WHERE r IN (SELECT 'AB' FROM dual);
SELECT id FROM rx WHERE r = ANY (ARRAY['ab', '00']) ORDER BY id;
SELECT id FROM rx WHERE r BETWEEN '0' || '0' AND '12' ORDER BY id;
SELECT id FROM rx WHERE (r, id) IN (('AB', 1), ('AB', 2));
SELECT id FROM rx WHERE b = 'AB' OR l = '56' ORDER BY id;
SELECT a.id, b.id FROM rx a JOIN rx b ON a.r = b.v ORDER BY 1, 2;
SELECT id FROM rx WHERE r = 'x';
-- but LIKE works on the hexadecimal digits
SELECT id FROM rx WHERE r LIKE '%2' ORDER BY id;
SELECT id FROM rx WHERE r LIKE 'A\_%' ESCAPE '\' OR r LIKE 'A_' ORDER BY id;

-- expressions with several values
SELECT NVL(r, 'CD') || '', NVL(v, r), COALESCE(r, 'CD') || '', NULLIF(r, 'AB') || '' FROM rx WHERE id IN (1, 8) ORDER BY id;
SELECT DECODE(r, 'AB', 'yes', 'no'), CASE r WHEN 'AB' THEN 'yes' ELSE 'no' END, CASE WHEN id = 1 THEN r ELSE 'EE' END || '' FROM rx WHERE id < 3 ORDER BY id;
SELECT GREATEST(r, '0B') || '', LEAST(r, '0B') || '' FROM rx WHERE id = 3;
SELECT MAX(r) || '', MIN(r) || '' FROM rx;
SELECT id, LAG(r, 1, 'EE') OVER (ORDER BY id) || '' FROM rx WHERE id < 4;
SELECT x || '' FROM (SELECT r x FROM rx WHERE id = 1 UNION ALL SELECT '01' FROM dual);

-- parameters
SELECT id FROM rx WHERE r = $1 \bind 'ab' \g
SELECT id FROM rx WHERE r = $1 \bind '\\xab' \g
INSERT INTO rx (id, r, b) VALUES ($1, $2, $3) RETURNING r, b \bind 20 'C0' 'DE' \g
INSERT INTO rx (id, r) VALUES ($1, $2) \bind 21 'G' \g
SELECT $1::bytea \bind 'AB' \g
PREPARE rx_varchar (varchar2) AS SELECT id FROM rx WHERE r = $1;
PREPARE rx_infer AS SELECT id FROM rx WHERE r = $1;
SELECT name, parameter_types FROM pg_prepared_statements ORDER BY name;
DEALLOCATE ALL;

-- an index is used for strings
CREATE INDEX rx_r ON rx (r);
SET enable_seqscan = off;
EXPLAIN (COSTS OFF) SELECT id FROM rx WHERE r = 'AB';
EXPLAIN (COSTS OFF) SELECT id FROM rx WHERE r IN ('AB', 'CD');
EXPLAIN (COSTS OFF) SELECT id FROM rx WHERE r = (SELECT v FROM rx WHERE id = 10);
SELECT id FROM rx WHERE r = (SELECT v FROM rx WHERE id = 10);
RESET enable_seqscan;

-- defaults, constraints, partitions, domains, changes of a type
CREATE TABLE rx_def (a int, r raw(4) DEFAULT 'AB', b blob DEFAULT 'CD', CHECK (r <> 'EE'));
INSERT INTO rx_def (a) VALUES (1);
INSERT INTO rx_def (a, r) VALUES (2, 'EE');
SELECT * FROM rx_def;
\d rx_def
ALTER TABLE rx_def ALTER COLUMN r TYPE varchar2(8);
SELECT r FROM rx_def;
CREATE TABLE rx_part (r raw(4)) PARTITION BY LIST (r);
CREATE TABLE rx_part1 PARTITION OF rx_part FOR VALUES IN ('AB', 'CD');
INSERT INTO rx_part VALUES ('cd');
INSERT INTO rx_part VALUES ('EF');
CREATE DOMAIN rx_dom AS raw(2) CHECK (VALUE <> 'FF');
SELECT CAST('0102' AS rx_dom), CAST('01' AS rx_dom) || '';
SELECT CAST('FF' AS rx_dom);

-- a view does not depend on the mode
CREATE VIEW rx_view AS
  SELECT id, r || 'x' s, r = 'AB' c1, r = v c2, r LIKE 'A%' li, CAST(v AS raw(4)) cv,
         NVL(r, '11') n, LENGTH(r) len, r || r rr, MAX(r) OVER () m
  FROM rx WHERE id IN (1, 10);
SELECT pg_get_viewdef('rx_view'::regclass);
SELECT * FROM rx_view ORDER BY id;
SET ivorysql.compatible_mode = pg;
SELECT * FROM rx_view ORDER BY id;
-- PostgreSQL mode uses the text format of bytea as before
INSERT INTO rx (id, r) VALUES (30, 'AB');
SELECT id, r FROM rx WHERE r = 'AB' ORDER BY id;
SET ivorysql.compatible_mode = oracle;

-- and so does COPY in both modes
COPY rx (id, r) FROM stdin;
40	\\xAB
41	AB
\.
COPY (SELECT id, r FROM rx WHERE id >= 40 ORDER BY id) TO stdout;

-- PL/iSQL
CREATE FUNCTION rx_raw(a varchar2) RETURN raw IS BEGIN RETURN a; END;
/
CREATE FUNCTION rx_char(a raw) RETURN varchar2 IS BEGIN RETURN a; END;
/
CREATE PROCEDURE rx_proc(a raw, b OUT raw, c IN OUT varchar2) IS BEGIN b := a || 'FF'; c := b; END;
/
SELECT rx_raw('ab'), rx_raw(r), rx_char('ab'), rx_char(r), rx_char(v) FROM rx WHERE id = 2;
DECLARE
  x raw(4) := 'AB';
  y varchar2(10);
  b blob;
  rec rx%ROWTYPE;
  TYPE raws IS TABLE OF raw(4) INDEX BY varchar2(4);
  arr raws;
  n number;
BEGIN
  y := x; RAISE NOTICE '%', y;
  y := 'cd01'; x := y; RAISE NOTICE '% % %', x || '', LENGTH(x), SUBSTR(x, 1, 2);
  IF x = 'CD01' AND x <> 'cd' AND x BETWEEN 'CD' AND 'CE' THEN RAISE NOTICE 'equal'; END IF;
  rx_proc('0A', x, y); RAISE NOTICE '% %', x || '', y;
  SELECT r INTO y FROM rx WHERE id = 1; RAISE NOTICE '%', y;
  SELECT v INTO x FROM rx WHERE id = 2; RAISE NOTICE '%', x || '';
  rec.r := 'ABCD'; rec.v := rec.r; RAISE NOTICE '%', rec.v;
  arr('a') := '01'; arr('b') := y; RAISE NOTICE '%', arr('a') || arr('b') || '';
  b := 'FFEE'; RAISE NOTICE '%', LENGTH(b);
  EXECUTE IMMEDIATE 'SELECT COUNT(*) FROM rx WHERE r = :1' INTO n USING y; RAISE NOTICE '%', n;
  UPDATE rx SET r = y WHERE id = 5 RETURNING r INTO y; RAISE NOTICE '%', y;
  BEGIN
    x := 'xx';
  EXCEPTION WHEN OTHERS THEN RAISE NOTICE '% %', SQLCODE, SQLERRM;
  END;
  BEGIN
    y := 'xx'; INSERT INTO rx (r) VALUES (y);
  EXCEPTION WHEN OTHERS THEN RAISE NOTICE '% %', SQLCODE, SQLERRM;
  END;
END;
/

DROP FUNCTION rx_raw;
DROP FUNCTION rx_char;
DROP PROCEDURE rx_proc;
DROP VIEW rx_view;
DROP DOMAIN rx_dom;
DROP TABLE rx_part;
DROP TABLE rx_def;
DROP TABLE rx;
