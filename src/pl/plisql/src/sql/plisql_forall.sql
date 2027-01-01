--
-- FORALL
--
CREATE TABLE fa_t(id number PRIMARY KEY, name varchar2(10), n number CHECK (n < 1000));

-- a range of subscripts
DECLARE
  TYPE nt IS TABLE OF number;
  TYPE st IS TABLE OF varchar2(10);
  ids nt := nt(1, 2, 3, 4);
  names st := st('a', 'b', 'c', 'd');
  i varchar2(5) := 'outer';
BEGIN
  FORALL i IN 1 .. ids.count
    INSERT INTO fa_t VALUES (ids(i), names(i), i * 10);
  RAISE NOTICE 'rowcount % found % %, i is %', sql%rowcount, sql%found, found, i;
  FORALL i IN ids.first .. ids.last
    UPDATE fa_t SET n = n + 1 WHERE id <= ids(i);
  RAISE NOTICE 'rowcount %: % % % %', sql%rowcount, sql%bulk_rowcount(1),
    sql%bulk_rowcount(2), SQL%BULK_ROWCOUNT(3), sql%bulk_rowcount(4);
  FORALL i IN 2 .. 3
    DELETE FROM fa_t WHERE id = ids(i) + 1;
  RAISE NOTICE 'rowcount %: % %, count %', sql%rowcount, sql%bulk_rowcount(2),
    sql%bulk_rowcount(3), sql%bulk_rowcount.count;
  -- no iteration
  FORALL i IN 1 .. 0
    DELETE FROM fa_t;
  RAISE NOTICE 'rowcount %, notfound %, count %', sql%rowcount, sql%notfound, sql%bulk_rowcount.count;
  FORALL i IN 1 .. 3
    MERGE INTO fa_t USING (SELECT ids(i) AS k FROM dual) s ON (fa_t.id = s.k)
      WHEN MATCHED THEN UPDATE SET n = 0
      WHEN NOT MATCHED THEN INSERT VALUES (s.k, 'merged', 5);
  RAISE NOTICE 'rowcount %', sql%rowcount;
END;
/
SELECT * FROM fa_t ORDER BY id;

-- collections of records
TRUNCATE fa_t;
DECLARE
  TYPE rt IS TABLE OF fa_t%ROWTYPE INDEX BY PLS_INTEGER;
  r rt;
BEGIN
  FOR k IN 1 .. 3 LOOP
    r(k).id := k;
    r(k).name := 'r' || k;
    r(k).n := k * 100;
  END LOOP;
  FORALL i IN 1 .. r.count
    INSERT INTO fa_t(id, name, n) VALUES (r(i).id, r(i).name, r(i).n);
  FORALL i IN 1 .. r.count
    INSERT INTO fa_t(id, name) VALUES (r(i).id + 10, upper(r(i).name));
  FORALL i IN 2 .. 3
    UPDATE fa_t SET n = r(i).n + 1 WHERE id = r(i).id;
END;
/
SELECT * FROM fa_t ORDER BY id;

-- INDICES OF and VALUES OF
TRUNCATE fa_t;
DECLARE
  TYPE nt IS TABLE OF number;
  TYPE it IS TABLE OF PLS_INTEGER;
  TYPE ia IS TABLE OF PLS_INTEGER INDEX BY PLS_INTEGER;
  ids nt := nt(1, 2, 3, 4, 5, 6);
  v it := it(6, 1, 1);
  a ia;
  none it;
  empty it := it();
