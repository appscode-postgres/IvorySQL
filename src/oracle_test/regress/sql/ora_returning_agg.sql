--
-- Aggregates in the RETURNING clause of UPDATE and DELETE
--
CREATE TABLE ragg (id number PRIMARY KEY, v number, s varchar2(10));
CREATE PROCEDURE ragg_fill IS
BEGIN
  DELETE FROM ragg;
  INSERT INTO ragg VALUES (1, 10, 'a'), (2, 20, 'b'), (3, NULL, 'c'), (4, 40, 'd');
END;
/

-- They are calculated over all changed rows, with the new values
DECLARE
  c number := -1; t number := -1; m varchar2(10) := 'old'; a number := -1;
BEGIN
  FOR i IN REVERSE 0 .. 3 LOOP
    ragg_fill;
    UPDATE ragg SET v = v + 1 WHERE id <= i RETURNING COUNT(*), SUM(v), MAX(s), AVG(v) INTO c, t, m, a;
    RAISE NOTICE 'update: count %, sum %, max %, avg %, rowcount %, found %', c, t, m, a, SQL%ROWCOUNT, SQL%FOUND;
    ragg_fill;
    DELETE FROM ragg WHERE id <= i RETURNING COUNT(v), SUM(v), MIN(s), AVG(v) INTO c, t, m, a;
    RAISE NOTICE 'delete: count %, sum %, min %, avg %, rowcount %, found %', c, t, m, a, SQL%ROWCOUNT, SQL%FOUND;
  END LOOP;
  SELECT count(*) INTO c FROM ragg;
  RAISE NOTICE '% rows left', c;
END;
/

-- The plan can be used again
DECLARE
  c number; t number; total number := 0;
BEGIN
  ragg_fill;
  FOR i IN 1 .. 20 LOOP
    UPDATE ragg SET v = v + i WHERE id <= MOD(i, 3) RETURNING COUNT(*), SUM(v) INTO c, t;
    total := total + NVL(t, 0) + c;
  END LOOP;
  RAISE NOTICE '%', total;
END;
/

-- In expressions, and with variables and subqueries
DECLARE
  x number := 3; l varchar2(100); n1 number; n2 number; n3 number; r varchar2(10);
BEGIN
  ragg_fill;
  UPDATE ragg SET v = v * 2 WHERE id <= x
    RETURNING LISTAGG(s, ',') WITHIN GROUP (ORDER BY id DESC), SUM(v) * 2 + x, NVL(MAX(v), 0),
      STDDEV(v), MAX(s) || 'x' INTO l, n1, n2, n3, r;
  RAISE NOTICE '% % % % %', l, n1, n2, n3, r;
  DELETE FROM ragg r1 WHERE id > 1
    RETURNING SUM(CASE WHEN id > x THEN 1 ELSE 0 END), COUNT(DISTINCT v), SUM((SELECT r2.id FROM ragg r2 WHERE r2.id = r1.id)) + (SELECT 100 FROM dual)
    INTO n1, n2, n3;
  RAISE NOTICE '% % %', n1, n2, n3;
END;
/

-- EXECUTE IMMEDIATE
DECLARE
  c number; t number;
BEGIN
  ragg_fill;
  EXECUTE IMMEDIATE 'UPDATE ragg SET v = v + 1 WHERE id <= :1 RETURNING COUNT(*), SUM(v) INTO :2, :3' USING 3 RETURNING INTO c, t;
  RAISE NOTICE '% % %', c, t, SQL%ROWCOUNT;
  EXECUTE IMMEDIATE 'DELETE FROM ragg WHERE id > 5 RETURNING COUNT(*), SUM(v) INTO :1, :2' RETURNING INTO c, t;
  RAISE NOTICE '% % %', c, t, SQL%ROWCOUNT;
END;
/

-- BULK COLLECT gets one element, and one for each iteration of FORALL
DECLARE
  TYPE numbers IS TABLE OF number INDEX BY PLS_INTEGER;
  ids numbers; n numbers; t numbers;
