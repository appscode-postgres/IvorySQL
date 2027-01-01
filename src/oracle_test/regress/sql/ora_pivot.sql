--
-- PIVOT and UNPIVOT, as in Oracle
--
CREATE TABLE ora_pv (d number, j varchar2(10), x number, y number, r varchar2(5));
INSERT INTO ora_pv VALUES (10, 'CLERK', 1, 2, 'a'), (10, 'CLERK', 3, 4, 'a'), (10, 'Boss', 5, 6, 'a'),
  (20, 'CLERK', 7, NULL, 'b'), (30, 'other', 9, 9, 'c'), (30, NULL, 8, 8, 'c');

-- one row for each value of the other columns, and the names of the new ones
SELECT * FROM (SELECT d, j, x FROM ora_pv) PIVOT (sum(x) FOR j IN ('CLERK', 'Boss')) ORDER BY d;
SELECT * FROM (SELECT d, j, x FROM ora_pv) PIVOT (sum(x) AS t, count(*) c FOR j IN ('CLERK' AS ck, 'Boss' bo, 'none')) ORDER BY d;
SELECT * FROM (SELECT d, j, x, y FROM ora_pv) PIVOT (sum(x) a, max(y) FOR (d, j) IN ((10, 'CLERK'), (10, 'Boss') AS b));
SELECT * FROM (SELECT d, x FROM ora_pv) PIVOT (sum(x) FOR d IN (10, 1+1, 10.50, - 1 /* x */, NULL, to_number( '20' ), NULL AS n));
SELECT * FROM (SELECT d, j, x FROM ora_pv) PIVOT (sum(x) t FOR j IN ('it''s', '  a b ')) ORDER BY d;
SELECT "'CLERK'_T", "'CLERK'_Mix", b_t, "Oth_T", "B_Mix" FROM (SELECT j, x FROM ora_pv)
  PIVOT (sum(x) t, sum(x) "Mix" FOR j IN ('CLERK', 'Boss' b, 'other' "Oth"));
-- NULL finds the rows without a value
SELECT * FROM (SELECT j, x FROM ora_pv) PIVOT (sum(x) FOR j IN (NULL AS n, '' AS e, to_char(NULL) AS f, upper('clerk') AS c));
SELECT * FROM (SELECT j, d, x FROM ora_pv) PIVOT (sum(x) FOR (j, d) IN ((NULL, 30) AS n, ('CLERK', -10)));
-- no rows, no other columns
SELECT * FROM (SELECT j, x FROM ora_pv WHERE 1 = 0) PIVOT (sum(x) s, count(*) c FOR j IN ('CLERK' AS k));
SELECT * FROM (SELECT d, j, x FROM ora_pv WHERE 1 = 0) PIVOT (sum(x) s, count(*) c FOR j IN ('CLERK' AS k));
-- other aggregates
SELECT * FROM (SELECT d, j, x FROM ora_pv) PIVOT (median(x) m, count(DISTINCT x) n,
  listagg(x, '/') WITHIN GROUP (ORDER BY x DESC) l, max(x) KEEP (DENSE_RANK FIRST ORDER BY x) f FOR j IN ('CLERK' c)) ORDER BY d;

-- in a FROM clause with aliases, joins, WITH and outer references
SELECT p.d, p.y, k FROM ora_pv q PIVOT (sum(x) FOR j IN ('CLERK' AS k)) p WHERE k IS NOT NULL ORDER BY p.d, p.y;
SELECT e.dummy, p.k, f.dummy FROM dual e JOIN (SELECT j, x FROM ora_pv) PIVOT (sum(x) FOR j IN ('CLERK' k)) p ON 1 = 1 CROSS JOIN dual f;
WITH w AS (SELECT d, j, x FROM ora_pv)
SELECT * FROM w PIVOT (sum(x) FOR j IN ('CLERK' k)) WHERE d IN (SELECT d FROM w PIVOT (max(x) FOR j IN ('Boss' b)) WHERE b > 1);
SELECT DISTINCT d, (SELECT k FROM (SELECT j, x FROM ora_pv b WHERE b.d = a.d) PIVOT (sum(x) FOR j IN ('CLERK' k))) FROM ora_pv a ORDER BY d;

