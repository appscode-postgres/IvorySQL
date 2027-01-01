--
-- PL/iSQL code must not get the rights of another user, or keep them
--
CREATE USER regress_plr_owner;
CREATE USER regress_plr_other;
GRANT USAGE ON SCHEMA regress_plr_owner TO regress_plr_other;
SET SESSION AUTHORIZATION regress_plr_owner;
CREATE TYPE nums AS TABLE OF number;
/
CREATE TYPE obj AS OBJECT (id number, name varchar2(64));
/
CREATE TYPE objs AS TABLE OF obj;
/
CREATE TABLE secret (v number);
INSERT INTO secret VALUES (42), (43), (44);

--
-- A pipelined function with the rights of its owner.  Between two rows, and
-- after it has ended in any way, the caller has his own rights.
--
CREATE FUNCTION read_secret RETURN nums PIPELINED AUTHID DEFINER IS
BEGIN
  FOR r IN (SELECT v FROM secret ORDER BY v) LOOP
    PIPE ROW (r.v);
  END LOOP;
END;
/
CREATE FUNCTION who_forever RETURN objs PIPELINED AUTHID DEFINER IS
  i number := 0;
BEGIN
  LOOP
    i := i + 1;
    PIPE ROW (obj(i, current_user));
  END LOOP;
END;
/
CREATE FUNCTION one_row_then_error RETURN nums PIPELINED AUTHID DEFINER IS
BEGIN
  PIPE ROW (1);
  RAISE_APPLICATION_ERROR(-20001, 'failed');
END;
/
SET SESSION AUTHORIZATION regress_plr_other;
SET search_path = regress_plr_other, regress_plr_owner;
CREATE FUNCTION caller(x number) RETURN varchar2 AUTHID CURRENT_USER IS
BEGIN
  RETURN current_user || ' ' || x;
END;
/
-- all rows, and only the first ones
SELECT caller(column_value) FROM TABLE(read_secret());
SELECT caller(column_value) FROM TABLE(read_secret()) WHERE ROWNUM <= 2;
SELECT id, name, caller(id) FROM TABLE(who_forever()) WHERE ROWNUM <= 2;
SELECT current_user FROM dual;
SELECT * FROM secret;
-- an error in the function
SELECT * FROM TABLE(one_row_then_error());
SELECT current_user FROM dual;
SELECT * FROM secret;
-- a loop that is left early, and the time between two fetches
DECLARE
  n number;
  w varchar2(100);
  CURSOR c IS SELECT caller(column_value) FROM TABLE(read_secret());
BEGIN
  FOR r IN (SELECT * FROM TABLE(read_secret())) LOOP
    RAISE NOTICE 'in the loop: %', current_user;
    EXIT;
  END LOOP;
  OPEN c;
  FETCH c INTO w;
  RAISE NOTICE 'fetched as %, now %', w, current_user;
  BEGIN
    SELECT count(*) INTO n FROM secret;
    RAISE NOTICE 'the table can be read';
  EXCEPTION WHEN OTHERS THEN
    RAISE NOTICE '%', SQLERRM;
  END;
  FETCH c INTO w;
  RAISE NOTICE 'fetched as %', w;
  CLOSE c;
  RAISE NOTICE 'after the cursor: %', current_user;
END;
/

--
-- ROLLBACK TO in a procedure with the rights of its owner, and in its caller
--
SET SESSION AUTHORIZATION regress_plr_owner;
CREATE TABLE log (who varchar2(64), n number);
CREATE PROCEDURE write_log AUTHID DEFINER IS
BEGIN
  SAVEPOINT s;
  INSERT INTO log VALUES (current_user, 1);
  ROLLBACK TO s;
  INSERT INTO log VALUES (current_user, 2);
  RAISE NOTICE 'definer: %', current_user;
END;
/
CREATE PROCEDURE fail_after_savepoint AUTHID DEFINER IS
BEGIN
  SAVEPOINT s;
  INSERT INTO log VALUES (current_user, 3);
  RAISE NO_DATA_FOUND;
END;
/
SET SESSION AUTHORIZATION regress_plr_other;
CREATE PROCEDURE call_both AUTHID CURRENT_USER IS
BEGIN
  SAVEPOINT a;
  write_log();
  ROLLBACK TO a;
  RAISE NOTICE 'after ROLLBACK TO: %', current_user;
  BEGIN
    fail_after_savepoint();
  EXCEPTION WHEN NO_DATA_FOUND THEN
    RAISE NOTICE 'after an error: %', current_user;
  END;
  INSERT INTO log VALUES (current_user, 4);
END;
/
CALL write_log();
SELECT current_user FROM dual;
CALL call_both();
SELECT current_user FROM dual;
SET SESSION AUTHORIZATION regress_plr_owner;
SELECT * FROM log ORDER BY n;

--
-- The types of another user need a privilege in every place
--
SET SESSION AUTHORIZATION regress_plr_other;
DECLARE
  x regress_plr_owner.nums;
BEGIN
  x := regress_plr_owner.nums(1);
  RAISE NOTICE 'not allowed: %', x;
END;
/
DECLARE
  TYPE r IS RECORD (x regress_plr_owner.nums);
  y r;
BEGIN
  SELECT regress_plr_owner.nums(1) INTO y.x FROM dual;
  RAISE NOTICE 'not allowed: %', y.x;
END;
/
CREATE TYPE mine AS TABLE OF regress_plr_owner.obj;
/
CREATE TYPE mine AS OBJECT (x regress_plr_owner.nums);
/
CREATE TABLE mine (x regress_plr_owner.nums);
CREATE FUNCTION mine(x regress_plr_owner.nums) RETURN number IS
BEGIN
  RETURN x.COUNT;
END;
/
-- and nobody else can change them
CREATE OR REPLACE TYPE regress_plr_owner.nums AS TABLE OF varchar2(1);
/
DROP TYPE regress_plr_owner.nums;
SET SESSION AUTHORIZATION regress_plr_owner;
SELECT nums(1, 2) FROM dual;

RESET SESSION AUTHORIZATION;
RESET search_path;
SET client_min_messages = warning;
DROP USER regress_plr_other CASCADE;
DROP USER regress_plr_owner CASCADE;
