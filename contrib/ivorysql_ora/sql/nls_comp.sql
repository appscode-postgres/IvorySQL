--
-- NLS_COMP = LINGUISTIC: strings are compared by NLS_SORT, see ora_compare.c
--
SET client_min_messages = error;	-- not every database has a binary locale
ALTER SESSION SET NLS_COMP = ANSI;
ALTER SESSION SET NLS_SORT = BINARY_CI NLS_COMP = LINGUISTIC;
SHOW nls_comp;
SELECT parameter, value FROM nls_session_parameters WHERE parameter IN ('NLS_SORT', 'NLS_COMP') ORDER BY LENGTH(value);
CREATE TABLE regress_comp (id int PRIMARY KEY, name varchar2(40), code char(8), txt varchar2(4000));
INSERT INTO regress_comp VALUES (1, 'Müller', 'AB', 'x'), (2, 'MÜLLER', 'ab', 'X'), (3, 'muller', 'Ab ', 'y'), (4, 'Mueller', 'b', NULL),
  (5, NULL, NULL, NULL), (6, 'Straße', 'a', 'ß'), (7, 'STRASSE', 'A', 'SS'), (8, 'Chad', 'ch', 'ch'), (9, 'cindy', 'c', 'C');

-- comparisons
SELECT LISTAGG(id, ',') WITHIN GROUP (ORDER BY id) AS ids FROM regress_comp WHERE name = 'müller';
SELECT LISTAGG(id, ',') WITHIN GROUP (ORDER BY id) AS ids FROM regress_comp WHERE name <> 'müller';
SELECT LISTAGG(id, ',') WITHIN GROUP (ORDER BY id) AS ids FROM regress_comp WHERE name IN ('CINDY', 'strasse', NULL);
SELECT LISTAGG(id, ',') WITHIN GROUP (ORDER BY id) AS ids FROM regress_comp WHERE name NOT IN ('CINDY', 'strasse');
SELECT COUNT(*) AS n FROM regress_comp WHERE name NOT IN ('CINDY', NULL);
SELECT LISTAGG(id, ',') WITHIN GROUP (ORDER BY id) AS ids FROM regress_comp WHERE name BETWEEN 'CH' AND 'MUELLER';
SELECT LISTAGG(id, ',') WITHIN GROUP (ORDER BY id) AS ids FROM regress_comp WHERE (name, txt) IN (('MÜLLER', 'x'), ('CHAD', 'CH'));
SELECT LISTAGG(id, ',') WITHIN GROUP (ORDER BY id) AS ids FROM regress_comp WHERE name = ANY (ARRAY['CHAD', 'cindy']::varchar2[]);
SELECT id, CASE name WHEN 'MÜLLER' THEN 'm' WHEN 'CINDY' THEN 'c' ELSE '-' END AS c, DECODE(name, 'MÜLLER', 1, 'chad', 2, NULL, 3, 0) AS d,
  NULLIF(name, 'CHAD') AS n FROM regress_comp ORDER BY id;
SELECT NVL2(NULLIF('a', 'A'), 'different', 'same') AS n, CASE WHEN 'a' = 'A' THEN 'same' END AS c FROM dual;

-- CHAR: blanks at the end don't count
SELECT LISTAGG(id, ',') WITHIN GROUP (ORDER BY id) AS ids FROM regress_comp WHERE code = 'AB';
SELECT LISTAGG(a.id || b.id, ',') WITHIN GROUP (ORDER BY a.id, b.id) AS ids FROM regress_comp a, regress_comp b WHERE a.code = CAST(b.code AS char(20)) AND a.id < b.id;
SELECT CASE WHEN CAST(' ' AS char(3)) = ' ' THEN 1 END AS y FROM dual;

-- LIKE, where wildcards and the escape character stay
SELECT LISTAGG(id, ',') WITHIN GROUP (ORDER BY id) AS ids FROM regress_comp WHERE name LIKE 'MÜ%';
SELECT LISTAGG(id, ',') WITHIN GROUP (ORDER BY id) AS ids FROM regress_comp WHERE name LIKE '_ÜLLER';
SELECT LISTAGG(id, ',') WITHIN GROUP (ORDER BY id) AS ids FROM regress_comp WHERE name NOT LIKE '%L%ER';
SELECT 'A%B' LIKE 'a\%b' ESCAPE '\' AS y, 'AxB' LIKE 'a\%b' ESCAPE '\' AS n, 'A_b' LIKE 'aX_B' ESCAPE 'X' AS y, 'aab' LIKE '%AB' AS y,
  'abcabd' LIKE '%ABD%' AS y, '' LIKE '%' AS u, 'a' LIKE 'A_' AS n, 'mississippi' LIKE '%ISS%IP%I' AS y, 'a' LIKE '%%_%%' AS y FROM dual;