-- UNPIVOT
SELECT * FROM ora_pv UNPIVOT (v FOR n IN (x, y)) ORDER BY d, v, n COLLATE "C";
SELECT * FROM ora_pv UNPIVOT INCLUDE NULLS (v FOR n IN (x AS 'first', y AS 'second')) WHERE d = 20 ORDER BY n COLLATE "C";
SELECT * FROM ora_pv UNPIVOT EXCLUDE NULLS (v FOR n IN (x AS 1, y AS 2)) WHERE d = 20;
-- a row is left out only if all of its values are null
SELECT * FROM (SELECT d, x, y FROM ora_pv UNION ALL SELECT 40, NULL, NULL FROM dual)
  UNPIVOT ((a, b) FOR n IN ((x, y), (y, x) AS 'sw')) WHERE d >= 20 ORDER BY d, a, b, n COLLATE "C";
SELECT * FROM (SELECT d, x, y FROM ora_pv) UNPIVOT (v FOR (n, m) IN (x AS ('a', 1), y AS ('b', 2))) WHERE d = 20;
SELECT * FROM (SELECT d, j, x FROM ora_pv) PIVOT (sum(x) FOR j IN ('CLERK' AS k, 'Boss' b)) UNPIVOT (v FOR n IN (k, b)) ORDER BY d, v;

-- the words can still be names
CREATE FUNCTION pivot(a number) RETURN number IS BEGIN RETURN a + 1; END;
/
SELECT pivot(1), pivot(pivot(2)) AS pivot FROM dual pivot WHERE pivot(1) = 2;
SELECT unpivot.a FROM (SELECT 1 b FROM dual) unpivot(a);
SELECT pivot.a FROM (SELECT 1 b FROM dual) pivot(a) FOR UPDATE;
DROP FUNCTION pivot(number);

-- errors
SELECT * FROM (SELECT d, j, x FROM ora_pv) PIVOT (sum(x), count(x) FOR j IN ('CLERK'));
SELECT * FROM (SELECT d, j, x FROM ora_pv) PIVOT (sum(x) FOR j IN ('CLERK' AS k, 'Boss' AS k));
SELECT * FROM (SELECT d, j, x FROM ora_pv) PIVOT (sum(x) FOR j IN ('CLERK' AS d));
SELECT * FROM (SELECT d, j, x FROM ora_pv) PIVOT (sum(x) + 1 FOR j IN ('CLERK'));
SELECT * FROM (SELECT d, j, x FROM ora_pv) PIVOT (upper(x) FOR j IN ('CLERK'));
SELECT * FROM (SELECT d, j, x FROM ora_pv) PIVOT (sum(x) OVER () FOR j IN ('CLERK'));
SELECT * FROM (SELECT d, j, x FROM ora_pv) PIVOT (json_arrayagg(x) FOR j IN ('CLERK'));
SELECT * FROM (SELECT d, j, x FROM ora_pv) PIVOT (sum(x) FOR j IN (SELECT 'CLERK' FROM dual));
SELECT * FROM (SELECT d, j, x FROM ora_pv) PIVOT (sum(x) FOR j IN (r));
SELECT * FROM (SELECT d, j, x FROM ora_pv) PIVOT (sum(x) FOR j IN (x));
SELECT * FROM (SELECT d, j, x FROM ora_pv) PIVOT (sum(x) FOR j IN (('a', 'b')));
SELECT * FROM (SELECT d, j, x FROM ora_pv) PIVOT XML (sum(x) FOR j IN (ANY));
SELECT * FROM ora_pv a JOIN ora_pv b ON a.d = b.d PIVOT (sum(x) FOR d IN (1));
SELECT (SELECT k FROM (SELECT x FROM ora_pv) PIVOT (sum(x) FOR j IN ('CLERK' k))) FROM ora_pv;
SELECT (SELECT max(v) FROM (SELECT x FROM ora_pv) UNPIVOT (v FOR n IN (y))) FROM ora_pv;
SELECT * FROM ora_pv UNPIVOT (v FOR n IN (x, r));
SELECT * FROM ora_pv UNPIVOT (v FOR n IN (x AS 1, y AS 'b'));
SELECT * FROM ora_pv UNPIVOT (v FOR d IN (x, y));
SELECT * FROM ora_pv UNPIVOT (v FOR n IN ((x, y)));
SELECT * FROM ora_pv UNPIVOT ((v, w) FOR (n, m) IN ((x, y) AS 'a'));
SELECT * FROM ora_pv UNPIVOT (v FOR n IN (x AS j));
UPDATE (SELECT * FROM (SELECT d, j, x FROM ora_pv) PIVOT (sum(x) FOR j IN ('CLERK' k))) SET k = 1;
DELETE FROM (SELECT * FROM ora_pv UNPIVOT (v FOR n IN (x, y)));

