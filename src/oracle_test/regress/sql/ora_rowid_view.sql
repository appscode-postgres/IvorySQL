--
-- The ROWID of views and subqueries in FROM: as in Oracle, a view on one table
-- passes on the ROWIDs of the table's rows
--
CREATE SCHEMA rowid_view;
SET search_path = rowid_view, public;
SET ivorysql.default_with_rowids = on;
CREATE TABLE t (id int PRIMARY KEY, v varchar2(10), g int);
CREATE TABLE p (id int, v varchar2(10), g int) WITHOUT ROWID;
INSERT INTO t SELECT i, 'v' || i, i % 3 FROM generate_series(1, 9) i;
INSERT INTO p SELECT * FROM t;
CREATE VIEW vt AS SELECT id, v FROM t WHERE id > 2;
CREATE VIEW vp AS SELECT id + 0 AS i, id, v FROM p WHERE id > 2;
CREATE VIEW vv AS SELECT v, id FROM vt WHERE id < 8;
CREATE VIEW vb WITH (security_barrier) AS SELECT id, v FROM t;
CREATE VIEW vg AS SELECT g, count(*) AS n FROM t GROUP BY g;
CREATE VIEW vd AS SELECT DISTINCT g FROM t;
CREATE VIEW vj AS SELECT t.id FROM t, p WHERE t.id = p.id;
CREATE VIEW vu AS SELECT id FROM t UNION ALL SELECT id FROM p;
CREATE VIEW vs AS SELECT id, rowid AS rid, (SELECT count(*) FROM vt) n FROM vv;
-- the same as of the table
SELECT count(*) FROM vt JOIN t ON t.id = vt.id WHERE vt.rowid = t.rowid;
SELECT count(*) FROM vp JOIN p ON p.id = vp.id WHERE vp.rowid = p.rowid;
SELECT count(*) FROM vv, t WHERE vv.rowid = t.rowid AND vv.id = t.id;
SELECT count(*) FROM vb, t WHERE vb.rowid = t.rowid AND vb.id = t.id;
SELECT count(*) FROM vs, t WHERE vs.rowid = t.rowid AND vs.rid = t.rowid AND vs.id = t.id;
SELECT * FROM vv ORDER BY id;
SELECT x, x.rowid IS NOT NULL AS r FROM vb x WHERE id < 3 ORDER BY id;
SELECT x, x.rowid IS NOT NULL AS r FROM vt x WHERE id < 4 ORDER BY id;
SELECT to_json(x) FROM vb x WHERE id < 3 AND rowid IS NOT NULL ORDER BY id;
SELECT id FROM vt WHERE rowid = (SELECT max(rowid) FROM vv);
-- plans go to the row
SET enable_seqscan = off;
EXPLAIN (COSTS OFF) SELECT * FROM vp WHERE rowid = (SELECT max(rowid) FROM p);
-- the name of the index has the number of the table
CREATE FUNCTION plan_has(query text, what text) RETURNS boolean LANGUAGE plpgsql AS $$
DECLARE l text;
BEGIN
  FOR l IN EXECUTE 'EXPLAIN ' || query LOOP
    IF l LIKE '%' || what || '%' THEN RETURN true; END IF;
  END LOOP;
  RETURN false;
END $$;
/
-- (a value from a subquery could be a leak in the one with the security barrier)
SELECT plan_has('SELECT * FROM vt WHERE rowid = (SELECT max(rowid) FROM t)', 'Index Scan using t_') AS vt,
  plan_has('SELECT * FROM vb WHERE rowid = ''AAAEAAAAAAAAAAAAAB''', 'Index Scan using t_') AS vb;
