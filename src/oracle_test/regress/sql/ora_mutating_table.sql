--
-- ORA-04091: ivorysql.check_mutating_tables
--
CREATE SCHEMA mutating;
SET search_path = mutating;
CREATE TABLE item (id number PRIMARY KEY, price number);
CREATE TABLE part (id number PRIMARY KEY, item_id number REFERENCES item ON DELETE CASCADE);
CREATE TABLE screw (id number PRIMARY KEY, part_id number REFERENCES part ON DELETE SET NULL);
CREATE TABLE note (id number, txt varchar2(100));
CREATE VIEW item_view AS SELECT * FROM item;
INSERT INTO item VALUES (1, 100);
INSERT INTO item VALUES (2, 200);
INSERT INTO part VALUES (1, 1);
INSERT INTO part VALUES (2, 2);
INSERT INTO screw VALUES (1, 1);
CREATE FUNCTION items RETURN number IS n number; BEGIN SELECT count(*) INTO n FROM item; RETURN n; END;
/

-- it's off by default
SHOW ivorysql.check_mutating_tables;
CREATE TRIGGER t BEFORE INSERT OR UPDATE OR DELETE ON item FOR EACH ROW
BEGIN RAISE INFO 'before row: %', items(); END;
/
BEGIN;
UPDATE item SET price = 1;
ROLLBACK;

SET ivorysql.check_mutating_tables = on;

-- BEFORE EACH ROW: only INSERT with VALUES for one row can use the table
BEGIN;
INSERT INTO item VALUES (3, 300);
INSERT INTO item (id) VALUES (4) RETURNING id;
ROLLBACK;
INSERT INTO item VALUES (3, 300), (4, 400);
INSERT INTO item SELECT id + 10, price FROM item WHERE id = 1;
INSERT ALL INTO item VALUES (5, 1) INTO item VALUES (6, 1) SELECT 1 FROM dual;
UPDATE item SET price = 1 WHERE id = 1;
DELETE FROM item WHERE id = 1;
MERGE INTO item USING dual ON (id = 8) WHEN NOT MATCHED THEN INSERT VALUES (8, 800);
WITH w AS (UPDATE item SET price = 1 RETURNING id) SELECT * FROM w;
COPY item FROM stdin;
7	700
\.
-- it depends on the rows, not on the command
UPDATE item SET price = 1 WHERE id = 99;
INSERT INTO item SELECT 9, 9 FROM dual WHERE 1 = 0;
-- a query without FROM is the same as VALUES, but one from dual is not
BEGIN;
INSERT INTO item SELECT 9, 9;
INSERT INTO item SELECT 10, 9 FROM dual;
ROLLBACK;
-- each row of FORALL counts as a statement
DECLARE
  TYPE ids IS TABLE OF number;
  a ids := ids(11, 12);
BEGIN
  FORALL i IN 1 .. a.COUNT INSERT INTO item VALUES (a(i), 0);
  ROLLBACK;
END;
/
-- SQLCODE and SQLERRM
DECLARE
BEGIN
  UPDATE item SET price = 1;
EXCEPTION WHEN OTHERS THEN
  RAISE INFO '% %', sqlcode, sqlerrm;
END;
/
DROP TRIGGER t;

-- AFTER EACH ROW: nothing can
CREATE TRIGGER t AFTER INSERT OR UPDATE OR DELETE ON item FOR EACH ROW
BEGIN RAISE INFO 'after row: %', items(); END;
/
INSERT INTO item VALUES (3, 300);
UPDATE item SET price = 1;
-- a change of the table, and a view
CREATE OR REPLACE TRIGGER t AFTER INSERT OR UPDATE OR DELETE ON item FOR EACH ROW WHEN (1 = 1)
BEGIN UPDATE item SET price = 0 WHERE id = 2; END;
/
INSERT INTO item VALUES (3, 300);
CREATE OR REPLACE TRIGGER t AFTER INSERT OR UPDATE OR DELETE ON item FOR EACH ROW
DECLARE n number;
BEGIN
  SELECT count(*) INTO n FROM item_view;
EXCEPTION WHEN OTHERS THEN
  RAISE INFO 'caught %', sqlerrm;
END;
/
BEGIN;
UPDATE item_view SET price = 1 WHERE id = 1;
ROLLBACK;
-- EXPLAIN without ANALYZE doesn't run the query
CREATE OR REPLACE TRIGGER t AFTER UPDATE ON item FOR EACH ROW
BEGIN EXECUTE IMMEDIATE 'EXPLAIN (COSTS OFF) SELECT * FROM item'; END;
/
BEGIN;
UPDATE item SET price = 1 WHERE id = 1;
ROLLBACK;

-- an autonomous transaction can use it
CREATE OR REPLACE TRIGGER t AFTER INSERT OR UPDATE OR DELETE ON item FOR EACH ROW
DECLARE
  PRAGMA AUTONOMOUS_TRANSACTION;
BEGIN
  RAISE INFO 'autonomous: %', items();
  COMMIT;
END;
/
BEGIN;
DELETE FROM part;
DELETE FROM item WHERE id = 1;
ROLLBACK;

