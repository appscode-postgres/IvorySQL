--
-- Pipelined table functions
--
SET client_min_messages = notice;
CREATE TYPE pl_num AS TABLE OF NUMBER;
/
CREATE TYPE pl_str AS VARRAY(100) OF VARCHAR2(5) NOT NULL;
/
CREATE TYPE pl_obj AS OBJECT(id NUMBER, name VARCHAR2(10));
/
CREATE TYPE pl_obj2 AS OBJECT(id NUMBER, name VARCHAR2(10));
/
CREATE TYPE pl_objs AS TABLE OF pl_obj;
/
CREATE TYPE pl_nested AS TABLE OF pl_num;
/
CREATE TABLE pl_tab(a NUMBER, b VARCHAR2(10));
INSERT INTO pl_tab SELECT i, 'row ' || i FROM generate_series(1, 5) i;

CREATE FUNCTION pl_f(n NUMBER) RETURN pl_num PIPELINED IS
BEGIN
  FOR i IN 1..n LOOP
    PIPE ROW(i * 1.5);
  END LOOP;
  RETURN;
END;
/
SELECT * FROM TABLE(pl_f(3));
SELECT column_value + 1 AS c FROM TABLE(pl_f(3)) ORDER BY COLUMN_VALUE DESC;
SELECT t.column_value FROM TABLE(pl_f(2)) t;
SELECT * FROM pl_f(2);
SELECT x.column_value FROM pl_f(2) x;
SELECT * FROM TABLE(CAST(pl_f(2) AS pl_num));
SELECT * FROM TABLE(pl_f(0));
SELECT * FROM TABLE(pl_f(n => 1));
-- the argument comes from another table
SELECT a, column_value FROM pl_tab, TABLE(pl_f(a)) WHERE a < 3 ORDER BY 1, 2;
SELECT a FROM pl_tab WHERE a IN (SELECT column_value FROM TABLE(pl_f(5))) ORDER BY 1;
INSERT INTO pl_tab(a) SELECT column_value FROM TABLE(pl_f(2));
DELETE FROM pl_tab WHERE b IS NULL;
-- in PL/iSQL
DECLARE
  c NUMBER; v pl_num;
BEGIN
  SELECT SUM(column_value) INTO c FROM TABLE(pl_f(4));
  RAISE NOTICE '%', c;
  SELECT column_value BULK COLLECT INTO v FROM TABLE(pl_f(4));
  RAISE NOTICE '% %', v.COUNT, v(4);
  FOR r IN (SELECT * FROM TABLE(pl_f(2))) LOOP
    RAISE NOTICE '%', r.column_value;
  END LOOP;
END;
/

-- objects, record variables, nested collections
CREATE FUNCTION pl_o(n NUMBER) RETURN pl_objs PIPELINED IS
  o pl_obj := pl_obj(0, NULL);
BEGIN
  PIPE ROW(NULL);
  FOR i IN 1..n LOOP
    o.id := i; o.name := 'x' || i;
    PIPE ROW(o);
    PIPE ROW(pl_obj(i + 100, 'y'));
  END LOOP;
END;
/
SELECT * FROM TABLE(pl_o(2));
SELECT t.name FROM TABLE(pl_o(2)) t WHERE t.id > 100;
CREATE FUNCTION pl_n RETURN pl_nested PIPELINED IS
BEGIN
  PIPE ROW(pl_num(1, 2)); PIPE ROW(pl_num()); PIPE ROW(NULL);
END;
/
SELECT n.column_value, CARDINALITY(n.column_value) AS c FROM TABLE(pl_n()) n;
SELECT b.column_value FROM TABLE(pl_n()) a, TABLE(a.column_value) b;

-- length and NOT NULL of the elements
CREATE FUNCTION pl_s(s VARCHAR2) RETURN pl_str PIPELINED IS
BEGIN PIPE ROW('abc'); PIPE ROW(s); END;
/
SELECT * FROM TABLE(pl_s('12345'));
SELECT * FROM TABLE(pl_s('123456'));
SELECT * FROM TABLE(pl_s(NULL));

