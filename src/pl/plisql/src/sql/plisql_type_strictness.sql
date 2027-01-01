--
-- A value of one collection type can't be used as another
--
CREATE TYPE ts_a AS TABLE OF NUMBER;
/
CREATE TYPE ts_b AS TABLE OF NUMBER;
/
CREATE TYPE ts_i AS TABLE OF INT;
/
CREATE TYPE ts_v AS VARRAY(2) OF NUMBER;
/
CREATE TYPE ts_s AS TABLE OF VARCHAR2(3);
/
CREATE TYPE ts_aa AS TABLE OF ts_a;
/
CREATE TYPE ts_o AS OBJECT(x ts_a);
/
CREATE TABLE ts_t(a ts_a, b ts_b, i ts_i, v ts_v);
-- columns
INSERT INTO ts_t(a) VALUES (ts_a(1.6, 2)) RETURNING a;
INSERT INTO ts_t(a) VALUES (ts_b(1.6, 2));
INSERT INTO ts_t(i) VALUES (ts_b(1.6, 2));
INSERT INTO ts_t(v) VALUES (ts_b(1.6, 2));
INSERT INTO ts_t(a) VALUES (ts_v(1));
INSERT INTO ts_t(a) SELECT b FROM ts_t;
INSERT INTO ts_t(a, b) VALUES (NULL, NULL);
UPDATE ts_t SET b = a;
UPDATE ts_t SET b = CAST(a AS ts_b), i = CAST(a AS ts_i) WHERE a IS NOT NULL RETURNING b, i;
UPDATE ts_t SET v = CAST(ts_a(1, 2, 3) AS ts_v);
ALTER TABLE ts_t ADD c ts_a DEFAULT ts_b(1);
MERGE INTO ts_t USING dual ON (1 = 1) WHEN MATCHED THEN UPDATE SET a = ts_b(1);
-- arrays without a collection type are still accepted
INSERT INTO ts_t(a) VALUES ('{1,2}') RETURNING a;
INSERT INTO ts_t(a) VALUES (ARRAY[1, 2]) RETURNING a;
-- elements, attributes and arguments
SELECT ts_aa(ts_a(1), NULL) AS c, ts_o(ts_a(1)) AS o FROM dual;
SELECT ts_aa(ts_b(1)) FROM dual;
SELECT ts_o(ts_b(1)) FROM dual;
SELECT ts_o(x => ts_b(1)) FROM dual;
-- the arguments of an object type's constructor are assigned to the attributes
CREATE TYPE ts_oo AS OBJECT(n NUMBER(3, 1), s VARCHAR2(5));
/
SELECT ts_oo(1.26, 'abcde') AS a, ts_oo('1', 5) AS b, ts_oo(s => NULL, n => 2) AS c FROM dual;
SELECT ts_oo(1, 'abcdef') FROM dual;
SELECT ts_oo(1, 'a', 2) FROM dual;
CREATE FUNCTION ts_count(x ts_a) RETURN NUMBER IS BEGIN RETURN x.COUNT; END;
/
SELECT ts_count(ts_a(1)) AS a, ts_count(CAST(ts_i(1, 2) AS ts_a)) AS b FROM dual;
SELECT ts_count(ts_b(1)) FROM dual;
SELECT ts_count(x => ts_b(1)) FROM dual;
-- the common type of several expressions
SELECT pg_typeof(CASE WHEN 1 = 1 THEN ts_a(1) END) AS a, pg_typeof(NVL(ts_a(1), ts_a(2))) AS b,
  pg_typeof(DECODE(1, 1, ts_a(1), NULL)) AS c, pg_typeof(COALESCE(NULL, ts_a(2))) AS d FROM dual;
