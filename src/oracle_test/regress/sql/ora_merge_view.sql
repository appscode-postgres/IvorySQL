--
-- MERGE and INSERT ALL into views whose columns differ from the table's
--

-- Reordered and left-out columns, with a source of any width
CREATE TABLE ora_mv_t (id number, s varchar2(20), z number DEFAULT 7);
INSERT INTO ora_mv_t VALUES (1, 'a', 1);
INSERT INTO ora_mv_t VALUES (2, 'b', 2);
CREATE VIEW ora_mv_swap AS SELECT s, id FROM ora_mv_t;
CREATE VIEW ora_mv_expr AS SELECT z * 2 AS dbl, s, id FROM ora_mv_t;

MERGE INTO ora_mv_swap a USING (SELECT 1 AS id, 'y' AS s FROM dual) b ON (a.id = b.id)
  WHEN MATCHED THEN UPDATE SET a.s = b.s
  WHEN NOT MATCHED THEN INSERT (id, s) VALUES (b.id, b.s);
MERGE INTO ora_mv_swap a USING (SELECT 3 AS id, 'n' AS s, 10 AS q, 20 AS r FROM dual) b ON (a.id = b.id)
  WHEN MATCHED THEN UPDATE SET a.s = b.s
  WHEN NOT MATCHED THEN INSERT (id, s) VALUES (b.id, b.s);
SELECT * FROM ora_mv_t ORDER BY id;
-- a computed column is only refused if it is assigned
MERGE INTO ora_mv_expr a USING (SELECT 1 AS id, 'e' AS s FROM dual) b ON (a.id = b.id)
  WHEN MATCHED THEN UPDATE SET a.s = b.s
  WHEN NOT MATCHED THEN INSERT (id, s) VALUES (b.id, b.s);
MERGE INTO ora_mv_expr a USING (SELECT 1 AS id, 'e' AS s FROM dual) b ON (a.id = b.id)
  WHEN MATCHED THEN UPDATE SET dbl = 1;
-- the DELETE clause sees the updated row
MERGE INTO ora_mv_swap a USING (SELECT level AS id, 'x' AS s, 5 AS q FROM dual CONNECT BY level <= 2) b ON (a.id = b.id)
  WHEN MATCHED THEN UPDATE SET a.s = b.s || b.id DELETE WHERE a.s = 'x2';
SELECT * FROM ora_mv_t ORDER BY id;

-- Generated, default, dropped and duplicated columns, a check option, and a
-- view on the view
CREATE TABLE ora_mv_g (d1 number, a number, b number DEFAULT 5,
  c number GENERATED ALWAYS AS (a * 2) STORED, d number, e varchar2(10) DEFAULT 'dflt');
ALTER TABLE ora_mv_g DROP COLUMN d1;
CREATE VIEW ora_mv_gv AS SELECT e, d AS x, a, b, c, d + 1 AS dd, a AS a2
  FROM ora_mv_g WHERE a < 100 WITH CHECK OPTION;
CREATE VIEW ora_mv_gv2 AS SELECT b AS bb, upper(e) AS ue, a AS k, e
  FROM ora_mv_gv WHERE a > 0 WITH CASCADED CHECK OPTION;
INSERT INTO ora_mv_g (a, d) VALUES (1, 1);
MERGE INTO ora_mv_gv t USING (SELECT level AS n, 'v' || level AS v FROM dual CONNECT BY level <= 2) s ON (t.a = s.n)
  WHEN MATCHED THEN UPDATE SET t.e = s.v, t.b = 6
  WHEN NOT MATCHED THEN INSERT (a, x, e) VALUES (s.n, s.n * 10, s.v);
MERGE INTO ora_mv_gv2 t USING (SELECT 2 AS n, 'w' AS v, 1 AS z1, 2 AS z2, 3 AS z3, 4 AS z4, 5 AS z5, 6 AS z6 FROM dual) s ON (t.k = s.n)
  WHEN MATCHED THEN UPDATE SET e = s.v, bb = 77
  WHEN NOT MATCHED THEN INSERT (k, e) VALUES (s.n, s.v)
  RETURNING merge_action(), t.*, s.v;
MERGE INTO ora_mv_gv2 t USING (SELECT 9 AS n, 'w' AS v FROM dual) s ON (t.k = s.n)
  WHEN NOT MATCHED THEN INSERT (k, e) VALUES (s.n, s.v)
  RETURNING merge_action(), t.*, s.v;
SELECT * FROM ora_mv_g ORDER BY a;
-- refused
MERGE INTO ora_mv_gv t USING (SELECT 500 AS n FROM dual) s ON (t.a = s.n)
  WHEN NOT MATCHED THEN INSERT (x, a) VALUES (1, s.n);
MERGE INTO ora_mv_gv2 t USING (SELECT 10 AS n FROM dual) s ON (t.k = s.n)
  WHEN NOT MATCHED THEN INSERT (k) VALUES (-1);
MERGE INTO ora_mv_gv t USING (SELECT 1 AS n FROM dual) s ON (t.a = s.n)
  WHEN MATCHED THEN UPDATE SET c = 1;
MERGE INTO ora_mv_gv t USING (SELECT 1 AS n FROM dual) s ON (t.x = s.n)
  WHEN MATCHED THEN UPDATE SET a = 2, a2 = 2;
-- the default of the table's column must not become a null
MERGE INTO ora_mv_gv t USING (SELECT 1 AS n FROM dual) s ON (t.a = s.n)
  WHEN MATCHED THEN UPDATE SET b = DEFAULT;
