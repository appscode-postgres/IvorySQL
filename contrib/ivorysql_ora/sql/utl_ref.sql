--
-- The package UTL_REF: reading and changing objects through references
--
CREATE TYPE utr_address AS OBJECT (city varchar2(10));
/
CREATE TYPE utr_person AS OBJECT (id int, name varchar2(10), "Home" utr_address, parent REF utr_person);
/
CREATE TABLE utr_people OF utr_person;
INSERT INTO utr_people VALUES (1, 'root', NULL, NULL);
INSERT INTO utr_people SELECT 2, 'kid', utr_address('rome'), REF(p) FROM utr_people p;
CREATE TABLE utr_refs (id int, r REF utr_person);
INSERT INTO utr_refs SELECT id, REF(p) FROM utr_people p;
CREATE FUNCTION utr_ref(n int) RETURN REF utr_person IS r REF utr_person;
BEGIN SELECT u.r INTO r FROM utr_refs u WHERE u.id = n; RETURN r; END;
/

-- read, change, lock and delete
DECLARE
  r REF utr_person := utr_ref(2);
  o utr_person;
BEGIN
  utl_ref.select_object(r, o);
  RAISE INFO 'selected: % % %', o.id, o.name, o."Home".city;
  o.name := 'new';
  o."Home" := utr_address('oslo');
  utl_ref.update_object(r, o);
  o := NULL;
  utl_ref.lock_object(r);
  utl_ref.lock_object(r, o);
  RAISE INFO 'locked: % %', o.name, o."Home".city;
  -- the parent, in one call
  utl_ref.select_object(o.parent, o);
  RAISE INFO 'parent: %', o.name;
  utl_ref.update_object(r, utr_person(3, NULL, NULL, NULL));
END;
/
SELECT * FROM utr_people ORDER BY id;
DECLARE o utr_person := utr_person(9, 'x', NULL, NULL);
BEGIN
  utl_ref.delete_object(reference => utr_ref(2));
  utl_ref.select_object(reference => utr_ref(1), object => o);
  RAISE INFO '% %', o.id, o.name;
END;
/
SELECT * FROM utr_people ORDER BY id;

-- a reference that is null or dangling
DECLARE
  o utr_person := utr_person(9, 'x', NULL, NULL);
  PROCEDURE try(what varchar2, n int) IS
  BEGIN
    CASE what
      WHEN 'select' THEN utl_ref.select_object(utr_ref(n), o);
      WHEN 'lock' THEN utl_ref.lock_object(utr_ref(n));
      WHEN 'lock2' THEN utl_ref.lock_object(utr_ref(n), o);
      WHEN 'update' THEN utl_ref.update_object(utr_ref(n), o);
      WHEN 'delete' THEN utl_ref.delete_object(utr_ref(n));
    END CASE;
    RAISE INFO '% %: done', what, n;
  EXCEPTION
    WHEN no_data_found THEN RAISE INFO '% %: no data found, %', what, n, o.id;
    WHEN OTHERS THEN RAISE INFO '% %: % %', what, n, SQLERRM, o.id;
  END;
BEGIN
  INSERT INTO utr_refs VALUES (3, NULL);
  FOR n IN 2 .. 3 LOOP
    try('select', n); try('lock', n); try('lock2', n); try('update', n); try('delete', n);
  END LOOP;
END;
/
-- no null objects in the table
DECLARE o utr_person; BEGIN utl_ref.update_object(utr_ref(1), o); END;
/
-- other types
DECLARE o utr_address; BEGIN utl_ref.select_object(utr_ref(1), o); END;
/
DECLARE n int; BEGIN utl_ref.select_object(utr_ref(1), n); END;
/
BEGIN utl_ref.update_object(utr_ref(1), 'x'::text); END;
/
SELECT sys.ora_ref_delete(5);

-- constraints and triggers apply, and the changes are undone like others
ALTER TABLE utr_people ADD CHECK (name <> 'bad');
DECLARE o utr_person;
BEGIN
  utl_ref.select_object(utr_ref(1), o);
  SAVEPOINT s;
  o.name := 'good';
  utl_ref.update_object(utr_ref(1), o);
  ROLLBACK TO s;
  utl_ref.select_object(utr_ref(1), o);
  RAISE INFO '%', o.name;
  o.name := 'bad';
  utl_ref.update_object(utr_ref(1), o);
EXCEPTION WHEN check_violation THEN RAISE INFO 'check';
END;
/