EXPLAIN (COSTS OFF, VERBOSE) SELECT id, rowid FROM vb;
EXPLAIN (COSTS OFF, VERBOSE) SELECT id, rowid FROM vb OFFSET 0;
RESET enable_seqscan;
-- outer joins, subqueries at other levels
SELECT t.id, vt.rowid IS NULL AS null FROM t LEFT JOIN vt ON vt.id = t.id ORDER BY 1 FETCH FIRST 4 ROWS ONLY;
SELECT id FROM t WHERE EXISTS (SELECT 1 FROM vt WHERE vt.rowid = t.rowid) ORDER BY 1;
SELECT id, (SELECT count(*) FROM t x WHERE x.rowid = vt.rowid) n FROM vt ORDER BY 1 FETCH FIRST 2 ROWS ONLY;
-- sorted by columns that the view or subquery doesn't have
CREATE VIEW vo AS SELECT id, v FROM t ORDER BY g, v COLLATE "C" DESC;
CREATE VIEW voo AS SELECT v, id FROM vo ORDER BY id + 1 DESC, v || 'x';
CREATE VIEW vf AS SELECT id FROM t ORDER BY g DESC, v FETCH FIRST 4 ROWS ONLY;
CREATE VIEW vw AS SELECT id, row_number() OVER (PARTITION BY g ORDER BY v DESC) AS n FROM t ORDER BY g, v;
SELECT vo.id, vo.rowid = t.rowid AS same FROM vo, t WHERE t.id = vo.id AND vo.id < 4 ORDER BY 1;
SELECT voo.id, voo.rowid = t.rowid AS same FROM voo, t WHERE t.id = voo.id AND voo.id < 4 ORDER BY 1;
SELECT x.v, x.rowid = t.rowid AS same FROM (SELECT v, id FROM t ORDER BY g DESC, id + 1) x, t
  WHERE t.id = x.id AND x.id < 4 ORDER BY t.id;
SELECT x.*, rowid IS NOT NULL AS has FROM (SELECT v FROM t ORDER BY g, id) x;
SELECT x, x.rowid IS NOT NULL AS has FROM voo x WHERE id < 3;
SELECT v FROM (SELECT v FROM t ORDER BY g, id) ORDER BY rowid DESC FETCH FIRST 2 ROWS ONLY;
SELECT count(*), count(DISTINCT rowid) FROM (SELECT v FROM vo ORDER BY id);
SELECT id FROM vf WHERE rowid IN (SELECT rowid FROM t) ORDER BY id;
SELECT id FROM vf WHERE rowid = (SELECT rowid FROM t WHERE id = 1);
WITH w AS (SELECT id, v FROM vo) SELECT x.id, x.rowid = t.rowid AS same
  FROM (SELECT id FROM vo ORDER BY v) x JOIN w ON w.id = x.id JOIN t ON t.id = x.id WHERE x.id < 3 ORDER BY 1;
SELECT rowid IS NOT NULL FROM (SELECT v FROM vo ORDER BY id) WHERE v = 'v1'
  UNION ALL SELECT rowid IS NOT NULL FROM (SELECT v FROM t ORDER BY g) WHERE v = 'v2';
SELECT g, max(r) IS NOT NULL AS has FROM (SELECT g, x.rowid AS r FROM (SELECT g FROM t ORDER BY id) x) GROUP BY g ORDER BY g;
-- window functions: a condition on the ROWID doesn't change what they count
SELECT id, n FROM vw WHERE rowid = (SELECT rowid FROM t WHERE id = 1);
SELECT x.id, x.n FROM (SELECT id, row_number() OVER (ORDER BY g, id) AS n FROM t ORDER BY g, id) x
  WHERE x.rowid = (SELECT rowid FROM t WHERE id = 4);
SELECT x.id, x.n FROM (SELECT id, count(*) OVER (PARTITION BY g) AS n FROM t) x
  WHERE x.rowid = (SELECT rowid FROM t WHERE id = 4);
-- row locks, changes and cursors
SELECT x.id FROM (SELECT id FROM t ORDER BY g, v) x WHERE x.rowid = (SELECT rowid FROM t WHERE id = 2) FOR UPDATE;
SELECT vo.id FROM vo, p WHERE p.id = vo.id AND vo.rowid = (SELECT rowid FROM t WHERE id = 2) FOR UPDATE OF vo;
SELECT vo.id FROM vo, p WHERE p.id = vo.id AND vo.rowid = (SELECT rowid FROM t WHERE id = 2) FOR UPDATE OF p;
UPDATE t SET v = 'o' WHERE rowid IN (SELECT rowid FROM vo WHERE id = 1) RETURNING id, v;
UPDATE vo SET v = 'vo' WHERE rowid = (SELECT rowid FROM voo WHERE id = 1) RETURNING id, v;
UPDATE (SELECT id, v FROM t ORDER BY g, v) SET v = 'v1' WHERE rowid = (SELECT rowid FROM t WHERE id = 1);
DELETE FROM (SELECT v FROM p ORDER BY id) WHERE rowid = (SELECT rowid FROM p WHERE id = 9);
DECLARE
  CURSOR c IS SELECT id FROM (SELECT id FROM t ORDER BY g, v) x WHERE x.rowid IS NOT NULL AND id < 3 FOR UPDATE;
  CURSOR d IS SELECT x.rowid AS r, x.v FROM (SELECT v FROM t ORDER BY id DESC) x;
  n int := 0;