SELECT CASE WHEN 1 = 1 THEN ts_a(1) ELSE ts_b(1) END FROM dual;
SELECT NVL(ts_a(1), ts_b(2)) FROM dual;
SELECT COALESCE(ts_a(1), ts_i(2)) FROM dual;
SELECT DECODE(1, 1, ts_a(1), ts_b(1)) FROM dual;
SELECT ts_a(1) AS a FROM dual UNION ALL SELECT NULL FROM dual;
SELECT ts_a(1) FROM dual UNION ALL SELECT ts_b(1) FROM dual;
SELECT ts_a(1) MULTISET UNION ts_a(2) AS a FROM dual;
SELECT ts_a(1) MULTISET UNION ts_b(2) FROM dual;
SELECT ts_a(1) = ts_a(1) AS a FROM dual;
SELECT ts_a(1) = ts_b(1) FROM dual;
SELECT ts_a(1) <> ts_i(1) FROM dual;
SELECT ts_a(1) IN (ts_a(2), ts_b(1)) FROM dual;
SELECT ts_b(1) MEMBER OF ts_aa(ts_a(1)) FROM dual;
-- PL/iSQL, with the types of the schema
DECLARE a ts_a := ts_a(1.6); b ts_b; BEGIN b := a; END;
/
DECLARE a ts_a := ts_a(1.6); i ts_i; BEGIN i := a; END;
/
DECLARE a ts_a := ts_a(1.6); i ts_i; BEGIN i := CAST(a AS ts_i); RAISE NOTICE '%', i; a := NULL; i := NULL; END;
/
DECLARE a ts_a := ts_b(1.6); BEGIN NULL; END;
/
DECLARE a ts_a; BEGIN SELECT ts_b(1.5) INTO a FROM dual; END;
/
DECLARE a ts_a; BEGIN EXECUTE IMMEDIATE 'SELECT ts_i(4) FROM dual' INTO a; END;
/
DECLARE a ts_a; c SYS_REFCURSOR; BEGIN OPEN c FOR SELECT ts_b(1) FROM dual; FETCH c INTO a; END;
/
DECLARE TYPE r IS RECORD(x ts_a); v r; BEGIN v.x := ts_a(1); RAISE NOTICE '%', v; v.x := ts_b(1); END;
/
DECLARE v ts_aa := ts_aa(NULL); BEGIN v(1) := ts_a(3); RAISE NOTICE '%', v; v(1) := ts_b(3); END;
/
DECLARE b ts_b := ts_b(1); n NUMBER; BEGIN EXECUTE IMMEDIATE 'SELECT ts_count(:1) FROM dual' INTO n USING b; END;
/
CREATE FUNCTION ts_f1 RETURN ts_a IS BEGIN RETURN ts_b(1); END;
/
SELECT ts_f1() FROM dual;
CREATE FUNCTION ts_f2 RETURN ts_a IS x ts_b := ts_b(1); BEGIN RETURN x; END;
/
SELECT ts_f2() FROM dual;
CREATE PROCEDURE ts_out(x OUT ts_a) IS BEGIN x := ts_a(7); END;
/
DECLARE a ts_a; b ts_b; BEGIN ts_out(a); RAISE NOTICE '%', a; ts_out(b); END;
/
-- types declared in the block
DECLARE
  TYPE l IS TABLE OF NUMBER; TYPE m IS TABLE OF NUMBER; TYPE va IS VARRAY(3) OF NUMBER;
  SUBTYPE sl IS l;
  x l := l(1); x2 x%TYPE; x3 sl; y m; z va;
  FUNCTION f(p l) RETURN l IS BEGIN RETURN p; END;
  PROCEDURE test(what VARCHAR2) IS
  BEGIN
    CASE what
      WHEN 'good' THEN x2 := x; x3 := x2; x := f(x3); x3 := sl(1, 2); x := x3; x := l(3);
        x := NULL; x := f(NULL); x := f(l(2));
        SELECT column_value BULK COLLECT INTO y FROM TABLE(x);
        RAISE NOTICE 'y = %', y;
      WHEN 'variable' THEN y := x;
      WHEN 'varray' THEN z := x;
      WHEN 'constructor' THEN y := l(1);
      WHEN 'function' THEN y := f(x);
      WHEN 'argument' THEN x := f(y);
      WHEN 'argument 2' THEN x := f(m(1));
      WHEN 'to schema' THEN DECLARE a ts_a; BEGIN a := x; END;
      WHEN 'to schema 2' THEN DECLARE a ts_a; BEGIN a := l(1); END;
      WHEN 'from schema' THEN x := ts_a(1);
      WHEN 'from schema 2' THEN DECLARE a ts_a := ts_a(1); BEGIN x := a; END;
      WHEN 'select' THEN SELECT ts_a(1) INTO x FROM dual;
      WHEN 'schema argument' THEN RAISE NOTICE '%', ts_count(x);
      WHEN 'insert' THEN INSERT INTO ts_t(a) VALUES (x);
      WHEN 'initial value' THEN DECLARE w m := l(1); BEGIN NULL; END;
      WHEN 'initial value 2' THEN DECLARE w m := x; BEGIN NULL; END;
    END CASE;
  END;
  PROCEDURE try(what VARCHAR2) IS
  BEGIN
    test(what);
  EXCEPTION WHEN OTHERS THEN RAISE NOTICE '%: %', what, SQLERRM;
  END;