-- errors
CREATE FUNCTION pl_e1 RETURN NUMBER PIPELINED IS BEGIN RETURN; END;
/
CREATE FUNCTION pl_e2 RETURN pl_num PIPELINED IS BEGIN RETURN pl_num(1); END;
/
CREATE FUNCTION pl_e3 RETURN pl_num IS BEGIN PIPE ROW(1); RETURN NULL; END;
/
CREATE PROCEDURE pl_e4 IS BEGIN PIPE ROW(1); END;
/
CREATE FUNCTION pl_e5(a OUT NUMBER) RETURN pl_num PIPELINED IS BEGIN PIPE ROW(1); END;
/
CREATE FUNCTION pl_e6 RETURN pl_num PIPELINED USING pl_obj IS BEGIN RETURN; END;
/
CREATE FUNCTION pl_e7 RETURN pl_num PIPELINED IS
  FUNCTION g RETURN pl_num PIPELINED IS BEGIN PIPE ROW(1); END;
BEGIN PIPE ROW(1); END;
/
CREATE FUNCTION pl_e8 RETURN pl_objs PIPELINED IS BEGIN PIPE ROW(pl_obj2(1, 'a')); END;
/
SELECT * FROM TABLE(pl_e8());
CREATE FUNCTION pl_e9 RETURN pl_num PIPELINED IS BEGIN PIPE ROW(1), 2; END;
/
CREATE FUNCTION pl_e10 RETURN pl_num PIPELINED IS BEGIN PIPE ROW(); END;
/
CREATE FUNCTION pl_e11 RETURN pl_num PIPELINED IS BEGIN PIPE ROW('x'); END;
/
SELECT * FROM TABLE(pl_e11());
SELECT pl_f(2) FROM dual;
SELECT * FROM TABLE(CAST(pl_f(2) AS pl_nested));
SELECT * FROM pl_tab WHERE pl_f(1) IS NOT NULL;
DECLARE v pl_num; BEGIN v := pl_f(2); END;
/
DROP FUNCTION pl_e2, pl_e3, pl_e7, pl_e8, pl_e9, pl_e10, pl_e11;
DROP PROCEDURE pl_e4;
-- PIPE and ROW are ordinary names
DECLARE
  PROCEDURE pipe(a NUMBER) IS BEGIN RAISE NOTICE 'pipe %', a; END;
  PROCEDURE "row" IS BEGIN RAISE NOTICE 'row'; END;
BEGIN pipe(1); "row"; END;
/
DECLARE pipe NUMBER := 1; BEGIN pipe := pipe + 1; RAISE NOTICE '%', pipe; END;
/

-- packages
CREATE PACKAGE pl_pkg IS
  TYPE rec IS RECORD(id NUMBER, name VARCHAR2(10));
  TYPE recs IS TABLE OF rec;
  TYPE nums IS TABLE OF NUMBER(5,1);
  TYPE strs IS VARRAY(10) OF VARCHAR2(5);
  TYPE rows_t IS TABLE OF pl_tab%ROWTYPE;
  TYPE names IS TABLE OF pl_tab.b%TYPE;
  TYPE assoc IS TABLE OF NUMBER INDEX BY VARCHAR2(5);
  calls NUMBER := 0;
  FUNCTION r(n NUMBER) RETURN recs PIPELINED;
  FUNCTION f(s VARCHAR2) RETURN strs PIPELINED;
  FUNCTION g(c SYS_REFCURSOR) RETURN rows_t PIPELINED;
  FUNCTION f(n DATE) RETURN nums PIPELINED;
  FUNCTION h RETURN nums PIPELINED;
  FUNCTION o(n NUMBER) RETURN pl_objs PIPELINED;
  FUNCTION twice(n NUMBER DEFAULT 2) RETURN NUMBER;