SELECT 'a' LIKE 'b\' ESCAPE '\' FROM dual;
SELECT COUNT(CASE WHEN code LIKE 'AB' THEN 1 END) AS n0, COUNT(CASE WHEN code LIKE 'AB%' THEN 1 END) AS n3, COUNT(CASE WHEN code LIKE 'AB      ' THEN 1 END) AS n3 FROM regress_comp;

-- INSTR, REPLACE, TRIM and TRANSLATE
SELECT INSTR('abcABC', 'B') AS i2, INSTR('abcABC', 'B', 3) AS i5, INSTR('abcABC', 'b', 1, 2) AS i5, INSTR('abcABC', 'b', -1) AS i5,
  INSTR('abcABC', 'B', -3) AS i2, INSTR('äÄab', 'Ä', 2) AS i2, INSTRB('äÄab', 'Ä', 2) AS i3, INSTR('abc', 'X') AS i0, INSTR('aaaa', 'AA', 1, 3) AS i3 FROM dual;
SELECT REPLACE('Abcab', 'AB', 'x') AS r, REPLACE('Abcab', 'AB') AS r2, REPLACE('abc', NULL, 'x') AS r3, REPLACE('aA', 'a') IS NULL AS r4,
  TRIM('X' FROM 'xXaXx') AS t, LTRIM('xXaXx', 'X') AS l, RTRIM('xXaXx', 'X') AS r, TRANSLATE('Hello', 'EL', 'ip') AS tr, TRANSLATE('Hello', 'Lo', '0') AS tr2 FROM dual;
SELECT RTRIM(CAST('abA' AS char(5)), ' a') AS r, REPLACE('aBc', 'b', '') AS e, TRIM('a' FROM 'AaA') IS NULL AS n, TRIM(' a ') AS b FROM dual;

CREATE TABLE regress_comp_types (v varchar2(20), c char(10), n nvarchar2(20), l clob);
INSERT INTO regress_comp_types VALUES ('xaBa', 'xaBa', 'xaBa', 'xaBa');
SELECT INSTR(v, 'b') AS v3, INSTR(c, 'b') AS c3, INSTR(n, 'b') AS n3, INSTR(l, 'b') AS l3,
  REPLACE(v, 'A', '-') AS v, REPLACE(c, 'A', '-') AS c, REPLACE(n, 'A', '-') AS n, REPLACE(l, 'A', '-') AS l,
  LTRIM(v, 'X') AS v, LTRIM(c, 'X') AS c, LTRIM(n, 'X') AS n, LTRIM(l, 'X') AS l, TRANSLATE(v, 'A', '-') AS v, TRANSLATE(c, 'A', '-') AS c FROM regress_comp_types;
SELECT COUNT(CASE WHEN v LIKE '%AB%' THEN 1 END) AS v1, COUNT(CASE WHEN c LIKE '%AB%' THEN 1 END) AS c1, COUNT(CASE WHEN n LIKE '%AB%' THEN 1 END) AS n1,
  COUNT(CASE WHEN l LIKE '%AB%' THEN 1 END) AS l1, COUNT(CASE WHEN v = n THEN 1 END) AS vn1, COUNT(CASE WHEN UPPER(v) = n THEN 1 END) AS un1 FROM regress_comp_types;
DROP TABLE regress_comp_types;

-- PL/iSQL and prepared statements follow a change of the setting
CREATE FUNCTION regress_comp_same(a varchar2, b varchar2) RETURN varchar2 IS
  n int;
BEGIN
  SELECT COUNT(*) INTO n FROM regress_comp WHERE name = a;
  RETURN CASE WHEN a = b THEN 'same' ELSE 'different' END || n;