BEGIN
  try('good'); try('variable'); try('varray'); try('constructor'); try('function');
  try('argument'); try('argument 2'); try('to schema'); try('to schema 2');
  try('from schema'); try('from schema 2'); try('select'); try('schema argument');
  try('insert'); try('initial value'); try('initial value 2');
  /* the check isn't skipped the next time */
  try('variable'); try('constructor');
END;
/
DECLARE TYPE l IS TABLE OF NUMBER INDEX BY PLS_INTEGER; TYPE m IS TABLE OF NUMBER INDEX BY PLS_INTEGER;
  x l; x2 l; y m;
BEGIN x(5) := 1; x2 := x; RAISE NOTICE '%', x2(5); y := x; END;
/
-- a return value
DECLARE
  TYPE l IS TABLE OF NUMBER; TYPE m IS TABLE OF NUMBER; x l;
  FUNCTION f RETURN l IS BEGIN RETURN m(1); END;
BEGIN x := f(); END;
/
DECLARE
  TYPE l IS TABLE OF NUMBER; TYPE m IS TABLE OF NUMBER; x l;
  FUNCTION f RETURN l IS y m; BEGIN RETURN y; END;
BEGIN x := f(); END;
/
-- packages
CREATE PACKAGE ts_pkg IS
  TYPE p IS TABLE OF NUMBER;
  TYPE q IS TABLE OF NUMBER;
  v p; w q;
  FUNCTION f(x p) RETURN NUMBER;
  FUNCTION g RETURN q;
  PROCEDURE o(x OUT p);
  PROCEDURE own;
END;
/
CREATE PACKAGE BODY ts_pkg IS
  FUNCTION f(x p) RETURN NUMBER IS BEGIN RETURN x.COUNT; END;
  FUNCTION g RETURN q IS BEGIN RETURN q(1, 2); END;
  PROCEDURE o(x OUT p) IS BEGIN x := p(1); END;
  PROCEDURE own IS BEGIN w := g; RAISE NOTICE '%', w; v := p(4); v := w; END;