-- views, which keep the names whatever the setting is
CREATE VIEW ora_pv_v1 AS SELECT * FROM (SELECT d, j, x, y FROM ora_pv)
  PIVOT (sum(x) t, count(y) FOR j IN ('CLERK', 'Boss' AS bo, NULL AS n));
CREATE VIEW ora_pv_v2 AS SELECT * FROM (SELECT d, x, y FROM ora_pv) UNPIVOT INCLUDE NULLS ((a, b) FOR n IN ((x, y), (y, x) AS 'sw'));
CREATE VIEW ora_pv_v3 AS SELECT * FROM (SELECT d, x, y FROM ora_pv) UNPIVOT (v FOR (n, m) IN (x AS ('a', 1), y AS ('b', 2)));
SELECT pg_get_viewdef('ora_pv_v1');
SELECT pg_get_viewdef('ora_pv_v2');
SELECT pg_get_viewdef('ora_pv_v3');
DO $$
BEGIN
  FOR i IN 1 .. 3 LOOP
    EXECUTE IMMEDIATE 'CREATE VIEW ora_pv_c' || i || ' AS ' || pg_get_viewdef('ora_pv_v' || i);
  END LOOP;
END $$;
/
SELECT pg_get_viewdef('ora_pv_v1') = pg_get_viewdef('ora_pv_c1') a, pg_get_viewdef('ora_pv_v2') = pg_get_viewdef('ora_pv_c2') b,
  pg_get_viewdef('ora_pv_v3') = pg_get_viewdef('ora_pv_c3') c FROM dual;
SELECT * FROM ora_pv_c1 ORDER BY d;

-- PL/iSQL: variables and bind variables can be anywhere but in the lists
DECLARE
  z varchar2(10) := 'CLERK';
  j number := 2;
  n number;
BEGIN
  FOR r IN (SELECT * FROM (SELECT d, j, x FROM ora_pv WHERE j = z) PIVOT (sum(x) FOR j IN ('CLERK', 'Boss' b)) ORDER BY d) LOOP
    RAISE NOTICE '% % %', r.d, r."'CLERK'", r.b;
  END LOOP;
  EXECUTE IMMEDIATE 'SELECT :1 + k FROM (SELECT j, x FROM ora_pv WHERE x <> :2) PIVOT (sum(x * :3) FOR j IN (''CLERK'' AS k)) WHERE k > :4'
    INTO n USING 1000, 7, 10, 0;
  RAISE NOTICE '%', n;
END;
/
DECLARE z varchar2(10) := 'CLERK'; n number;
BEGIN SELECT k INTO n FROM (SELECT j, x FROM ora_pv) PIVOT (sum(x) FOR j IN (z AS k)); END;
/
BEGIN EXECUTE IMMEDIATE 'SELECT * FROM ora_pv UNPIVOT (v FOR n IN (x AS :1))' USING 'a'; END;
/

-- the case of names
SET ivorysql.identifier_case_switch = interchange;
SELECT "'CLERK'", "'Boss'", "'CLERK'_T", "'Boss'_T" FROM (SELECT j, x FROM ora_pv) PIVOT (sum(x) FOR j IN ('CLERK', 'Boss')),
  (SELECT j, x FROM ora_pv) PIVOT (sum(x) t FOR j IN ('CLERK', 'Boss'));
SELECT B_T, "B_T", "Cl_T" FROM (SELECT j, x FROM ora_pv) PIVOT (sum(x) t FOR j IN ('CLERK' "Cl", 'Boss' b));
SELECT * FROM (SELECT 1 "Low", 2 up, 3 "lo" FROM dual) UNPIVOT (v FOR n IN ("Low", up, "lo")) ORDER BY v;
RESET ivorysql.identifier_case_switch;