END;
/
CREATE PACKAGE BODY pl_pkg IS
  FUNCTION r(n NUMBER) RETURN recs PIPELINED IS
    r rec;
  BEGIN
    calls := calls + 1;
    FOR i IN 1..n LOOP
      r.id := i; r.name := 'n' || i;
      PIPE ROW(r);
    END LOOP;
  END;
  FUNCTION f(s VARCHAR2) RETURN strs PIPELINED IS
  BEGIN PIPE ROW(s); PIPE ROW(s || s); RETURN; END;
  FUNCTION g(c SYS_REFCURSOR) RETURN rows_t PIPELINED IS
    r pl_tab%ROWTYPE;
  BEGIN
    LOOP
      FETCH c INTO r;
      EXIT WHEN c%NOTFOUND;
      r.b := UPPER(r.b);
      PIPE ROW(r);
    END LOOP;
    CLOSE c;
  END;
  FUNCTION f(n DATE) RETURN nums PIPELINED IS BEGIN PIPE ROW(EXTRACT(YEAR FROM n)); END;
  FUNCTION h RETURN nums PIPELINED IS BEGIN PIPE ROW(1.26); PIPE ROW(NULL); END;
  FUNCTION o(n NUMBER) RETURN pl_objs PIPELINED IS
  BEGIN
    FOR r IN (SELECT * FROM TABLE(pl_o(n))) LOOP
      PIPE ROW(pl_obj(r.id, r.name));
    END LOOP;
  END;
  FUNCTION twice(n NUMBER) RETURN NUMBER IS
    total NUMBER;
  BEGIN
    SELECT SUM(id) * 2 INTO total FROM TABLE(pl_pkg.r(n));
    RETURN total;
  END;
END;
/
SELECT * FROM TABLE(pl_pkg.r(2));
SELECT name, t.id + 1 AS i FROM TABLE(pl_pkg.r(n => 2)) t ORDER BY id DESC;
SELECT * FROM pl_pkg.r(1);
SELECT * FROM TABLE(pl_pkg.f('ab'));
SELECT * FROM TABLE(pl_pkg.f('abc'));
SELECT * FROM TABLE(pl_pkg.f(DATE '2020-02-03'));
SELECT * FROM TABLE(pl_pkg.h());
SELECT * FROM TABLE(pl_pkg.h);
SELECT * FROM TABLE(pl_pkg.o(1));
SELECT pl_pkg.twice(3) AS t, pl_pkg.twice AS d FROM dual;
SELECT a, t.name FROM pl_tab, TABLE(pl_pkg.r(a)) t WHERE a = 2;
DECLARE
  c SYS_REFCURSOR;
  r pl_pkg.rec;
  rs pl_pkg.recs;
BEGIN
  OPEN c FOR SELECT * FROM pl_tab WHERE a < 3;
  FOR x IN (SELECT * FROM TABLE(pl_pkg.g(c))) LOOP
    RAISE NOTICE '% %', x.a, x.b;
  END LOOP;
  SELECT * INTO r FROM TABLE(pl_pkg.r(1));
  RAISE NOTICE '%', r;
  SELECT * BULK COLLECT INTO rs FROM TABLE(pl_pkg.r(3));
  RAISE NOTICE '% %', rs.COUNT, rs(3).name;
END;
/
SELECT pl_pkg.r(2) FROM dual;
-- views
CREATE VIEW pl_v AS SELECT t.id, t.name FROM TABLE(pl_pkg.r(2)) t;
CREATE VIEW pl_v2 AS SELECT * FROM TABLE(pl_f(2));
SELECT * FROM pl_v;
SELECT * FROM pl_v2;
SELECT pg_get_viewdef('pl_v'::regclass) AS v, pg_get_viewdef('pl_v2'::regclass) AS v2 FROM dual;
DROP VIEW pl_v, pl_v2;
-- a standalone function with a type of a package
CREATE FUNCTION pl_p(n NUMBER) RETURN pl_pkg.recs PIPELINED IS
  r pl_pkg.rec;
