--
-- Elements of collections, and fields of them, as the target of INTO and as
-- OUT and IN OUT arguments
--
CREATE TYPE et_st AS TABLE OF int;
/
CREATE TABLE et_e (id int, name varchar2(20));
INSERT INTO et_e VALUES (1, 'a'), (2, 'b'), (3, 'c');
CREATE PROCEDURE et_out(a OUT int) IS BEGIN a := 42; END;
/
CREATE PROCEDURE et_inout(a IN OUT int, b IN int) IS BEGIN a := a + b; END;
/
CREATE PROCEDURE et_fail(a IN OUT int, b OUT int) IS BEGIN a := 99; b := 99; RAISE EXCEPTION 'failed'; END;
/
CREATE PROCEDURE et_st2(a IN OUT et_st) IS BEGIN a.extend; a(a.last) := a.count; END;
/
-- INTO
DECLARE
  TYPE t1 IS TABLE OF varchar2(20); TYPE r IS RECORD (id int, name varchar2(20)); TYPE tr IS TABLE OF r; TYPE ts IS TABLE OF r INDEX BY varchar2(5);
  TYPE rr IS RECORD (q r, c t1);
  a t1 := t1('x', 'y'); v tr := tr(); n int; s ts; z rr;
  CURSOR c IS SELECT id, name FROM et_e ORDER BY id;
BEGIN
  SELECT 5 INTO a(1) FROM dual; RAISE NOTICE '%', a(1);
  SELECT id, name INTO n, a(2) FROM et_e WHERE id = 2; RAISE NOTICE '% %', n, a(2);
  v.extend(2); SELECT id, name INTO v(1) FROM et_e WHERE id = 3; RAISE NOTICE '%', v(1);
  SELECT name, id INTO v(2).name, v(2).id FROM et_e WHERE id = 1; RAISE NOTICE '%', v(2);
  SELECT id, name INTO s('k') FROM et_e WHERE id = 1; RAISE NOTICE '%', s('k').name;
  SELECT 'new' INTO s('n').name FROM dual; RAISE NOTICE '% %', s('n').name, s.count;
  z.c := t1('p'); SELECT 9, 'zc' INTO z.q.id, z.c(1) FROM dual; RAISE NOTICE '% %', z.q.id, z.c(1);
  OPEN c; FETCH c INTO v(1); RAISE NOTICE '%', v(1); FETCH c INTO n, a(1); RAISE NOTICE '%', a(1);
  FETCH c INTO v(1).id, v(1).name; RAISE NOTICE '%', v(1);
  -- nothing is changed without a row
  FETCH c INTO v(1); RAISE NOTICE '% %', c%NOTFOUND, v(1); CLOSE c;
  INSERT INTO et_e VALUES (4, 'd') RETURNING name INTO a(1); RAISE NOTICE '%', a(1);
  UPDATE et_e SET name = 'zz' WHERE id = 99 RETURNING name INTO a(1); RAISE NOTICE '% %', SQL%ROWCOUNT, a(1);
  DELETE FROM et_e WHERE id = 4 RETURNING id, name INTO v(2); RAISE NOTICE '%', v(2);
END;
/
-- dynamic SQL
DECLARE
  TYPE t1 IS TABLE OF varchar2(20); TYPE r IS RECORD (id int, name varchar2(20)); TYPE ts IS TABLE OF r INDEX BY varchar2(5);
  a t1 := t1('x', 'y'); s ts; c SYS_REFCURSOR;
BEGIN
  EXECUTE IMMEDIATE 'select name from et_e where id = :1' INTO a(1) USING 2; RAISE NOTICE '%', a(1);
  EXECUTE IMMEDIATE 'select id, name from et_e where id = :1' INTO s('x') USING 3; RAISE NOTICE '%', s('x');
  EXECUTE IMMEDIATE 'begin :1 := :2 || ''!''; end;' USING OUT a(2), a(1); RAISE NOTICE '%', a(2);
  EXECUTE IMMEDIATE 'begin :1 := :1 || ''!''; end;' USING IN OUT a(2); RAISE NOTICE '%', a(2);
  EXECUTE IMMEDIATE 'update et_e set name = ''U'' where id = 1 returning name into :1' RETURNING INTO s('x').name; RAISE NOTICE '%', s('x');
  OPEN c FOR SELECT 'rc' FROM dual; FETCH c INTO a(1); CLOSE c; RAISE NOTICE '%', a(1);
