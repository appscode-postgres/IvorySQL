--
-- Objects as a whole, and their attributes, in SQL
--
CREATE TYPE ov_address AS OBJECT (city varchar2(20), zip int);
/
CREATE TYPE ov_person AS OBJECT (id int, name varchar2(20), home ov_address, MEMBER FUNCTION label RETURN varchar2);
/
CREATE TYPE BODY ov_person AS
  MEMBER FUNCTION label RETURN varchar2 IS BEGIN RETURN SELF.name || ' in ' || SELF.home.city; END;
END;
/
CREATE TYPE ov_persons AS TABLE OF ov_person;
/
CREATE TYPE ov_names AS TABLE OF varchar2(20);
/
CREATE TABLE ov_objects OF ov_person;
CREATE TABLE ov_column (id int, p ov_person, l ov_persons);
INSERT INTO ov_column VALUES (1, ov_person(5, 'cec', ov_address('oslo', 22)),
  ov_persons(ov_person(6, 'dan', ov_address('bern', 33))));
INSERT INTO ov_column VALUES (2, NULL, NULL);

--
-- INSERT takes an object for a row of an object table
--
CREATE SEQUENCE ov_seq;
CREATE FUNCTION ov_make(name varchar2) RETURN ov_person IS
BEGIN
  RETURN ov_person(ov_seq.NEXTVAL, name, ov_address('rome', 11));
END;
/
INSERT INTO ov_objects VALUES (ov_person(50, 'bob', NULL));
-- the function runs once, so the number is 1, and 2 for the next one
INSERT INTO ov_objects VALUES (ov_make('ann'));
INSERT INTO ov_objects t VALUES (ov_make('eve')) RETURNING VALUE(t);
INSERT INTO ov_objects VALUES ((SELECT p FROM ov_column WHERE id = 1));
INSERT INTO ov_objects SELECT ov_person(51, c.p.name, c.p.home) FROM ov_column c WHERE id = 1;
WITH w AS (SELECT ov_person(52, 'with', NULL) AS p FROM dual) INSERT INTO ov_objects VALUES ((SELECT p FROM w));
INSERT INTO ov_objects VALUES (ov_person(53, 'first', NULL)), (ov_person(54, 'second', NULL));
INSERT ALL INTO ov_objects VALUES (o) SELECT ov_person(55, 'all', NULL) AS o FROM dual;
MERGE INTO ov_objects t USING (SELECT ov_person(56, 'merge', NULL) AS o FROM dual) s ON (t.id = 56)
  WHEN NOT MATCHED THEN INSERT VALUES (s.o);
-- the usual ways still work
INSERT INTO ov_objects VALUES (57, 'columns', NULL);
INSERT INTO ov_objects (id) VALUES (58);
SELECT * FROM ov_objects ORDER BY id;
-- another type, or a list of columns
INSERT INTO ov_objects VALUES (ov_address('x', 1));
INSERT INTO ov_objects (id) VALUES (ov_person(1, 'x', NULL));
DELETE FROM ov_objects WHERE id > 50;

--
-- VALUE(alias)
--
SELECT VALUE(t) FROM ov_objects t ORDER BY id;
SELECT VALUE(t).name AS name, VALUE(t).home.city AS city, VALUE(t).label() AS label
  FROM ov_objects t WHERE id = 1;
INSERT INTO ov_column (id, p) SELECT 3, VALUE(t) FROM ov_objects t WHERE id = 1;
SELECT p FROM ov_column WHERE id = 3;
-- the elements of a collection, also of one that has no objects
SELECT VALUE(e) FROM TABLE(ov_persons(ov_person(1, 'x', NULL), ov_person(2, 'y', NULL))) e;
SELECT VALUE(e) FROM TABLE(ov_names('x', 'y')) e;
SELECT c.id, e.name, VALUE(e).home.zip AS zip FROM ov_column c, TABLE(c.l) e;
-- a row that an outer join doesn't find has no object
SELECT VALUE(t) IS NULL AS missing FROM dual LEFT JOIN ov_objects t ON 1 = 2;
-- this isn't an object table
SELECT VALUE(c) FROM ov_column c;