BEGIN
  ids.delete(2);
  ids.delete(5);
  FORALL i IN INDICES OF ids
    INSERT INTO fa_t VALUES (ids(i), 'indices', i);
  RAISE NOTICE 'rowcount %, count %, last %', sql%rowcount, sql%bulk_rowcount.count, sql%bulk_rowcount(6);
  FORALL i IN INDICES OF ids BETWEEN 2 AND ids.count
    UPDATE fa_t SET name = 'between' WHERE id = ids(i);
  RAISE NOTICE 'rowcount %', sql%rowcount;
  FORALL i IN VALUES OF v
    UPDATE fa_t SET n = n + 1 WHERE id = ids(i);
  RAISE NOTICE 'rowcount %', sql%rowcount;
  a(-5) := 3;
  a(70) := 4;
  FORALL i IN VALUES OF a
    UPDATE fa_t SET name = 'values' WHERE id = ids(i);
  FORALL i IN INDICES OF a
    INSERT INTO fa_t VALUES (i, 'a', a(i));
  RAISE NOTICE 'rowcount %', sql%rowcount;
  FORALL i IN INDICES OF empty
    DELETE FROM fa_t;
  RAISE NOTICE 'rowcount %', sql%rowcount;
  BEGIN
    FORALL i IN VALUES OF empty DELETE FROM fa_t;
  EXCEPTION WHEN OTHERS THEN RAISE NOTICE '% %', sqlcode, sqlerrm;
  END;
  BEGIN
    FORALL i IN INDICES OF none DELETE FROM fa_t;
  EXCEPTION WHEN collection_is_null THEN RAISE NOTICE '% %', sqlcode, sqlerrm;
  END;
  BEGIN
    FORALL i IN 1 .. NULL DELETE FROM fa_t;
  EXCEPTION WHEN value_error THEN RAISE NOTICE '% %', sqlcode, sqlerrm;
  END;
  v(2) := NULL;
  BEGIN
    FORALL i IN VALUES OF v DELETE FROM fa_t;
  EXCEPTION WHEN value_error THEN RAISE NOTICE '% %', sqlcode, sqlerrm;
  END;
END;
/
SELECT * FROM fa_t ORDER BY id;

-- a hole in a range is an error
DECLARE
  TYPE nt IS TABLE OF number;
  ids nt := nt(1, 2, 3);
BEGIN
  ids.delete(2);
  FORALL i IN 1 .. 3
    DELETE FROM fa_t WHERE id = ids(i);
END;
/

-- SAVE EXCEPTIONS keeps the iterations without errors
TRUNCATE fa_t;
DECLARE
  TYPE nt IS TABLE OF number;
  TYPE st IS TABLE OF varchar2(20);
  ids nt := nt(1, 2, 2, NULL, 5, 6, 7);
  names st := st('ok', 'ok', 'dup', 'null', 'far too long for it', 'ok', 'ok');
  dml_errors EXCEPTION;
  PRAGMA EXCEPTION_INIT(dml_errors, -24381);
BEGIN
  INSERT INTO fa_t VALUES (100, 'before', 0);
  FORALL i IN 1 .. ids.count SAVE EXCEPTIONS
    INSERT INTO fa_t VALUES (ids(i), names(i), i);
  RAISE NOTICE 'not reached';
EXCEPTION
  WHEN dml_errors THEN
    RAISE NOTICE '% %', sqlcode, sqlerrm;
    RAISE NOTICE 'rowcount %, errors %', sql%rowcount, sql%bulk_exceptions.count;
    FOR k IN 1 .. SQL%BULK_EXCEPTIONS.COUNT LOOP
      RAISE NOTICE 'error % in iteration %', SQL%BULK_EXCEPTIONS(k).ERROR_CODE, SQL%BULK_EXCEPTIONS(k).ERROR_INDEX;
    END LOOP;
    FOR k IN 1 .. ids.count LOOP
      RAISE NOTICE 'iteration %: % rows', k, sql%bulk_rowcount(k);
    END LOOP;
END;
/
SELECT * FROM fa_t ORDER BY id;

-- no errors; errors through nested blocks, loops and handlers; and unhandled
CREATE PROCEDURE fa_p(hi number, bad number) AS
  TYPE nt IS TABLE OF number;
  got nt := nt(42);
BEGIN
  FOR r IN (SELECT 1 AS x FROM generate_series(1, 2)) LOOP
    <<b>>
    BEGIN
      FORALL i IN 1 .. hi SAVE EXCEPTIONS
        INSERT INTO fa_t VALUES (200 + i, 'p', 10 / (i - bad)) RETURNING id BULK COLLECT INTO got;
      RAISE NOTICE 'no errors: %, got %', sql%bulk_exceptions.count, got;
      DELETE FROM fa_t WHERE id > 200;
    EXCEPTION
      WHEN dup_val_on_index THEN
        RAISE NOTICE 'wrong handler';
    END;
  END LOOP;
