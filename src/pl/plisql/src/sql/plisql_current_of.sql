--
-- UPDATE and DELETE ... WHERE CURRENT OF for tables with partitions
--
CREATE TABLE co_part (id NUMBER, s VARCHAR2(10)) PARTITION BY RANGE (id)
  (PARTITION p1 VALUES LESS THAN (10), PARTITION p2 VALUES LESS THAN (20),
   PARTITION p3 VALUES LESS THAN (MAXVALUE));
INSERT INTO co_part SELECT LEVEL * 3, 'a' FROM dual CONNECT BY LEVEL <= 9;

-- the cursor reads one of the partitions, two of them, and all
DECLARE
  CURSOR c IS SELECT id FROM co_part WHERE id < 7 ORDER BY id FOR UPDATE;
BEGIN
  FOR x IN c LOOP
    UPDATE co_part SET s = 'x' WHERE CURRENT OF c;
    RAISE NOTICE '% %', x.id, SQL%ROWCOUNT;
  END LOOP;
END;
/
DECLARE
  CURSOR c (low NUMBER) IS SELECT id FROM co_part WHERE id > low ORDER BY id FOR UPDATE;
  n NUMBER;
BEGIN
  OPEN c(16);
  LOOP
    FETCH c INTO n;
    EXIT WHEN c%NOTFOUND;
    UPDATE co_part SET s = 'y' || n WHERE CURRENT OF c;
    RAISE NOTICE '% %', n, SQL%ROWCOUNT;
  END LOOP;
  CLOSE c;
END;
/
DECLARE
  CURSOR c IS SELECT id FROM co_part WHERE MOD(id, 2) = 0 FOR UPDATE NOWAIT;
BEGIN
  FOR x IN c LOOP
    UPDATE co_part SET s = s || '!' WHERE CURRENT OF c;
  END LOOP;
END;
/
SELECT * FROM co_part ORDER BY id;
-- a cursor for one partition by its name, and with a join
DECLARE
  CURSOR c IS SELECT id FROM co_part PARTITION (p2) ORDER BY id FOR UPDATE;
  CURSOR d IS SELECT p.id FROM co_part p, (SELECT 24 AS n FROM dual) q
    WHERE p.id = q.n FOR UPDATE;
BEGIN
  FOR x IN c LOOP
    UPDATE co_part SET s = 'p2' WHERE CURRENT OF c;
  END LOOP;
  FOR x IN d LOOP
    UPDATE co_part SET s = 'join' WHERE CURRENT OF d;
  END LOOP;
END;
/
SELECT * FROM co_part ORDER BY id;
-- an update can move the row to another partition
DECLARE
  CURSOR c IS SELECT id FROM co_part WHERE id < 7 ORDER BY id FOR UPDATE;
BEGIN
  FOR x IN c LOOP
    UPDATE co_part SET id = id + 100 WHERE CURRENT OF c;
    RAISE NOTICE '% %', x.id, SQL%ROWCOUNT;
  END LOOP;
END;
/
SELECT id FROM co_part PARTITION (p3) ORDER BY id;
-- but then the cursor has lost it
INSERT INTO co_part VALUES (1, 'a');
INSERT INTO co_part VALUES (2, 'a');
DECLARE
  CURSOR c IS SELECT id FROM co_part WHERE id = 9 FOR UPDATE;
BEGIN
  FOR x IN c LOOP
    UPDATE co_part SET id = id + 100 WHERE CURRENT OF c;
    UPDATE co_part SET s = 'again' WHERE CURRENT OF c;
  END LOOP;
EXCEPTION
  WHEN OTHERS THEN
    RAISE NOTICE '% %', SQLCODE, SQLERRM;
END;
/
DECLARE
  CURSOR c IS SELECT id FROM co_part WHERE id = 1 FOR UPDATE;
BEGIN
  FOR x IN c LOOP
    UPDATE co_part SET s = 'first' WHERE CURRENT OF c;
    UPDATE co_part SET id = id + 100 WHERE CURRENT OF c;
    DELETE FROM co_part WHERE CURRENT OF c;
  END LOOP;
EXCEPTION
  WHEN OTHERS THEN
    RAISE NOTICE '% %', SQLCODE, SQLERRM;
END;
/
-- within a partition it has not
DECLARE
  CURSOR c IS SELECT id FROM co_part WHERE id = 2 FOR UPDATE;
BEGIN
  FOR x IN c LOOP
    UPDATE co_part SET id = id + 1 WHERE CURRENT OF c;
    UPDATE co_part SET s = 'again' WHERE CURRENT OF c;
    RAISE NOTICE '% %', x.id, SQL%ROWCOUNT;
  END LOOP;
END;
/
SELECT * FROM co_part ORDER BY id;
-- DELETE
DECLARE
  CURSOR c IS SELECT id FROM co_part WHERE id < 20 FOR UPDATE;
BEGIN
  FOR x IN c LOOP
    DELETE FROM co_part WHERE CURRENT OF c;
  END LOOP;
END;
/
SELECT * FROM co_part ORDER BY id;
-- partitions of partitions, which are chosen when the cursor is opened
CREATE TABLE co_sub (a NUMBER, b NUMBER, s VARCHAR2(10)) PARTITION BY LIST (a);
CREATE TABLE co_sub1 PARTITION OF co_sub FOR VALUES IN (1) PARTITION BY LIST (b);
CREATE TABLE co_sub11 PARTITION OF co_sub1 FOR VALUES IN (1);
CREATE TABLE co_sub12 PARTITION OF co_sub1 FOR VALUES IN (2);
CREATE TABLE co_sub2 PARTITION OF co_sub FOR VALUES IN (2);
INSERT INTO co_sub VALUES (1, 1, 'a');
INSERT INTO co_sub VALUES (1, 2, 'a');
INSERT INTO co_sub VALUES (2, 1, 'a');
CREATE PROCEDURE co_proc (x NUMBER, y NUMBER) IS
  CURSOR c IS SELECT * FROM co_sub WHERE a = x AND b = y FOR UPDATE;
BEGIN
  FOR r IN c LOOP
    UPDATE co_sub SET s = s || x || y WHERE CURRENT OF c;
    RAISE NOTICE '% % %', x, y, SQL%ROWCOUNT;
  END LOOP;
END;
/
BEGIN
  FOR i IN 1 .. 4 LOOP
    co_proc(1, 1);
    co_proc(1, 2);
    co_proc(2, 1);
  END LOOP;
END;
/
SELECT * FROM co_sub ORDER BY a, b;
-- a cursor of another table
DECLARE
  CURSOR c IS SELECT id FROM co_part WHERE id < 25 FOR UPDATE;
BEGIN
  FOR x IN c LOOP
    UPDATE co_sub SET s = 'wrong' WHERE CURRENT OF c;
  END LOOP;
END;
/
-- two references to the table: which row is meant?
DECLARE
  CURSOR c IS SELECT p.id FROM co_part p, co_part q WHERE p.id = 21 AND q.id > 100 FOR UPDATE;
BEGIN
  FOR x IN c LOOP
    UPDATE co_part SET s = 'wrong' WHERE CURRENT OF c;
  END LOOP;
END;
/
DECLARE
  CURSOR c IS SELECT p.a FROM co_sub p, co_sub q WHERE p.a = 1 AND q.a = 2 FOR UPDATE;
BEGIN
  FOR x IN c LOOP
    UPDATE co_sub SET s = 'wrong' WHERE CURRENT OF c;
  END LOOP;
END;
/
DROP PROCEDURE co_proc;
DROP TABLE co_sub;
DROP TABLE co_part;
