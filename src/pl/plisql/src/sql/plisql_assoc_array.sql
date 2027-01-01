--
-- Associative arrays: TYPE ... IS TABLE OF ... INDEX BY ...
--

-- integer subscripts
DECLARE
  TYPE at IS TABLE OF varchar2(20) INDEX BY PLS_INTEGER;
  a at;
  b at;
  i PLS_INTEGER;
  j BINARY_INTEGER := 7;
  s varchar2(200);
BEGIN
  RAISE NOTICE 'empty: % % % % %', a.count, a.first, a.last, a.exists(1), a IS NULL;
  a(10) := 'ten';
  a(-5) := 'minus five';
  a(0) := 'zero';
  a(j) := 'seven';
  a(2147483647) := 'max';
  a(10) := a(10) || '!';
  RAISE NOTICE '% % % % %', a.count, a.first, a.last, a.next(0), a.prior(0);
  i := a.first;
  WHILE i IS NOT NULL LOOP
    s := s || ' ' || i || '=' || a(i);
    i := a.next(i);
  END LOOP;
  RAISE NOTICE '%', s;
  RAISE NOTICE 'next % %, prior % %', a.next(8), a.next(2147483647), a.prior(8), a.prior(-5);
  RAISE NOTICE 'exists % %, limit %', a.exists(7), a.exists(8), a.limit;
  BEGIN s := a(8); EXCEPTION WHEN no_data_found THEN RAISE NOTICE '% %', sqlcode, sqlerrm; END;
  BEGIN a(NULL) := 'x'; EXCEPTION WHEN value_error THEN RAISE NOTICE '% %', sqlcode, sqlerrm; END;
  BEGIN a(5000000000) := 'x'; EXCEPTION WHEN value_error THEN RAISE NOTICE '% %', sqlcode, sqlerrm; END;
  BEGIN a(1) := 'this is much too long for it'; EXCEPTION WHEN value_error THEN RAISE NOTICE '% %', sqlcode, sqlerrm; END;
  RAISE NOTICE 'not created by a failed assignment: %', a.exists(1);
  b := a;
  a.delete(7);
  a.delete(7);
  a.delete(-10, 0);
  RAISE NOTICE '% %, % %', a.count, a.first, b.count, b.first;
  a.delete;
  RAISE NOTICE '% %, %', a.count, a.first, b(0);
  a(3) := NULL;
  RAISE NOTICE '% %', a.exists(3), a(3) IS NULL;
END;
/

-- string subscripts, in the order of their bytes
DECLARE
  TYPE at IS TABLE OF number INDEX BY varchar2(10);
  a at;
  b at;
  k varchar2(10);
BEGIN
  RAISE NOTICE '% % %', a.count, a.first, a.last;
  a('b') := 2;
  a('a') := 1;
  a('C') := 3;
  a('ab') := 12;
  a('a') := a('a') + 0.5;
  a(42) := 42;
  k := a.first;
  WHILE k IS NOT NULL LOOP
    RAISE NOTICE '% -> %', k, a(k);
    k := a.next(k);
  END LOOP;
  RAISE NOTICE '% % % %', a.last, a.prior('b'), a.next('aa'), a.prior('0');
  RAISE NOTICE '% % %', a.exists('a'), a.exists('A'), a.exists('a' || 'b');
  RAISE NOTICE '%', a.first || '/' || a.last;
  k := 'b';
  IF a.last = k AND k = a.next('ab') AND a.last = 'b' AND a.first <> a.last THEN
    RAISE NOTICE 'subscripts compare like VARCHAR2, % %', length(a.next('a')), upper(a.last);
  END IF;
  BEGIN RAISE NOTICE '%', a('missing'); EXCEPTION WHEN no_data_found THEN RAISE NOTICE '% %', sqlcode, sqlerrm; END;
  BEGIN a('much too long') := 1; EXCEPTION WHEN value_error THEN RAISE NOTICE '% %', sqlcode, sqlerrm; END;
  BEGIN a(NULL) := 1; EXCEPTION WHEN value_error THEN RAISE NOTICE '% %', sqlcode, sqlerrm; END;
  BEGIN a('') := 1; EXCEPTION WHEN value_error THEN RAISE NOTICE '% %', sqlcode, sqlerrm; END;
  b := a;
  a.delete('a');
  a.delete('nothing');
  RAISE NOTICE '% %', a.count, a.first;
  a.delete('A', 'a~');
  RAISE NOTICE '% %, % %', a.count, a.first, b.count, b('a');
  a.delete;
  a('z') := 26;
  RAISE NOTICE '% %', a.count, a.first;
