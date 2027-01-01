--
-- SQLERRM, DBMS_UTILITY.FORMAT_ERROR_STACK and FORMAT_ERROR_BACKTRACE begin with
-- Oracle's number of the error
--
CREATE TABLE estack_t (a int CONSTRAINT estack_u PRIMARY KEY, b varchar2(3) NOT NULL);
INSERT INTO estack_t VALUES (1, 'x');
CREATE PROCEDURE estack_show(t varchar2) IS
BEGIN
  RAISE NOTICE E'--- %: % <%>\n%', t, SQLCODE, SQLERRM,
    DBMS_UTILITY.FORMAT_ERROR_STACK;
END;
/
CREATE PROCEDURE estack_p(k int) IS
  n int;
  v varchar2(2);
  e exception;
  e5 exception;
  e1 exception;
  PRAGMA EXCEPTION_INIT(e5, -20005);
  PRAGMA EXCEPTION_INIT(e1, -1);
  c sys_refcursor;
BEGIN
  CASE k
  WHEN 1 THEN n := 1 / 0;
  WHEN 2 THEN RAISE no_data_found;
  WHEN 3 THEN raise_application_error(-20001, 'app');
  WHEN 4 THEN raise_application_error(-20001, 'app keep', true);
  WHEN 5 THEN RAISE e5;
  WHEN 6 THEN RAISE e;
  WHEN 7 THEN RAISE e1;
  WHEN 8 THEN raise_application_error(-20001, 'ORA-01403: fake');
  WHEN 9 THEN SELECT a INTO n FROM estack_t WHERE a = 99;
  WHEN 10 THEN INSERT INTO estack_t VALUES (1, 'y');
  WHEN 11 THEN v := 'abc';
  WHEN 12 THEN n := 'abc';
  WHEN 13 THEN INSERT INTO estack_t VALUES (2, NULL);
  WHEN 14 THEN INSERT INTO estack_t VALUES (2, 'long');
  WHEN 15 THEN EXECUTE IMMEDIATE 'SELECT 1 FROM estack_nothing' INTO n;
  WHEN 16 THEN FETCH c INTO n;
  WHEN 17 THEN RAISE too_many_rows;
  WHEN 18 THEN raise_application_error(-20001, NULL);
  WHEN 19 THEN EXECUTE IMMEDIATE 'selec';
  WHEN 20 THEN RAISE EXCEPTION 'ORA-01403: of a user';
  END CASE;
END;
/
CREATE PROCEDURE estack_q(a int, b int) IS
BEGIN
  estack_p(a);
EXCEPTION WHEN OTHERS THEN
  estack_p(b);
END;
/
BEGIN
  FOR k IN 1 .. 20 LOOP
    BEGIN
      estack_p(k);
    EXCEPTION WHEN OTHERS THEN
      estack_show('direct ' || k);
    END;
  END LOOP;
END;
/
-- it has up to 512 bytes, and no half characters
BEGIN
  raise_application_error(-20001, rpad('x', 1000, 'x'));
EXCEPTION WHEN OTHERS THEN
  RAISE NOTICE '% % %', lengthb(SQLERRM), substr(SQLERRM, 1, 15),
    lengthb(DBMS_UTILITY.FORMAT_ERROR_STACK);
END;
/
-- SQLERRM of an error in the message of the next one
BEGIN
  BEGIN
    estack_p(9);
  EXCEPTION WHEN OTHERS THEN
    raise_application_error(-20002, SQLERRM);
  END;
EXCEPTION WHEN OTHERS THEN
  estack_show('SQLERRM as message');
END;
/
-- An error in an exception handler: the former one follows in the stack.
BEGIN
  FOR b IN 1 .. 5 LOOP
    BEGIN
      estack_p(1);
    EXCEPTION WHEN OTHERS THEN
      BEGIN
        estack_p(b);
      EXCEPTION WHEN OTHERS THEN
        estack_show('inner block ' || b);
      END;
      estack_show('after inner block ' || b);
    END;
  END LOOP;
  FOR b IN 1 .. 5 LOOP
    BEGIN
      estack_q(2, b);
    EXCEPTION WHEN OTHERS THEN
      estack_show('out of handler ' || b);
      RAISE NOTICE '%', DBMS_UTILITY.FORMAT_ERROR_BACKTRACE;
    END;
  END LOOP;
  BEGIN
    estack_p(4);
  EXCEPTION WHEN OTHERS THEN
    estack_show('keep without a former error');
  END;
  BEGIN
    BEGIN estack_q(2, 1); EXCEPTION WHEN OTHERS THEN estack_p(5); END;
  EXCEPTION WHEN OTHERS THEN
    estack_show('three');
  END;
  BEGIN
    BEGIN estack_q(2, 1); EXCEPTION WHEN OTHERS THEN estack_p(4); END;
  EXCEPTION WHEN OTHERS THEN
    estack_show('three, keep');
  END;
  BEGIN
    BEGIN estack_q(2, 1); EXCEPTION WHEN OTHERS THEN estack_p(3); END;
  EXCEPTION WHEN OTHERS THEN
    estack_show('three, no keep');
  END;
  BEGIN
    BEGIN estack_q(2, 1); EXCEPTION WHEN OTHERS THEN RAISE; END;
  EXCEPTION WHEN OTHERS THEN
    estack_show('raised again');
  END;
  BEGIN
    BEGIN estack_p(2); EXCEPTION WHEN OTHERS THEN NULL; END;
    estack_p(1);
  EXCEPTION WHEN OTHERS THEN
    estack_show('after a handler');
  END;
END;
/
-- An error that left a handler, and that the client got, is forgotten.
CALL estack_q(2, 1);
BEGIN
  estack_p(1);
EXCEPTION WHEN OTHERS THEN
  estack_show('after an error of the client');
END;
/
-- The client gets the same message as before, except for an exception of the
-- package STANDARD that is raised by its name.
\set VERBOSITY terse
CALL estack_p(1);
CALL estack_p(2);
CALL estack_p(3);
CALL estack_p(6);
CALL estack_p(9);
CALL estack_p(17);
\set VERBOSITY default
DROP PROCEDURE estack_q;
DROP PROCEDURE estack_p;
DROP PROCEDURE estack_show;
DROP TABLE estack_t;