BEGIN
  FOR x IN c LOOP UPDATE t SET v = 'c' || id WHERE CURRENT OF c; END LOOP;
  FOR x IN d LOOP UPDATE t SET v = 'v' || id WHERE rowid = x.r AND v LIKE 'c%'; n := n + SQL%ROWCOUNT; END LOOP;
  RAISE NOTICE '% rows', n;
END;
/
SELECT id, v FROM t WHERE id < 4 ORDER BY id;
EXPLAIN (COSTS OFF, VERBOSE) SELECT v, rowid FROM (SELECT v FROM t ORDER BY g, id);
DROP VIEW vw, vf, voo, vo;
-- changes
UPDATE vt SET v = 'new' WHERE rowid = (SELECT rowid FROM vt WHERE id = 3) RETURNING id, v, rowid = (SELECT rowid FROM t WHERE id = 3) AS same;
UPDATE vv SET v = 'vv' WHERE rowid = (SELECT rowid FROM t WHERE id = 4) RETURNING *;
DELETE FROM vp WHERE rowid = (SELECT rowid FROM p WHERE id = 5) RETURNING id, v;
INSERT INTO vt VALUES (20, 'ins') RETURNING id, rowid IS NOT NULL;
MERGE INTO vt USING (SELECT rowid AS r FROM t WHERE id = 6) s ON (vt.rowid = s.r) WHEN MATCHED THEN UPDATE SET v = 'merged';
SELECT * FROM t WHERE v LIKE '%e%' OR v LIKE 'vv' ORDER BY id;
-- an old ROWID
DECLARE
  r ROWID; n int;
BEGIN
  SELECT rowid INTO r FROM vp WHERE id = 7;
  UPDATE vp SET v = 'a' WHERE rowid = r;
  UPDATE vp SET v = 'b' WHERE rowid = r;
  RAISE NOTICE '% row', SQL%ROWCOUNT;
  FOR x IN (SELECT rowid AS r, v.* FROM vt v FOR UPDATE) LOOP UPDATE vt SET v = x.id WHERE rowid = x.r; END LOOP;
