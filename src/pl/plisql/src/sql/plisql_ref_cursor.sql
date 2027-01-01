--
-- TYPE ... IS REF CURSOR, and OPEN ... FOR a string
--
CREATE TABLE cv_emp (id int, name varchar2(10), sal number);
INSERT INTO cv_emp VALUES (1, 'ann', 10), (2, 'bob', 20), (3, 'cid', 30);
CREATE PROCEDURE cv_show(c IN SYS_REFCURSOR) IS
  r cv_emp%ROWTYPE;
BEGIN
  LOOP
    FETCH c INTO r;
    EXIT WHEN c%NOTFOUND;
    RAISE NOTICE '%', r;
  END LOOP;
  CLOSE c;
END;
/
-- types in a block, with and without RETURN
DECLARE
  TYPE weak IS REF CURSOR;
  TYPE strong IS REF CURSOR RETURN cv_emp%ROWTYPE;
  TYPE rec IS RECORD (id int, name varchar2(10));
  TYPE strong_rec IS REF CURSOR RETURN rec;
  a weak;
  b strong;
  c strong_rec;
  d c%TYPE;
  r rec;
  n int;
  v varchar2(10);
  FUNCTION f(p weak) RETURN weak IS BEGIN RETURN p; END;
  PROCEDURE g(p IN OUT strong, q OUT strong_rec) IS
  BEGIN
    IF p IS NULL THEN OPEN p FOR SELECT * FROM cv_emp WHERE id = 2; END IF;
    OPEN q FOR SELECT id, name FROM cv_emp WHERE id = 3;
  END;
  PROCEDURE own IS
    TYPE weak IS REF CURSOR RETURN rec;
    x weak;
  BEGIN
    OPEN x FOR SELECT 7, 'seven' FROM dual;
    FETCH x INTO r;
    CLOSE x;
  END;
BEGIN
  OPEN a FOR SELECT * FROM cv_emp WHERE id = 1;
  cv_show(f(a));
  g(b, c);
  cv_show(b);
  FETCH c INTO r;
  RAISE NOTICE '% % %', r.id, r.name, c%ROWCOUNT;
  CLOSE c;
  OPEN d FOR WITH q AS (SELECT 4 x, 'd'::varchar2(5) y) SELECT x, y FROM q;
  FETCH d INTO n, v;
  RAISE NOTICE '% %', n, v;
  CLOSE d;
  own;
  RAISE NOTICE '%', r;
END;
/
-- The rows must match the RETURN clause, both for OPEN ...
DECLARE
  TYPE t IS REF CURSOR RETURN cv_emp%ROWTYPE;
  c t;
BEGIN
  OPEN c FOR SELECT id, name FROM cv_emp;
END;
/
DECLARE
  TYPE t IS REF CURSOR RETURN cv_emp%ROWTYPE;
  c t;
BEGIN
  OPEN c FOR SELECT e.*, 1 FROM cv_emp e;
END;
/
DECLARE
  TYPE t IS REF CURSOR RETURN cv_emp%ROWTYPE;
  c t;
BEGIN
  OPEN c FOR SELECT now(), name, sal FROM cv_emp;
END;
/
-- ... and for FETCH, if the cursor was opened in another way
DECLARE
  TYPE rec IS RECORD (id int, name varchar2(10));
  TYPE t IS REF CURSOR RETURN rec;
  w SYS_REFCURSOR;
  c t;
  r rec;
  n int;
BEGIN
  OPEN w FOR SELECT id, name FROM cv_emp ORDER BY id;
  c := w;
  FETCH c INTO r;
  RAISE NOTICE '%', r;
  CLOSE w;
  OPEN w FOR SELECT id FROM cv_emp;
  c := w;
  BEGIN
    FETCH c INTO r;
  EXCEPTION WHEN datatype_mismatch THEN
    RAISE NOTICE 'caught: %', sqlerrm;
  END;
  FETCH w INTO n;
  RAISE NOTICE '%', n;
  CLOSE w;
END;
/
-- what a RETURN clause can't be used for
DECLARE TYPE t IS REF CURSOR RETURN int; BEGIN NULL; END;
/
DECLARE TYPE t IS REF CURSOR RETURN record; BEGIN NULL; END;
/
DECLARE
  TYPE t IS REF CURSOR RETURN cv_emp%ROWTYPE;
  c t;
BEGIN
  OPEN c FOR 'SELECT * FROM cv_emp';
END;
/
DECLARE
  TYPE t IS REF CURSOR RETURN cv_emp%ROWTYPE;
  c t;
BEGIN
  OPEN c FOR EXECUTE 'SELECT * FROM cv_emp';