END;
/
-- arguments of procedures
DECLARE
  TYPE t1 IS TABLE OF int; TYPE t2 IS TABLE OF t1; TYPE r IS RECORD (x int, c t1, s et_st); TYPE tr IS TABLE OF r INDEX BY varchar2(10);
  a t1 := t1(1, 2); b t2 := t2(t1(1, 2)); v r; w tr; n int;
  PROCEDURE loc(x OUT t1, y IN OUT r) IS BEGIN x := t1(8, 9); y.x := y.x + 1; END;
BEGIN
  et_out(a(1)); et_inout(a(2), 5); RAISE NOTICE '%', a;
  et_out(b(1)(2)); RAISE NOTICE '%', b;
  v.c := t1(1); et_out(v.c(1)); et_out(v.x); RAISE NOTICE '%', v;
  et_out(w('q').x); w('q').c := t1(3); et_inout(w('q').c(1), 4); et_inout(b => w('q').c(1), a => w('q').x); RAISE NOTICE '% %', w('q').x, w('q').c(1);
  et_inout(a(1), a(1) + a(2)); RAISE NOTICE '%', a;
  loc(b(1), w('q')); RAISE NOTICE '% %', b, w('q').x;
  loc(w('q').c, w('q')); RAISE NOTICE '% %', w('q').x, w('q').c;
  w('q').s := et_st(1); et_st2(w('q').s); RAISE NOTICE '%', w('q').s;
  CALL et_out(a(2)); RAISE NOTICE '%', a;
END;
/
-- a subscript is evaluated once, and before the statement
DECLARE
  TYPE t1 IS TABLE OF int; a t1 := t1(1, 2, 3); n int := 1;
  FUNCTION i(k int) RETURN int IS BEGIN RAISE NOTICE 'subscript %', k; RETURN k; END;
BEGIN
  SELECT 7, 8 INTO a(i(1)), a(i(2)) FROM dual; et_inout(a(i(3)), 1); RAISE NOTICE '%', a;
  EXECUTE IMMEDIATE 'begin :1 := :1 + 1; end;' USING IN OUT a(i(1)); RAISE NOTICE '%', a;
  SELECT 2, 20 INTO n, a(n) FROM dual; RAISE NOTICE '% %', n, a;
END;
/
-- nothing is changed if it fails
DECLARE
  TYPE t1 IS TABLE OF int; TYPE va IS VARRAY(3) OF int NOT NULL; TYPE r IS RECORD (x int, c t1); a t1 := t1(1, 2, 3); b va := va(1, 2); v r;
BEGIN
  v.c := t1(5);
  BEGIN SELECT 'x' INTO a(1) FROM dual; EXCEPTION WHEN OTHERS THEN RAISE NOTICE '% %', SQLERRM, a; END;
  BEGIN SELECT 9, 9 INTO a(1), a(9) FROM dual; EXCEPTION WHEN OTHERS THEN RAISE NOTICE '% %', SQLERRM, a; END;
  BEGIN SELECT 9, 9 INTO v.c(1), a(9) FROM dual; EXCEPTION WHEN OTHERS THEN RAISE NOTICE '% %', SQLERRM, v.c; END;
  BEGIN SELECT 9, NULL INTO a(1), b(1) FROM dual; EXCEPTION WHEN OTHERS THEN RAISE NOTICE '% % %', SQLERRM, a, b; END;
  BEGIN SELECT 9 INTO a(NULL) FROM dual; EXCEPTION WHEN OTHERS THEN RAISE NOTICE '% %', SQLERRM, a; END;
  BEGIN SELECT id INTO a(1) FROM et_e WHERE id = 77; EXCEPTION WHEN no_data_found THEN RAISE NOTICE '% %', SQLERRM, a; END;
  BEGIN SELECT id INTO a(1) FROM et_e; EXCEPTION WHEN too_many_rows THEN RAISE NOTICE '% %', SQLERRM, a; END;
  BEGIN et_fail(a(1), v.c(1)); EXCEPTION WHEN OTHERS THEN RAISE NOTICE '% % %', SQLERRM, a, v.c; END;
  BEGIN et_out(a(5)); EXCEPTION WHEN OTHERS THEN RAISE NOTICE '% %', SQLERRM, a; END;
  BEGIN et_inout(a(5), 1); EXCEPTION WHEN OTHERS THEN RAISE NOTICE '% %', SQLERRM, a; END;