END;
/
PREPARE regress_comp_p (varchar2) AS SELECT COUNT(*) AS n FROM regress_comp WHERE name = $1;
SELECT regress_comp_same('müller', 'MÜLLER') AS f FROM dual;
EXPLAIN (COSTS OFF) EXECUTE regress_comp_p('müller');
ALTER SESSION SET NLS_COMP = BINARY;
SELECT regress_comp_same('müller', 'MÜLLER') AS f FROM dual;
EXPLAIN (COSTS OFF) EXECUTE regress_comp_p('müller');
ALTER SESSION SET NLS_COMP = LINGUISTIC NLS_SORT = BINARY_AI;
SELECT regress_comp_same('müller', 'MÜLLER') AS f FROM dual;
EXPLAIN (COSTS OFF) EXECUTE regress_comp_p('müller');
DEALLOCATE regress_comp_p;

-- joins: the same as with NLSSORT
CREATE TABLE regress_comp_b AS SELECT id + 10 AS id, CASE WHEN MOD(id, 2) = 0 THEN UPPER(name) ELSE LOWER(name) END AS name FROM regress_comp WHERE id <> 9;
CREATE PROCEDURE regress_comp_joins IS
  TYPE names IS TABLE OF varchar2(400);
  queries names := names(
    'SELECT COUNT(*) || ''.'' || SUM(a.id * b.id) FROM regress_comp a JOIN regress_comp_b b ON {a.name} = {b.name}',
    'SELECT COUNT(*) || ''.'' || SUM(a.id * NVL(b.id, 1)) FROM regress_comp a LEFT JOIN regress_comp_b b ON {a.name} = {b.name}',
    'SELECT COUNT(*) || ''.'' || SUM(NVL(a.id, 3) * NVL(b.id, 1)) FROM regress_comp a FULL JOIN regress_comp_b b ON {a.name} = {b.name}',
    'SELECT COUNT(*) || ''.'' || SUM(a.id) FROM regress_comp a WHERE EXISTS (SELECT 1 FROM regress_comp_b b WHERE {a.name} = {b.name})',
    'SELECT COUNT(*) || ''.'' || SUM(a.id) FROM regress_comp a WHERE NOT EXISTS (SELECT 1 FROM regress_comp_b b WHERE {a.name} = {b.name})',
    'SELECT COUNT(*) || ''.'' || SUM(a.id) FROM regress_comp a WHERE {a.name} IN (SELECT {b.name} FROM regress_comp_b b)',
    'SELECT COUNT(*) || ''.'' || SUM(a.id) FROM regress_comp a WHERE {a.name} NOT IN (SELECT {b.name} FROM regress_comp_b b)',
    'SELECT COUNT(*) || ''.'' || SUM(a.id) FROM regress_comp a WHERE {a.name} NOT IN (SELECT {b.name} FROM regress_comp_b b WHERE b.name IS NOT NULL)',
    'SELECT COUNT(*) || ''.'' || SUM(a.id * b.id) FROM regress_comp a JOIN regress_comp_b b ON {a.name} < {b.name}',
    'SELECT COUNT(*) || ''.'' || SUM(a.id) FROM regress_comp a WHERE {a.name} >= ALL (SELECT {b.name} FROM regress_comp_b b WHERE b.name IS NOT NULL)');
  sorts names := names('BINARY_CI', 'BINARY_AI', 'GERMAN', 'GERMAN_CI', 'GERMAN_AI', 'XSPANISH', 'GENERIC_M', 'GENERIC_M_AI');
  methods names := names('enable_hashjoin', 'enable_mergejoin', 'enable_nestloop');
  results varchar2(400);
  expected varchar2(100);
  result varchar2(100);
