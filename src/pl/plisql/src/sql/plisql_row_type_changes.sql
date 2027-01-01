--
-- The row type of a value can change while PL/iSQL holds the value.  Using the
-- value afterwards has to work or to raise an error.
--
CREATE TYPE rtc AS (a int, b varchar2(20));
-- A record in a package
CREATE PACKAGE rtc_pkg IS
  TYPE list IS TABLE OF rtc INDEX BY BINARY_INTEGER;
  TYPE outer_rec IS RECORD (n int, r rtc);
  TYPE nested IS TABLE OF outer_rec INDEX BY BINARY_INTEGER;
  r rtc;
  l list;
  o outer_rec;
  ne nested;
  any_rec record;
  PROCEDURE fill;
  PROCEDURE show(what varchar2);
END;
/
CREATE PACKAGE BODY rtc_pkg IS
  PROCEDURE fill IS
  BEGIN
    r := ROW(1, 'one')::rtc;
    l(1) := r;
    o.n := 1;
    o.r := r;
    ne(1) := o;
  END;
  PROCEDURE show(what varchar2) IS
    t varchar2(200);
  BEGIN
    BEGIN
      IF what = 'record' THEN t := r.b;
      ELSIF what = 'collection' THEN t := l(1).b;
      ELSIF what = 'record in a record' THEN t := o.r.b;
      ELSIF what = 'record in a collection of records' THEN t := ne(1).r.b;
      ELSIF what = 'change in a collection' THEN l(1).a := 5; t := l(1).b;
      ELSIF what = 'change in a record' THEN o.r.a := 5; t := o.r.b;
      ELSIF what = 'change in a collection of records' THEN ne(1).r.a := 5; t := ne(1).r.b;
      END IF;
      RAISE NOTICE '%: %', what, t;
    EXCEPTION WHEN OTHERS THEN
      RAISE NOTICE '%: %', what, SQLERRM;
    END;
  END;
END;
/
-- Each of them in one session, with a change of the type after the values have
-- been stored
CREATE PROCEDURE rtc_try(ddl varchar2, what varchar2) IS
BEGIN
  rtc_pkg.fill;
  EXECUTE IMMEDIATE ddl;
  rtc_pkg.show(what);
  ROLLBACK;
END;
/
CREATE PROCEDURE rtc_try_all(ddl varchar2) IS
BEGIN
  RAISE NOTICE '== %', ddl;
  rtc_try(ddl, 'record');
  rtc_try(ddl, 'collection');
  rtc_try(ddl, 'record in a record');
  rtc_try(ddl, 'record in a collection of records');
  rtc_try(ddl, 'change in a collection');
  rtc_try(ddl, 'change in a record');
  rtc_try(ddl, 'change in a collection of records');
END;
/
CALL rtc_try_all('SELECT 1');
CALL rtc_try_all('ALTER TYPE rtc ALTER ATTRIBUTE a TYPE bigint');
CALL rtc_try_all('ALTER TYPE rtc ADD ATTRIBUTE c int');
CALL rtc_try('ALTER TYPE rtc DROP ATTRIBUTE a', 'collection');
CALL rtc_try('ALTER TYPE rtc DROP ATTRIBUTE a', 'record in a collection of records');
CALL rtc_try('ALTER TYPE rtc DROP ATTRIBUTE a', 'change in a collection');
CALL rtc_try('ALTER TYPE rtc DROP ATTRIBUTE a', 'change in a record');
CALL rtc_try('ALTER TYPE rtc DROP ATTRIBUTE a', 'change in a collection of records');
-- The same with values of a block
DECLARE
  TYPE list IS TABLE OF rtc INDEX BY BINARY_INTEGER;
  TYPE nested IS TABLE OF list INDEX BY BINARY_INTEGER;
  l list;
  ne nested;
  PROCEDURE try(n int) IS
    t varchar2(200);
  BEGIN
    IF n = 1 THEN t := l(1).b;
    ELSIF n = 2 THEN t := ne(1)(1).b;
    ELSIF n = 3 THEN l(1).a := 2; t := l(1).b;
    ELSE ne(1)(1).a := 2; t := ne(1)(1).b;
    END IF;
    RAISE NOTICE '%: %', n, t;
  EXCEPTION WHEN OTHERS THEN
    RAISE NOTICE '%: %', n, SQLERRM;
  END;
BEGIN
  l(1) := ROW(1, 'one')::rtc;
  ne(1) := l;
  EXECUTE IMMEDIATE 'ALTER TYPE rtc ALTER ATTRIBUTE a TYPE bigint';
  FOR i IN 1..4 LOOP
    try(i);
  END LOOP;
  ROLLBACK;
END;
/
-- The conversion of a value can run code that gives the record another row type
CREATE DOMAIN rtc_int AS int;
CREATE PACKAGE rtc_rec IS
  r record;
  PROCEDURE p(how int);
END;
/
CREATE FUNCTION rtc_change(v int) RETURN boolean IS
BEGIN
  IF v = 42 THEN
    SELECT 'text'::varchar2(20) AS other, 'x'::varchar2(20) AS f INTO rtc_rec.r;
  ELSIF v = 43 THEN
    SELECT 'text'::varchar2(20) AS other, 7::rtc_int AS f INTO rtc_rec.r;
  ELSIF v = 44 THEN
    SELECT 'text'::varchar2(20) AS other INTO rtc_rec.r;
  END IF;
  RETURN true;
END;
/
ALTER DOMAIN rtc_int ADD CHECK (rtc_change(VALUE));
CREATE PACKAGE BODY rtc_rec IS
  PROCEDURE p(how int) IS
  BEGIN
    FOR i IN 41..44 LOOP
      BEGIN
        SELECT 1::rtc_int AS f, 2 AS g INTO r;
        -- an assignment and SELECT INTO convert the value in different places
        IF how = 1 THEN r.f := i; ELSE SELECT i INTO r.f; END IF;
        RAISE NOTICE '%: %', i, r;
      EXCEPTION WHEN OTHERS THEN
        RAISE NOTICE '%: %', i, SQLERRM;
      END;
    END LOOP;
  END;
END;
/
CALL rtc_rec.p(1);
CALL rtc_rec.p(2);
DROP PACKAGE rtc_rec;
DROP DOMAIN rtc_int;
DROP FUNCTION rtc_change(int);
DROP PROCEDURE rtc_try_all(varchar2);
DROP PROCEDURE rtc_try(varchar2, varchar2);
DROP PACKAGE rtc_pkg;
DROP TYPE rtc;
