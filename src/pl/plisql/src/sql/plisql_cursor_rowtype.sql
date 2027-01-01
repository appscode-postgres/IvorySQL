--
-- %ROWTYPE of cursors
--
CREATE TABLE cr_dept (id int PRIMARY KEY, dname varchar2(20));
INSERT INTO cr_dept VALUES (10, 'sales'), (20, 'it');
CREATE TABLE cr_emp (id int, name varchar2(10), sal number(6,2), dept int);
INSERT INTO cr_emp VALUES (1, 'ann', 100.5, 10), (2, 'bob', 200.25, 20), (3, 'cy', 300, 20);
-- a join with aliases, SELECT *, parameters
DECLARE
  CURSOR c IS
    SELECT e.name, e.sal * 2 AS dbl, d.dname, CAST(e.sal AS number(5,1)) s1
      FROM cr_emp e JOIN cr_dept d ON d.id = e.dept ORDER BY e.id;
  CURSOR c2(p int, q varchar2) IS SELECT * FROM cr_emp WHERE id >= p AND name <> q ORDER BY id;
  r c%ROWTYPE;
  r2 c2%ROWTYPE := NULL;
BEGIN
  OPEN c;
  LOOP
    FETCH c INTO r;
    EXIT WHEN c%NOTFOUND;
    RAISE NOTICE '% % % %', r.name, r.dbl, r.dname, r.s1;
  END LOOP;
  CLOSE c;
  FOR x IN c2(1, 'ann') LOOP
    r2 := x;
    RAISE NOTICE '% %', r2.id, r2.name;
  END LOOP;
  -- the fields have the types of the query
  r.s1 := 12.36;
  RAISE NOTICE '%', r.s1;
  BEGIN
    r2.name := 'longer than ten';
  EXCEPTION WHEN OTHERS THEN
    RAISE NOTICE '%', sqlerrm;
  END;
  BEGIN
    SELECT id, name INTO r2 FROM cr_emp WHERE id = 3;
  EXCEPTION WHEN OTHERS THEN
    RAISE NOTICE '%', sqlerrm;
  END;
END;
/
-- outer blocks, nested routines, record fields, collections, cursor variables
<<o>>
DECLARE
  CURSOR c IS SELECT id, name AS n FROM cr_emp ORDER BY id;
  TYPE rec IS RECORD (k int, r c%ROWTYPE);
  TYPE tab IS TABLE OF c%ROWTYPE;
  TYPE idx IS TABLE OF c%ROWTYPE INDEX BY pls_integer;
  TYPE strong IS REF CURSOR RETURN c%ROWTYPE;
  a rec;
  t tab;
  i idx;
  s strong;
  v s%ROWTYPE;
  FUNCTION f(p c%ROWTYPE) RETURN c%ROWTYPE IS
    r c%ROWTYPE := p;
  BEGIN
    r.n := r.n || '!';
    RETURN r;
  END;
  PROCEDURE p(x IN OUT c%ROWTYPE, y OUT c%ROWTYPE) IS
  BEGIN
    y := x;
    x.id := x.id * 10;
  END;
BEGIN
  OPEN c;
  LOOP
    FETCH c BULK COLLECT INTO t LIMIT 2;
    EXIT WHEN t.COUNT = 0;
    RAISE NOTICE '% rows, last %', t.COUNT, t(t.COUNT).n;
  END LOOP;
  CLOSE c;
  SELECT id, name BULK COLLECT INTO i FROM cr_emp ORDER BY id DESC;
  RAISE NOTICE '%', i(1).n;
  DECLARE
    CURSOR c IS SELECT 'inner' AS x FROM dual;
    r1 c%ROWTYPE;
    r2 o.c%ROWTYPE;
  BEGIN
    r1.x := 'in';
    r2 := f(i(2));
    RAISE NOTICE '% %', r1.x, r2.n;
    p(r2, v);
    RAISE NOTICE '% %', r2.id, v.id;
    a.r := r2;
    RAISE NOTICE '%', a.r.n;
  END;
  OPEN s FOR SELECT 7, 'seven' FROM dual;
  FETCH s INTO v;
  RAISE NOTICE '% %', v.id, v.n;
  CLOSE s;