--
-- alias.column.attribute
--
SELECT c.p.name, c.p.home.city, c.p.home FROM ov_column c WHERE c.p.home.zip > 20 ORDER BY c.p.home.zip;
SELECT t.home.city, COUNT(*) FROM ov_objects t GROUP BY t.home.city ORDER BY t.home.city;
SELECT id FROM ov_column c WHERE EXISTS (SELECT 1 FROM dual WHERE c.p.name = 'cec');
SELECT c.p.label() AS label FROM ov_column c WHERE id = 1;
UPDATE ov_column c SET c.p.home.zip = 23 WHERE c.p.home.city = 'oslo';
SELECT p FROM ov_column WHERE id = 1;
-- neither an unknown attribute nor a function
SELECT c.p.nothing FROM ov_column c;
SELECT c.p.upper FROM ov_column c;
SELECT c.id.name FROM ov_column c;
-- the column alone isn't enough
SELECT p.name FROM ov_column;
-- a schema has priority
CREATE SCHEMA ov_schema;
CREATE TABLE ov_schema.p (name varchar2(20));
INSERT INTO ov_schema.p VALUES ('of the schema');
SELECT ov_schema.p.name FROM ov_schema.p, ov_column ov_schema WHERE ov_schema.id = 1;
DROP TABLE ov_schema.p;
DROP SCHEMA ov_schema;

-- all columns of the row
CREATE TABLE ov_update OF ov_person;
INSERT INTO ov_update VALUES (1, 'one', ov_address('rome', 11));
INSERT INTO ov_update VALUES (2, 'two', NULL);
CREATE SEQUENCE ov_seq2;
CREATE FUNCTION ov_make2 RETURN ov_person IS BEGIN RETURN ov_person(10 + ov_seq2.NEXTVAL, 'made', NULL); END;
/
UPDATE ov_update t SET VALUE(t) = ov_person(3, 'three', ov_address('oslo', 33)) WHERE id = 2;
SELECT * FROM ov_update ORDER BY id;
-- the expression is evaluated once for each row, and can use the old values
UPDATE ov_update t SET VALUE(t) = ov_make2() WHERE id = 3;
UPDATE ov_update t SET VALUE(t) = ov_person(t.id * 2, t.name || '!', t.home) RETURNING VALUE(t);
UPDATE ov_update SET VALUE(ov_update) = VALUE(ov_update);
UPDATE ov_update t SET VALUE(t) = (SELECT VALUE(x) FROM ov_update x WHERE x.id = 2) WHERE id = 22;
SELECT * FROM ov_update ORDER BY id;
DECLARE
  v ov_person;
BEGIN
  SELECT VALUE(t) INTO v FROM ov_update t WHERE ROWNUM = 1;
  v.name := 'variable';
  UPDATE ov_update t SET VALUE(t) = v WHERE t.id = v.id;
  RAISE INFO '%', SQL%ROWCOUNT;
END;
/
MERGE INTO ov_update t USING (SELECT 1 FROM dual) ON (1 = 1)
  WHEN MATCHED THEN UPDATE SET VALUE(t) = ov_person(t.id, 'merged', NULL);
