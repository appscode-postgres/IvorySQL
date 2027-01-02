--
-- NLS_COMP = LINGUISTIC in GROUP BY, DISTINCT, PARTITION BY, set operations, MIN,
-- MAX, GREATEST and LEAST.  Any one of equal strings is in the result, so most
-- queries here show UPPER of it.
--
SET client_min_messages = error;	-- not every database has a binary locale
CREATE TABLE regress_group (id int, name varchar2(20), code char(6), note clob);
INSERT INTO regress_group VALUES (1, 'Anna', 'x', 'n'), (2, 'ANNA', 'X ', 'N'), (3, 'bert', 'y', 'm'), (4, 'Bert', 'Y', NULL), (5, 'bert', NULL, 'o'),
  (6, NULL, 'z', 'p'), (7, NULL, NULL, NULL), (8, 'ZoË', 'z', 'q'), (9, 'zoe', 'Z', 'r');
ALTER SESSION SET NLS_SORT = BINARY_CI NLS_COMP = LINGUISTIC;

-- GROUP BY
SELECT UPPER(name) AS name, COUNT(*) AS n, SUM(id) AS ids FROM regress_group GROUP BY name ORDER BY name;
SELECT UPPER(name) AS name, UPPER(code) AS code, COUNT(*) AS n FROM regress_group GROUP BY name, code ORDER BY name, code;
SELECT COUNT(*) AS n FROM regress_group GROUP BY SUBSTR(name, 1, 1) ORDER BY SUBSTR(name, 1, 1);
SELECT UPPER(name) AS name, GROUPING(name) AS g, COUNT(*) AS n FROM regress_group GROUP BY ROLLUP(name) ORDER BY GROUPING(name), name;
SELECT UPPER(name) AS name, UPPER(code) AS code, COUNT(*) AS n FROM regress_group WHERE id < 6 GROUP BY CUBE(name, code) ORDER BY name, code, n;
SELECT UPPER(name) AS name, COUNT(*) AS n FROM regress_group GROUP BY name HAVING name = 'ANNA' OR name LIKE 'B%' ORDER BY name;
SELECT UPPER(name) AS name, (SELECT COUNT(*) FROM regress_group b WHERE b.name = a.name) AS n FROM regress_group a GROUP BY name ORDER BY name;
ALTER SESSION SET NLS_SORT = BINARY_AI;
SELECT COUNT(*) AS n FROM regress_group GROUP BY name ORDER BY name;
ALTER SESSION SET NLS_SORT = BINARY_CI;

-- a condition on a group must not remove rows before they are in it
SELECT COUNT(*) AS n3 FROM (SELECT name, COUNT(*) AS n FROM regress_group GROUP BY name HAVING ASCII(name) IN (66, 98)) WHERE n = 3;
SELECT SUM(n) AS n FROM (SELECT name, COUNT(*) AS n FROM regress_group GROUP BY name) WHERE ASCII(name) IN (66, 98);
SELECT MIN(n) AS n3 FROM (SELECT name, COUNT(*) OVER (PARTITION BY name) AS n FROM regress_group) WHERE ASCII(name) = 98;
EXPLAIN (COSTS OFF) SELECT * FROM (SELECT name, COUNT(*) AS n FROM regress_group GROUP BY name) WHERE name = 'bert';
EXPLAIN (COSTS OFF) SELECT * FROM (SELECT name, COUNT(*) AS n FROM regress_group GROUP BY name) WHERE LENGTH(name) = 4;

-- DISTINCT
SELECT COUNT(*) AS n4 FROM (SELECT DISTINCT name FROM regress_group);
SELECT UPPER(name) AS name FROM (SELECT DISTINCT name FROM regress_group ORDER BY name DESC);
SELECT COUNT(*) AS n FROM (SELECT DISTINCT name, code FROM regress_group);
SELECT COUNT(DISTINCT name) AS n4, COUNT(DISTINCT code) AS n3 FROM regress_group;
SELECT UPPER(LISTAGG(DISTINCT name, ',') WITHIN GROUP (ORDER BY name DESC)) AS names FROM regress_group;
CREATE TABLE regress_group_c AS SELECT DISTINCT name FROM regress_group;
\d regress_group_c
DROP TABLE regress_group_c;

