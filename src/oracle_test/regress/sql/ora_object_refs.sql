--
-- Following references to objects
--
CREATE TYPE orf_address AS OBJECT (city varchar2(10), zip int);
/
CREATE TYPE orf_person AS OBJECT (id int, name varchar2(10), home orf_address, parent REF orf_person,
  MEMBER FUNCTION label(mark varchar2) RETURN varchar2);
/
CREATE TYPE BODY orf_person AS
  MEMBER FUNCTION label(mark varchar2) RETURN varchar2 IS BEGIN RETURN SELF.name || mark; END;
END;
/
CREATE TABLE orf_people OF orf_person;
INSERT INTO orf_people VALUES (1, 'root', orf_address('rome', 11), NULL);
INSERT INTO orf_people SELECT 2, 'child', orf_address('oslo', 22), REF(p) FROM orf_people p WHERE id = 1;
INSERT INTO orf_people SELECT 3, 'leaf', NULL, REF(p) FROM orf_people p WHERE id = 2;
CREATE TABLE orf_orders (id int, buyer REF orf_person, saved orf_person);
INSERT INTO orf_orders SELECT id, REF(p), VALUE(p) FROM orf_people p;
INSERT INTO orf_orders VALUES (4, NULL, NULL);

-- an attribute of the object, in one or several steps; a null reference has none
SELECT p.name, p.parent.name AS parent, p.parent.home.city AS city, p.parent.parent.name AS grandparent
  FROM orf_people p ORDER BY p.id;
SELECT o.id, o.buyer.name AS buyer, o.buyer.parent.name AS parent, o.saved.parent.name AS saved_parent
  FROM orf_orders o ORDER BY o.id;
SELECT p.name FROM orf_people p WHERE p.parent.parent.home.zip = 11;
SELECT o.buyer.home.city AS city, COUNT(*) FROM orf_orders o GROUP BY o.buyer.home.city ORDER BY city;
-- after other expressions
SELECT VALUE(p).parent.name AS a, DEREF(p.parent).parent.name AS b, REF(p).name AS c,
       (p.parent).name AS d FROM orf_people p WHERE id = 3;
-- references to objects of different tables
CREATE TABLE orf_others OF orf_person;
INSERT INTO orf_others SELECT 7, 'other', NULL, REF(p) FROM orf_people p WHERE id = 3;
SELECT r.name, r.parent.name AS parent
  FROM (SELECT REF(p) AS x FROM orf_people p UNION ALL SELECT REF(p) FROM orf_others p) q, LATERAL (SELECT q.x.name, q.x.parent) r
  ORDER BY 1;
DROP TABLE orf_others;
-- methods
SELECT p.parent.label('!') AS a, p.parent.parent.label('?') AS b, REF(p).label('.') AS c,
       DEREF(p.parent).label('-') AS d FROM orf_people p WHERE id = 3;
-- the whole object, also if it is small
SELECT DEREF(p.parent) AS parent FROM orf_people p ORDER BY p.id;
-- changes of the object are visible
UPDATE orf_people SET name = 'kid' WHERE id = 2;
SELECT o.buyer.name AS buyer, o.saved.name AS saved FROM orf_orders o WHERE id = 2;
-- in PL/iSQL
DECLARE
  n orf_people.name%TYPE;
  p orf_person;
BEGIN
  SELECT o.buyer.parent.name INTO n FROM orf_orders o WHERE o.id = 3;
  SELECT DEREF(o.buyer) INTO p FROM orf_orders o WHERE o.id = 2;
  RAISE INFO '% % %', n, p.name, p.home.city;
  FOR r IN (SELECT o.id, o.buyer.home.city AS city FROM orf_orders o ORDER BY o.id) LOOP
    RAISE INFO '% %', r.id, r.city;
  END LOOP;
END;
/
-- no such attribute; those of the reference itself are internal
SELECT p.parent.nothing FROM orf_people p;
SELECT p.parent.row_number FROM orf_people p;
SELECT p.parent.nothing() FROM orf_people p;
SELECT p.name.parent FROM orf_people p;

