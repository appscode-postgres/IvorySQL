--
-- Labels of statements, and GOTO
--
CREATE TABLE gt (a int);
DECLARE
  i int := 0;
BEGIN
  <<again>> i := i + 1;
  IF i < 3 THEN GOTO again; END IF;
  RAISE NOTICE 'i %', i;
  <<outer>> FOR a IN 1..3 LOOP
    FOR b IN 1..3 LOOP
      IF a = 1 AND b = 2 THEN GOTO next_a; END IF;
      IF a * b = 6 THEN GOTO done; END IF;
      RAISE NOTICE '% %', a, b;
    END LOOP;
    RAISE NOTICE 'end of %', a;
    <<next_a>> NULL;
  END LOOP;
  RAISE NOTICE 'not here';
  <<done>> RAISE NOTICE 'done';
END;
/
-- blocks and loops, several labels, EXIT and CONTINUE
DECLARE n int := 0; BEGIN
  <<retry>> BEGIN
    n := n + 1;
    IF n < 3 THEN RAISE division_by_zero; END IF;
    RAISE NOTICE 'worked at %', n;
  EXCEPTION WHEN division_by_zero THEN
    RAISE NOTICE 'failed at %', n;
    GOTO retry;
  END;
  <<a>> <<b>> LOOP
    n := n + 1; EXIT b WHEN n > 9;
    IF n = 5 THEN GOTO a; END IF;
    IF n = 7 THEN GOTO b; END IF;
    CONTINUE b;
  END LOOP b;
  RAISE NOTICE '%', n;
  <<c>> DECLARE n int := 1; BEGIN c.n := c.n + 1; IF n = 2 THEN EXIT c; END IF; RAISE NOTICE 'no'; END c;
  <<d>> WHILE n < 12 LOOP n := n + 1; IF n = 11 THEN GOTO d; END IF; END LOOP d;
  <<e>> IF n < 15 THEN n := n + 1; GOTO e; END IF;
  <<f>> CASE n WHEN 15 THEN n := 20; GOTO f; ELSE RAISE NOTICE '%', n; END CASE;
END;
/
-- the variables of a block start again only if the block does
DECLARE n int := 0; BEGIN
  <<blk>> DECLARE v int := 0; BEGIN
    <<inside>> v := v + 1; n := n + 1;
    IF n = 2 THEN GOTO inside; END IF;
    IF n < 5 THEN GOTO blk; END IF;
    RAISE NOTICE 'v %, n %', v, n;
  END;
END;
/
-- the changes of a block that is left stay, except if it fails
DECLARE n int := 0; BEGIN
  BEGIN INSERT INTO gt VALUES (1); GOTO out; EXCEPTION WHEN OTHERS THEN NULL; END;
  RAISE NOTICE 'not here';
  <<out>>
  BEGIN INSERT INTO gt VALUES (2); n := 1 / 0; EXCEPTION WHEN OTHERS THEN GOTO out2; END;
  RAISE NOTICE 'not here';
  <<out2>> INSERT INTO gt VALUES (3);
END;
/
SELECT * FROM gt ORDER BY a;
-- leaving a cursor loop closes the cursor
CREATE FUNCTION goto_cursor RETURN int IS
  CURSOR c IS SELECT a FROM gt ORDER BY a; s int := 0; n int := 0;
BEGIN
  <<start_over>>
  FOR r IN c LOOP
    s := s + r.a;
    IF r.a = 2 AND n < 2 THEN n := n + 1; GOTO start_over; END IF;
    IF r.a = 3 THEN GOTO finish; END IF;
  END LOOP;
  RETURN -1;
  <<finish>> RETURN s;
END;
/
SELECT goto_cursor() FROM dual;
-- savepoints
CREATE PROCEDURE goto_savepoint IS n int := 0; BEGIN
  <<again>> SAVEPOINT s;
  INSERT INTO gt VALUES (10 + n);
  n := n + 1;
  IF n < 3 THEN ROLLBACK TO s; GOTO again; END IF;
  BEGIN SAVEPOINT s2; INSERT INTO gt VALUES (20); GOTO fin; EXCEPTION WHEN OTHERS THEN NULL; END;
  <<fin>> COMMIT;