BEGIN
  FOR i IN 1..n LOOP
    r.id := i; r.name := 'p' || i;
    PIPE ROW(r);
  END LOOP;
END;
/
SELECT * FROM TABLE(pl_p(2));
CREATE FUNCTION pl_p2 RETURN pl_pkg.names PIPELINED IS BEGIN PIPE ROW('a'); END;
/
SELECT * FROM TABLE(pl_p2);
CREATE FUNCTION pl_e12 RETURN pl_pkg.assoc PIPELINED IS BEGIN PIPE ROW(1); END;
/
SELECT proname, proretset, pg_get_function_result(oid) AS result FROM pg_proc
  WHERE proname IN ('pl_f', 'pl_p', 'pl_p2', 'pl_e12') ORDER BY 1;
SELECT pg_get_functiondef('pl_p2'::regproc) AS def FROM dual;
-- constraints of the elements and their fields
CREATE PACKAGE pl_con IS
  SUBTYPE small IS PLS_INTEGER RANGE 1 .. 5;
  TYPE smalls IS TABLE OF small;
  TYPE some IS TABLE OF VARCHAR2(3) NOT NULL;
  TYPE rec IS RECORD(id small, name VARCHAR2(3) NOT NULL := 'x');
  TYPE recs IS TABLE OF rec;
  TYPE loose IS RECORD(id NUMBER, name VARCHAR2(10));
  FUNCTION s(n NUMBER) RETURN smalls PIPELINED;
  FUNCTION v(t VARCHAR2) RETURN some PIPELINED;
  FUNCTION r(n NUMBER, t VARCHAR2) RETURN recs PIPELINED;
  FUNCTION d RETURN recs PIPELINED;
END;
/
CREATE PACKAGE BODY pl_con IS
  FUNCTION s(n NUMBER) RETURN smalls PIPELINED IS
  BEGIN PIPE ROW(NULL); PIPE ROW(n); END;
  FUNCTION v(t VARCHAR2) RETURN some PIPELINED IS BEGIN PIPE ROW(t); END;
  FUNCTION r(n NUMBER, t VARCHAR2) RETURN recs PIPELINED IS l loose;
  BEGIN l.id := n; l.name := t; PIPE ROW(l); END;
  FUNCTION d RETURN recs PIPELINED IS l rec; BEGIN PIPE ROW(l); PIPE ROW(NULL); END;
END;
/
SELECT * FROM TABLE(pl_con.s(5));
SELECT * FROM TABLE(pl_con.s(6));
SELECT * FROM TABLE(pl_con.v('abc'));
SELECT * FROM TABLE(pl_con.v(NULL));
SELECT * FROM TABLE(pl_con.r(1.2, 'abc'));
SELECT * FROM TABLE(pl_con.r(0, 'abc'));
SELECT * FROM TABLE(pl_con.r(1, 'abcd'));
SELECT * FROM TABLE(pl_con.r(1, NULL));
SELECT * FROM TABLE(pl_con.d) WHERE ROWNUM = 1;
SELECT * FROM TABLE(pl_con.d);
CREATE FUNCTION pl_con_f(n NUMBER) RETURN pl_con.smalls PIPELINED IS
BEGIN PIPE ROW(n); EXCEPTION WHEN VALUE_ERROR THEN PIPE ROW(1); END;
/
SELECT * FROM TABLE(pl_con_f(3));
SELECT * FROM TABLE(pl_con_f(7));
DROP FUNCTION pl_con_f;
DROP PACKAGE pl_con;
-- PIPELINED has to be in the declaration and in the definition
CREATE PACKAGE pl_bad IS FUNCTION f RETURN pl_num; END;
/
CREATE PACKAGE BODY pl_bad IS
  FUNCTION f RETURN pl_num PIPELINED IS BEGIN PIPE ROW(1); END;