END;
/
-- the query can use variables, collections and local functions
DECLARE
  TYPE nt IS TABLE OF int;
  n nt := nt(4, 5);
  k cr_emp%ROWTYPE;
  FUNCTION lf(i int) RETURN varchar2 IS BEGIN RETURN 'f' || i; END;
  CURSOR c(p cr_emp.id%TYPE) IS SELECT n(2) n2, lf(p) fp, k.sal ks, p pp FROM dual;
  r c%ROWTYPE;
BEGIN
  k.sal := 1.25;
  OPEN c(8);
  FETCH c INTO r;
  RAISE NOTICE '% % % %', r.n2, r.fp, r.ks, r.pp;
END;
/
-- whole rows in INSERT and UPDATE
CREATE TABLE cr_copy (id int, name varchar2(10));
DECLARE
  CURSOR c IS SELECT id a, name b FROM cr_emp ORDER BY id;
  TYPE tab IS TABLE OF c%ROWTYPE;
  r c%ROWTYPE;
  t tab;
BEGIN
  r.a := 9;
  INSERT INTO cr_copy VALUES r;
  r.b := 'nine';
  UPDATE cr_copy SET ROW = r WHERE id = 9;
  OPEN c;
  FETCH c BULK COLLECT INTO t;
  CLOSE c;
  FORALL i IN 1..t.COUNT INSERT INTO cr_copy VALUES t(i);
END;
/
SELECT * FROM cr_copy ORDER BY id;
-- in a trigger
CREATE TRIGGER cr_trig BEFORE INSERT ON cr_copy FOR EACH ROW
DECLARE
  CURSOR c IS SELECT :new.name nm, max(id) m FROM cr_emp;
  r c%ROWTYPE;
BEGIN
  OPEN c;
  FETCH c INTO r;
  CLOSE c;
  :new.name := r.nm || r.m;
END;
/
INSERT INTO cr_copy VALUES (4, 'dan');
SELECT name FROM cr_copy WHERE id = 4;
-- an expression without an alias
DECLARE
  CURSOR c IS SELECT id + 1 FROM cr_emp WHERE id = 1;
  r c%ROWTYPE;
BEGIN
  OPEN c;
  FETCH c INTO r;
  RAISE NOTICE '%', r."ID+1";
END;
/
-- errors
DECLARE
  CURSOR c IS SELECT e.id, d.id FROM cr_emp e, cr_dept d;
  r c%ROWTYPE;
BEGIN NULL; END;
/
DECLARE -- no error if the type is not used
  CURSOR c IS SELECT e.id, d.id FROM cr_emp e, cr_dept d ORDER BY 1, 2;
  a int;
  b int;
BEGIN
  OPEN c;
  FETCH c INTO a, b;
  RAISE NOTICE '% %', a, b;
END;
/
DECLARE
  CURSOR c IS SELECT * FROM cr_missing;
  r c%ROWTYPE;
BEGIN NULL; END;
/
DECLARE
  c SYS_REFCURSOR;
  r c%ROWTYPE;
BEGIN NULL; END;
/
DECLARE
  n int;
  r n%ROWTYPE;
BEGIN NULL; END;
/
--
-- Packages
--
CREATE PACKAGE cr_pk AS
  CURSOR c IS SELECT id, name n, sal FROM cr_emp ORDER BY id;
  CURSOR cp(p_dept int) IS
    SELECT e.*, d.dname FROM cr_emp e, cr_dept d WHERE d.id = e.dept AND d.id = p_dept ORDER BY e.id;
  r c%ROWTYPE;
  n int;
  TYPE t IS TABLE OF cp%ROWTYPE;
  TYPE rcur IS REF CURSOR RETURN cr_pk.c%ROWTYPE;
  FUNCTION f(p c%ROWTYPE) RETURN varchar2;
  FUNCTION g(i int) RETURN c%ROWTYPE;
  FUNCTION h RETURN t;
  PROCEDURE p(o OUT cp%ROWTYPE);
  PROCEDURE op(x IN OUT rcur);