END;
/
DECLARE TYPE t IS REFERENCE CURSOR; BEGIN NULL; END;
/
DECLARE TYPE t IS REF CURSOR; BEGIN RAISE NOTICE '%', t; END;
/
-- packages
CREATE PACKAGE cv_pk IS
  TYPE weak IS REF CURSOR;
  TYPE rec IS RECORD (id int, name varchar2(10));
  TYPE strong IS REF CURSOR RETURN cv_emp%ROWTYPE;
  TYPE strong_rec IS REF CURSOR RETURN rec;
  FUNCTION f(p int) RETURN weak;
  PROCEDURE p(c IN OUT strong);
  PROCEDURE q(c OUT strong_rec);
  PROCEDURE bad(c OUT strong);
END;
/
CREATE PACKAGE BODY cv_pk IS
  TYPE priv IS REF CURSOR RETURN rec;
  FUNCTION f(p int) RETURN weak IS c weak;
  BEGIN OPEN c FOR 'SELECT * FROM cv_emp WHERE id >= :x ORDER BY id' USING p; RETURN c; END;
  PROCEDURE p(c IN OUT strong) IS
  BEGIN OPEN c FOR SELECT * FROM cv_emp WHERE id = 1; END;
  PROCEDURE q(c OUT strong_rec) IS x priv;
  BEGIN OPEN x FOR SELECT 5, 'five' FROM dual; c := x; END;
  PROCEDURE bad(c OUT strong) IS
  BEGIN OPEN c FOR SELECT id FROM cv_emp; END;
END;
/
CREATE FUNCTION cv_result(p cv_pk.weak) RETURN cv_pk.weak IS
  c cv_pk.weak := p;
BEGIN RETURN c; END;
/
CREATE PROCEDURE cv_param(c IN OUT cv_pk.strong_rec) IS
BEGIN OPEN c FOR SELECT name, id FROM cv_emp WHERE id = 1; END;
/
CREATE PROCEDURE cv_param_bad(c IN OUT cv_pk.strong_rec) IS
BEGIN OPEN c FOR SELECT id FROM cv_emp; END;
/
SELECT proname, pg_get_function_arguments(oid) AS args, pg_get_function_result(oid) AS result
  FROM pg_proc WHERE proname IN ('cv_result', 'cv_param') ORDER BY proname;
DECLARE
  a cv_pk.weak;
  b cv_pk.strong;
  c public.cv_pk.strong_rec;
  r cv_pk.rec;
BEGIN
  a := cv_pk.f(2);
  cv_show(cv_result(a));
  cv_pk.p(b);
  cv_show(b);
  cv_pk.q(c);
  FETCH c INTO r;
  RAISE NOTICE '%', r;
  CLOSE c;
  cv_pk.bad(b);
END;
/
DECLARE c cv_pk.strong_rec; BEGIN cv_param_bad(c); END;
/
DECLARE c cv_pk.priv; BEGIN NULL; END;
/
-- a changed table
CREATE FUNCTION cv_changed RETURN int IS
  TYPE t IS REF CURSOR RETURN cv_emp%ROWTYPE;
  c t;
BEGIN
  OPEN c FOR SELECT 1, 'x', 2 FROM dual;
  CLOSE c;
  RETURN 1;
END;
/
SELECT cv_changed() FROM dual;
ALTER TABLE cv_emp ADD note varchar2(5);
SELECT cv_changed() FROM dual;
ALTER TABLE cv_emp DROP COLUMN note;
SELECT cv_changed() FROM dual;
--
-- OPEN ... FOR a string: a literal, a variable, an expression
--
CREATE FUNCTION cv_text(cond varchar2) RETURN varchar2 IS
BEGIN RETURN 'SELECT * FROM cv_emp WHERE ' || cond || ' ORDER BY id'; END;
/
DECLARE
  TYPE rec IS RECORD (q varchar2(100));
  c SYS_REFCURSOR;
  q varchar2(100) := 'SELECT * FROM cv_emp WHERE id = ';
  "select" varchar2(100) := 'SELECT 1, ''quoted'', 1 FROM dual';
  show varchar2(100) := 'SELECT 2, ''show'', 2 FROM dual';
  r rec;
  evil varchar2(100) := '0 OR 1 = 1';
  n varchar2(20) := 'x'' OR ''a'' = ''a';
  i int := 3;
BEGIN
  OPEN c FOR 'SELECT * FROM cv_emp WHERE id = 1';
  cv_show(c);
  OPEN c FOR q || 2;
  cv_show(c);
  OPEN c FOR (q || '3');
  cv_show(c);
  OPEN c FOR ((q) || (i - 1));
  cv_show(c);
  OPEN c FOR cv_text('id > 1');
  cv_show(c);
  OPEN c FOR public.cv_text('id > 2');
  cv_show(c);
  r.q := 'SELECT 3, ''field'', 3 FROM dual';
  OPEN c FOR r.q;
  cv_show(c);
  OPEN c FOR "select";
  cv_show(c);
  OPEN c FOR show;
  cv_show(c);
  OPEN c FOR CASE WHEN i = 3 THEN show ELSE q END;
  cv_show(c);
  OPEN c FOR EXECUTE q || 1;
  cv_show(c);
  -- The values are bound.
  OPEN c FOR cv_text('id = :1 OR name = :2') USING i, 'bob';
  cv_show(c);
  OPEN c FOR cv_text('id = :x AND sal = :y') USING IN i, i * 10;
  cv_show(c);
  OPEN c FOR cv_text('name = :n') USING n;
  cv_show(c);
  OPEN c FOR cv_text('id = :n') USING 2;
  i := 1;
  cv_show(c);
  BEGIN
    OPEN c FOR cv_text('id = :n') USING evil;
    cv_show(c);
  EXCEPTION WHEN OTHERS THEN
    RAISE NOTICE '%', sqlerrm;
  END;
  OPEN c FOR cv_text('sal = :s OR :s IS NULL') USING NULL::number;
  cv_show(c);