END;
/

-- elements that are records
CREATE TABLE assoc_emp(id number, name varchar2(20), sal number);
INSERT INTO assoc_emp SELECT i, 'emp' || i, i * 100 FROM generate_series(1, 4) i;
DECLARE
  TYPE rt IS RECORD(n number, s varchar2(10));
  TYPE byid IS TABLE OF assoc_emp%ROWTYPE INDEX BY PLS_INTEGER;
  TYPE byname IS TABLE OF rt INDEX BY assoc_emp.name%TYPE;
  e byid;
  m byname;
  k varchar2(20);
BEGIN
  FOR r IN (SELECT * FROM assoc_emp ORDER BY name DESC) LOOP
    e(r.id * 100) := r;
    m(r.name).n := r.id;
    m(r.name).s := 'x' || r.id;
  END LOOP;
  RAISE NOTICE '% % %', e.count, e(300).name, e(400).sal;
  e(300).sal := e(300).sal + 1;
  RAISE NOTICE '%', e(300).sal;
  k := m.first;
  WHILE k IS NOT NULL LOOP
    RAISE NOTICE '% % %', k, m(k).n, m(k).s;
    k := m.next(k);
  END LOOP;
  m('new').n := 5;
  RAISE NOTICE '% %', m('new').n, m('new').s IS NULL;
  RAISE NOTICE '%', m('none').n;
END;
/
DROP TABLE assoc_emp;

-- passed to subprograms, and in a package
CREATE PACKAGE assoc_pkg AS
  TYPE at IS TABLE OF varchar2(20) INDEX BY BINARY_INTEGER;
  TYPE st IS TABLE OF number INDEX BY VARCHAR2(30);
  TYPE nt IS TABLE OF number;
  cache st;
  PROCEDURE show(a at);
  PROCEDURE show(s st);
  PROCEDURE change(a IN OUT at, s IN OUT st);
  PROCEDURE fill(a OUT at);
  FUNCTION make(n number) RETURN st;
  FUNCTION get(k varchar2) RETURN number;
END;
/
CREATE PACKAGE BODY assoc_pkg AS
  PROCEDURE show(a at) IS
    i PLS_INTEGER := a.first;
    r varchar2(100);
  BEGIN
    WHILE i IS NOT NULL LOOP
      r := r || ' ' || i || '=' || a(i);
      i := a.next(i);
    END LOOP;
    RAISE NOTICE '%:%', a.count, r;
  END;
  PROCEDURE show(s st) IS
    k varchar2(30) := s.first;
    r varchar2(100);
  BEGIN
    WHILE k IS NOT NULL LOOP
      r := r || ' ' || k || '=' || s(k);
      k := s.next(k);
    END LOOP;
    RAISE NOTICE '%:%', s.count, r;
  END;
  PROCEDURE change(a IN OUT at, s IN OUT st) IS
  BEGIN
    a(-1) := 'changed';
    a.delete(a.last);
    s('changed') := 1;
    s.delete(s.last);
  END;
  PROCEDURE fill(a OUT at) IS
  BEGIN
    RAISE NOTICE 'OUT argument has % elements', a.count;
    a(33) := 'filled';
  END;
  FUNCTION make(n number) RETURN st IS
    s st;
  BEGIN
    FOR i IN 1 .. n LOOP s('k' || i) := i; END LOOP;
    RETURN s;
  END;
  FUNCTION get(k varchar2) RETURN number IS
  BEGIN
    IF NOT cache.exists(k) THEN
      cache(k) := length(k);
      RAISE NOTICE 'computed for %', k;
    END IF;
    RETURN cache(k);
  END;
END;
/
DECLARE
  a assoc_pkg.at;
  s assoc_pkg.st;