-- PARTITION BY and DISTINCT with OVER, also with NLS_COMP = BINARY
SELECT id, COUNT(*) OVER (PARTITION BY name) AS n, ROW_NUMBER() OVER (PARTITION BY name ORDER BY id) AS r, name FROM regress_group ORDER BY id;
ALTER SESSION SET NLS_COMP = BINARY;
SELECT id, COUNT(*) OVER (PARTITION BY name) AS n, COUNT(DISTINCT name) OVER () AS d, name FROM regress_group ORDER BY id;
SELECT COUNT(*) AS n FROM regress_group GROUP BY name ORDER BY n;
-- but not in a view with security_barrier, where the session must not matter
CREATE VIEW regress_group_b WITH (security_barrier) AS SELECT id, COUNT(*) OVER (PARTITION BY name) AS n, COUNT(DISTINCT name) OVER () AS d FROM regress_group;
SELECT * FROM regress_group_b WHERE id < 4 ORDER BY id;
DROP VIEW regress_group_b;
ALTER SESSION SET NLS_COMP = LINGUISTIC;

-- set operations
SELECT COUNT(*) AS n4 FROM (SELECT name FROM regress_group UNION SELECT UPPER(name) FROM regress_group);
SELECT UPPER(name) AS name FROM (SELECT name FROM regress_group WHERE id IN (1, 3, 8) INTERSECT SELECT LOWER(name) FROM regress_group WHERE id < 6) ORDER BY name;
SELECT UPPER(name) AS name FROM (SELECT name FROM regress_group MINUS SELECT 'ANNA' FROM dual) ORDER BY name;
-- a condition on the result must not choose a row before the equal ones are found
SELECT COUNT(*) AS n1 FROM (SELECT DISTINCT name FROM regress_group) WHERE ASCII(name) IN (66, 98);
SELECT COUNT(*) AS n1 FROM (SELECT name FROM regress_group UNION SELECT UPPER(name) FROM regress_group) WHERE ASCII(name) IN (66, 98);
SELECT COUNT(*) AS n0 FROM (SELECT name FROM regress_group MINUS SELECT 'BERT' FROM dual) WHERE ASCII(name) = 98;
SELECT COUNT(*) AS n18 FROM (SELECT name FROM regress_group UNION ALL SELECT UPPER(name) FROM regress_group);
SELECT COUNT(*) AS n FROM (SELECT name, id FROM regress_group WHERE id < 3 UNION SELECT UPPER(name), id FROM regress_group WHERE id < 4 MINUS SELECT 'bert', 3 FROM dual);
SELECT UPPER(n) AS n FROM (SELECT name AS n FROM regress_group UNION SELECT 'anna' FROM dual) ORDER BY n NULLS FIRST;

-- each plan gives the same result as NLSSORT, which doesn't depend on the setting
CREATE PROCEDURE regress_group_check IS
  TYPE names IS TABLE OF varchar2(400);
  queries names := names(
    'SELECT COUNT(*) || ''.'' || SUM(n * n) FROM (SELECT COUNT(*) AS n FROM regress_group GROUP BY {name})',
    'SELECT COUNT(*) || ''.'' || SUM(n * n) FROM (SELECT COUNT(*) AS n FROM regress_group GROUP BY {name}, {code})',
    'SELECT COUNT(*) || ''.'' || SUM(n * n) FROM (SELECT COUNT(*) AS n FROM regress_group GROUP BY CUBE({name}, {code}))',
    'SELECT COUNT(*) || ''.'' FROM (SELECT DISTINCT {name} AS n FROM regress_group)',
    'SELECT COUNT(*) || ''.'' FROM (SELECT {name} AS n FROM regress_group UNION SELECT {UPPER(name)} FROM regress_group)',
    'SELECT COUNT(*) || ''.'' FROM (SELECT {name} AS n FROM regress_group WHERE id < 5 INTERSECT SELECT {UPPER(name)} FROM regress_group WHERE id > 1)',
    'SELECT COUNT(*) || ''.'' FROM (SELECT {name} AS n FROM regress_group MINUS SELECT {UPPER(name)} FROM regress_group WHERE id < 5)',
    'SELECT COUNT(DISTINCT {name}) || ''.'' || COUNT(DISTINCT {code}) FROM regress_group');
  sorts names := names('BINARY_CI', 'BINARY_AI', 'GERMAN', 'GERMAN_CI', 'GERMAN_AI', 'GENERIC_M', 'GENERIC_M_AI', 'UCA1210_DUCET_S2_VN_BN_NY_EN_FN_HN_DN_MN');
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
      FOR m IN 1 .. 2 LOOP
        EXECUTE IMMEDIATE 'SET enable_hashagg = ' || CASE m WHEN 1 THEN 'on' ELSE 'off' END;
        EXECUTE IMMEDIATE 'SET enable_sort = ' || CASE m WHEN 1 THEN 'off' ELSE 'on' END;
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
CALL regress_group_check();
RESET enable_hashagg;
RESET enable_sort;

