--
-- Queries that put whole objects into variables
--
CREATE TYPE obj_address AS OBJECT (city varchar2(20), zip int);
/
CREATE TYPE obj_person AS OBJECT (id int, name varchar2(20), home obj_address);
/
CREATE TYPE obj_persons AS TABLE OF obj_person;
/
CREATE TABLE obj_rows OF obj_person;
INSERT INTO obj_rows VALUES (obj_person(1, 'ann', obj_address('rome', 11)));
INSERT INTO obj_rows VALUES (obj_person(2, 'bob', NULL));
CREATE TABLE obj_column (id int, p obj_person);
INSERT INTO obj_column VALUES (1, obj_person(5, 'cec', obj_address('oslo', 22)));
INSERT INTO obj_column VALUES (2, NULL);
CREATE PACKAGE obj_pkg IS
  p obj_person;
  n int;
END;
/
CREATE PROCEDURE obj_show(what varchar2, p obj_person, n int DEFAULT NULL) IS
BEGIN
  RAISE INFO '%: % % % %', what, n, CASE WHEN p IS NULL THEN 'null' ELSE 'object' END, p.name, p.home.city;
END;
/

-- SELECT INTO
DECLARE
  p obj_person;
  q obj_person;
  a obj_address;
  n int;
  s varchar2(20);
  l obj_persons;
  r obj_column%ROWTYPE;
BEGIN
  SELECT p INTO p FROM obj_column WHERE id = 1;
  obj_show('a column', p);
  SELECT VALUE(t) INTO p FROM obj_rows t WHERE id = 1;
  obj_show('a row', p);
  SELECT p INTO p FROM obj_column WHERE id = 2;
  obj_show('no object', p);
  -- one column for each attribute works, too
  SELECT id, name, home INTO p FROM obj_rows WHERE id = 1;
  obj_show('attributes', p);
  -- in a list, at any place
  SELECT id, p INTO n, p FROM obj_column WHERE id = 1;
  obj_show('second in a list', p, n);
  SELECT c.p, c.id, VALUE(t) INTO p, n, q FROM obj_column c, obj_rows t WHERE c.id = 1 AND t.id = 1;
  obj_show('first in a list', p, n);
  obj_show('last in a list', q);
  SELECT c.p.home, c.p.home.city INTO a, s FROM obj_column c WHERE id = 1;
  RAISE INFO 'attribute: % % %', a.city, a.zip, s;
  -- into a part of a variable
  SELECT home INTO p.home FROM obj_rows WHERE id = 1;
  obj_show('into an attribute', p);
  l := obj_persons(NULL, NULL);
  SELECT p INTO l(2) FROM obj_column WHERE id = 1;
  obj_show('into an element', l(2), l.COUNT);
  -- into a package
  SELECT p INTO obj_pkg.p FROM obj_column WHERE id = 1;
  obj_show('package', obj_pkg.p);
  SELECT id, VALUE(t) INTO obj_pkg.n, obj_pkg.p FROM obj_rows t WHERE id = 1;
  obj_show('package, list', obj_pkg.p, obj_pkg.n);
  -- a record for the row isn't an object for the column
  SELECT * INTO r FROM obj_column WHERE id = 1;
  obj_show('record', r.p, r.id);
  SELECT p BULK COLLECT INTO l FROM obj_column ORDER BY id;
  obj_show('bulk collect', l(1), l.COUNT);
  SELECT VALUE(t) BULK COLLECT INTO l FROM obj_rows t ORDER BY id;
  obj_show('bulk collect of rows', l(1), l.COUNT);
END;
/

-- what raises an error leaves the variable as it was
DECLARE
  p obj_person := obj_person(9, 'before', NULL);
BEGIN
  BEGIN
    SELECT p INTO p FROM obj_column WHERE id = 99;
  EXCEPTION WHEN NO_DATA_FOUND THEN obj_show('no data', p);
  END;
  BEGIN
    SELECT p INTO p FROM obj_column;
  EXCEPTION WHEN TOO_MANY_ROWS THEN obj_show('too many rows', p);
  END;
  -- one column of another type
  BEGIN
    SELECT home INTO p FROM obj_rows WHERE id = 1;
  EXCEPTION WHEN OTHERS THEN obj_show('another type', p);
  END;
END;
/

-- cursors
DECLARE
  CURSOR c1 IS SELECT p FROM obj_column ORDER BY id;
  CURSOR c2 IS SELECT id, VALUE(t) AS p FROM obj_rows t ORDER BY id;
  r SYS_REFCURSOR;
  p obj_person;
  n int;
BEGIN
  OPEN c1;
  LOOP
    FETCH c1 INTO p;
    EXIT WHEN c1%NOTFOUND;
    obj_show('fetch', p);
  END LOOP;
  CLOSE c1;
  OPEN c2;
  FETCH c2 INTO n, p;
  obj_show('fetch, list', p, n);
  CLOSE c2;
  OPEN r FOR 'SELECT p FROM obj_column WHERE id = :1' USING 1;
  FETCH r INTO p;
  obj_show('cursor variable', p);
  CLOSE r;
  FOR x IN c2 LOOP
    obj_show('loop', x.p, x.id);
  END LOOP;
END;
/

-- RETURNING and dynamic SQL
DECLARE
  p obj_person;
  n int;
BEGIN
  UPDATE obj_column SET id = id WHERE id = 1 RETURNING p INTO p;
  obj_show('returning', p);
  UPDATE obj_column SET id = id WHERE id = 1 RETURNING id, p INTO n, p;
  obj_show('returning, list', p, n);
  INSERT INTO obj_rows t VALUES (obj_person(3, 'new', NULL)) RETURNING VALUE(t) INTO p;
  obj_show('returning a row', p);
  EXECUTE IMMEDIATE 'SELECT VALUE(t) FROM obj_rows t WHERE id = :1' INTO p USING 1;
  obj_show('dynamic', p);
  EXECUTE IMMEDIATE 'SELECT id, p FROM obj_column WHERE id = :1' INTO n, p USING 1;
  obj_show('dynamic, list', p, n);
  -- and back into a table
  p.id := 4;
  INSERT INTO obj_rows VALUES (p);
  SELECT COUNT(*) INTO n FROM obj_rows t WHERE t.id = p.id AND t.home.city = p.home.city;
  RAISE INFO 'inserted: %', n;
END;
/
DECLARE
  l obj_persons;
  n int;
BEGIN
  SELECT VALUE(t) BULK COLLECT INTO l FROM obj_rows t;
  FORALL i IN 1 .. l.COUNT INSERT INTO obj_rows VALUES (l(i));
  SELECT COUNT(*) INTO n FROM obj_rows;
  RAISE INFO 'forall: % %', l.COUNT, n;
END;
/

-- a variable with the name of a table alias
DECLARE
  t obj_person := obj_person(1, 'variable', obj_address('paris', 75));
  s varchar2(20);
BEGIN
  SELECT t.home.city INTO s FROM dual;
  RAISE INFO 'variable: %', s;
  SELECT c.p.home.city || ' ' || t.home.city INTO s FROM obj_column c WHERE c.id = t.id;
  RAISE INFO 'both: %', s;
END;
/

-- a record can't be in a list
DECLARE
  r obj_column%ROWTYPE;
  n int;
BEGIN
  SELECT id, p, 1 INTO r, n FROM obj_column WHERE id = 1;
END;
/

DROP PROCEDURE obj_show;
DROP PACKAGE obj_pkg;
DROP TABLE obj_column, obj_rows;
DROP TYPE obj_persons;
DROP TYPE obj_person;
DROP TYPE obj_address;