END;
/
CALL goto_savepoint();
SELECT * FROM gt ORDER BY a;
-- each routine has its own labels
DECLARE
  goto int := 1;
  PROCEDURE p(n int) IS BEGIN IF n = 1 THEN GOTO l; END IF; RAISE NOTICE 'n %', n; <<l>> NULL; END;
  FUNCTION f RETURN int IS BEGIN GOTO l; RETURN 1; <<l>> RETURN 2; END;
BEGIN
  <<l>> p(goto); goto := goto + f; IF goto < 6 THEN GOTO l; END IF; RAISE NOTICE '%', goto;
END;
/
CREATE PACKAGE goto_pkg IS FUNCTION f(n int) RETURN int; END;
/
CREATE PACKAGE BODY goto_pkg IS
  x int := 0;
  FUNCTION f(n int) RETURN int IS r int := 1; i int := n; BEGIN <<l>> r := r * i; i := i - 1; IF i > 0 THEN GOTO l; END IF; RETURN r + x; END;
BEGIN <<l>> x := x + 1; IF x < 1000 THEN GOTO l; END IF; END;
/
SELECT goto_pkg.f(5) FROM dual;
CREATE TRIGGER gt_tr FOR INSERT ON gt COMPOUND TRIGGER
  BEFORE EACH ROW IS BEGIN IF :new.a < 100 THEN GOTO skip; END IF; :new.a := 0; <<skip>> NULL; END BEFORE EACH ROW;
  AFTER STATEMENT IS BEGIN <<skip>> RAISE NOTICE 'after'; END AFTER STATEMENT;
END;
/
INSERT INTO gt VALUES (99), (100);
SELECT * FROM gt WHERE a = 0 OR a = 99 ORDER BY a;
-- quoted names and names of keywords
BEGIN GOTO "My Label"; RAISE NOTICE 'no'; <<"My Label">> NULL; GOTO next; RAISE NOTICE 'no'; <<next>> RAISE NOTICE 'yes'; END;
/
-- where GOTO cannot lead to
BEGIN GOTO x; IF true THEN <<x>> NULL; END IF; END;
/
BEGIN IF true THEN GOTO x; ELSE <<x>> NULL; END IF; END;
/
BEGIN CASE 1 WHEN 1 THEN GOTO x; WHEN 2 THEN <<x>> NULL; END CASE; END;
/
BEGIN GOTO x; LOOP <<x>> EXIT; END LOOP; END;
/
BEGIN GOTO x; BEGIN <<x>> NULL; END; END;
/
BEGIN BEGIN <<x>> NULL; EXCEPTION WHEN OTHERS THEN GOTO x; END; END;
/
BEGIN GOTO x; EXCEPTION WHEN OTHERS THEN <<x>> NULL; END;
/
BEGIN
  NULL;
  GOTO x;
END;
/
DECLARE PROCEDURE p IS BEGIN GOTO o; END; BEGIN <<o>> NULL; END;
/
BEGIN <<x>> NULL; <<x>> NULL; GOTO x; END;
/
BEGIN <<x>> NULL; <<x>> NULL; END;
/
BEGIN GOTO x; <<x>> END;
/
BEGIN LOOP GOTO x; <<x>> END LOOP; END;
/
<<main>> DECLARE x int; BEGIN GOTO main; END;
/
BEGIN <<x>> NULL; EXIT x; END;
/
CREATE FUNCTION goto_bad RETURN int IS BEGIN
  GOTO nowhere;
  RETURN 1;
END;
/
DROP PACKAGE goto_pkg;
DROP PROCEDURE goto_savepoint;
DROP FUNCTION goto_cursor;
DROP TABLE gt;
