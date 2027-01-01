--
-- INSERT, UPDATE and DELETE on an inline view
--
CREATE TABLE iv_emp (id number PRIMARY KEY, name varchar2(20), sal number DEFAULT 7, dept number) WITH ROWID;
INSERT INTO iv_emp VALUES (1, 'a', 10, 1), (2, 'b', 20, 1), (3, 'c', 30, 2), (4, 'd', 40, 2);

UPDATE (SELECT id, name n, sal FROM iv_emp WHERE dept = 1) SET sal = sal + 1, n = n || 'x' WHERE id > 1;
UPDATE (SELECT id, name n, sal FROM iv_emp WHERE dept = 1) v SET v.sal = v.sal + 1 WHERE v.id = 1
  RETURNING id, n, v.sal, old.sal, new.sal;
-- drivers change a row of a result by its ROWID, which needn't be selected
UPDATE (SELECT * FROM iv_emp) SET name = 'z' WHERE ROWID = (SELECT ROWID FROM iv_emp WHERE id = 3) RETURNING *;
UPDATE (SELECT ROWID AS r, e.* FROM iv_emp e) SET name = 'zz' WHERE r = (SELECT ROWID FROM iv_emp WHERE id = 3)
  RETURNING id, name, CASE WHEN r = ROWID THEN 'same' END AS r;
UPDATE (SELECT id i, sal * 2 dbl, sal FROM iv_emp) AS x SET sal = dbl WHERE i = 3 RETURNING i, dbl, sal;
UPDATE (SELECT id, sal, dept FROM iv_emp) SET (sal, dept) = (SELECT MAX(sal), 9 FROM iv_emp) WHERE id = 4 RETURNING *;
UPDATE (SELECT id, sal FROM iv_emp ORDER BY sal DESC) SET sal = DEFAULT WHERE id = 4 RETURNING *;
UPDATE (SELECT id, sal FROM iv_emp WHERE id IN (SELECT MAX(id) FROM iv_emp)) SET sal = 98
  WHERE sal = (SELECT MIN(sal) FROM iv_emp) RETURNING *;
DELETE FROM (SELECT * FROM iv_emp WHERE dept = 2) WHERE id < 3;
DELETE (SELECT * FROM iv_emp WHERE dept = 2) x WHERE x.id = 3 RETURNING x.name;
-- FROM is optional
DELETE iv_emp WHERE id = 77;
DELETE iv_emp e WHERE e.id = 4;
INSERT INTO (SELECT id, dept FROM iv_emp) VALUES (5, 1);
INSERT INTO (SELECT id i, dept d FROM iv_emp) v (d, i) VALUES (1, 6) RETURNING i, d, v.*;
INSERT INTO (SELECT id i, dept d FROM iv_emp) SELECT id + 10, dept FROM iv_emp WHERE id > 1;
INSERT INTO (SELECT id, name FROM iv_emp) VALUES (7, 'p'), (8, 'q');
SELECT * FROM iv_emp ORDER BY id;
EXPLAIN (COSTS OFF) UPDATE (SELECT id, sal FROM iv_emp WHERE dept = 1) v SET sal = 5 WHERE id = 3;

-- WITH CHECK OPTION and WITH READ ONLY
INSERT INTO (SELECT id i, dept d FROM iv_emp WHERE dept = 1 WITH CHECK OPTION) VALUES (100, 1);
INSERT INTO (SELECT id i, dept d FROM iv_emp WHERE dept = 1 WITH CHECK OPTION) v VALUES (101, 2);
INSERT INTO (SELECT id i FROM iv_emp WHERE dept IN (SELECT 1 FROM DUAL) WITH CHECK OPTION) v VALUES (101);
UPDATE (SELECT id i, dept d FROM iv_emp WHERE dept = 1 WITH CHECK OPTION) v SET d = 2 WHERE i = 1;
UPDATE (SELECT id i, dept d FROM iv_emp WHERE dept = 1 WITH CHECK OPTION) v SET i = 102 WHERE i = 100;
DELETE (SELECT id i, dept d FROM iv_emp WHERE dept = 1 WITH CHECK OPTION) WHERE i = 102;
DELETE (SELECT id i, dept d FROM iv_emp WHERE dept = 1 WITH READ ONLY);