END;
/
CREATE OR REPLACE PACKAGE pl_bad IS FUNCTION f RETURN pl_num PIPELINED; END;
/
CREATE PACKAGE BODY pl_bad IS
  FUNCTION f RETURN pl_num IS BEGIN RETURN pl_num(1); END;
END;
/
CREATE OR REPLACE PACKAGE pl_bad IS FUNCTION f RETURN NUMBER PIPELINED; END;
/
CREATE OR REPLACE PACKAGE pl_bad IS
  TYPE assoc IS TABLE OF NUMBER INDEX BY VARCHAR2(5);
  FUNCTION f RETURN assoc PIPELINED;
END;
/
DROP PACKAGE pl_bad;
-- a change of the package is noticed
CREATE OR REPLACE PACKAGE pl_pkg IS
  TYPE rec IS RECORD(id NUMBER, name VARCHAR2(10), extra NUMBER);
  TYPE recs IS TABLE OF rec;
  TYPE names IS TABLE OF pl_tab.b%TYPE;
END;
/
SELECT * FROM TABLE(pl_p(1));

--
-- The function ends when no more rows are needed
--
CREATE ROLE regress_pl_owner;
GRANT CREATE, USAGE ON SCHEMA public TO regress_pl_owner;
CREATE TABLE pl_log(msg VARCHAR2(100));
GRANT ALL ON pl_log TO PUBLIC;
GRANT USAGE ON TYPE pl_num TO PUBLIC;
SET ROLE regress_pl_owner;
CREATE FUNCTION pl_inf RETURN pl_num PIPELINED IS
  i NUMBER := 0;
BEGIN
  RAISE NOTICE 'start as %', CURRENT_USER;
  LOOP
    i := i + 1;
    PIPE ROW(i);
    RAISE NOTICE 'after %', i;
  END LOOP;
END;
/
RESET ROLE;
SELECT * FROM TABLE(pl_inf()) WHERE ROWNUM <= 2;
SELECT CURRENT_USER = SESSION_USER AS restored FROM dual;
SELECT * FROM TABLE(pl_inf()) LIMIT 1;
SELECT * FROM TABLE(pl_inf()) OFFSET 1 FETCH FIRST 2 ROWS ONLY;
SELECT ROWNUM, column_value * 2 AS c FROM TABLE(pl_inf()) WHERE ROWNUM < 3;
SELECT * FROM (SELECT * FROM TABLE(pl_inf())) WHERE ROWNUM = 1;
-- more rows needed in a rescan
SELECT n, (SELECT SUM(x) FROM (SELECT column_value AS x FROM TABLE(pl_f(10)) LIMIT n) s) AS s
  FROM generate_series(1, 4) n;
-- handlers
CREATE FUNCTION pl_h(how VARCHAR2) RETURN pl_num PIPELINED IS
  CURSOR c IS SELECT a FROM pl_tab ORDER BY a;
BEGIN
  INSERT INTO pl_log VALUES ('started ' || how);
  BEGIN
    FOR r IN c LOOP
      PIPE ROW(r.a);
    END LOOP;
    RAISE NOTICE 'all rows';
  EXCEPTION
    WHEN NO_DATA_NEEDED THEN
      RAISE NOTICE 'clean up: % %, open %', SQLCODE, SQLERRM, c%ISOPEN;
      INSERT INTO pl_log VALUES ('cleaned up ' || how);
      IF how = 'raise' THEN RAISE; END IF;
      IF how = 'name' THEN RAISE NO_DATA_NEEDED; END IF;
      IF how = 'more' THEN PIPE ROW(100); END IF;
      IF how = 'error' THEN RAISE_APPLICATION_ERROR(-20001, 'failed'); END IF;
  END;
  RAISE NOTICE 'after the block';
EXCEPTION
  WHEN OTHERS THEN
    RAISE NOTICE 'others: %', SQLCODE;
    RAISE;