-- also with parallel workers, in views, recursive queries and PL/iSQL
ALTER SESSION SET NLS_SORT = BINARY_CI;
CREATE VIEW regress_group_v AS SELECT name, COUNT(*) AS n, MAX(name) AS m, GREATEST('a', name) AS g FROM regress_group GROUP BY name;
SELECT pg_get_viewdef('regress_group_v') AS def FROM dual;
SELECT COUNT(*) AS n5 FROM regress_group_v;
ALTER SESSION SET NLS_COMP = BINARY;
SELECT COUNT(*) AS n7 FROM regress_group_v;
ALTER SESSION SET NLS_COMP = LINGUISTIC;
SET debug_parallel_query = on;
SET parallel_setup_cost = 0;
SET parallel_tuple_cost = 0;
SET min_parallel_table_scan_size = 0;
SELECT UPPER(name) AS name, COUNT(*) AS n, MIN(name) AS min, MAX(code) AS max FROM regress_group GROUP BY name ORDER BY name;
RESET debug_parallel_query;
RESET parallel_setup_cost;
RESET parallel_tuple_cost;
RESET min_parallel_table_scan_size;
WITH RECURSIVE r (n) AS (SELECT CAST('a' AS varchar2(5)) FROM dual UNION SELECT CAST(CASE n WHEN 'a' THEN 'B' ELSE 'A' END AS varchar2(5)) FROM r) SELECT COUNT(*) AS n2 FROM r;
DECLARE
  n int;
BEGIN
  SELECT COUNT(DISTINCT name) INTO n FROM regress_group;
  RAISE INFO '% %', n, GREATEST('a', 'B');
END;
/

-- MIN, MAX, GREATEST and LEAST
ALTER SESSION SET NLS_SORT = BINARY_CI;
SELECT MIN(name) AS "ANNA", MAX(name) AS "ZoË", MIN(code) AS "X", MAX(note) AS "r", MIN(id) AS i1 FROM regress_group;
SELECT MIN(name) KEEP (DENSE_RANK LAST ORDER BY id) AS "zoe", MAX(name) KEEP (DENSE_RANK FIRST ORDER BY code) AS "Anna" FROM regress_group;
SELECT id, MAX(name) OVER (ORDER BY id ROWS 1 PRECEDING) AS m, MIN(name) OVER (PARTITION BY code) AS p FROM regress_group ORDER BY id;
SELECT GREATEST('a', 'B', 'c') AS c, LEAST('b', 'A', 'C') AS "A", GREATEST('B', 'a') AS "B", GREATEST('a', NULL) IS NULL AS n,
  LEAST(CAST('b' AS char(3)), 'B ', 'c') AS "B", GREATEST(1, 2) AS i2 FROM dual;
ALTER SESSION SET NLS_SORT = GERMAN;
SELECT MIN(name) AS "Anna", MAX(name) AS "ZoË", GREATEST('a', 'Z', 'ä') AS "Z", LEAST('b', 'Ä', 'z') AS "Ä" FROM regress_group;
SELECT MIN(name) AS n FROM regress_group WHERE id > 100;

-- strings longer than a key in an index
CREATE TABLE regress_group_long AS SELECT level AS id, RPAD('a', 3000, 'b') || CASE WHEN level < 3 THEN 'x' ELSE 'y' END AS s FROM dual CONNECT BY level < 5;
ALTER SESSION SET NLS_SORT = GERMAN_CI;
SELECT COUNT(*) AS n2 FROM (SELECT s FROM regress_group_long GROUP BY s);
SELECT COUNT(DISTINCT s) AS n2 FROM regress_group_long;
SELECT COUNT(*) AS n2 FROM (SELECT DISTINCT UPPER(s) FROM regress_group_long);
SELECT MAX(n) AS n2 FROM (SELECT COUNT(*) OVER (PARTITION BY s) AS n FROM regress_group_long);

-- functions for regular expressions aren't supported, nor is DISTINCT ON
ALTER SESSION SET NLS_SORT = BINARY_CI;
SELECT COUNT(*) FROM regress_group WHERE REGEXP_LIKE(name, 'a');
SELECT DISTINCT ON (name) name, id FROM regress_group ORDER BY name, id;
SELECT COUNT(*) FROM regress_group GROUP BY note;
SELECT COUNT(DISTINCT note) FROM regress_group;

ALTER SESSION SET NLS_COMP = BINARY NLS_SORT = BINARY;
DROP VIEW regress_group_v;
DROP TABLE regress_group, regress_group_long;
DROP PROCEDURE regress_group_check();