-- the same result as with a view
CREATE TABLE iv_a AS SELECT level id, MOD(level, 7) g, level * 3 v FROM DUAL CONNECT BY level <= 500;
CREATE TABLE iv_b AS SELECT * FROM iv_a;
CREATE VIEW iv_view AS SELECT id i, v w, v + g s, g FROM iv_b WHERE g IN (1, 2, 5);
UPDATE (SELECT id i, v w, v + g s, g FROM iv_a WHERE g IN (1, 2, 5)) SET w = s + 1, g = g + 1 WHERE MOD(s, 2) = 0;
UPDATE iv_view SET w = s + 1, g = g + 1 WHERE MOD(s, 2) = 0;
DELETE (SELECT id i, v w, v + g s, g FROM iv_a WHERE g IN (1, 2, 5)) WHERE s BETWEEN 200 AND 400;
DELETE iv_view WHERE s BETWEEN 200 AND 400;
SELECT COUNT(*), SUM(v) FROM iv_a;
SELECT COUNT(*) FROM (SELECT * FROM iv_a MINUS SELECT * FROM iv_b);
SELECT COUNT(*) FROM (SELECT * FROM iv_b MINUS SELECT * FROM iv_a);

-- on a view, also with conditions of its own
UPDATE (SELECT * FROM iv_view WHERE i < 10) SET w = 0 WHERE g = 5 RETURNING *;
CREATE OR REPLACE VIEW iv_ro AS SELECT id, v FROM iv_b WITH READ ONLY;
UPDATE (SELECT * FROM iv_ro) SET v = 0;
DROP VIEW iv_ro;
DROP VIEW iv_view;
DROP TABLE iv_a;
DROP TABLE iv_b;

-- an inline view in an inline view
UPDATE (SELECT i, s2 FROM (SELECT id i, sal s2, dept d, sal + 1 p FROM iv_emp WHERE dept = 1) WHERE p > 2) SET s2 = s2 + 1
  WHERE i = 1 RETURNING *, ROWID IS NOT NULL;
DELETE (SELECT * FROM (SELECT id, dept d FROM iv_emp e WHERE e.id IN (SELECT 16 FROM DUAL)) WHERE d = 1) RETURNING *;
UPDATE (SELECT * FROM (SELECT id i, sal + 1 p FROM iv_emp)) SET p = 1;
UPDATE (SELECT * FROM (SELECT id i, sal FROM iv_emp WHERE ROWNUM < 3)) SET sal = 1;
UPDATE (SELECT * FROM (SELECT DISTINCT sal FROM iv_emp)) SET sal = 1;

-- errors
UPDATE (SELECT id i, sal * 2 dbl FROM iv_emp) SET dbl = 1;
UPDATE (SELECT id i FROM iv_emp) SET sal = 1;
UPDATE (SELECT id i, sal FROM iv_emp) SET sal = 1 WHERE dept = 1;
UPDATE (SELECT id, sal, sal FROM iv_emp) SET sal = 1;
UPDATE (SELECT id, sal a, sal b FROM iv_emp) SET a = 1, b = 2;
INSERT INTO (SELECT id i, id + 1 j FROM iv_emp) VALUES (1, 3);
UPDATE (SELECT a.id i, b.dept d FROM iv_emp a, iv_emp b WHERE a.dept = b.dept) SET d = 2;
DELETE (SELECT a.id i, b.dept d FROM iv_emp a JOIN iv_emp b ON a.id = b.id);
INSERT INTO (SELECT a.id i, b.dept d FROM iv_emp a, iv_emp b) VALUES (1, 2);
UPDATE (SELECT DISTINCT dept FROM iv_emp) SET dept = 2;
UPDATE (SELECT dept, COUNT(*) c FROM iv_emp GROUP BY dept) SET dept = 2;
UPDATE (SELECT dept FROM iv_emp UNION SELECT 1 FROM DUAL) SET dept = 2;
UPDATE (SELECT id, sal FROM iv_emp WHERE ROWNUM <= 2) SET sal = 2;
UPDATE (SELECT id, sal FROM iv_emp CONNECT BY PRIOR id = dept) SET sal = 2;
UPDATE (SELECT 1 a FROM DUAL) SET a = 2;
UPDATE (SELECT id, sal FROM iv_emp FOR UPDATE) SET sal = 1;
UPDATE (SELECT id, sal FROM iv_emp) SET sal = 1 WHERE CURRENT OF c;
UPDATE (SELECT id, sal FROM iv_nothing) SET sal = 1;
INSERT ALL INTO (SELECT id FROM iv_emp) VALUES (1) SELECT 1 FROM DUAL;
-- ROWNUM in a view
CREATE VIEW iv_rownum AS SELECT id, sal FROM iv_emp WHERE ROWNUM <= 2;
UPDATE iv_rownum SET sal = 0;
DROP VIEW iv_rownum;

