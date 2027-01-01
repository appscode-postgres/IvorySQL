--
-- References to objects in PL/iSQL
--
CREATE TYPE por_person AS OBJECT (id int, name varchar2(10), parent REF por_person);
/
CREATE TABLE por_people OF por_person;
INSERT INTO por_people VALUES (1, 'root', NULL);
INSERT INTO por_people SELECT 2, 'kid', REF(p) FROM por_people p;
CREATE TABLE por_orders (id int, buyer REF por_person);
INSERT INTO por_orders SELECT id, REF(p) FROM por_people p;

-- parameters, results and variables
CREATE FUNCTION por_name(r REF por_person) RETURN varchar2 IS
  p por_person;
BEGIN
  SELECT DEREF(r) INTO p FROM dual;
  RETURN p.name;
END;
/
CREATE FUNCTION por_ref(n int) RETURN REF por_person IS
  r REF por_person;
BEGIN
  SELECT REF(p) INTO r FROM por_people p WHERE p.id = n;
  RETURN r;
END;
/
SELECT id, por_name(buyer) AS buyer FROM por_orders ORDER BY id;
SELECT por_name(por_ref(2)) AS a, DEREF(por_ref(2)).name AS b, por_ref(2).parent.name AS c,
       por_name(NULL) AS d FROM dual;
DECLARE
  a REF por_person := por_ref(2);
  b REF por_person;
  n varchar2(10);
BEGIN
  RAISE INFO 'null: %, %', a IS NULL, b IS NULL;
  b := a;
  RAISE INFO 'same: %, %', b = a, b = por_ref(1);
  SELECT DEREF(a).parent.name INTO n FROM dual;
  RAISE INFO 'parent: %', n;
  UPDATE por_orders SET buyer = a WHERE id = 1;
  INSERT INTO por_orders VALUES (3, por_ref(1));
  a := NULL;
  RAISE INFO 'null: %, %', a IS NULL, b IS NULL;
  FOR c IN (SELECT id, buyer FROM por_orders ORDER BY id) LOOP
    a := c.buyer;
    RAISE INFO '% %', c.id, por_name(a);
  END LOOP;
END;
/
-- %TYPE, %ROWTYPE, records, collections and cursors
DECLARE
  a por_orders.buyer%TYPE;
  o por_orders%ROWTYPE;
  TYPE rec IS RECORD (id int, r REF por_person);
  TYPE list IS TABLE OF REF por_person;
  TYPE cur IS REF CURSOR;
  v rec;
  l list;
  rc cur;
  CURSOR c(p REF por_person) IS SELECT id FROM por_orders WHERE buyer = p ORDER BY id;
BEGIN
  SELECT buyer INTO a FROM por_orders WHERE id = 3;
  SELECT * INTO o FROM por_orders WHERE id = 2;
  SELECT id, buyer INTO v FROM por_orders WHERE id = 1;
  RAISE INFO '% % %', por_name(a), por_name(o.buyer), por_name(v.r);
  SELECT buyer BULK COLLECT INTO l FROM por_orders ORDER BY id;
  RAISE INFO '% % %', l.COUNT, por_name(l(1)), por_name(l(3));
  FOR i IN c(a) LOOP RAISE INFO 'order %', i.id; END LOOP;
  OPEN rc FOR SELECT buyer FROM por_orders WHERE id = 3;
  FETCH rc INTO a;
  CLOSE rc;
  RAISE INFO '%', por_name(a);
END;
/
-- packages and nested subprograms
CREATE PACKAGE por_pkg IS
  last REF por_person;
  PROCEDURE take(r IN OUT REF por_person);
END;
/
CREATE PACKAGE BODY por_pkg IS
  PROCEDURE take(r IN OUT REF por_person) IS BEGIN last := r; r := NULL; END;
END;
/
DECLARE
  a REF por_person;
  FUNCTION nested(n int) RETURN REF por_person IS BEGIN RETURN por_ref(n); END;
  PROCEDURE give(r OUT REF por_person) IS BEGIN r := nested(1); END;
BEGIN
  give(a);
  por_pkg.take(a);
  RAISE INFO '% %', a IS NULL, por_name(por_pkg.last);
END;
/
-- other types
SELECT CAST(NULL AS REF por_person) IS NULL AS no_reference FROM dual;
CREATE TYPE por_list AS TABLE OF REF por_person;
/
CREATE TYPE por_other AS OBJECT (id int);
/
CREATE TABLE por_others OF por_other;
INSERT INTO por_others VALUES (1);
\set VERBOSITY sqlstate
DECLARE a REF por_person; BEGIN SELECT REF(o) INTO a FROM por_others o; END;
/
DECLARE a REF por_other; BEGIN a := por_ref(1); END;
/
\set VERBOSITY default
DECLARE a REF por_missing; BEGIN NULL; END;
/
DECLARE a REF varchar2; BEGIN NULL; END;
/

-- "ref" is still a name
CREATE TABLE por_names (ref int, x int);
INSERT INTO por_names VALUES (1, 2);
SELECT n.ref a, n.x b, ref.x FROM por_names ref, por_names n;
CREATE FUNCTION por_named(ref por_other) RETURN int IS BEGIN RETURN ref.id; END;
/
SELECT por_named(por_other(5)) FROM dual;

DROP FUNCTION por_named;
DROP TABLE por_names, por_others;
DROP TYPE por_list;
DROP TYPE por_other;
DROP PACKAGE por_pkg;
DROP FUNCTION por_name;
DROP FUNCTION por_ref;
DROP TABLE por_orders, por_people;
DROP TYPE por_person;