SELECT * FROM ov_update ORDER BY id;
UPDATE ov_update t SET t.id = 1, VALUE(t) = ov_make2();
UPDATE ov_update t SET VALUE(x) = ov_make2();
UPDATE ov_update t SET VALUE(t) = ov_address('x', 1);
UPDATE ov_update t SET VALUE(t) = 5;
UPDATE ov_column t SET VALUE(t) = ov_make2();
UPDATE ov_update t SET t = ov_person(8, 'alias', NULL) WHERE ROWNUM = 1;
SELECT * FROM ov_update ORDER BY id, name;
-- a row can't be a null object, but all attributes can be null
\set VERBOSITY terse
INSERT INTO ov_update VALUES (NULL);
INSERT INTO ov_update VALUES (NULL::ov_person);
INSERT INTO ov_update VALUES (CAST(NULL AS ov_person));
INSERT INTO ov_update SELECT p FROM ov_column WHERE p IS NULL;
INSERT INTO ov_update SELECT NULL::ov_person FROM dual;
UPDATE ov_update t SET VALUE(t) = NULL;
UPDATE ov_update t SET t = NULL;
UPDATE ov_update t SET VALUE(t) = NULL WHERE id = -1;
DECLARE v ov_person; BEGIN INSERT INTO ov_update VALUES (v); END;
/
DECLARE v ov_person; BEGIN UPDATE ov_update t SET VALUE(t) = v; EXCEPTION WHEN OTHERS THEN RAISE INFO '% %', SQLCODE, SQLERRM; END;
/
\set VERBOSITY default
DELETE FROM ov_update;
INSERT INTO ov_update VALUES (ov_person(NULL, NULL, NULL));
DECLARE v ov_person := ov_person(NULL, NULL, NULL); BEGIN INSERT INTO ov_update VALUES (v); UPDATE ov_update t SET VALUE(t) = v; END;
/
SELECT COUNT(*) FROM ov_update;
-- an object is null as a whole, whatever its attributes are
SELECT COUNT(*) FROM ov_update t WHERE VALUE(t) IS NOT NULL;
CREATE TABLE ov_nulls (n int, p ov_person);
INSERT INTO ov_nulls VALUES (1, NULL), (2, ov_person(NULL, NULL, NULL)), (3, ov_person(1, NULL, NULL));
CREATE VIEW ov_nulls_view AS SELECT n, p IS NULL AS a, p IS NOT NULL AS b, NOT p IS NULL AS c FROM ov_nulls;
SELECT * FROM ov_nulls_view ORDER BY n;
SELECT pg_get_viewdef('ov_nulls_view'::regclass);
SELECT n FROM ov_nulls WHERE p IS NULL ORDER BY n;
SELECT n FROM ov_nulls WHERE p IS NOT NULL ORDER BY n;
DECLARE
  a ov_person;
  b ov_person := ov_person(NULL, NULL, NULL);
  c ov_person := ov_person(1, NULL, NULL);
BEGIN
  RAISE INFO '% % %', a IS NULL, b IS NULL, c IS NULL;
  RAISE INFO '% % %', a IS NOT NULL, b IS NOT NULL, c IS NOT NULL;
END;
/
DROP VIEW ov_nulls_view;
DROP TABLE ov_nulls;
-- a column with this name
CREATE TABLE ov_value (value int);
INSERT INTO ov_value VALUES (1);
UPDATE ov_value SET value = 5;
UPDATE ov_value t SET t.value = t.value + 1;
SELECT * FROM ov_value;
DROP TABLE ov_value, ov_update;
DROP FUNCTION ov_make2;
DROP SEQUENCE ov_seq2;

-- attributes that were dropped and added
CREATE TYPE ov_change AS (a int, b int, c int);
CREATE TABLE ov_changed OF ov_change;
ALTER TYPE ov_change DROP ATTRIBUTE b CASCADE;
ALTER TYPE ov_change ADD ATTRIBUTE d int CASCADE;
INSERT INTO ov_changed VALUES (ROW(1, 3, 4)::ov_change);
INSERT INTO ov_changed SELECT VALUE(t) FROM ov_changed t;
UPDATE ov_changed t SET VALUE(t) = ROW(5, 6, 7)::ov_change WHERE ROWNUM = 1;
SELECT * FROM ov_changed;
DROP TABLE ov_changed;
DROP TYPE ov_change;

-- both in a view
CREATE VIEW ov_view AS SELECT VALUE(t) AS v, t.home.city AS city FROM ov_objects t;
SELECT * FROM ov_view ORDER BY city;
SELECT pg_get_viewdef('ov_view'::regclass);
-- the text of the view creates the same one
DO $$
BEGIN
  EXECUTE 'CREATE VIEW ov_view2 AS ' || pg_get_viewdef('ov_view'::regclass);
END $$ LANGUAGE plpgsql;
/
SELECT COUNT(*) FROM ov_view a, ov_view2 b WHERE a.v.id = b.v.id AND a.city = b.city;
DROP VIEW ov_view2;

DROP VIEW ov_view;
DROP TABLE ov_column, ov_objects;
DROP FUNCTION ov_make;
DROP SEQUENCE ov_seq;
DROP TYPE ov_names;
DROP TYPE ov_persons;
DROP TYPE ov_person;
DROP TYPE ov_address;