BEGIN
  ragg_fill;
  UPDATE ragg SET v = v + 1 WHERE id <= 3 RETURNING SUM(v) BULK COLLECT INTO n;
  RAISE NOTICE '% element, %, rowcount %', n.COUNT, n(1), SQL%ROWCOUNT;
  DELETE FROM ragg WHERE id = 99 RETURNING SUM(v) BULK COLLECT INTO n;
  RAISE NOTICE '% element, %, rowcount %', n.COUNT, n(1), SQL%ROWCOUNT;
  ids(1) := 2; ids(2) := 0; ids(3) := 4;
  FORALL i IN 1 .. 3
    UPDATE ragg SET v = v + 1 WHERE id <= ids(i) RETURNING COUNT(*), SUM(v) BULK COLLECT INTO n, t;
  RAISE NOTICE '% elements: % %, % %, % %, rowcount %', n.COUNT, n(1), t(1), n(2), t(2), n(3), t(3), SQL%ROWCOUNT;
END;
/

-- As a statement of its own: the command tag has the number of changed rows
CALL ragg_fill();
UPDATE ragg SET v = v + 1 WHERE id < 3 RETURNING COUNT(*), SUM(v) AS total;
\echo :ROW_COUNT
DELETE FROM ragg WHERE id = 99 RETURNING COUNT(*);
\echo :ROW_COUNT
EXPLAIN (COSTS OFF) UPDATE ragg SET v = v + 1 WHERE id < 3 RETURNING COUNT(*), SUM(v);

-- Triggers, partitions and views
CREATE TABLE ragg_part (id number, v number) PARTITION BY RANGE (id);
CREATE TABLE ragg_p1 PARTITION OF ragg_part FOR VALUES FROM (0) TO (10);
CREATE TABLE ragg_p2 PARTITION OF ragg_part FOR VALUES FROM (10) TO (20);
INSERT INTO ragg_part SELECT LEVEL, LEVEL FROM dual CONNECT BY LEVEL < 20;
CREATE TRIGGER ragg_trg BEFORE UPDATE ON ragg_part FOR EACH ROW
BEGIN
  :NEW.v := :NEW.v + 100;
END;
/
UPDATE ragg_part SET id = 12 WHERE id IN (1, 2, 11) RETURNING COUNT(*), SUM(v), MIN(id);
CREATE VIEW ragg_view AS SELECT v AS w, id AS i FROM ragg_part WHERE id > 11;
DELETE FROM ragg_view WHERE i = 12 RETURNING COUNT(*), SUM(w);
DELETE FROM (SELECT id + 1 AS i, v FROM ragg_part) WHERE i < 6 RETURNING COUNT(*), SUM(i);

-- A stored function keeps the clause
CREATE FUNCTION ragg_func(x number) RETURNS bigint LANGUAGE sql
BEGIN ATOMIC
  DELETE FROM ragg_part WHERE id = x RETURNING COUNT(*) + 1;
END;
/
SELECT pg_get_function_sqlbody('ragg_func'::regproc);
SELECT ragg_func(13), ragg_func(99) FROM dual;

-- Errors
UPDATE ragg SET v = 1 RETURNING id, COUNT(*);
UPDATE ragg SET v = 1 RETURNING COUNT(*), (SELECT d.dummy FROM dual d WHERE ragg.id = 1);
UPDATE ragg SET v = 1 RETURNING COUNT(*), (SELECT SUM(ragg.id) FROM dual);
WITH w AS (SELECT 1 AS a FROM dual) DELETE FROM ragg RETURNING COUNT(*), (SELECT a FROM w);
WITH w AS (DELETE FROM ragg RETURNING COUNT(*) AS n) SELECT n FROM w;
UPDATE ragg SET v = COUNT(*);
INSERT INTO ragg VALUES (9, 90, 'z') RETURNING COUNT(*);
INSERT INTO ragg SELECT 9, 90, 'z' FROM dual RETURNING SUM(v);
DECLARE
  i number; c number;
BEGIN
  DELETE FROM ragg RETURNING id, COUNT(*) INTO i, c;
EXCEPTION WHEN OTHERS THEN
  RAISE NOTICE '% %', SQLCODE, SQLERRM;
END;
/
SELECT COUNT(*) FROM ragg;
-- PostgreSQL has no such clause
SET ivorysql.compatible_mode TO pg;
DELETE FROM ragg RETURNING count(*);
RESET ivorysql.compatible_mode;

DROP FUNCTION ragg_func;
DROP VIEW ragg_view;
DROP TABLE ragg_part;
DROP PROCEDURE ragg_fill;
DROP TABLE ragg;