-- so can triggers for the statement, also after an error in a row
CREATE OR REPLACE TRIGGER t AFTER INSERT OR UPDATE OR DELETE ON item
BEGIN RAISE INFO 'after statement: %', items(); END;
/
BEGIN;
UPDATE item SET price = 1;
INSERT INTO item VALUES (3, 300), (4, 400);
ROLLBACK;
CREATE OR REPLACE TRIGGER t FOR UPDATE ON item COMPOUND TRIGGER
  ids varchar2(100);
  BEFORE STATEMENT IS BEGIN RAISE INFO 'before statement: %', items(); END BEFORE STATEMENT;
  AFTER EACH ROW IS
  BEGIN
    ids := ids || ' ' || :NEW.id;
    IF :NEW.price < 0 THEN RAISE INFO '%', items(); END IF;
  END AFTER EACH ROW;
  AFTER STATEMENT IS BEGIN RAISE INFO 'after statement: %, rows%', items(), ids; END AFTER STATEMENT;
END;
/
BEGIN;
UPDATE item SET price = id;
UPDATE item SET price = -id;
ROLLBACK;
DROP TRIGGER t;

-- a trigger of another table, which fires in a trigger of this one
CREATE TRIGGER n AFTER INSERT ON note BEGIN RAISE INFO 'note: %', items(); END;
/
CREATE TRIGGER t AFTER UPDATE ON item FOR EACH ROW BEGIN INSERT INTO note VALUES (:NEW.id, 'x'); END;
/
INSERT INTO note VALUES (1, 'fine');
UPDATE item SET price = 1;
DROP TRIGGER n;
-- without it, the trigger can write to the other table
BEGIN;
UPDATE item SET price = 1;
SELECT * FROM note ORDER BY id, txt;
ROLLBACK;
DROP TRIGGER t;

-- foreign keys
CREATE TRIGGER p AFTER DELETE ON part FOR EACH ROW BEGIN RAISE INFO 'part: %', items(); END;
/
DELETE FROM item WHERE id = 1;
BEGIN;
DELETE FROM part WHERE id = 1;
ROLLBACK;
CREATE OR REPLACE TRIGGER p BEFORE DELETE ON part FOR EACH ROW
DECLARE n number; BEGIN SELECT count(*) INTO n FROM part; END;
/
DELETE FROM item WHERE id = 1;
DROP TRIGGER p;
CREATE TRIGGER t AFTER DELETE OR UPDATE ON item FOR EACH ROW
DECLARE n number;
BEGIN
  SELECT count(*) INTO n FROM screw;
  RAISE INFO 'screws: %', n;
END;
/
DELETE FROM item WHERE id = 1;
-- an update doesn't cascade here
BEGIN;
UPDATE item SET price = 1 WHERE id = 1;
ROLLBACK;
DROP TRIGGER t;
-- the queries of foreign keys themselves can use the table
CREATE TABLE tree (id number PRIMARY KEY, parent number REFERENCES tree ON DELETE CASCADE);
INSERT INTO tree VALUES (1, NULL), (2, 1), (3, 2);
DELETE FROM tree WHERE id = 1;
SELECT count(*) FROM tree;

-- functions in the statement itself
UPDATE item SET price = items();
DELETE FROM part WHERE id = (SELECT max(id) FROM part) AND items() = 2 RETURNING id;
DELETE FROM item WHERE price = items();
INSERT INTO item SELECT items() + id, 1 FROM item;
BEGIN;
INSERT INTO item VALUES (30, items()) RETURNING *;
ROLLBACK;
SELECT items();

-- partitions are parts of their table
CREATE TABLE sale (id number, day number) PARTITION BY RANGE (day);
CREATE TABLE sale_1 PARTITION OF sale FOR VALUES FROM (0) TO (10);
CREATE TABLE sale_2 PARTITION OF sale FOR VALUES FROM (10) TO (20);
INSERT INTO sale VALUES (1, 1), (2, 11);
CREATE TRIGGER s BEFORE UPDATE ON sale FOR EACH ROW
DECLARE n number; BEGIN SELECT count(*) INTO n FROM sale_2; END;
/
UPDATE sale SET id = 3 WHERE day = 1;
UPDATE sale_1 SET id = 3;

-- INSTEAD OF: the view is not a table
CREATE TRIGGER v INSTEAD OF INSERT ON item_view FOR EACH ROW
BEGIN RAISE INFO 'instead: %', items(); INSERT INTO item VALUES (:NEW.id, :NEW.price); END;
/
BEGIN;
INSERT INTO item_view SELECT id + 50, 1 FROM item;
ROLLBACK;

-- a deferred trigger fires when the statement is over
CREATE FUNCTION deferred_check() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN RAISE INFO 'deferred: %', (SELECT count(*) FROM mutating.note); RETURN NULL; END $$;
/
CREATE CONSTRAINT TRIGGER c AFTER INSERT ON note DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION deferred_check();
BEGIN;
INSERT INTO note VALUES (2, 'deferred');
COMMIT;
BEGIN;
SET CONSTRAINTS ALL IMMEDIATE;
INSERT INTO note VALUES (3, 'immediate');
ROLLBACK;

-- turned on and off while a statement is running
CREATE TRIGGER t BEFORE UPDATE ON item FOR EACH ROW
BEGIN
  EXECUTE IMMEDIATE 'SET ivorysql.check_mutating_tables = ' || CASE :NEW.id WHEN 1 THEN 'off' ELSE 'on' END;
  RAISE INFO 'id %: %', :NEW.id, items();
END;
/
UPDATE item SET price = 1;

RESET ivorysql.check_mutating_tables;
DROP SCHEMA mutating CASCADE;