END;
/
SELECT * FROM TABLE(pl_h('goon')) WHERE ROWNUM <= 2;
SELECT * FROM TABLE(pl_h('raise')) WHERE ROWNUM <= 2;
SELECT * FROM TABLE(pl_h('name')) WHERE ROWNUM <= 2;
SELECT * FROM TABLE(pl_h('more')) WHERE ROWNUM <= 2;
SELECT * FROM TABLE(pl_h('error')) WHERE ROWNUM <= 2;
SELECT * FROM TABLE(pl_h('none'));
SELECT * FROM pl_log;
-- an error without a limit is an ordinary one
CREATE FUNCTION pl_r RETURN pl_num PIPELINED IS
BEGIN PIPE ROW(1); RAISE NO_DATA_NEEDED; END;
/
SELECT * FROM TABLE(pl_r());
SELECT * FROM TABLE(pl_r()) WHERE ROWNUM = 1;
-- rows piped before a handled error are kept
CREATE FUNCTION pl_k RETURN pl_num PIPELINED IS
BEGIN
  BEGIN PIPE ROW(1); PIPE ROW(1 / 0);
  EXCEPTION WHEN ZERO_DIVIDE THEN PIPE ROW(-1); END;
  PIPE ROW(2);
END;
/
SELECT * FROM TABLE(pl_k());

-- exceptions and cursors of a package, also with the name of the schema
CREATE PACKAGE pl_dots IS
  exc EXCEPTION;
  PRAGMA EXCEPTION_INIT(exc, -20005);
  CURSOR cur(n NUMBER) IS SELECT a, b FROM pl_tab WHERE a < n ORDER BY a;
  PROCEDURE p;
END;
/
CREATE PACKAGE BODY pl_dots IS
  PROCEDURE p IS BEGIN RAISE exc; END;
END;
/
GRANT EXECUTE ON PACKAGE pl_dots TO regress_pl_owner;
GRANT SELECT ON pl_tab TO regress_pl_owner;
CREATE PROCEDURE pl_use AUTHID CURRENT_USER IS
  r pl_dots.cur%ROWTYPE;
BEGIN
  BEGIN pl_dots.p; EXCEPTION WHEN pl_dots.exc THEN RAISE NOTICE 'caught %', SQLCODE; END;
  BEGIN RAISE pl_dots.exc; EXCEPTION WHEN public.pl_dots.exc THEN RAISE NOTICE 'caught %', SQLCODE; END;
  BEGIN RAISE public.pl_dots.exc; EXCEPTION WHEN OTHERS THEN RAISE NOTICE 'caught %', SQLCODE; END;
  FOR x IN pl_dots.cur(3) LOOP RAISE NOTICE '%', x.b; END LOOP;
  FOR x IN public.pl_dots.cur(2) LOOP RAISE NOTICE '%', x.b; END LOOP;
  OPEN pl_dots.cur(5);
  FETCH pl_dots.cur INTO r;
  RAISE NOTICE '% %', r.a, pl_dots.cur%ROWCOUNT;
  CLOSE pl_dots.cur;
  RAISE NOTICE '%', public.pl_dots.cur%ISOPEN;
END;
/
CALL pl_use();
SET ROLE regress_pl_owner;
CALL pl_use();
RESET ROLE;

DROP PROCEDURE pl_use;
DROP PACKAGE pl_dots;
DROP FUNCTION pl_f, pl_o, pl_n, pl_s, pl_p, pl_p2, pl_inf, pl_h, pl_r, pl_k;
DROP FUNCTION pl_e12;
DROP PACKAGE pl_pkg;
DROP TYPE pl_nested, pl_objs, pl_obj, pl_obj2, pl_str, pl_num;
DROP TABLE pl_tab, pl_log;
REVOKE ALL ON SCHEMA public FROM regress_pl_owner;
DROP ROLE regress_pl_owner;