-- bind variables and RETURNING INTO
DECLARE
  d number := 1; m number := 1000; x number; n varchar2(20); r ROWID;
  TYPE nums IS TABLE OF number; l nums;
BEGIN
  SELECT ROWID INTO r FROM iv_emp WHERE id = 1;
  UPDATE (SELECT id, sal s, name FROM iv_emp WHERE dept = d) SET s = s + m WHERE ROWID = r RETURNING s, name INTO x, n;
  RAISE NOTICE '% %', x, n;
  EXECUTE IMMEDIATE 'UPDATE (SELECT id, sal s FROM iv_emp WHERE dept = :1) SET s = s + :2 WHERE id = :3 RETURNING s INTO :4'
    USING d, m, 1 RETURNING INTO x;
  RAISE NOTICE '%', x;
  INSERT INTO (SELECT id, sal FROM iv_emp WHERE dept = d) VALUES (200, m) RETURNING sal INTO x;
  RAISE NOTICE '%', x;
  DELETE (SELECT id i, dept FROM iv_emp WHERE dept = d) WHERE i > 1 RETURNING i BULK COLLECT INTO l;
  RAISE NOTICE '% rows, % elements', SQL%ROWCOUNT, l.COUNT;
  DELETE iv_emp WHERE id = 200;
  RAISE NOTICE '%', SQL%ROWCOUNT;
END;
/

-- rights are those of the user
CREATE USER regress_iv_user;
GRANT USAGE ON SCHEMA public TO regress_iv_user;
GRANT SELECT (id, sal), UPDATE (sal) ON iv_emp TO regress_iv_user;
SET ROLE regress_iv_user;
UPDATE (SELECT id, sal FROM iv_emp) SET sal = 1 WHERE id = 1 RETURNING *;
UPDATE (SELECT id, sal FROM iv_emp) SET id = 1 WHERE id = 1;
UPDATE (SELECT id, sal FROM iv_emp WHERE dept = 1) SET sal = 1 WHERE id = 1;
UPDATE (SELECT id, sal FROM iv_emp) SET sal = 1 WHERE ROWID IS NOT NULL;
UPDATE (SELECT id, sal, name FROM iv_emp) SET sal = 1 WHERE id = 1;
DELETE (SELECT id, sal FROM iv_emp) WHERE id = 1;
INSERT INTO (SELECT id, sal FROM iv_emp) VALUES (1, 2);
RESET ROLE;
-- row security
CREATE POLICY p1 ON iv_emp USING (dept = 1);
ALTER TABLE iv_emp ENABLE ROW LEVEL SECURITY;
INSERT INTO iv_emp VALUES (50, 'rls', 1, 2);
SET ROLE regress_iv_user;
UPDATE (SELECT id, sal FROM iv_emp) SET sal = 2 WHERE id IN (1, 50) RETURNING *;
RESET ROLE;
ALTER TABLE iv_emp DISABLE ROW LEVEL SECURITY;

-- triggers, partitions and temporary tables
CREATE TABLE iv_part (id number, k number, v number) PARTITION BY RANGE (k)
  (PARTITION p1 VALUES LESS THAN (10), PARTITION p2 VALUES LESS THAN (20));
INSERT INTO iv_part VALUES (1, 5, 0), (2, 15, 0);
CREATE OR REPLACE TRIGGER iv_trg BEFORE UPDATE ON iv_part FOR EACH ROW
BEGIN
  :NEW.v := :OLD.k + :NEW.k;
END;
/
UPDATE (SELECT id, k FROM iv_part) SET k = 12 WHERE id = 1 RETURNING *;
UPDATE (SELECT id, v FROM iv_part PARTITION (p2)) SET v = 1 WHERE id = 2 RETURNING *;
DELETE (SELECT * FROM iv_part PARTITION (p1));
SELECT * FROM iv_part ORDER BY id;
CREATE TEMPORARY TABLE iv_tmp (a number, b number);
INSERT INTO (SELECT b, a FROM iv_tmp) VALUES (1, 2);
UPDATE (SELECT b FROM iv_tmp t WHERE t.a = 2) SET b = 3;
SELECT * FROM iv_tmp;
DROP TABLE iv_tmp;

-- the command on the table is stored in a rule
CREATE TABLE iv_log (n number);
CREATE RULE iv_rule AS ON INSERT TO iv_log DO INSTEAD
  UPDATE (SELECT id i, sal s FROM iv_emp WHERE dept = 1) SET s = s + NEW.n WHERE i = 1;