BEGIN
  assoc_pkg.show(a);
  a(1) := 'one';
  a(2) := 'two';
  assoc_pkg.show(a);
  a(5) := 'five';
  a(6) := NULL;
  s('x') := 1;
  s('y') := 2;
  s('') := 3;
EXCEPTION WHEN value_error THEN
  assoc_pkg.show(a);
  assoc_pkg.show(s);
  assoc_pkg.change(a, s);
  assoc_pkg.show(a);
  assoc_pkg.show(s);
  assoc_pkg.fill(a);
  assoc_pkg.show(a);
  s := assoc_pkg.make(3);
  assoc_pkg.show(s);
  assoc_pkg.show(assoc_pkg.make(0));
END;
/
BEGIN
  RAISE NOTICE '% %', assoc_pkg.get('abc'), assoc_pkg.get('abc');
END;
/
BEGIN
  RAISE NOTICE '% %', assoc_pkg.get('abc'), assoc_pkg.cache.count;
  assoc_pkg.cache('abc') := 4;
  assoc_pkg.cache('d') := 5;
  RAISE NOTICE '% %', assoc_pkg.cache('abc'), assoc_pkg.cache.next('abc');
  assoc_pkg.cache.delete('abc');
  RAISE NOTICE '%', assoc_pkg.cache.first;
END;
/

-- a value of another collection type is not accepted
DECLARE
  a assoc_pkg.at;
  s assoc_pkg.st;
  n assoc_pkg.nt := assoc_pkg.nt(1, 2);
BEGIN
  BEGIN s := n; EXCEPTION WHEN datatype_mismatch THEN RAISE NOTICE '%', sqlerrm; END;
  s('x') := 1;
  BEGIN n := s; EXCEPTION WHEN datatype_mismatch THEN RAISE NOTICE '%', sqlerrm; END;
  DECLARE
    TYPE at IS TABLE OF number INDEX BY PLS_INTEGER;
    a at;
  BEGIN
    a(7) := 1;
    BEGIN n := a; EXCEPTION WHEN datatype_mismatch THEN RAISE NOTICE '%', sqlerrm; END;
  END;
  RAISE NOTICE '%', n;
END;
/

-- an empty constructor empties it; the others are for integer subscripts
DECLARE
  TYPE at IS TABLE OF number INDEX BY PLS_INTEGER;
  a at := at(5, 6);
BEGIN
  RAISE NOTICE '% %', a.count, a(2);
  a := at();
  RAISE NOTICE '%', a.count;
END;
/
DECLARE
  s assoc_pkg.st;
BEGIN
  s := assoc_pkg.st(1, 2);
END;
/

-- what does not apply to associative arrays
DECLARE
  a assoc_pkg.at;
BEGIN
  a.extend;
END;
/
DECLARE
  a assoc_pkg.at;
BEGIN
  a.trim(1);
END;
/
DECLARE
  TYPE at IS TABLE OF number INDEX BY date;
BEGIN
  NULL;
END;
/
DECLARE
  TYPE at IS TABLE OF number INDEX BY;
BEGIN
  NULL;
END;
/

-- many elements, and memory
DECLARE
  TYPE at IS TABLE OF number INDEX BY PLS_INTEGER;
  TYPE st IS TABLE OF varchar2(30) INDEX BY varchar2(30);
  a at;
  s st;
  t number := 0;
  m1 number;
  m2 number;
BEGIN
  FOR i IN 1 .. 20000 LOOP
    a(mod(i * 7919, 100003)) := i;
    s('key' || mod(i * 7919, 1009)) := 'value' || i;
    IF i = 2000 THEN SELECT sum(total_bytes) INTO m1 FROM pg_backend_memory_contexts WHERE name <> 'CacheMemoryContext'; END IF;
  END LOOP;
  SELECT sum(total_bytes) INTO m2 FROM pg_backend_memory_contexts WHERE name <> 'CacheMemoryContext';
  RAISE NOTICE '% % %', a.count, s.count, m2 - m1 < 3000000;
  FOR i IN a.first .. a.last LOOP
    IF a.exists(i) THEN t := t + a(i); a.delete(i); END IF;
  END LOOP;
  RAISE NOTICE '% %', t, a.count;
END;
/
DROP PACKAGE assoc_pkg;