END;
/
CREATE PACKAGE BODY cr_pk AS
  CURSOR b IS SELECT dname, count(*) cnt FROM cr_dept d JOIN cr_emp e ON e.dept = d.id GROUP BY dname ORDER BY 1;
  br b%ROWTYPE;
  FUNCTION f(p c%ROWTYPE) RETURN varchar2 IS
  BEGIN RETURN p.id || ':' || p.n || ':' || p.sal; END;
  FUNCTION g(i int) RETURN c%ROWTYPE IS
    r1 cr_pk.c%ROWTYPE;
  BEGIN
    FOR x IN c LOOP IF x.id = i THEN r1 := x; END IF; END LOOP;
    RETURN r1;
  END;
  FUNCTION h RETURN t IS
    v t;
  BEGIN OPEN cp(20); FETCH cp BULK COLLECT INTO v; CLOSE cp; RETURN v; END;
  PROCEDURE p(o OUT cp%ROWTYPE) IS
  BEGIN
    OPEN cp(10); FETCH cp INTO o; CLOSE cp;
    OPEN b; FETCH b INTO br; CLOSE b;
    RAISE NOTICE '% %', br.dname, br.cnt;
  END;
  PROCEDURE op(x IN OUT rcur) IS
  BEGIN OPEN x FOR SELECT id, name, sal FROM cr_emp WHERE id = 2; END;
END;
/
DECLARE
  a cr_pk.c%ROWTYPE;
  b cr_pk.cp%ROWTYPE;
  t cr_pk.t;
  rc cr_pk.rcur;
  x rc%ROWTYPE;
  y public.cr_pk.c%ROWTYPE;
BEGIN
  a := cr_pk.g(2);
  RAISE NOTICE '% %', a.n, cr_pk.f(a);
  cr_pk.p(b);
  RAISE NOTICE '% %', b.name, b.dname;
  t := cr_pk.h();
  RAISE NOTICE '% %', t.COUNT, t(2).name;
  cr_pk.op(rc);
  FETCH rc INTO x;
  CLOSE rc;
  RAISE NOTICE '%', x.n;
  OPEN cr_pk.c;
  FETCH cr_pk.c INTO cr_pk.r;
  CLOSE cr_pk.c;
  y := cr_pk.r;
  RAISE NOTICE '%', y.n;
  FOR z IN cr_pk.c LOOP RAISE NOTICE '%', z.n; END LOOP;
  FOR z IN public.cr_pk.cp(p_dept => 20) LOOP RAISE NOTICE '%', z.name; END LOOP;
END;
/
-- in the signature of a standalone routine
CREATE FUNCTION cr_sf(p cr_pk.c%ROWTYPE) RETURN varchar2 IS BEGIN RETURN p.n; END;
/
CREATE FUNCTION cr_sg(i int) RETURN cr_pk.c%ROWTYPE IS
  r cr_pk.c%ROWTYPE;
BEGIN
  r := cr_pk.g(i);
  RETURN r;
END;
/
SELECT cr_sf(cr_pk.g(1)), cr_sg(3) FROM dual;
\df cr_s*
SELECT position, type_name FROM pg_get_function_arg_reference_typerowtype()
  WHERE oid::regproc::text LIKE 'cr_s%' ORDER BY type_name, position;
-- errors
DECLARE r cr_pk.n%ROWTYPE; BEGIN NULL; END;
/
DECLARE r cr_pk.f%ROWTYPE; BEGIN NULL; END;
/
DECLARE r cr_pk.missing%ROWTYPE; BEGIN NULL; END;
/
CREATE PACKAGE cr_bad AS
  CURSOR c IS SELECT id, id FROM cr_emp;
  r c%ROWTYPE;