BEGIN
  FOR s IN 1 .. sorts.COUNT LOOP
    EXECUTE IMMEDIATE 'ALTER SESSION SET NLS_SORT = ' || sorts(s);
    results := NULL;
    FOR q IN 1 .. queries.COUNT LOOP
      EXECUTE IMMEDIATE 'ALTER SESSION SET NLS_COMP = BINARY';
      EXECUTE IMMEDIATE REGEXP_REPLACE(queries(q), '{([^}]*)}', 'NLSSORT(\1, ''NLS_SORT=' || sorts(s) || ''')') INTO expected;
      EXECUTE IMMEDIATE 'ALTER SESSION SET NLS_COMP = LINGUISTIC';
      FOR m IN 1 .. methods.COUNT LOOP
        EXECUTE IMMEDIATE 'SET ' || methods(1) || ' = ' || CASE m WHEN 1 THEN 'on' ELSE 'off' END;
        EXECUTE IMMEDIATE 'SET ' || methods(2) || ' = ' || CASE m WHEN 2 THEN 'on' ELSE 'off' END;
        EXECUTE IMMEDIATE 'SET ' || methods(3) || ' = ' || CASE m WHEN 3 THEN 'on' ELSE 'off' END;
        EXECUTE IMMEDIATE TRANSLATE(queries(q), '.{}', '.') INTO result;
        IF NLSSORT(result || '-', 'NLS_SORT=BINARY') <> NLSSORT(expected || '-', 'NLS_SORT=BINARY') THEN
          RAISE INFO '% query % method %: % instead of %', sorts(s), q, m, result, expected;
        END IF;
      END LOOP;
      results := results || ' ' || result;
    END LOOP;
    RAISE INFO '%:%', sorts(s), results;
  END LOOP;
END;
/
CALL regress_comp_joins();
RESET enable_hashjoin;
RESET enable_mergejoin;
RESET enable_nestloop;

-- letters of a sort
ALTER SESSION SET NLS_SORT = XSPANISH NLS_COMP = LINGUISTIC;
SELECT LISTAGG(id, ',') WITHIN GROUP (ORDER BY id) AS ids FROM regress_comp WHERE name LIKE 'C%';
SELECT LISTAGG(id, ',') WITHIN GROUP (ORDER BY id) AS ids FROM regress_comp WHERE name LIKE 'Ch%';
SELECT 'Chad' LIKE '%h%' AS y, 'Chad' LIKE '__ad' AS y, 'Chad' LIKE '_ad' AS n, 'Chad' LIKE 'C_ad' AS n FROM dual;
SELECT REPLACE('character', 'c', 't') AS r, INSTR('chico', 'c') AS i4, INSTR('chico', 'h') AS i2, 'cz' < 'ch' AS less, LTRIM('chad', 'c') AS chad,
  LTRIM('cad', 'c') AS ad, RTRIM('ach', 'h') AS ac, RTRIM('ach', 'ch') AS a, TRANSLATE('character', 'c', 't') AS t FROM dual;
ALTER SESSION SET NLS_SORT = UCA1210_TSPANISH;
SELECT LISTAGG(id, ',') WITHIN GROUP (ORDER BY id) AS ids FROM regress_comp WHERE name LIKE 'C%';
SELECT REPLACE('character', 'c', 't') AS r FROM dual;
ALTER SESSION SET NLS_SORT = GERMAN_AI;
SELECT LISTAGG(id, ',') WITHIN GROUP (ORDER BY id) AS ids FROM regress_comp WHERE name LIKE 'mu%';
SELECT INSTR('Café' || UNISTR('e\0301'), 'E', 1, 2) AS i5, 'E' || UNISTR('\0301') LIKE 'e%' AS y FROM dual;
ALTER SESSION SET NLS_SORT = GENERIC_M_AI;
SELECT LISTAGG(id, ',') WITHIN GROUP (ORDER BY id) AS ids FROM regress_comp WHERE name LIKE 'mu%';
SELECT 'Cafe' || UNISTR('\0301') LIKE 'CAFE' AS y, 'Cafe' || UNISTR('\0301') LIKE 'CAF_' AS n, 'Cafe' || UNISTR('\0301') LIKE 'CAF__' AS y,
  RTRIM('cafe' || UNISTR('\0301'), 'E') AS caf FROM dual;
ALTER SESSION SET NLS_SORT = BINARY_AI;
SELECT 'Café' LIKE 'CAFE' AS y, 'Café' LIKE 'CAF_' AS y, 'Cafe' || UNISTR('\0301') LIKE 'CAFE' AS n, 'Cafe' || UNISTR('\0301') LIKE 'CAF__' AS y FROM dual;

-- characters that don't count are skipped before a letter, but can be searched
ALTER SESSION SET NLS_SORT = GENERIC_M_CI;
SELECT CASE WHEN 'black-bird' = 'BLACKBIRD' THEN 1 END AS y, 'black-bird' LIKE 'BLACK_BIRD' AS y, 'black-bird' LIKE 'BLACKBIRD' AS y, 'black-bird' LIKE '%-%' AS y,
  'blackbird' LIKE '%-%' AS n, '-blackbird' LIKE 'BLACKBIRD' AS y, 'blackbird-' LIKE 'BLACKBIRD' AS n, 'blackbird-' LIKE 'BLACKBIRD%' AS y,
  'blackbird' LIKE 'BLACK-BIRD' AS y, '-blackbird' LIKE '%BLACKBIRD' AS y FROM dual;
SELECT INSTR('black-bird', 'KB') AS i5, INSTR('black-bird', '-') AS i6, INSTR('-blackbird', 'BL') AS i2, INSTR('blackbird', 'K-B') AS i5,
  REPLACE('black-bird', 'KB', '+') AS r, REPLACE('black-bird', '-') AS r2, LTRIM('-black', 'B') AS lack, LTRIM('-black', '-') AS black, RTRIM('black-', 'K') AS blac FROM dual;

-- long strings are only equal if all of them is
CREATE TABLE regress_comp_long AS SELECT level AS id, RPAD('a', 3000, 'b') || CASE WHEN level < 3 THEN 'x' ELSE 'y' END AS s FROM dual CONNECT BY level < 5;
ALTER SESSION SET NLS_SORT = GERMAN_CI;
SELECT COUNT(*) AS n8 FROM regress_comp_long a, regress_comp_long b WHERE a.s = UPPER(b.s);
CREATE INDEX regress_comp_long_i ON regress_comp_long (NLSSORT(s, 'NLS_SORT=GERMAN_CI'));
SELECT COUNT(*) AS n8 FROM regress_comp_long a, regress_comp_long b WHERE a.s = UPPER(b.s);
SELECT COUNT(*) AS n4 FROM regress_comp_long a, regress_comp_long b WHERE a.s < UPPER(b.s);
ALTER SESSION SET NLS_SORT = GENERIC_M_CI;
SELECT COUNT(*) AS n8 FROM regress_comp_long a, regress_comp_long b WHERE a.s = UPPER(b.s);
ALTER SESSION SET NLS_SORT = BINARY_CI;
SELECT COUNT(*) AS n8 FROM regress_comp_long a, regress_comp_long b WHERE a.s = UPPER(b.s);

-- indexes
CREATE INDEX regress_comp_i ON regress_comp (NLSSORT(name, 'NLS_SORT=BINARY_CI'));
CREATE INDEX regress_comp_j ON regress_comp (NLSSORT(name, 'NLS_SORT=GERMAN_CI'));
CREATE INDEX regress_comp_k ON regress_comp (NLSSORT(code, 'NLS_SORT=BINARY_CI'));
SET enable_seqscan = off;
EXPLAIN (COSTS OFF) SELECT id FROM regress_comp WHERE name = 'CINDY';
EXPLAIN (COSTS OFF) SELECT id FROM regress_comp WHERE name IN ('CINDY', 'chad');
EXPLAIN (COSTS OFF) SELECT id FROM regress_comp WHERE code = 'AB';
SELECT LISTAGG(id, ',') WITHIN GROUP (ORDER BY id) AS ids FROM regress_comp WHERE name IN ('CINDY', 'chad');
ALTER SESSION SET NLS_SORT = GERMAN_CI;
EXPLAIN (COSTS OFF) SELECT id FROM regress_comp WHERE name = 'CINDY';
SELECT LISTAGG(id, ',') WITHIN GROUP (ORDER BY id) AS ids FROM regress_comp WHERE name = 'CINDY';
RESET enable_seqscan;

-- an explicit NLSSORT or COLLATE decides
ALTER SESSION SET NLS_SORT = BINARY_CI;
SELECT COUNT(*) AS n FROM regress_comp WHERE NLSSORT(name, 'NLS_SORT=BINARY') = NLSSORT('CINDY', 'NLS_SORT=BINARY');
SELECT COUNT(*) AS n FROM regress_comp WHERE name = 'CINDY' COLLATE pg_catalog."C";

-- only the statements of the user: not foreign keys, constraints and partitions
CREATE TABLE regress_comp_pk (k varchar2(10) PRIMARY KEY, CHECK (k <> 'BAD'));
INSERT INTO regress_comp_pk VALUES ('a'), ('A'), ('b');
INSERT INTO regress_comp_pk VALUES ('a');
INSERT INTO regress_comp_pk VALUES ('bad');
INSERT INTO regress_comp_pk VALUES ('BAD');
CREATE TABLE regress_comp_fk (k varchar2(10) REFERENCES regress_comp_pk ON DELETE CASCADE);
INSERT INTO regress_comp_fk VALUES ('a'), ('A');
INSERT INTO regress_comp_fk VALUES ('B');
DELETE FROM regress_comp_pk WHERE NLSSORT(k, 'NLS_SORT=BINARY') = NLSSORT('A', 'NLS_SORT=BINARY');
SELECT k FROM regress_comp_fk;
ALTER TABLE regress_comp_fk ADD CONSTRAINT regress_comp_fk2 FOREIGN KEY (k) REFERENCES regress_comp_pk;
CREATE TABLE regress_comp_part (k varchar2(10)) PARTITION BY LIST (k) (PARTITION p1 VALUES ('a'), PARTITION p2 VALUES ('A'), PARTITION p3 VALUES ('b'));
INSERT INTO regress_comp_part VALUES ('a'), ('A'), ('b');
SELECT COUNT(*) AS n2 FROM regress_comp_part WHERE k = 'A';
SELECT COUNT(*) AS n1 FROM regress_comp_part WHERE k COLLATE pg_catalog."C" = 'A';

-- a materialized view is the same whoever refreshes it
CREATE MATERIALIZED VIEW regress_comp_mv AS SELECT COUNT(*) AS n0 FROM regress_comp WHERE name = 'CINDY';
SELECT n0 FROM regress_comp_mv;
REFRESH MATERIALIZED VIEW regress_comp_mv;
SELECT n0 FROM regress_comp_mv;

-- a view has the setting of the session that uses it, and nothing of it is stored
CREATE VIEW regress_comp_v AS SELECT id FROM regress_comp WHERE name = 'CINDY';
SELECT pg_get_viewdef('regress_comp_v'::regclass) AS definition FROM dual;
SELECT COUNT(*) AS n1 FROM regress_comp_v;
ALTER SESSION SET NLS_COMP = BINARY;
SELECT COUNT(*) AS n0 FROM regress_comp_v;
ALTER SESSION SET NLS_COMP = LINGUISTIC;

-- but not conditions that protect rows, nor views of the system
CREATE VIEW regress_comp_sb WITH (security_barrier) AS SELECT id FROM regress_comp WHERE name = 'CINDY';
SELECT COUNT(*) AS n0 FROM regress_comp_sb;
CREATE USER regress_comp_u;
GRANT SELECT, INSERT ON regress_comp_pk TO regress_comp_u;
ALTER TABLE regress_comp_pk ENABLE ROW LEVEL SECURITY;
CREATE POLICY regress_comp_policy ON regress_comp_pk USING (k = 'B' OR k IN ('a', 'X')) WITH CHECK (k = 'c');
SET ROLE regress_comp_u;
SELECT k FROM regress_comp_pk;
SELECT k FROM regress_comp_pk WHERE k = 'A';
INSERT INTO regress_comp_pk VALUES ('c');
INSERT INTO regress_comp_pk VALUES ('C');
RESET ROLE;
SELECT COUNT(*) AS n FROM user_tables WHERE table_name = 'regress_comp_pk';

-- what isn't supported
SELECT COUNT(*) FROM regress_comp GROUP BY name;
SELECT DISTINCT name FROM regress_comp;
SELECT name FROM regress_comp UNION SELECT name FROM regress_comp;
SELECT MAX(name) FROM regress_comp;
SELECT COUNT(DISTINCT name) FROM regress_comp;
SELECT ROW_NUMBER() OVER (PARTITION BY name ORDER BY id) FROM regress_comp;
SELECT GREATEST(name, 'a') FROM regress_comp;
SELECT COUNT(*) FROM regress_comp WHERE REGEXP_LIKE(name, 'a');
SELECT name FROM regress_comp UNION ALL SELECT name FROM regress_comp ORDER BY 1 FETCH FIRST 1 ROWS ONLY;
SELECT id FROM regress_comp GROUP BY id ORDER BY id FETCH FIRST 1 ROWS ONLY;

ALTER SESSION SET NLS_COMP = BINARY NLS_SORT = BINARY;
DROP VIEW regress_comp_v, regress_comp_sb;
DROP MATERIALIZED VIEW regress_comp_mv;
DROP TABLE regress_comp, regress_comp_b, regress_comp_long, regress_comp_fk, regress_comp_pk, regress_comp_part;
DROP FUNCTION regress_comp_same(varchar2, varchar2);
DROP PROCEDURE regress_comp_joins();
DROP USER regress_comp_u;