END;
/
CALL ts_pkg.own();
DECLARE x ts_pkg.p := ts_pkg.p(1, 2); y ts_pkg.q := ts_pkg.g; x2 ts_pkg.v%TYPE;
BEGIN
  ts_pkg.v := x; x2 := x; x := ts_pkg.v; ts_pkg.o(x); ts_pkg.v := ts_pkg.p();
  RAISE NOTICE '% %', ts_pkg.f(x), ts_pkg.f(public.ts_pkg.p(1, 2, 3));
  BEGIN ts_pkg.v := y; EXCEPTION WHEN OTHERS THEN RAISE NOTICE '%', SQLERRM; END;
  BEGIN ts_pkg.v := ts_pkg.g; EXCEPTION WHEN OTHERS THEN RAISE NOTICE '%', SQLERRM; END;
  BEGIN ts_pkg.v := ts_a(5); EXCEPTION WHEN OTHERS THEN RAISE NOTICE '%', SQLERRM; END;
  BEGIN ts_pkg.v := ts_pkg.q(5); EXCEPTION WHEN OTHERS THEN RAISE NOTICE '%', SQLERRM; END;
  BEGIN ts_pkg.o(y); EXCEPTION WHEN OTHERS THEN RAISE NOTICE '%', SQLERRM; END;
  BEGIN RAISE NOTICE '%', ts_pkg.f(ts_pkg.g); EXCEPTION WHEN OTHERS THEN RAISE NOTICE '%', SQLERRM; END;
  BEGIN RAISE NOTICE '%', ts_pkg.f(x => y); EXCEPTION WHEN OTHERS THEN RAISE NOTICE '%', SQLERRM; END;
END;
/
CREATE FUNCTION ts_f3(x ts_pkg.p) RETURN ts_pkg.p IS BEGIN RETURN x; END;
/
CREATE FUNCTION ts_f4(x ts_pkg.p) RETURN ts_pkg.q IS BEGIN RETURN x; END;
/
DECLARE x ts_pkg.p := ts_pkg.p(1); y ts_pkg.q;
BEGIN
  x := ts_f3(x); RAISE NOTICE '%', x;
  BEGIN y := ts_f3(x); EXCEPTION WHEN OTHERS THEN RAISE NOTICE '%', SQLERRM; END;
  BEGIN x := ts_f3(y); EXCEPTION WHEN OTHERS THEN RAISE NOTICE '%', SQLERRM; END;
  BEGIN x := ts_f3(x => y); EXCEPTION WHEN OTHERS THEN RAISE NOTICE '%', SQLERRM; END;
  BEGIN y := ts_f4(x); EXCEPTION WHEN OTHERS THEN RAISE NOTICE '%', SQLERRM; END;
END;
/
-- it is the same type after the package has been compiled again
CREATE FUNCTION ts_f5 RETURN NUMBER IS x ts_pkg.p := ts_pkg.p(1); BEGIN ts_pkg.v := x; x := ts_pkg.v; RETURN ts_pkg.f(x); END;
/
SELECT ts_f5() FROM dual;
CREATE OR REPLACE PACKAGE BODY ts_pkg IS
  FUNCTION f(x p) RETURN NUMBER IS BEGIN RETURN x.COUNT + 10; END;
  FUNCTION g RETURN q IS BEGIN RETURN q(1, 2); END;
  PROCEDURE o(x OUT p) IS BEGIN x := p(1); END;
  PROCEDURE own IS BEGIN NULL; END;
END;
/
SELECT ts_f5() FROM dual;
-- the other places where a value is assigned or two are combined
CREATE TABLE ts_t2(a ts_a, b ts_b);
INSERT INTO ts_t2 VALUES (ts_a(1,2), ts_b(3,4));
CREATE PACKAGE ts_pk2 IS
  TYPE p IS TABLE OF NUMBER;
  TYPE pa IS TABLE OF NUMBER INDEX BY PLS_INTEGER;
  TYPE r IS RECORD(x p, y ts_a);
  TYPE rc IS TABLE OF ts_t2%ROWTYPE;
  PROCEDURE io(x IN OUT p, y IN OUT NOCOPY pa);
  CURSOR pc(p1 p, p2 NUMBER DEFAULT 1) IS SELECT CARDINALITY(p1) + p2 AS n FROM dual; rv r;
  FUNCTION pi RETURN p PIPELINED;
END;
/
CREATE PACKAGE BODY ts_pk2 IS
  PROCEDURE io(x IN OUT p, y IN OUT NOCOPY pa) IS BEGIN x.EXTEND; x(x.LAST) := 9; y(7) := 1; END;
  FUNCTION pi RETURN p PIPELINED IS BEGIN PIPE ROW(1); RETURN; END;