END;
/
-- a package cursor whose query uses the package
CREATE PACKAGE cr_pf AS
  TYPE rt IS RECORD (k int, t varchar2(7));
  v int := 3;
  rr rt;
  FUNCTION dbl(i int) RETURN number;
  CURSOR c IS SELECT cr_pf.dbl(id) d, dbl(id) d2, v vv, rr.t tt, cr_pf.v v3 FROM cr_emp ORDER BY id;
  x c%ROWTYPE;
END;
/
CREATE PACKAGE BODY cr_pf AS
  FUNCTION dbl(i int) RETURN number IS BEGIN RETURN i * 2; END;
END;
/
DECLARE
  r cr_pf.c%ROWTYPE;
BEGIN
  cr_pf.rr.t := 'abc';
  OPEN cr_pf.c;
  FETCH cr_pf.c INTO r;
  CLOSE cr_pf.c;
  cr_pf.x := r;
  RAISE NOTICE '% % %', cr_pf.x, r.tt, r.d;
END;
/
--
-- Changes of the table
--
CREATE FUNCTION cr_ff RETURN varchar2 IS
  CURSOR c IS SELECT * FROM cr_emp WHERE id = 1;
  r c%ROWTYPE;
BEGIN
  OPEN c;
  FETCH c INTO r;
  CLOSE c;
  RETURN r;
END;
/
SELECT cr_ff() FROM dual;
ALTER TABLE cr_emp ADD z int DEFAULT 7;
SELECT cr_ff() FROM dual;
BEGIN;
ALTER TABLE cr_emp DROP COLUMN z;
SELECT cr_ff() FROM dual;
ROLLBACK;
SELECT cr_ff() FROM dual;
ALTER TABLE cr_emp DROP COLUMN z;
ALTER TABLE cr_emp ALTER COLUMN name TYPE varchar2(30);
UPDATE cr_emp SET name = 'a much longer name' WHERE id = 1;
SELECT cr_ff() FROM dual;
-- A package loses its state only if the row type has changed
DECLARE BEGIN cr_pk.r.n := 'state'; END;
/
DECLARE BEGIN cr_pk.r.n := 'state'; END;
/
ANALYZE cr_emp;
CREATE INDEX ON cr_emp (id);
ALTER TABLE cr_emp ADD z int;
DECLARE BEGIN RAISE NOTICE '%', cr_pk.r.n; END;
/
ALTER TABLE cr_emp ALTER COLUMN sal TYPE number(8,3);
DECLARE BEGIN RAISE NOTICE '%', cr_pk.r.n; END;
/
DECLARE BEGIN RAISE NOTICE '%', cr_pk.f(cr_pk.g(1)); END;
/
SELECT cr_sf(cr_pk.g(1)), cr_sg(3) FROM dual;
-- while it runs
CREATE PROCEDURE cr_running IS
  CURSOR c IS SELECT * FROM cr_copy WHERE id = 9;
  r c%ROWTYPE;
BEGIN
  OPEN c;
  FETCH c INTO r;
  CLOSE c;
  RAISE NOTICE '%', r;
  EXECUTE IMMEDIATE 'ALTER TABLE cr_copy ADD w int DEFAULT 3';
  OPEN c;
  FETCH c INTO r;
  RAISE NOTICE '%', r;
END;
/
CALL cr_running();
-- the query does not work any more
CREATE VIEW cr_view AS SELECT id, name FROM cr_emp;
CREATE FUNCTION cr_fv RETURN varchar2 IS
  CURSOR c IS SELECT * FROM cr_view WHERE id = 2;
  r c%ROWTYPE;
BEGIN OPEN c; FETCH c INTO r; CLOSE c; RETURN r; END;
/
SELECT cr_fv() FROM dual;
DROP VIEW cr_view;
SELECT cr_fv() FROM dual;
CREATE VIEW cr_view AS SELECT dept, name, id FROM cr_emp;
SELECT cr_fv() FROM dual;
--
-- Names and rights are those of the package
--
CREATE USER regress_cr_own;
CREATE USER regress_cr_app;
CREATE SCHEMA cr_s1 AUTHORIZATION regress_cr_own;
CREATE SCHEMA cr_s2 AUTHORIZATION regress_cr_app;
GRANT USAGE ON SCHEMA cr_s1 TO regress_cr_app;
SET ROLE regress_cr_own;
SET search_path = cr_s1;
CREATE TABLE t (a int, b varchar2(5));
INSERT INTO t VALUES (1, 's1');
CREATE PACKAGE p AS
  FUNCTION secret RETURN number;
  CURSOR c IS SELECT t.*, secret() s FROM t;
  FUNCTION g(x c%ROWTYPE) RETURN varchar2;