EXCEPTION
  WHEN OTHERS THEN
    RAISE NOTICE '% error %, got %', sql%bulk_exceptions.count, sql%bulk_exceptions(1).error_code, got;
    BEGIN
      FORALL i IN 1 .. 2 SAVE EXCEPTIONS
        INSERT INTO fa_t VALUES (201, 'again', 1);
    EXCEPTION
      WHEN OTHERS THEN
        RAISE NOTICE 'in the handler: %, % errors', sqlcode, sql%bulk_exceptions.count;
    END;
    RAISE;
END;
/
CALL fa_p(3, 9);
CALL fa_p(3, 2);
SELECT count(*) FROM fa_t WHERE id > 200;
BEGIN
  FORALL i IN 1 .. 3 SAVE EXCEPTIONS
    INSERT INTO fa_t VALUES (300, 'x', i);
END;
/
SELECT count(*) FROM fa_t WHERE id = 300;

-- without SAVE EXCEPTIONS the first error ends it
DECLARE
  TYPE nt IS TABLE OF number;
  ids nt := nt(301, 302, 301, 303);
  got nt := nt(0);
BEGIN
  FORALL i IN 1 .. 4 INSERT INTO fa_t VALUES (ids(i), 'x', i) RETURNING id BULK COLLECT INTO got;
EXCEPTION
  WHEN dup_val_on_index THEN
    RAISE NOTICE '%, completed %, got %', sqlerrm, sql%bulk_rowcount.count, got;
    -- does not go to the rows that FORALL had collected
    SELECT id BULK COLLECT INTO got FROM fa_t WHERE id > 99;
    RAISE NOTICE 'got %', got;
END;
/

-- RETURNING collects the rows of all iterations; also dynamic SQL
TRUNCATE fa_t;
DECLARE
  TYPE nt IS TABLE OF number;
  TYPE st IS TABLE OF varchar2(10);
  TYPE rt IS TABLE OF fa_t%ROWTYPE;
  ids nt := nt(1, 2, 3);
  out_ids nt;
  names st;
  recs rt;
BEGIN
  FORALL i IN 1 .. 3
    INSERT INTO fa_t VALUES (ids(i), 'n' || i, i) RETURNING id, name BULK COLLECT INTO out_ids, names;
  RAISE NOTICE '% %', out_ids, names;
  -- a target that the statement reads
  FORALL i IN INDICES OF ids
    UPDATE fa_t SET n = n + 1 WHERE id >= ids(i) RETURNING id BULK COLLECT INTO ids;
  RAISE NOTICE '% %', ids, sql%rowcount;
  FORALL i IN 1 .. 2
    EXECUTE IMMEDIATE 'INSERT INTO fa_t VALUES (:1, :2, 7)' USING i + 10, names(i);
  RAISE NOTICE '% %', sql%rowcount, sql%bulk_rowcount(2);
  FORALL i IN 1 .. 3 SAVE EXCEPTIONS
    EXECUTE IMMEDIATE 'UPDATE fa_t SET n = 6 / (:1 - id) WHERE id < 3 RETURNING id INTO :2'
      USING i + 1 RETURNING BULK COLLECT INTO out_ids;
EXCEPTION
  WHEN OTHERS THEN
    RAISE NOTICE '% % %', sqlcode, out_ids, sql%bulk_exceptions(1).error_index;
    FORALL i IN 1 .. 1 DELETE FROM fa_t RETURNING id, name, n BULK COLLECT INTO recs;
    RAISE NOTICE '%', recs.count;
END;
/

-- in a package, with collections of the package
CREATE PACKAGE fa_pkg AS
  TYPE nt IS TABLE OF number;
  ids nt := nt(1, 2, 3);
  PROCEDURE ins;
END;
/
CREATE PACKAGE BODY fa_pkg AS
  PROCEDURE ins IS
    FUNCTION inner_count RETURN number IS
    BEGIN
      RETURN sql%bulk_rowcount.count;
    END;
  BEGIN
    FORALL i IN INDICES OF ids SAVE EXCEPTIONS
      INSERT INTO fa_t VALUES (ids(i), 'pkg', i);
    RAISE NOTICE '% % %, inner %', sql%rowcount, sql%bulk_rowcount(3), sql%bulk_exceptions.count, inner_count();
  END;