END;
/
CREATE SYNONYM ts_syn FOR ts_pk2;
DECLARE
  x ts_syn.p := ts_syn.p(1); y ts_pk2.pa; z public.ts_pk2.p; r ts_pk2.r; r2 ts_pk2.r;
  q ts_t2%ROWTYPE; c ts_t2.a%TYPE; rc ts_pk2.rc; b ts_b := ts_b(5); s ts_a;
  TYPE l IS TABLE OF NUMBER; TYPE m IS TABLE OF NUMBER; vl l := l(1); vm m := m(6);
  CURSOR cu(p1 l, p2 ts_a) IS SELECT CARDINALITY(p1) + CARDINALITY(p2) AS n FROM dual;
  PROCEDURE df(p1 l DEFAULT l(1), p2 OUT m, p3 l := NULL) IS BEGIN p2 := m(p1.COUNT); END;
  PROCEDURE t(w INT) IS w1 INT; BEGIN
    CASE w
    WHEN 1 THEN ts_pk2.io(x, y); z := x; r.x := z; r2 := r; x := r2.x; r.y := ts_a(3); s := r.y; RAISE NOTICE '% %', x, s;
    WHEN 2 THEN r.x := vm;
    WHEN 3 THEN r.y := b;
    WHEN 4 THEN SELECT * INTO q FROM ts_t2; c := q.a; s := c; RAISE NOTICE '% %', s, q; q.a := b;
    WHEN 5 THEN SELECT * BULK COLLECT INTO rc FROM ts_t2; s := rc(1).a; RAISE NOTICE '%', s; 
    WHEN 6 THEN s := rc(1).b;
    WHEN 7 THEN FOR i IN cu(vl, s) LOOP RAISE NOTICE '%', i.n; END LOOP; FOR i IN cu(vm, s) LOOP NULL; END LOOP;
    WHEN 8 THEN FOR i IN cu(vl, b) LOOP NULL; END LOOP;
    WHEN 9 THEN df(p2 => vm); RAISE NOTICE '%', vm; df(vl, vl);
    WHEN 10 THEN s := CAST(vl AS ts_a); RAISE NOTICE '%', s; SELECT CAST(vm AS ts_b) INTO b FROM dual; RAISE NOTICE '%', b;
    WHEN 11 THEN SELECT CAST(COLLECT(column_value) AS ts_a) INTO s FROM TABLE(ts_pk2.pi()); RAISE NOTICE '%', s;
    WHEN 12 THEN SELECT CAST(COLLECT(column_value) AS ts_a) INTO b FROM TABLE(ts_pk2.pi());
    WHEN 13 THEN UPDATE ts_t2 SET a = s RETURNING a INTO s; RAISE NOTICE '%', s; UPDATE ts_t2 SET a = s RETURNING a INTO b;
    WHEN 14 THEN SELECT a INTO x FROM ts_t2;
    WHEN 15 THEN vl := vl MULTISET UNION l(8); RAISE NOTICE '%', vl; 
    WHEN 16 THEN vl := vl MULTISET UNION vm;
    WHEN 17 THEN IF vl = l(1) THEN NULL; END IF; RAISE NOTICE '%', vl = l(1); RAISE NOTICE '%', vl = vm;
    WHEN 18 THEN vl := CASE WHEN w > 0 THEN vl ELSE NULL END; vl := NVL(vl, l()); RAISE NOTICE '%', vl; vl := NVL(vm, vl);
    WHEN 19 THEN SELECT vl, 1 INTO r.x, w1 FROM dual;
    WHEN 20 THEN SELECT x, s INTO r FROM dual; RAISE NOTICE '%', r; SELECT x, s INTO r.x, r.y FROM dual; SELECT vl, s INTO r FROM dual;
    WHEN 21 THEN OPEN ts_pk2.pc(x); CLOSE ts_pk2.pc; OPEN ts_pk2.pc(p2 => 3, p1 => x); CLOSE ts_pk2.pc; OPEN ts_pk2.pc(p2 => 3, p1 => vl);
    WHEN 22 THEN ts_pk2.rv.x := x; x := ts_pk2.rv.x; ts_pk2.rv.x := vl;
    WHEN 23 THEN vl := ts_pk2.rv.x;
    WHEN 24 THEN SELECT vl INTO vm FROM dual;
    WHEN 25 THEN SELECT vl, vm INTO vl, vm FROM dual; SELECT CASE w WHEN 1 THEN vl END, NVL(vm, vm) INTO vl, vm FROM dual; RAISE NOTICE '% %', vl, vm; vl := CASE w WHEN 1 THEN vl ELSE vm END;
    WHEN 26 THEN UPDATE ts_t2 SET a = s WHERE 1 = 0 RETURNING x INTO vl;
    WHEN 27 THEN IF vl IS NULL OR CARDINALITY(vl) > 0 OR vl IS EMPTY OR 1 MEMBER OF vl THEN NULL; END IF; RAISE NOTICE '%', vl || vm;
    WHEN 28 THEN vm := vl MULTISET UNION vl;
    WHEN 29 THEN r.x := ts_a(1);
    END CASE;
  END;