-- compare with other ways to write it
CREATE TABLE ora_pv_r AS SELECT mod(level * 7919, 13) a, nullif(mod(level * 31, 5), 4) b, mod(level * 17, 3) c,
  nullif(mod(level * 104729, 101), 0) v, mod(level * 7, 11) w FROM dual CONNECT BY level <= 2000;
CREATE VIEW ora_pv_p1 AS SELECT * FROM (SELECT a, b, v FROM ora_pv_r) PIVOT (sum(v) s, count(*) c, min(v) m FOR b IN (0 AS b0, 3 AS b3, NULL AS bn, 7 AS b7));
CREATE VIEW ora_pv_q1 AS SELECT a, sum(CASE WHEN b = 0 THEN v END) b0_s, count(CASE WHEN b = 0 THEN 1 END) b0_c, min(CASE WHEN b = 0 THEN v END) b0_m,
  sum(CASE WHEN b = 3 THEN v END) b3_s, count(CASE WHEN b = 3 THEN 1 END) b3_c, min(CASE WHEN b = 3 THEN v END) b3_m,
  sum(CASE WHEN b IS NULL THEN v END) bn_s, count(CASE WHEN b IS NULL THEN 1 END) bn_c, min(CASE WHEN b IS NULL THEN v END) bn_m,
  sum(CASE WHEN b = 7 THEN v END) b7_s, count(CASE WHEN b = 7 THEN 1 END) b7_c, min(CASE WHEN b = 7 THEN v END) b7_m FROM ora_pv_r GROUP BY a;
CREATE VIEW ora_pv_p2 AS SELECT * FROM ora_pv_r PIVOT (avg(v) FOR (b, c) IN ((0, 1) AS x, (2, 2) AS y));
CREATE VIEW ora_pv_q2 AS SELECT a, w, avg(CASE WHEN b = 0 AND c = 1 THEN v END) x, avg(CASE WHEN b = 2 AND c = 2 THEN v END) y FROM ora_pv_r GROUP BY a, w;
CREATE VIEW ora_pv_p3 AS SELECT * FROM ora_pv_r UNPIVOT (val FOR n IN (b, v, w AS 'ww'));
CREATE VIEW ora_pv_q3 AS SELECT a, c, 'B' n, b val FROM ora_pv_r WHERE b IS NOT NULL UNION ALL
  SELECT a, c, 'V', v FROM ora_pv_r WHERE v IS NOT NULL UNION ALL SELECT a, c, 'ww', w FROM ora_pv_r;
SELECT 1 n, (SELECT count(*) FROM ora_pv_p1) cnt, (SELECT count(*) FROM (SELECT * FROM ora_pv_p1 EXCEPT ALL SELECT * FROM ora_pv_q1)) diff1,
  (SELECT count(*) FROM (SELECT * FROM ora_pv_q1 EXCEPT ALL SELECT * FROM ora_pv_p1)) diff2 FROM dual
UNION ALL SELECT 2, (SELECT count(*) FROM ora_pv_p2), (SELECT count(*) FROM (SELECT * FROM ora_pv_p2 EXCEPT ALL SELECT * FROM ora_pv_q2)),
  (SELECT count(*) FROM (SELECT * FROM ora_pv_q2 EXCEPT ALL SELECT * FROM ora_pv_p2)) FROM dual
UNION ALL SELECT 3, (SELECT count(*) FROM ora_pv_p3), (SELECT count(*) FROM (SELECT * FROM ora_pv_p3 EXCEPT ALL SELECT * FROM ora_pv_q3)),
  (SELECT count(*) FROM (SELECT * FROM ora_pv_q3 EXCEPT ALL SELECT * FROM ora_pv_p3)) FROM dual ORDER BY n;

DROP VIEW ora_pv_p1, ora_pv_q1, ora_pv_p2, ora_pv_q2, ora_pv_p3, ora_pv_q3, ora_pv_c1, ora_pv_c2, ora_pv_c3, ora_pv_v1, ora_pv_v2, ora_pv_v3;
DROP TABLE ora_pv, ora_pv_r;