-- other operators and functions in search_path don't matter
CREATE SCHEMA utr_names;
CREATE FUNCTION utr_names.same_row(a rowid, b rowid) RETURN boolean IS
BEGIN RAISE INFO 'another operator'; RETURN false; END;
/
CREATE OPERATOR utr_names.= (LEFTARG = rowid, RIGHTARG = rowid, FUNCTION = utr_names.same_row);
SET search_path = utr_names, pg_catalog, public;
DECLARE o utr_person; n int;
BEGIN
  SELECT COUNT(*) INTO n FROM utr_people p WHERE p.rowid = p.rowid AND id = 1;
  utl_ref.select_object(utr_ref(1), o);
  utl_ref.lock_object(utr_ref(1));
  utl_ref.lock_object(utr_ref(1), o);
  utl_ref.update_object(utr_ref(1), o);
  RAISE INFO '% %', n, o.name;
  utl_ref.delete_object(utr_ref(1));
  SELECT COUNT(*) INTO n FROM utr_people WHERE id = 1;
  RAISE INFO 'left: %', n;
  ROLLBACK;
END;
/
RESET search_path;
DROP OPERATOR utr_names.= (rowid, rowid);
DROP FUNCTION utr_names.same_row;
DROP SCHEMA utr_names;

-- the privileges are those of the caller
CREATE ROLE regress_utr;
GRANT USAGE ON SCHEMA public TO regress_utr;
GRANT SELECT ON utr_refs TO regress_utr;
GRANT SELECT, UPDATE (name) ON utr_people TO regress_utr;
\set VERBOSITY terse
SET ROLE regress_utr;
DECLARE o utr_person; BEGIN utl_ref.select_object(utr_ref(1), o); RAISE INFO '%', o.name; END;
/
DECLARE o utr_person; BEGIN utl_ref.select_object(utr_ref(1), o); utl_ref.update_object(utr_ref(1), o); END;
/
BEGIN utl_ref.delete_object(utr_ref(1)); END;
/
RESET ROLE;
REVOKE ALL ON utr_people FROM regress_utr;
SET ROLE regress_utr;
DECLARE o utr_person; BEGIN utl_ref.select_object(utr_ref(1), o); END;
/
BEGIN utl_ref.lock_object(utr_ref(1)); END;
/
-- to lock an object, SELECT is not enough
RESET ROLE;
GRANT SELECT ON utr_people TO regress_utr;
SET ROLE regress_utr;
BEGIN utl_ref.lock_object(utr_ref(1)); END;
/
DECLARE o utr_person; BEGIN utl_ref.lock_object(utr_ref(1), o); END;
/
-- also if the same call has only read the object before
SELECT sys.ora_ref_select(utr_ref(1), NULL::utr_person, l) FROM (SELECT false AS l FROM dual) v;
SELECT sys.ora_ref_select(utr_ref(1), NULL::utr_person, l) FROM (SELECT false AS l FROM dual UNION ALL SELECT true FROM dual) v;
-- the policies are those for the caller, and their functions have this user
RESET ROLE;
GRANT UPDATE ON utr_people TO regress_utr;
INSERT INTO utr_people VALUES (2, 'hidden', NULL, NULL);
DELETE FROM utr_refs;
INSERT INTO utr_refs SELECT id, REF(p) FROM utr_people p;
CREATE FUNCTION utr_called_by(name pg_catalog.text) RETURN boolean AUTHID CURRENT_USER IS
BEGIN RETURN CURRENT_USER::pg_catalog.text = name; END;
/
CREATE POLICY utr_policy ON utr_people TO regress_utr USING (utr_called_by('regress_utr') AND id = 1);
ALTER TABLE utr_people ENABLE ROW LEVEL SECURITY;
SET ROLE regress_utr;
DECLARE o utr_person;
BEGIN
  utl_ref.select_object(utr_ref(1), o);
  utl_ref.lock_object(utr_ref(1));
  utl_ref.lock_object(utr_ref(1), o);
  RAISE INFO '%', o.name;
  utl_ref.update_object(utr_ref(1), o);
END;
/
BEGIN utl_ref.lock_object(utr_ref(2)); END;
/
DECLARE o utr_person; BEGIN utl_ref.lock_object(utr_ref(2), o); END;
/
RESET ROLE;
\set VERBOSITY default

DROP FUNCTION utr_ref;
DROP TABLE utr_refs, utr_people;
DROP FUNCTION utr_called_by;
DROP TYPE utr_person;
DROP TYPE utr_address;
REVOKE USAGE ON SCHEMA public FROM regress_utr;
DROP ROLE regress_utr;