BEGIN
  FOR i IN 1..29 LOOP
    BEGIN t(i); EXCEPTION WHEN OTHERS THEN RAISE NOTICE '% %', i, SQLERRM; END;
  END LOOP;
END;
/
DROP SYNONYM ts_syn;
DROP PACKAGE ts_pk2;
DROP TABLE ts_t2;
--
-- NUMBER(*, s) has 38 digits and keeps the scale
--
CREATE TABLE ts_n(a NUMBER(*, 2), b NUMBER(*, 0), c NUMBER(*), d NUMBER(*, -2), e DECIMAL(*, 1), f NUMERIC(*, 1), g DEC(*, 1));
\d ts_n
INSERT INTO ts_n VALUES (1.235, 1.6, 1.235, 1250, 1.25, 1.25, 1.25) RETURNING *;
INSERT INTO ts_n(a) VALUES (123456789012345678901234567890123456.789) RETURNING a;
INSERT INTO ts_n(a) VALUES (1234567890123456789012345678901234567);
SELECT CAST(1.26 AS NUMBER(*, 1)) AS a FROM dual;
DECLARE v NUMBER(*, 1) := 1.26; TYPE r IS RECORD(x NUMBER(*, 2)); w r; BEGIN w.x := 1.255; RAISE NOTICE '% %', v, w.x; END;
/
CREATE TABLE ts_n2(a NUMBER(*, 1, 2));
CREATE TABLE ts_n2(a NUMBER(2, *));
--
-- Routines that use a type that is dropped
--
CREATE TYPE ts_x AS TABLE OF NUMBER;
/
CREATE TYPE ts_y AS OBJECT(x NUMBER, y VARCHAR2(5));
/
CREATE FUNCTION ts_d1 RETURN NUMBER IS v ts_x := ts_x(1, 2); BEGIN RETURN v.COUNT; END;
/
CREATE FUNCTION ts_d2(v ts_x) RETURN NUMBER IS BEGIN RETURN v.COUNT; END;
/
CREATE FUNCTION ts_d3 RETURN NUMBER IS v ts_y := ts_y(1, 'a'); BEGIN RETURN v.x; END;
/
CREATE FUNCTION ts_d4 RETURN NUMBER IS n NUMBER; BEGIN SELECT COUNT(*) INTO n FROM TABLE(ts_x(1, 2)); RETURN n; END;
/
CREATE PACKAGE ts_dp IS v ts_x := ts_x(1); g NUMBER := 5; o ts_y; FUNCTION f(x ts_x) RETURN NUMBER; FUNCTION h RETURN NUMBER; END;
/
CREATE PACKAGE BODY ts_dp IS
  FUNCTION f(x ts_x) RETURN NUMBER IS BEGIN RETURN x.COUNT; END;
  FUNCTION h RETURN NUMBER IS BEGIN RETURN v.COUNT + g; END;