END;
/
SELECT * FROM vt ORDER BY id;
-- INSTEAD OF
CREATE FUNCTION tr() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN RAISE NOTICE '% %', OLD, NEW; RETURN NEW; END $$;
/
CREATE VIEW vi AS SELECT id, v FROM t;
CREATE TRIGGER tr INSTEAD OF UPDATE ON vi FOR EACH ROW EXECUTE FUNCTION tr();
UPDATE vi SET v = 'x' WHERE rowid = (SELECT rowid FROM t WHERE id = 1);
UPDATE vi SET v = 'y' WHERE id = 1 RETURNING id;
-- no ROWID
SELECT rowid FROM vg;
SELECT vd.rowid FROM vd;
SELECT rowid FROM vj;
SELECT rowid FROM vu;
-- a column of its own has precedence
SET ivorysql.compatible_mode = pg;
CREATE VIEW rowid_view.vown AS SELECT id AS rowid, v FROM rowid_view.t;
RESET ivorysql.compatible_mode;
SET search_path = rowid_view, public;
SELECT rowid, v FROM vown WHERE rowid = 2;
-- rights: any column of the view, and the owner needs one of the table
CREATE USER regress_rowid_view_user;
GRANT USAGE ON SCHEMA rowid_view TO regress_rowid_view_user;
GRANT SELECT (id) ON vt TO regress_rowid_view_user;
SET ROLE regress_rowid_view_user;
SELECT count(rowid) FROM vt;
SELECT rowid FROM vb;
RESET ROLE;
-- definitions
SELECT pg_get_viewdef('vs'::regclass);
SET ivorysql.compatible_mode = pg;
SET search_path = rowid_view, public;
SELECT count(*) FROM (SELECT vt.rowid FROM vt) x;
SELECT rowid FROM vt;
RESET ivorysql.compatible_mode;
SET search_path = rowid_view, public;
CREATE OR REPLACE VIEW vv AS SELECT max(v)::varchar2(10) AS v, max(id) AS id FROM vt;
SELECT * FROM vs;
SELECT pg_get_viewdef('vs'::regclass);
--
-- Subqueries in FROM
--
TRUNCATE t, p;
INSERT INTO t SELECT i, 'v' || i, i % 3 FROM generate_series(1, 9) i;
INSERT INTO p SELECT * FROM t;
SELECT count(*) FROM (SELECT id FROM t) x, t WHERE x.rowid = t.rowid AND x.id = t.id;
SELECT count(*) FROM (SELECT id FROM (SELECT * FROM p WHERE id > 1)) x, p WHERE x.rowid = p.rowid AND x.id = p.id;
SELECT x, rowid IS NULL FROM (SELECT id FROM p ORDER BY id DESC FETCH FIRST 2 ROWS ONLY) x;
SELECT x FROM (SELECT id, v FROM t WHERE rownum < 3) x WHERE rowid IS NOT NULL;
SELECT id, rowid IS NULL FROM (SELECT rownum rn, a.* FROM (SELECT id, rowid AS rid FROM p ORDER BY id) a) WHERE rn BETWEEN 2 AND 3;
SELECT g, count(rowid) FROM (SELECT * FROM t) GROUP BY g ORDER BY g;
SELECT rowid = min(rowid) OVER () FROM (SELECT * FROM t ORDER BY id) FETCH FIRST 1 ROW ONLY;
SELECT count(*) FROM (SELECT rowid FROM (SELECT * FROM t) GROUP BY rowid);
SELECT rowid FROM (SELECT g FROM t GROUP BY g);
SELECT rowid FROM (SELECT t.id FROM t, p);
SELECT rowid FROM (SELECT id FROM t) a, (SELECT id FROM p) b;
SELECT a.id FROM (SELECT id FROM t) a LEFT JOIN (SELECT id FROM p WHERE id < 8) b ON a.id = b.id WHERE b.rowid IS NULL ORDER BY 1;
SELECT max(rowid) IS NOT NULL FROM (SELECT 1 FROM t);
-- changes through a subquery, also of a table without the number
DECLARE r ROWID;
BEGIN
  SELECT rowid INTO r FROM (SELECT * FROM p WHERE id = 3);
  UPDATE (SELECT id, v FROM p) SET v = 'a' WHERE rowid = r;
  UPDATE (SELECT id, v FROM p) SET v = v || 'b' WHERE rowid = r RETURNING rowid INTO r;
  RAISE NOTICE '%', SQL%ROWCOUNT;
  DELETE FROM (SELECT id, v FROM p) WHERE rowid = r;
  RAISE NOTICE '%', SQL%ROWCOUNT;
END;
/
-- definitions, in both modes
CREATE VIEW w1 AS SELECT x.id, x.rowid AS r FROM (SELECT id FROM t) x;
CREATE VIEW w2 AS SELECT rowid AS r, id FROM (SELECT id FROM (SELECT * FROM p) y) x;
CREATE VIEW w3 AS SELECT w1.id, w1.rowid AS r FROM w1, p WHERE w1.id = p.id AND w1.rowid IS NOT NULL;
SELECT pg_get_viewdef('w1'::regclass), pg_get_viewdef('w2'::regclass), pg_get_viewdef('w3'::regclass);
SELECT count(*) FROM w1 JOIN t USING (id) WHERE w1.r = t.rowid AND w1.rowid = t.rowid;
SELECT count(r) FROM w3;
SET ivorysql.compatible_mode = pg;
SET search_path = rowid_view, public;
CREATE VIEW w4 AS SELECT x.id, x.rowid AS r FROM (SELECT id FROM t) x;
CREATE VIEW w5 AS SELECT x.rowid AS r, x.id FROM (SELECT y.id FROM (SELECT p.id FROM p) y) x;
CREATE VIEW w6 AS SELECT w1.id, w1.rowid AS r FROM w1, p WHERE w1.id = p.id AND w1.rowid IS NOT NULL;
SELECT count(r) FROM w5;
SELECT count(r) FROM w6;
RESET ivorysql.compatible_mode;
SET search_path = rowid_view, public;
EXPLAIN (VERBOSE, COSTS OFF) SELECT id, rowid FROM (SELECT id FROM t OFFSET 0);
RESET ivorysql.default_with_rowids;
RESET search_path;
SET client_min_messages = warning;
DROP SCHEMA rowid_view CASCADE;
DROP USER regress_rowid_view_user;