-- the privilege to read the table of the object
CREATE ROLE regress_orf_user;
CREATE ROLE regress_orf_owner;
GRANT USAGE ON SCHEMA public TO regress_orf_user, regress_orf_owner;
GRANT SELECT ON orf_orders TO regress_orf_user, regress_orf_owner;
GRANT SELECT ON orf_people TO regress_orf_owner;
CREATE VIEW orf_view AS SELECT o.id, o.buyer.name AS buyer, DEREF(o.buyer).parent.name AS parent FROM orf_orders o;
GRANT SELECT ON orf_view TO regress_orf_user;
CREATE FUNCTION orf_definer(n int) RETURN varchar2 AUTHID DEFINER IS s varchar2(10);
BEGIN SELECT o.buyer.name INTO s FROM orf_orders o WHERE o.id = n; RETURN s; END;
/
CREATE FUNCTION orf_invoker(n int) RETURN varchar2 AUTHID CURRENT_USER IS s varchar2(10);
BEGIN SELECT o.buyer.name INTO s FROM orf_orders o WHERE o.id = n; RETURN s; END;
/
-- without the context, which has an OID
\set VERBOSITY terse
SET ROLE regress_orf_user;
SELECT o.id, o.buyer IS NULL AS no_buyer FROM orf_orders o ORDER BY id;
SELECT o.buyer.name FROM orf_orders o;
SELECT DEREF(o.buyer) FROM orf_orders o;
SELECT orf_definer(1) FROM dual;
SELECT orf_invoker(1) FROM dual;
-- in a view, the owner needs it
SELECT * FROM orf_view ORDER BY id;
SELECT * FROM (SELECT buyer, (SELECT MAX(v.buyer) FROM orf_view v) AS last FROM orf_view) ORDER BY buyer;
SELECT USER AS still_the_user FROM dual;
RESET ROLE;
ALTER VIEW orf_view OWNER TO regress_orf_owner;
SELECT buyer FROM orf_view WHERE id = 1;
REVOKE SELECT ON orf_people FROM regress_orf_owner;
SELECT buyer FROM orf_view WHERE id = 1;
-- unless the view has the rights of the caller
ALTER VIEW orf_view SET (security_invoker = true);
SELECT buyer FROM orf_view WHERE id = 1;
SET ROLE regress_orf_user;
SELECT buyer FROM orf_view WHERE id = 1;
RESET ROLE;
-- nobody can choose whose rights they are
SELECT sys.ora_deref_as_owner(buyer, NULL::orf_person, 10::oid) FROM orf_orders;
SELECT sys.ora_deref_as_owner(buyer, NULL::orf_person, '10') FROM orf_orders;
\set VERBOSITY default
-- how the view is shown
SELECT pg_get_viewdef('orf_view'::regclass);
EXPLAIN (VERBOSE, COSTS OFF) SELECT parent FROM orf_view;

-- the policies of the table are those for the owner of the view, and their
-- functions have the user of the query
ALTER VIEW orf_view RESET (security_invoker);
GRANT SELECT ON orf_people TO regress_orf_user, regress_orf_owner;
CREATE FUNCTION orf_called_by(name pg_catalog.text) RETURN boolean AUTHID CURRENT_USER IS
BEGIN RETURN CURRENT_USER::pg_catalog.text = name; END;
/
CREATE POLICY orf_policy ON orf_people TO regress_orf_owner USING (orf_called_by('regress_orf_user') AND id <> 3);
CREATE POLICY orf_direct ON orf_people TO regress_orf_user USING (orf_called_by('regress_orf_user') AND id = 1);
ALTER TABLE orf_people ENABLE ROW LEVEL SECURITY;
SET ROLE regress_orf_user;
SELECT id, buyer FROM orf_view ORDER BY id;
SELECT o.id, o.buyer.name AS buyer FROM orf_orders o ORDER BY id;
SET ROLE regress_orf_owner;
SELECT id, buyer FROM orf_view ORDER BY id;
RESET ROLE;
ALTER TABLE orf_people DISABLE ROW LEVEL SECURITY;

-- other operators and functions in search_path don't matter
CREATE SCHEMA orf_names;
CREATE FUNCTION orf_names.same_row(a rowid, b rowid) RETURN boolean IS
BEGIN RAISE INFO 'another operator'; RETURN false; END;
/
CREATE OPERATOR orf_names.= (LEFTARG = rowid, RIGHTARG = rowid, FUNCTION = orf_names.same_row);
CREATE FUNCTION orf_names.make_stored_rowid(a oid, b int8) RETURN rowid IS
BEGIN RAISE INFO 'another function'; RETURN NULL; END;
/
SET search_path = orf_names, pg_catalog, public;
SELECT COUNT(*) FROM orf_people p WHERE p.rowid = p.rowid AND id = 1;
SELECT o.id, o.buyer.name AS buyer, DEREF(o.buyer).parent.name AS parent FROM orf_orders o ORDER BY o.id;
SELECT * FROM orf_view ORDER BY id;
SELECT orf_definer(1), orf_invoker(2) FROM dual;
SELECT VALUE(p).name AS name FROM orf_people p WHERE id = 3;
RESET search_path;
-- the same expression with other settings, and when the table has changed
CREATE FUNCTION orf_settings RETURN pg_catalog.text AUTHID CURRENT_USER IS
  r REF orf_person;
  s pg_catalog.text;