END;
/
-- the static forms are still that
DECLARE
  c SYS_REFCURSOR;
  i int := 2;
BEGIN
  OPEN c FOR SELECT a.* FROM cv_emp a JOIN cv_emp b USING (id) WHERE id = i;
  cv_show(c);
  OPEN c FOR (SELECT * FROM cv_emp WHERE id = 1) UNION ALL (SELECT * FROM cv_emp WHERE id = i);
  cv_show(c);
  OPEN c FOR /* a comment ( */ ((SELECT * FROM cv_emp WHERE id = 3));
  cv_show(c);
  OPEN c FOR WITH w AS (SELECT * FROM cv_emp) SELECT * FROM w WHERE id = i;
  cv_show(c);
  OPEN c FOR VALUES (8, 'values', 8);
  cv_show(c);
  OPEN c FOR TABLE cv_emp;
  CLOSE c;
  OPEN c SCROLL FOR SELECT * FROM cv_emp ORDER BY id;
  MOVE LAST FROM c;
  cv_show(c);
  OPEN c FOR EXPLAIN (COSTS OFF) SELECT 1;
  CLOSE c;
  OPEN c FOR UPDATE cv_emp SET sal = sal WHERE id = 1 RETURNING id, name, sal;
  cv_show(c);
END;
/
-- errors
DECLARE c SYS_REFCURSOR; BEGIN OPEN c FOR 'UPDATE cv_emp SET id = id'; END;
/
DECLARE c SYS_REFCURSOR; BEGIN OPEN c FOR 'SELECT 1 FROM dual WHERE 1 = :x'; END;
/
DECLARE c SYS_REFCURSOR; q varchar2(10); BEGIN OPEN c FOR q; END;
/
DECLARE c SYS_REFCURSOR; x int; BEGIN OPEN c FOR 'SELECT 1 FROM dual' USING OUT x; END;
/
DECLARE c SYS_REFCURSOR; BEGIN OPEN c FOR SELCT 1 FROM dual; END;
/
DECLARE c SYS_REFCURSOR; BEGIN OPEN c FOR; END;
/
-- The query has the rights and the names of the package.
CREATE USER regress_cv_joe;
CREATE SCHEMA cv_app;
GRANT USAGE ON SCHEMA cv_app TO regress_cv_joe;
SET search_path = cv_app;
CREATE TABLE cv_secret (t varchar2(20));
INSERT INTO cv_secret VALUES ('secret');
CREATE PACKAGE def IS
  TYPE t IS REF CURSOR;
  FUNCTION f(q varchar2) RETURN t;
END;
/
CREATE PACKAGE BODY def IS
  FUNCTION f(q varchar2) RETURN t IS c t;
  BEGIN OPEN c FOR 'SELECT t FROM cv_secret WHERE t = :1' USING q; RETURN c; END;
END;
/
CREATE PACKAGE inv AUTHID CURRENT_USER IS
  TYPE t IS REF CURSOR;
  FUNCTION f RETURN t;
END;
/
CREATE PACKAGE BODY inv IS
  FUNCTION f RETURN t IS c t;
  BEGIN OPEN c FOR 'SELECT t FROM cv_app.cv_secret'; RETURN c; END;
END;
/
GRANT EXECUTE ON PACKAGE def TO regress_cv_joe;
GRANT EXECUTE ON PACKAGE inv TO regress_cv_joe;
RESET search_path;
SET SESSION AUTHORIZATION regress_cv_joe;
DECLARE c cv_app.def.t; v varchar2(20);
BEGIN c := cv_app.def.f('secret'); FETCH c INTO v; RAISE NOTICE '%', v; CLOSE c; END;
/
DECLARE c cv_app.inv.t; BEGIN c := cv_app.inv.f; END;
/
RESET SESSION AUTHORIZATION;
SET client_min_messages = warning;
DROP SCHEMA cv_app CASCADE;
RESET client_min_messages;
DROP USER regress_cv_joe;
DROP FUNCTION cv_changed;
DROP FUNCTION cv_text;
DROP FUNCTION cv_result;
DROP PROCEDURE cv_param;
DROP PROCEDURE cv_param_bad;
DROP PACKAGE cv_pk;
DROP PROCEDURE cv_show;
DROP TABLE cv_emp;