UPDATE ora_mv_gv SET b = DEFAULT;
ALTER VIEW ora_mv_gv ALTER COLUMN b SET DEFAULT 8;
UPDATE ora_mv_gv SET b = DEFAULT WHERE a = 1;
SELECT * FROM ora_mv_g ORDER BY a;
-- INSERT ALL
INSERT ALL INTO ora_mv_gv (x, a) VALUES (n, n + 20)
  INTO ora_mv_gv2 (k, e) VALUES (n + 30, 'q' || n)
  INTO ora_mv_gv (e, b, a) VALUES ('z', DEFAULT, n + 40)
  SELECT level AS n FROM dual CONNECT BY level <= 2;
SELECT * FROM ora_mv_g WHERE a > 20 ORDER BY a;
INSERT ALL INTO ora_mv_gv (x, a) VALUES (n, 100) SELECT 1 AS n FROM dual;
INSERT ALL INTO ora_mv_gv (dd) VALUES (n) SELECT 1 AS n FROM dual;
INSERT ALL INTO ora_mv_gv (a, a2) VALUES (n, n) SELECT 1 AS n FROM dual;

--
-- MERGE with row triggers and partitions
--
CREATE FUNCTION ora_mv_trg() RETURNS trigger AS $$
BEGIN
  RAISE NOTICE '% % on %: % -> %', tg_when, tg_op, tg_table_name, old, new;
  IF tg_op = 'DELETE' AND old.s = 'keep' THEN
    RETURN NULL;
  END IF;
  RETURN coalesce(new, old);
END $$ LANGUAGE plpgsql;
/
CREATE TABLE ora_mv_p (id number, k number, s varchar2(20)) PARTITION BY LIST (k);
CREATE TABLE ora_mv_p1 PARTITION OF ora_mv_p FOR VALUES IN (1);
CREATE TABLE ora_mv_p2 PARTITION OF ora_mv_p FOR VALUES IN (2);
INSERT INTO ora_mv_p SELECT level, 1, 'r' || level FROM dual CONNECT BY level <= 4;
CREATE VIEW ora_mv_pv AS SELECT s, k, id FROM ora_mv_p;
CREATE TRIGGER b BEFORE INSERT OR UPDATE OR DELETE ON ora_mv_p FOR EACH ROW EXECUTE FUNCTION ora_mv_trg();
CREATE TRIGGER a AFTER INSERT OR UPDATE OR DELETE ON ora_mv_p FOR EACH ROW EXECUTE FUNCTION ora_mv_trg();
-- a row that moves to another partition counts once
MERGE INTO ora_mv_pv a USING (SELECT 2 AS id FROM dual) b ON (a.id = b.id)
  WHEN MATCHED THEN UPDATE SET k = 2, s = 'moved' DELETE WHERE s = 'other'
  RETURNING merge_action(), a.*;
-- BEFORE DELETE triggers of the DELETE clause
MERGE INTO ora_mv_pv a USING (SELECT 3 AS id FROM dual) b ON (a.id = b.id)
  WHEN MATCHED THEN UPDATE SET s = 'gone' DELETE WHERE s = 'gone';
MERGE INTO ora_mv_pv a USING (SELECT 4 AS id FROM dual) b ON (a.id = b.id)
  WHEN MATCHED THEN UPDATE SET s = 'keep' DELETE WHERE s = 'keep'
  RETURNING merge_action(), a.*;
ALTER TABLE ora_mv_p DISABLE TRIGGER USER;
-- not supported
MERGE INTO ora_mv_p a USING (SELECT 1 AS id FROM dual) b ON (a.id = b.id)
  WHEN MATCHED THEN UPDATE SET k = 2 DELETE WHERE k = 2;
SELECT tableoid::regclass, * FROM ora_mv_p ORDER BY id;

--
-- The DELETE clause of MERGE obeys the policies for DELETE
--
CREATE ROLE regress_ora_mv_user;
CREATE TABLE ora_mv_r (id number, s varchar2(20));
INSERT INTO ora_mv_r VALUES (1, 'a');
INSERT INTO ora_mv_r VALUES (2, 'b');
GRANT SELECT, UPDATE, DELETE ON ora_mv_r TO regress_ora_mv_user;
ALTER TABLE ora_mv_r ENABLE ROW LEVEL SECURITY;
CREATE POLICY sel ON ora_mv_r FOR SELECT USING (true);
CREATE POLICY upd ON ora_mv_r FOR UPDATE USING (true);
CREATE POLICY del ON ora_mv_r FOR DELETE USING (id = 2);
SET ROLE regress_ora_mv_user;
MERGE INTO ora_mv_r a USING (SELECT 1 AS id FROM dual) b ON (a.id = b.id)
  WHEN MATCHED THEN UPDATE SET s = 'x' DELETE WHERE s = 'x';
MERGE INTO ora_mv_r a USING (SELECT 2 AS id FROM dual) b ON (a.id = b.id)
  WHEN MATCHED THEN UPDATE SET s = 'x' DELETE WHERE s = 'x';
RESET ROLE;
SELECT * FROM ora_mv_r;

DROP TABLE ora_mv_r;
DROP ROLE regress_ora_mv_user;
DROP VIEW ora_mv_pv;
DROP TABLE ora_mv_p;
DROP FUNCTION ora_mv_trg();
DROP VIEW ora_mv_gv2;
DROP VIEW ora_mv_gv;
DROP TABLE ora_mv_g;
DROP VIEW ora_mv_expr;
DROP VIEW ora_mv_swap;
DROP TABLE ora_mv_t;