END;
/
-- package variables
CREATE PACKAGE et_pk IS
  TYPE t IS TABLE OF int; TYPE r IS RECORD (x int, c t); TYPE tr IS TABLE OF r INDEX BY PLS_INTEGER;
  a t := t(1, 2); l tr; cst CONSTANT t := t(1);
END;
/
BEGIN
  SELECT 5, 6 INTO et_pk.a(1), et_pk.l(1).x FROM dual; et_out(et_pk.a(2)); et_out(et_pk.l(2).x);
  RAISE NOTICE '% % %', et_pk.a, et_pk.l(1).x, et_pk.l(2).x;
END;
/
-- in a loop, with the plan that is there already, and with other types
CREATE PROCEDURE et_loop IS a et_pk.t := et_pk.t(); BEGIN
  FOR i IN 1..8 LOOP a.extend; SELECT i * i INTO a(i) FROM dual; et_inout(a(i), i); END LOOP; RAISE NOTICE '%', a;
END;
/
CALL et_loop(); CALL et_loop();
-- a procedure that commits
CREATE PROCEDURE et_commit(a IN OUT int) IS BEGIN a := a + 1; COMMIT; a := a + 1; END;
/
DECLARE TYPE t IS TABLE OF int; a t := t(1, 2); BEGIN et_commit(a(2)); RAISE NOTICE '%', a; END;
/
-- IN arguments are as before
DECLARE TYPE t IS TABLE OF int; a t := t(1, 2); b t := t(1); BEGIN et_inout(b(1), a(2)); et_inout(b(a(1)), a(b(1) - 2)); RAISE NOTICE '%', b; END;
/
-- errors
BEGIN SELECT 1 INTO et_pk.cst(1) FROM dual; END;
/
BEGIN et_out(et_pk.cst(1)); END;
/
DECLARE TYPE t IS TABLE OF int; a t := t(1); BEGIN SELECT 1 INTO a(1).x FROM dual; END;
/
DECLARE TYPE t IS TABLE OF int; a t := t(1); BEGIN SELECT 1 INTO a(1)(2) FROM dual; END;
/
DECLARE TYPE t IS TABLE OF int; a t := t(1); BEGIN SELECT 1 INTO a.count FROM dual; END;
/
DECLARE TYPE r IS RECORD (x int); TYPE t IS TABLE OF r; a t := t(); BEGIN SELECT 1 INTO a(1).nope FROM dual; END;
/
DECLARE TYPE t IS TABLE OF int; a t := t(1); BEGIN et_out(a(1) + 1); END;
/
-- not supported for functions in expressions
CREATE FUNCTION et_f(a OUT int) RETURN int IS BEGIN a := 1; RETURN 2; END;
/
DECLARE TYPE t IS TABLE OF int; a t := t(1); n int; BEGIN n := et_f(a(1)); END;
/
DROP FUNCTION et_f;
DROP PROCEDURE et_out; DROP PROCEDURE et_inout; DROP PROCEDURE et_fail; DROP PROCEDURE et_st2; DROP PROCEDURE et_loop; DROP PROCEDURE et_commit;
DROP PACKAGE et_pk;
DROP TABLE et_e;
DROP TYPE et_st;