END;
/
CREATE PACKAGE BODY p AS
  FUNCTION secret RETURN number IS
    n number;
  BEGIN
    RAISE NOTICE 'secret run by %', current_user;
    SELECT count(*) INTO n FROM t;
    RETURN n;
  END;
  FUNCTION g(x c%ROWTYPE) RETURN varchar2 IS BEGIN RETURN x.b || x.a; END;
END;
/
GRANT EXECUTE ON PACKAGE p TO regress_cr_app;
SET ROLE regress_cr_app;
SET search_path = cr_s2;
CREATE TABLE t (q date);
DECLARE
  r cr_s1.p.c%ROWTYPE;
BEGIN
  r.a := 5;
  r.b := 'q';
  RAISE NOTICE '%', cr_s1.p.g(r);
  OPEN cr_s1.p.c;
  FETCH cr_s1.p.c INTO r;
  CLOSE cr_s1.p.c;
  RAISE NOTICE '%', r;
END;
/
SELECT * FROM cr_s1.t;
SET ROLE regress_cr_own;
REVOKE EXECUTE ON PACKAGE cr_s1.p FROM regress_cr_app;
SET ROLE regress_cr_app;
DECLARE r cr_s1.p.c%ROWTYPE; BEGIN NULL; END;
/
RESET ROLE;
RESET search_path;
--
-- Variables of declared record types keep their fields, whatever they are
-- assigned from
--
DECLARE
  TYPE rec IS RECORD (a int, b varchar2(4));
  TYPE other IS RECORD (x number, y varchar2(20));
  TYPE tab IS TABLE OF rec;
  CURSOR c IS SELECT id, name FROM cr_emp WHERE id > 1 ORDER BY id;
  r rec;
  s other;
  t tab;
BEGIN
  SELECT id, name INTO r FROM cr_emp WHERE id = 2;
  RAISE NOTICE '% %', r.a, r.b;
  OPEN c;
  FETCH c INTO r;
  CLOSE c;
  RAISE NOTICE '% %', r.a, r.b;
  EXECUTE IMMEDIATE 'SELECT 5, ''five'' FROM dual' INTO r;
  RAISE NOTICE '% %', r.a, r.b;
  s := r;
  RAISE NOTICE '% %', s.x, s.y;
  r := ROW(9, 'nine');
  RAISE NOTICE '% %', r.a, r.b;
  s.y := 'too long';
  BEGIN r := s; EXCEPTION WHEN OTHERS THEN RAISE NOTICE '%', sqlerrm; END;
  BEGIN SELECT 1 INTO r FROM dual; EXCEPTION WHEN OTHERS THEN RAISE NOTICE '%', sqlerrm; END;
  BEGIN r := ROW(1, 'x', 2); EXCEPTION WHEN OTHERS THEN RAISE NOTICE '%', sqlerrm; END;
  RAISE NOTICE '%', r;
  SELECT id, name BULK COLLECT INTO t FROM cr_emp WHERE id > 1 ORDER BY id;
  RAISE NOTICE '%', t(1).b;
  SELECT 1, 2, 3 INTO r FROM dual;
END;
/
DROP SCHEMA cr_s1 CASCADE;
DROP SCHEMA cr_s2 CASCADE;
DROP USER regress_cr_own;
DROP USER regress_cr_app;
DROP FUNCTION cr_sf, cr_sg, cr_ff, cr_fv;
DROP PROCEDURE cr_running;
DROP PACKAGE cr_pk;
DROP PACKAGE cr_pf;
DROP VIEW cr_view;
DROP TABLE cr_copy, cr_emp, cr_dept;