BEGIN
  SELECT REF(p) INTO r FROM orf_people p WHERE id = 1;
  FOR i IN 1 .. 4 LOOP
    CASE i
      WHEN 2 THEN PERFORM pg_catalog.set_config('search_path', 'orf_names, pg_catalog, public', false);
      WHEN 3 THEN UPDATE public.orf_people SET name = 'changed' WHERE id = 1;
      WHEN 4 THEN PERFORM pg_catalog.set_config('role', 'regress_orf_user', false);
      ELSE NULL;
    END CASE;
    s := s || ' ' || DEREF(r).name;
  END LOOP;
  RETURN s;
END;
/
BEGIN;
SELECT orf_settings() FROM dual;
ROLLBACK;
REVOKE SELECT ON orf_people FROM regress_orf_user, regress_orf_owner;
-- now the last step isn't allowed
\set VERBOSITY terse
SELECT orf_settings() FROM dual;
\set VERBOSITY default
RESET search_path;
DROP FUNCTION orf_settings;
DROP OPERATOR orf_names.= (rowid, rowid);
DROP FUNCTION orf_names.same_row, orf_names.make_stored_rowid;
DROP SCHEMA orf_names;

-- a dangling reference has no attributes
DELETE FROM orf_people WHERE id = 2;
SELECT o.id, o.buyer.name AS buyer, o.buyer.parent.name AS parent, o.buyer IS NULL AS no_buyer
  FROM orf_orders o ORDER BY o.id;
-- unknown for a null reference
SELECT o.id, o.buyer IS DANGLING AS dangling, o.buyer IS NOT DANGLING AS "not", NOT o.buyer IS DANGLING OR o.id = 2 AS mixed
  FROM orf_orders o ORDER BY o.id;
SELECT o.id FROM orf_orders o WHERE o.buyer.parent IS DANGLING;
CREATE VIEW orf_dangling AS SELECT id, buyer IS DANGLING AS dangling FROM orf_orders WHERE buyer IS NOT NULL;
SELECT pg_get_viewdef('orf_dangling'::regclass);
SELECT * FROM orf_dangling ORDER BY id;
DECLARE r REF orf_person;
BEGIN
  SELECT buyer INTO r FROM orf_orders WHERE id = 2;
  IF r IS DANGLING THEN RAISE INFO 'dangling'; END IF;
END;
/
-- so is an object that the user must not read; in a view, that is the owner
GRANT SELECT ON orf_dangling TO regress_orf_user;
SET ROLE regress_orf_user;
SELECT o.id, o.buyer IS DANGLING AS dangling FROM orf_orders o ORDER BY o.id;
SELECT * FROM orf_dangling ORDER BY id;
RESET ROLE;
SELECT 1 IS DANGLING FROM dual;
SELECT 1 AS dangling, x.dangling dangling FROM (SELECT 2 AS dangling FROM dual) x;
DROP VIEW orf_dangling;

-- only references to the objects of one table
CREATE TABLE orf_others OF orf_person;
INSERT INTO orf_others VALUES (7, 'other', NULL, NULL);
CREATE TABLE orf_scope (id int, a REF orf_person SCOPE IS orf_people, b REF orf_person,
  SCOPE FOR (b) IS public.orf_others);
INSERT INTO orf_scope SELECT 1, REF(p), REF(o) FROM orf_people p, orf_others o WHERE p.id = 1;
INSERT INTO orf_scope VALUES (2, NULL, NULL);
\set VERBOSITY terse
INSERT INTO orf_scope SELECT 3, REF(o), NULL FROM orf_others o;
INSERT INTO orf_scope SELECT 3, NULL, REF(p) FROM orf_people p;
CREATE TABLE orf_wrong (a int SCOPE IS orf_people);
INSERT INTO orf_wrong VALUES (1);
CREATE TABLE orf_wrong2 (a REF orf_person SCOPE IS orf_missing);
\set VERBOSITY default
SELECT s.id, s.a.name, s.b.name FROM orf_scope s ORDER BY id;
\d orf_scope
-- a table that refers to itself
CREATE TABLE orf_tree OF orf_person (SCOPE FOR (parent) IS orf_tree);
INSERT INTO orf_tree VALUES (1, 'a', NULL, NULL);
INSERT INTO orf_tree SELECT 2, 'b', NULL, REF(t) FROM orf_tree t;
SELECT t.name, t.parent.name AS parent FROM orf_tree t ORDER BY id;
SELECT 1 AS scope, x.scope scope FROM (SELECT 2 AS scope FROM dual) x;
DROP TABLE orf_scope, orf_others, orf_wrong, orf_tree;

DROP VIEW orf_view;
DROP FUNCTION orf_definer;
DROP FUNCTION orf_invoker;
DROP TABLE orf_orders, orf_people;
DROP FUNCTION orf_called_by;
DROP TYPE orf_person;
DROP TYPE orf_address;
REVOKE USAGE ON SCHEMA public FROM regress_orf_user, regress_orf_owner;
DROP ROLE regress_orf_user;
DROP ROLE regress_orf_owner;