END;
/
CREATE TRIGGER ts_tr BEFORE INSERT ON ts_n FOR EACH ROW DECLARE z ts_x := ts_x(1); BEGIN :NEW.b := z.COUNT; END;
/
BEGIN ts_dp.v := ts_x(3, 4); ts_dp.g := 6; END;
/
SELECT ts_d1(), ts_d2(ts_x(1)), ts_d3(), ts_d4(), ts_dp.h, ts_dp.f(ts_x(1, 2)) FROM dual;
DROP TYPE ts_x;
DROP TYPE ts_x CASCADE;
DROP TYPE ts_y CASCADE;
SELECT ts_d1() FROM dual;
SELECT ts_d2(NULL) FROM dual;
SELECT ts_d3() FROM dual;
SELECT ts_d4() FROM dual;
SELECT ts_dp.h FROM dual;
SELECT ts_dp.g FROM dual;
SELECT ts_dp.f(NULL) FROM dual;
BEGIN RAISE NOTICE '%', ts_dp.g; END;
/
INSERT INTO ts_n(a) VALUES (1);
-- the types are made again, one with other elements
CREATE TYPE ts_x AS TABLE OF VARCHAR2(10);
/
CREATE TYPE ts_y AS OBJECT(x NUMBER, y VARCHAR2(5));
/
SELECT ts_d1(), ts_d3(), ts_d4(), ts_dp.h, ts_dp.f(ts_x('a', 'b')) FROM dual;
BEGIN RAISE NOTICE '%', ts_dp.v; END;
/
INSERT INTO ts_n(a) VALUES (1) RETURNING b;
-- names that don't exist
SELECT ts_dp.nothing FROM dual;
SELECT nothing.ts_dp.nothing FROM dual;
-- a package that can't be compiled any more, and routines that use its types,
-- can still be dropped
CREATE TABLE ts_gone(a NUMBER);
CREATE TYPE ts_gone2 AS TABLE OF NUMBER;
/
CREATE PACKAGE ts_dp2 IS TYPE r IS RECORD(x ts_gone%ROWTYPE); TYPE c IS TABLE OF ts_gone%ROWTYPE; TYPE n IS TABLE OF NUMBER; END;
/
CREATE PACKAGE ts_dp3 IS v ts_gone2; TYPE n IS TABLE OF NUMBER; END;
/
CREATE PROCEDURE ts_dp2_r(x ts_dp2.r) IS BEGIN NULL; END;
/
CREATE PROCEDURE ts_dp2_c(x ts_dp2.c) IS BEGIN NULL; END;
/
CREATE PROCEDURE ts_dp2_n(x ts_dp2.n) IS BEGIN NULL; END;
/
CREATE PROCEDURE ts_dp3_n(x ts_dp3.n) IS BEGIN NULL; END;
/
CREATE PROCEDURE ts_dp3_n2(x ts_dp3.n) IS BEGIN NULL; END;
/
DROP TABLE ts_gone;
DROP TABLE ts_gone CASCADE;
DROP TYPE ts_gone2;
DROP PROCEDURE ts_dp2_r;
DROP PACKAGE ts_dp2;
DROP PROCEDURE ts_dp2_n;
DROP PROCEDURE ts_dp3_n;
DROP PACKAGE ts_dp3;
DROP PROCEDURE ts_dp3_n2;
SELECT proname FROM pg_proc WHERE proname LIKE 'ts\_dp%';
DROP TABLE ts_t, ts_n;
DROP PACKAGE ts_dp;
DROP FUNCTION ts_d1, ts_d3, ts_d4, ts_f1, ts_f2, ts_f3, ts_f4, ts_f5, ts_count;
DROP PROCEDURE ts_out;
DROP PACKAGE ts_pkg;
DROP TYPE ts_x, ts_y, ts_o, ts_oo, ts_aa, ts_a, ts_b, ts_i, ts_v, ts_s;