SELECT pg_get_ruledef(oid) FROM pg_rewrite WHERE rulename = 'iv_rule';
INSERT INTO iv_log VALUES (5);
SELECT id, sal FROM iv_emp WHERE id = 1;
CREATE RULE iv_rule2 AS ON DELETE TO iv_log DO INSTEAD
  UPDATE (SELECT dept FROM iv_emp WHERE dept = 1 WITH CHECK OPTION) SET dept = 1;

-- common table expressions
WITH x AS (UPDATE (SELECT id, sal FROM iv_emp WHERE dept = 1) SET sal = 0 RETURNING id, sal) SELECT * FROM x ORDER BY id;
WITH w AS (SELECT 1 AS k FROM DUAL)
  UPDATE (SELECT id, sal FROM iv_emp WHERE dept IN (SELECT k FROM w)) SET sal = 3 WHERE id = 1 RETURNING *;

DROP TABLE iv_log;
DROP TABLE iv_part;
DROP TABLE iv_emp;
REVOKE ALL ON SCHEMA public FROM regress_iv_user;
DROP USER regress_iv_user;

-- Inline views that reorder, leave out, duplicate and compute columns, over a
-- table with generated, default and dropped columns, and over a view
CREATE TABLE ora_iv_odd (d1 number, a number, b number DEFAULT 5,
  c number GENERATED ALWAYS AS (a * 2) STORED, d number, e varchar2(10) DEFAULT 'dflt');
ALTER TABLE ora_iv_odd DROP COLUMN d1;
CREATE VIEW ora_iv_oddv AS SELECT e, d AS x, a, a AS a2 FROM ora_iv_odd WHERE a < 100 WITH CHECK OPTION;
INSERT INTO (SELECT e, d x, a, b, c, d + 1 dd, a a2 FROM ora_iv_odd WHERE a < 100 WITH CHECK OPTION) (x, a)
  VALUES (1, 2) RETURNING a, x, dd;
INSERT INTO (SELECT d, a FROM ora_iv_odd) VALUES (1, 3);
INSERT INTO (SELECT k, ue, e FROM (SELECT upper(e) ue, e, a k FROM ora_iv_oddv)) (k, e)
  VALUES (5, 'x') RETURNING k, ue, e;
INSERT INTO (SELECT k, e FROM (SELECT e, a k FROM ora_iv_oddv)) (k, e) VALUES (500, 'x');
UPDATE (SELECT e, d x, a, c, d + 1 dd, a a2 FROM ora_iv_odd WHERE a < 100)
  SET x = x + 10, e = a || 'u' WHERE a2 = 2 RETURNING dd, e, c;
UPDATE (SELECT e, a, b FROM ora_iv_odd) SET b = 1 WHERE a = 3;
UPDATE (SELECT e, a, b FROM ora_iv_odd) SET b = DEFAULT, e = NULL WHERE a = 3;
UPDATE (SELECT x, e FROM ora_iv_oddv WHERE a = 2) SET e = 'viaview' RETURNING x, e;
SELECT * FROM ora_iv_odd ORDER BY a;
-- refused
UPDATE (SELECT a, a a2 FROM ora_iv_odd) SET a = 1, a2 = 2;
UPDATE (SELECT c FROM ora_iv_odd) SET c = 1;
UPDATE (SELECT a2 FROM ora_iv_oddv) SET a2 = 200 WHERE a2 = 5;
UPDATE (SELECT a FROM ora_iv_odd WHERE a < 10 WITH CHECK OPTION) SET a = a + 50 WHERE a = 5;
DELETE FROM (SELECT k FROM (SELECT a k, e FROM ora_iv_oddv) WHERE e = 'x') RETURNING k;
DROP VIEW ora_iv_oddv;
DROP TABLE ora_iv_odd;

-- Partitions
CREATE TABLE ora_iv_part (id number, k number, s varchar2(20)) PARTITION BY LIST (k);
CREATE TABLE ora_iv_part1 PARTITION OF ora_iv_part FOR VALUES IN (1);
CREATE TABLE ora_iv_part2 PARTITION OF ora_iv_part FOR VALUES IN (2);
INSERT INTO (SELECT s, id x, k FROM ora_iv_part) (k, x) VALUES (1, 1);
INSERT INTO (SELECT s, id x, k FROM ora_iv_part) (k, x) VALUES (1, 2);
UPDATE (SELECT s, k, id FROM ora_iv_part WHERE k = 1) SET k = 2, s = 'moved' WHERE id = 1 RETURNING s, k, id;
UPDATE (SELECT s, k, id FROM ora_iv_part WHERE k = 1 WITH CHECK OPTION) v SET k = 2 WHERE id = 2;
SELECT tableoid::regclass, * FROM ora_iv_part ORDER BY id;
DROP TABLE ora_iv_part;