BEGIN
  FORALL i IN 1 .. ids.count
    INSERT INTO fa_t VALUES (ids(i) + 10, 'init', i);
  RAISE NOTICE 'init % %', sql%rowcount, sql%bulk_rowcount(2);
END;
/
CALL fa_pkg.ins();
DECLARE
BEGIN
  FORALL i IN fa_pkg.ids.first .. fa_pkg.ids.last
    DELETE FROM fa_t WHERE id = fa_pkg.ids(i);
  RAISE NOTICE '%', sql%rowcount;
END;
/

-- errors
DECLARE TYPE nt IS TABLE OF number; x nt := nt(1); BEGIN
  FORALL i IN 1 .. 1 SELECT id BULK COLLECT INTO x FROM fa_t WHERE id = x(i);
END;
/
DECLARE n number; BEGIN
  FORALL i IN 1 .. 1 DELETE FROM fa_t RETURNING id INTO n;
END;
/
DECLARE n number; BEGIN
  FORALL i IN 1 .. 1 EXECUTE IMMEDIATE 'BEGIN :1 := 1; END;' USING OUT n;
END;
/
DECLARE n number; BEGIN
  FORALL i IN INDICES OF n DELETE FROM fa_t;
END;
/
DECLARE TYPE nt IS TABLE OF number; x nt := nt(1); BEGIN
  FORALL i IN VALUES OF x DELETE FROM fa_t;
END;
/
DECLARE TYPE st IS TABLE OF number INDEX BY varchar2(5); x st; BEGIN
  FORALL i IN INDICES OF x DELETE FROM fa_t;
END;
/
BEGIN
  FORALL i IN 1 .. 2 LOOP NULL; END LOOP;
END;
/
BEGIN
  FORALL i IN 1 .. 2 DELETE FROM fa_t WHERE id = i;
  RAISE NOTICE '%', i;
END;
/
BEGIN
  RAISE NOTICE '%', sql%bulk_rowcount(1);
END;
/
DECLARE CURSOR c IS SELECT 1 FROM dual; BEGIN
  RAISE NOTICE '%', c%bulk_rowcount(1);
END;
/

-- collection types of a package behind a synonym
CREATE SCHEMA fa_s;
CREATE PACKAGE fa_s.cp AS
  TYPE nt IS TABLE OF number;
  TYPE va IS VARRAY(2) OF number;
  TYPE ia IS TABLE OF varchar2(10) INDEX BY PLS_INTEGER;
  TYPE rec IS RECORD(a number, b varchar2(10));
  TYPE rt IS TABLE OF rec;
  g nt := nt(7, 8);
  FUNCTION f(x nt) RETURN nt;
END;
/
CREATE PACKAGE BODY fa_s.cp AS
  FUNCTION f(x nt) RETURN nt IS y nt := x; BEGIN y.extend; y(y.last) := 99; RETURN y; END;
END;
/
CREATE SYNONYM fa_syn FOR fa_s.cp;
DECLARE
  x fa_syn.nt := fa_syn.nt(1, 2);
  v fa_syn.va := fa_syn.va(1, 2);
  a fa_syn.ia;
  r fa_syn.rt;
  y fa_s.cp.nt;
BEGIN
  x := fa_syn.f(x);
  y := x;
  a(5) := 'five';
  RAISE NOTICE '% % % %', y, y.count, v.limit, a.first;
  SELECT id, 'x' BULK COLLECT INTO r FROM unnest(x) id;
  RAISE NOTICE '% %', r.count, r(3).a;
  RAISE NOTICE '% % %', fa_syn.g, fa_syn.g.count, fa_syn.g(2);
  fa_syn.g(1) := 70;
  fa_syn.g.extend;
  FORALL i IN INDICES OF fa_syn.g
    INSERT INTO fa_t VALUES (300 + i, 'syn', fa_syn.g(i)) RETURNING id BULK COLLECT INTO fa_syn.g;
  RAISE NOTICE '%', fa_s.cp.g;
END;
/
DECLARE x fa_syn.nosuch; BEGIN NULL; END;
/
-- a method of a function result, which is not count(array)
DECLARE x fa_syn.nt := fa_syn.nt(1, 2); BEGIN
  RAISE NOTICE '%', fa_syn.f(x).count;
END;
/
DROP SYNONYM fa_syn;
DROP PACKAGE fa_s.cp;
DROP SCHEMA fa_s;

