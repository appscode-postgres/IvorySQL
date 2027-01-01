--
-- Collection types made by CREATE TYPE, in PL/iSQL
--
CREATE SCHEMA sc;
SET search_path = sc;
CREATE TYPE nt AS TABLE OF NUMBER;
/
CREATE TYPE nn AS TABLE OF NUMBER NOT NULL;
/
CREATE TYPE va AS VARRAY(3) OF VARCHAR2(5);
/
CREATE TYPE ob AS OBJECT (a NUMBER, b VARCHAR2(10));
/
CREATE TYPE obt AS TABLE OF ob;
/
CREATE TABLE tab (id NUMBER, n nt, o obt) NESTED TABLE n STORE AS n_store NESTED TABLE o STORE AS o_store;
INSERT INTO tab VALUES (1, nt(1, 2), obt(ob(1, 'x')));

-- Variables and methods
DECLARE
  x nt := nt(1, 2, 3);
  y va := va('a');
  z obt := obt();
  c tab.n%TYPE;
  i NUMBER;
BEGIN
  x.EXTEND; x(4) := 10; x.DELETE(2);
  RAISE NOTICE '% % % % %', x.COUNT, x.FIRST, x.LAST, x(4), x.EXISTS(2);
  i := x.FIRST;
  WHILE i IS NOT NULL LOOP RAISE NOTICE 'x(%) = %', i, x(i); i := x.NEXT(i); END LOOP;
  RAISE NOTICE 'limit % %', x.LIMIT, y.LIMIT;
  y.EXTEND(2); y(3) := 'z';
  RAISE NOTICE '%', y;
  BEGIN y.EXTEND; EXCEPTION WHEN SUBSCRIPT_OUTSIDE_LIMIT THEN RAISE NOTICE '%', SQLERRM; END;
  BEGIN y := va('1', '2', '3', '4'); EXCEPTION WHEN SUBSCRIPT_OUTSIDE_LIMIT THEN RAISE NOTICE '%', SQLERRM; END;
  BEGIN y(1) := 'too long'; EXCEPTION WHEN OTHERS THEN RAISE NOTICE '%', SQLERRM; END;
  z.EXTEND; z(1) := ob(5, 'five');
  RAISE NOTICE '% %', z(1).a, z(1).b;
  IF c IS NULL THEN RAISE NOTICE 'null'; END IF;
  BEGIN i := c.COUNT; EXCEPTION WHEN COLLECTION_IS_NULL THEN RAISE NOTICE '%', SQLERRM; END;
  c := nt(); IF c IS EMPTY THEN RAISE NOTICE 'empty'; END IF;
END;
/
-- NOT NULL elements
DECLARE x nn := nn(1);
BEGIN
  BEGIN x.EXTEND; EXCEPTION WHEN OTHERS THEN RAISE NOTICE '%', SQLERRM; END;
  BEGIN x(1) := NULL; EXCEPTION WHEN OTHERS THEN RAISE NOTICE '%', SQLERRM; END;
  BEGIN x := nn(NULL); EXCEPTION WHEN OTHERS THEN RAISE NOTICE '%', SQLERRM; END;
  BEGIN SELECT NULL BULK COLLECT INTO x FROM dual; EXCEPTION WHEN OTHERS THEN RAISE NOTICE '%', SQLERRM; END;
  x.EXTEND(2, 1);
  RAISE NOTICE '%', x;
END;
/
-- SQL in PL/iSQL
DECLARE
  x nt := nt(1, 2, 3); y nt; z obt; n NUMBER;
BEGIN
  x.DELETE(2);
  INSERT INTO tab VALUES (2, x, NULL);
  SELECT t.n INTO y FROM tab t WHERE id = 2;
  RAISE NOTICE 'dense: % %', y.COUNT, y.LAST;
  FOR r IN (SELECT COLUMN_VALUE v FROM TABLE(x)) LOOP RAISE NOTICE 'row %', r.v; END LOOP;
  SELECT o INTO z FROM tab WHERE id = 1;
  z.EXTEND; z(2) := ob(7, 'seven');
  SELECT COUNT(*) INTO n FROM TABLE(z) t WHERE t.a > 1;
  RAISE NOTICE 'n %', n;
  SELECT id BULK COLLECT INTO y FROM tab ORDER BY id;
  SELECT COLUMN_VALUE BULK COLLECT INTO y FROM TABLE(y) ORDER BY 1 DESC;
  RAISE NOTICE '%', y;
  SELECT CAST(MULTISET(SELECT id * 10 FROM tab ORDER BY id) AS nt) INTO y FROM dual;
  RAISE NOTICE '%', y;
  SELECT CAST(COLLECT(id ORDER BY id) AS nt) INTO y FROM tab;
  RAISE NOTICE '%', y;
  FORALL i IN 1 .. y.COUNT INSERT INTO tab (id) VALUES (y(i) + 100);
  SELECT COUNT(*) INTO n FROM tab;
  RAISE NOTICE 'n %', n;
  IF nt(1, 2) = nt(2, 1) AND x = nt(3, 1) THEN RAISE NOTICE 'equal'; END IF;
  IF 3 MEMBER OF x AND NOT 2 MEMBER OF x AND 2 NOT MEMBER OF x THEN RAISE NOTICE 'member'; END IF;
END;
/
-- MULTISET operators; the result is dense
DECLARE
  TYPE loc IS TABLE OF VARCHAR2(3);
  a nt := nt(1, 2, 3); b nt; c loc := loc('a', 'b');
BEGIN
  a.DELETE(2);
  b := a MULTISET UNION DISTINCT nt(3, 4);
  RAISE NOTICE '% %', b, b.LAST;
  c := c MULTISET EXCEPT loc('a');
  RAISE NOTICE '%', c;
  b := SET(nt(1, 1));
  RAISE NOTICE '%', b;
END;
/
-- Arguments and results keep the subscripts of a sparse collection
CREATE FUNCTION f RETURN nt IS x nt := nt(5, 6, 7); BEGIN x.DELETE(2); RETURN x; END;
/
CREATE PROCEDURE p(a IN OUT nt, b OUT va) IS BEGIN a.EXTEND; a(a.LAST) := 99; b := va('q'); END;
/
DECLARE x nt; y va;
BEGIN
  x := f; p(x, y);
  RAISE NOTICE '% % % % %', x.COUNT, x.LAST, x.EXISTS(2), x(4), y(1);
END;
/
SELECT * FROM TABLE(f());
SELECT * FROM TABLE(f);
-- Packages, overloading on the type, and %TYPE
CREATE PACKAGE pk IS
  v nt := nt(1, 2);
  FUNCTION g(a nt, b va DEFAULT va('x')) RETURN nt;
  PROCEDURE q(a nt);
  PROCEDURE q(a va);
END;
/
CREATE PACKAGE BODY pk IS
  FUNCTION g(a nt, b va DEFAULT va('x')) RETURN nt IS x nt;
  BEGIN x := a; x.EXTEND; x(x.LAST) := b.COUNT; RETURN x; END;
  PROCEDURE q(a nt) IS BEGIN RAISE NOTICE 'nt'; END;
  PROCEDURE q(a va) IS BEGIN RAISE NOTICE 'va'; END;
END;
/
SELECT pk.g(nt(8)) FROM dual;
SELECT * FROM TABLE(pk.g(nt(8), va('a', 'b')));
DECLARE x pk.v%TYPE;
BEGIN
  x := pk.v; pk.v(1) := 77;
  RAISE NOTICE '% % %', x(1), pk.v(1), pk.v.COUNT;
  pk.q(x); pk.q(va('x')); pk.q(pk.v);
END;
/
-- Attributes of objects
CREATE TYPE holder AS OBJECT (id NUMBER, l nt, MEMBER FUNCTION cnt RETURN NUMBER);
/
CREATE TYPE BODY holder IS
  MEMBER FUNCTION cnt RETURN NUMBER IS x nt := l; BEGIN RETURN x.COUNT; END;
END;
/
DECLARE h holder := holder(1, nt(1, 2, 3)); BEGIN RAISE NOTICE '% %', h.cnt(), h.l; END;
/
-- CREATE OR REPLACE TYPE also changes what has run in this session
CREATE TYPE rt AS TABLE OF VARCHAR2(3);
/
CREATE TYPE rv AS VARRAY(2) OF NUMBER;
/
CREATE FUNCTION rep1 RETURN NUMBER IS n NUMBER;
BEGIN SELECT CARDINALITY(rt('a', 'b')) INTO n FROM dual; RETURN n; END;
/
CREATE FUNCTION rep2(s VARCHAR2) RETURN VARCHAR2 IS x rt := rt('a');
BEGIN x.EXTEND; x(2) := s; RETURN x(2); END;
/
CREATE FUNCTION rep3 RETURN NUMBER IS
  x rv := rv(1, 2);
  PROCEDURE p(a IN OUT rv) IS BEGIN a.EXTEND; END;
BEGIN p(x); RETURN x.COUNT; END;
/
CREATE PACKAGE rep IS g rt := rt('a'); FUNCTION f(s VARCHAR2) RETURN VARCHAR2; END;
/
CREATE PACKAGE BODY rep IS
  n NUMBER := 0;
  FUNCTION f(s VARCHAR2) RETURN VARCHAR2 IS x rt := rt(s);
  BEGIN n := n + 1; RETURN n || x(1); END;
END;
/
SELECT rep1(), rep2('abc'), rep.f('a') FROM dual;
SELECT rep2('abcd') FROM dual;
SELECT rep3() FROM dual;
SELECT rep.f('abcd') FROM dual;
-- Other types don't matter
CREATE TYPE rx AS TABLE OF NUMBER;
/
DROP TYPE rx;
SELECT rep.f('b') FROM dual;
CREATE OR REPLACE TYPE rt AS TABLE OF VARCHAR2(5);
/
CREATE OR REPLACE TYPE rv AS VARRAY(3) OF NUMBER;
/
SELECT rep1(), rep2('abcd'), rep3() FROM dual;
-- The package has lost its state, which is reported once
SELECT rep.f('abcd') FROM dual;
SELECT rep.f('abcd') FROM dual;
DROP TYPE rt;
SELECT rep2('a') FROM dual;
CREATE TYPE rt AS TABLE OF VARCHAR2(7);
/
SELECT rep2('abcdef') FROM dual;
SET client_min_messages = warning;
DROP SCHEMA sc CASCADE;
RESET client_min_messages;
RESET search_path;