-- the word is not reserved
DECLARE
  forall int := 1;
  indices int := 1;
BEGIN
  forall := forall + 1;
  FORALL save IN indices .. forall DELETE FROM fa_t WHERE id = save;
  RAISE NOTICE '%', forall;
END;
/

-- memory
CREATE TABLE fa_big(a int, b int CHECK (b % 100 <> 0));
DECLARE
  TYPE it IS TABLE OF PLS_INTEGER INDEX BY PLS_INTEGER;
  x it;
  m1 number;
  m2 number;
BEGIN
  FOR k IN 1 .. 20000 LOOP x(k) := k; END LOOP;
  FOR r IN 1 .. 3 LOOP
    BEGIN
      FORALL i IN 1 .. x.count SAVE EXCEPTIONS
        INSERT INTO fa_big VALUES (r, x(i));
    EXCEPTION WHEN OTHERS THEN NULL;
    END;
    IF r = 1 THEN SELECT sum(total_bytes) INTO m1 FROM pg_backend_memory_contexts WHERE name <> 'CacheMemoryContext'; END IF;
  END LOOP;
  SELECT sum(total_bytes) INTO m2 FROM pg_backend_memory_contexts WHERE name <> 'CacheMemoryContext';
  RAISE NOTICE 'errors %, memory %', sql%bulk_exceptions.count, m2 - m1 < 1000000;
END;
/
SELECT a, count(*) FROM fa_big GROUP BY a ORDER BY a;


-- the attributes of SQL in a package that is called more than once
CREATE PACKAGE fa_twice IS
  PROCEDURE p;
END;
/
CREATE PACKAGE BODY fa_twice IS
  PROCEDURE p IS
  BEGIN
    FORALL i IN 1 .. 3 SAVE EXCEPTIONS
      INSERT INTO fa_t VALUES (900 + i, 'p', i * 500);
  EXCEPTION WHEN OTHERS THEN
    RAISE NOTICE '% % % %', sqlcode, sql%bulk_rowcount(1),
      sql%bulk_exceptions.count, sql%bulk_exceptions(1).error_index;
    DELETE FROM fa_t WHERE id > 900;
  END;
END;
/
CALL fa_twice.p();
CALL fa_twice.p();
DROP PACKAGE fa_twice;

-- FORALL and BULK COLLECT in the body of a trigger
CREATE TABLE fa_trig(id int, n int, s varchar2(5));
CREATE TABLE fa_log(id int, v int CHECK (v < 100));
CREATE TRIGGER fa_trig_t BEFORE INSERT OR UPDATE ON fa_trig FOR EACH ROW
DECLARE
  TYPE nt IS TABLE OF int;
  TYPE at IS TABLE OF int INDEX BY varchar2(5);
  ids nt := nt(1, 2, 3);
  got nt;
  deleting at;			-- hides the predicate
BEGIN
  IF inserting THEN
    ids.delete(2);
    FORALL i IN INDICES OF ids
      INSERT INTO fa_log VALUES (:new.id, ids(i) + :new.n) RETURNING v BULK COLLECT INTO got;
    deleting('key') := got(2);
    :new.n := deleting('key') + deleting.count;
    :new.s := deleting.first;
  ELSIF updating('n') THEN
    BEGIN
      FORALL i IN 1 .. 3 SAVE EXCEPTIONS
        INSERT INTO fa_log VALUES (:old.id, :old.n * i);
    EXCEPTION WHEN OTHERS THEN
      RAISE NOTICE '% % % %', sqlcode, sql%bulk_exceptions(1).error_index, :old.n, :new.n;
    END;
    SELECT v BULK COLLECT INTO got FROM fa_log WHERE id = :old.id ORDER BY v;
    :new.n := got(got.last);
  END IF;
END;
/
INSERT INTO fa_trig VALUES (1, 10, NULL), (2, 40, NULL);
SELECT * FROM fa_trig ORDER BY id;
UPDATE fa_trig SET n = 0;
SELECT * FROM fa_trig ORDER BY id;
SELECT * FROM fa_log ORDER BY id, v;
DROP TABLE fa_trig, fa_log;

DROP PACKAGE fa_pkg;
DROP PROCEDURE fa_p;
DROP TABLE fa_t, fa_big;
