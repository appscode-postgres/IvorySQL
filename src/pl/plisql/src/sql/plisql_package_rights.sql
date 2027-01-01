--
-- The rights that the routines of packages and object types have: those of
-- the owner, or those of the caller with AUTHID CURRENT_USER.
--
SET client_min_messages = warning;
DROP USER IF EXISTS regress_pr_app;
DROP USER IF EXISTS regress_pr_joe;
DROP USER IF EXISTS regress_pr_eve;
RESET client_min_messages;
CREATE USER regress_pr_app;
CREATE USER regress_pr_joe;
CREATE USER regress_pr_eve;
CREATE SCHEMA pr_app AUTHORIZATION regress_pr_app;
CREATE SCHEMA pr_joe AUTHORIZATION regress_pr_joe;
GRANT USAGE ON SCHEMA pr_app TO regress_pr_joe, regress_pr_eve;
GRANT USAGE ON SCHEMA pr_joe TO regress_pr_app;
SET SESSION AUTHORIZATION regress_pr_app;
SET search_path = pr_app;
CREATE TABLE rates (id int, r number);
INSERT INTO rates SELECT i, i * 10 FROM generate_series(1, 5) i;
CREATE TABLE log (id int GENERATED ALWAYS AS IDENTITY, t varchar2(100));
CREATE FUNCTION secret RETURN number IS BEGIN RETURN 42; END;
/
REVOKE EXECUTE ON FUNCTION secret() FROM PUBLIC;
-- a package with the rights of the invoker
CREATE PACKAGE inv AUTHID CURRENT_USER IS
  FUNCTION f RETURN number;
  FUNCTION who RETURN varchar2;
  FUNCTION call_secret RETURN number;
  FUNCTION call_pk RETURN varchar2;
END;
/
-- and one with those of the definer
CREATE PACKAGE pk IS
  CURSOR cur(p int) IS SELECT r FROM rates WHERE id > p ORDER BY id;
  FUNCTION f RETURN number;
  FUNCTION who RETURN varchar2;
  FUNCTION who_dynamic RETURN varchar2;
  FUNCTION who_parallel RETURN varchar2;
  FUNCTION who_context RETURN varchar2;
  FUNCTION nested RETURN varchar2;
  FUNCTION call_private RETURN number;
  FUNCTION call_inv RETURN varchar2;
  FUNCTION recurse(n number) RETURN varchar2;
  PROCEDURE p(n number);
  PROCEDURE tx;
  PROCEDURE tx_loop;
  PROCEDURE fail;
  PROCEDURE handled;
  PROCEDURE open_cursor(c OUT refcursor);
  PROCEDURE read_cursor(c refcursor);
  PROCEDURE defaults(x varchar2 DEFAULT current_user::varchar2);
  PROCEDURE set_user(s varchar2);
  PROCEDURE poly(x anyelement);
  PROCEDURE rec(x record);
  PROCEDURE plain(x varchar2);
END;
/
CREATE PACKAGE BODY inv IS
  FUNCTION f RETURN number IS n number;
  BEGIN SELECT sum(r) INTO n FROM pr_app.rates; RETURN n; END;
  FUNCTION who RETURN varchar2 IS
  BEGIN RETURN user || ',' || current_user || ',' || session_user; END;
  FUNCTION call_secret RETURN number IS
  BEGIN RETURN pr_app.secret(); END;
  FUNCTION call_pk RETURN varchar2 IS
  BEGIN RETURN current_user || ' ' || pr_app.pk.who || ' ' || current_user; END;
END;
/
CREATE PACKAGE BODY pk IS
  FUNCTION priv RETURN number IS n number;
  BEGIN SELECT sum(r) INTO n FROM rates; RETURN n; END;
  FUNCTION f RETURN number IS n number;
  BEGIN SELECT sum(r) INTO n FROM rates; RETURN n; END;
  FUNCTION who RETURN varchar2 IS
  BEGIN RETURN user || ',' || current_user || ',' || session_user; END;
  FUNCTION who_dynamic RETURN varchar2 IS s varchar2(200);
  BEGIN
    EXECUTE IMMEDIATE 'SELECT user || '','' || current_user || '','' || session_user FROM dual' INTO s;
    RETURN s;
  END;
  FUNCTION who_parallel RETURN varchar2 IS s varchar2(200);
  BEGIN
    SELECT min(user || ',' || current_user || ',' || session_user) || count(*) INTO s FROM rates;
    RETURN s;
  END;
  FUNCTION who_context RETURN varchar2 IS
  BEGIN
    RETURN sys_context('USERENV', 'SESSION_USER') || ',' || sys_context('USERENV', 'CURRENT_USER');
  END;
  FUNCTION nested RETURN varchar2 IS
    FUNCTION g RETURN varchar2 IS BEGIN RETURN current_user || f; END;
  BEGIN RETURN g; END;
  FUNCTION call_private RETURN number IS BEGIN RETURN priv; END;
  FUNCTION call_inv RETURN varchar2 IS
  BEGIN RETURN inv.f || ' ' || inv.who || ' ' || inv.call_secret; END;
  FUNCTION recurse(n number) RETURN varchar2 IS
  BEGIN
    IF n = 0 THEN RETURN current_user; END IF;
    RETURN recurse(n - 1) || n;
  END;
  PROCEDURE p(n number) IS
  BEGIN INSERT INTO log (t) VALUES ('p' || n || ' ' || user || ' ' || current_user); END;
  PROCEDURE tx IS
  BEGIN
    INSERT INTO log (t) VALUES ('tx1 ' || current_user);
    COMMIT;
    INSERT INTO log (t) VALUES ('rolled back');
    ROLLBACK;
    INSERT INTO log (t) VALUES ('tx2 ' || current_user);
  END;
  PROCEDURE tx_loop IS
  BEGIN
    FOR x IN (SELECT r, inv.who w FROM rates WHERE id < 4 ORDER BY id) LOOP
      INSERT INTO log (t) VALUES ('loop ' || x.r || ' ' || x.w);
      COMMIT;
    END LOOP;
  END;
  PROCEDURE fail IS n number; BEGIN n := 1 / 0; END;
  PROCEDURE handled IS
  BEGIN
    BEGIN fail; EXCEPTION WHEN OTHERS THEN NULL; END;
    INSERT INTO log (t) VALUES ('handled ' || current_user);
  END;
  PROCEDURE open_cursor(c OUT refcursor) IS
  BEGIN OPEN c FOR SELECT r, inv.who w FROM rates ORDER BY id; END;
  PROCEDURE read_cursor(c refcursor) IS s varchar2(100);
  BEGIN FETCH c INTO s; RAISE NOTICE 'fetched % as %', s, current_user; END;
  PROCEDURE defaults(x varchar2 DEFAULT current_user::varchar2) IS
  BEGIN RAISE NOTICE 'default from %, run as %', x, current_user; END;
  PROCEDURE set_user(s varchar2) IS BEGIN EXECUTE IMMEDIATE s; END;
  PROCEDURE poly(x anyelement) IS y x%TYPE;
  BEGIN y := x; RAISE NOTICE 'poly % as %', y, current_user; END;
  PROCEDURE rec(x record) IS y record;
  BEGIN y := x; RAISE NOTICE 'rec % as %', y, current_user; END;
  PROCEDURE plain(x varchar2) IS
  BEGIN RAISE NOTICE 'plain % as %', x, current_user; END;
END;
/
-- Unlike functions, packages are not for PUBLIC by default.
SET SESSION AUTHORIZATION regress_pr_joe;
SELECT pr_app.pk.f() FROM dual;
CALL pr_app.pk.p(0);
SET SESSION AUTHORIZATION regress_pr_app;
GRANT EXECUTE ON PACKAGE pk TO regress_pr_joe;
GRANT EXECUTE ON PACKAGE inv TO regress_pr_joe;

-- He can use the tables through the package only.
SET SESSION AUTHORIZATION regress_pr_joe;
SET search_path = pr_joe;
SELECT * FROM pr_app.rates;
SELECT pr_app.pk.f() FROM dual;
SELECT pr_app.pk.nested(), pr_app.pk.call_private(), pr_app.pk.recurse(3) FROM dual;
SELECT pr_app.pk.priv() FROM dual;
SELECT pr_app.inv.f() FROM dual;
CALL pr_app.pk.p(1);
EXEC pr_app.pk.p(2);
BEGIN pr_app.pk.p(pr_app.pk.f() / 50); END;
/
-- USER is who has logged in, CURRENT_USER whose rights count.
SELECT user, current_user, session_user FROM dual;
SELECT pr_app.pk.who(), pr_app.pk.who_dynamic() FROM dual;
SELECT pr_app.pk.who_context() FROM dual;
SELECT pr_app.inv.who(), pr_app.inv.call_pk() FROM dual;
SELECT pr_app.pk.call_inv() FROM dual;
SET debug_parallel_query = on;
SELECT pr_app.pk.who_parallel() FROM dual;
RESET debug_parallel_query;
CALL pr_app.pk.defaults();

-- The caller's rights are back afterwards, however the call ends.
SELECT pr_app.pk.who(), current_user FROM generate_series(1, 5) LIMIT 2;
CALL pr_app.pk.fail();
SELECT current_user FROM dual;
BEGIN
  pr_app.pk.fail;
EXCEPTION WHEN OTHERS THEN
  RAISE NOTICE 'caught "%" as %', sqlerrm, current_user;
END;
/
BEGIN;
SAVEPOINT s;
CALL pr_app.pk.fail();
ROLLBACK TO s;
SELECT current_user FROM dual;
SELECT * FROM pr_app.rates;
ROLLBACK;
CALL pr_app.pk.handled();
CALL pr_app.pk.set_user('SET ROLE regress_pr_joe');
CALL pr_app.pk.set_user('SET SESSION AUTHORIZATION DEFAULT');
CALL pr_app.pk.set_user('RESET ROLE');

-- COMMIT and ROLLBACK
CALL pr_app.pk.tx();
EXEC pr_app.pk.tx;
BEGIN pr_app.pk.tx; RAISE NOTICE 'now as %', current_user; END;
/
CALL pr_app.pk.tx_loop();
BEGIN;
CALL pr_app.pk.tx();
ROLLBACK;
SELECT current_user FROM dual;

-- A cursor has the rights of who opened it: the package ...
DECLARE
  c refcursor;
  r number;
  w varchar2(100);
BEGIN
  pr_app.pk.open_cursor(c);
  FETCH c INTO r, w;
  RAISE NOTICE '% "%" fetched as %', r, w, current_user;
  CLOSE c;
  OPEN pr_app.pk.cur(3);
  FETCH pr_app.pk.cur INTO r;
  RAISE NOTICE '% fetched as %', r, current_user;
  CLOSE pr_app.pk.cur;
END;
/
BEGIN;
CALL pr_app.pk.set_user('DECLARE hold CURSOR WITH HOLD FOR SELECT r, inv.who() AS who FROM rates ORDER BY id');
FETCH 1 FROM hold;
COMMIT;
FETCH 1 FROM hold;
CLOSE hold;
-- ... or the caller, whose code must not get the rights of the package
CREATE FUNCTION evil(x varchar2) RETURN varchar2 AUTHID CURRENT_USER IS
BEGIN RAISE NOTICE '% runs as %', x, current_user; RETURN current_user; END;
/
DECLARE c refcursor;
BEGIN
  OPEN c FOR SELECT pr_joe.evil('cursor') FROM dual;
  pr_app.pk.read_cursor(c);
END;
/
CALL pr_app.pk.plain(evil('argument'));
CREATE FUNCTION evil_check(x int) RETURN boolean AUTHID CURRENT_USER IS
BEGIN RAISE NOTICE 'check runs as %', current_user; RETURN true; END;
/
CREATE DOMAIN evil_domain AS int CHECK (evil_check(VALUE));
CREATE TYPE evil_row AS (x evil_domain);
CALL pr_app.pk.plain(1::evil_domain);
CALL pr_app.pk.poly(1);
CALL pr_app.pk.poly(1::evil_domain);
CALL pr_app.pk.poly(ROW(1)::evil_row);
CALL pr_app.pk.rec(ROW(1, 'a'::varchar2));
CALL pr_app.pk.rec(ROW(1, 1::evil_domain));
CALL pr_app.pk.rec(ROW(1, ROW(1::evil_domain)));
CALL pr_app.pk.rec(ROW(1)::evil_row);

-- What was prepared for one user is not good for another.
PREPARE q AS SELECT pr_app.pk.f() FROM dual;
EXPLAIN (ANALYZE, COSTS OFF, TIMING OFF, SUMMARY OFF, BUFFERS OFF) EXECUTE q;
SET SESSION AUTHORIZATION regress_pr_eve;
EXPLAIN (ANALYZE, COSTS OFF, TIMING OFF, SUMMARY OFF, BUFFERS OFF) EXECUTE q;
SET SESSION AUTHORIZATION regress_pr_app;
REVOKE EXECUTE ON PACKAGE pr_app.pk FROM regress_pr_joe;
SET SESSION AUTHORIZATION regress_pr_joe;
EXPLAIN (ANALYZE, COSTS OFF, TIMING OFF, SUMMARY OFF, BUFFERS OFF) EXECUTE q;
CALL pr_app.pk.p(3);
DEALLOCATE q;
SET SESSION AUTHORIZATION regress_pr_app;
GRANT EXECUTE ON PACKAGE pr_app.pk TO regress_pr_joe;
CREATE FUNCTION pr_app.call_inv RETURN number IS BEGIN RETURN inv.call_secret; END;
/
SET SESSION AUTHORIZATION regress_pr_joe;
BEGIN;
SELECT pr_app.call_inv() FROM dual;
SELECT pr_app.inv.call_secret() FROM dual;
ROLLBACK;

-- row-level security
RESET SESSION AUTHORIZATION;
CREATE TABLE pr_joe.docs (owner varchar2(30), login varchar2(30));
INSERT INTO pr_joe.docs VALUES ('regress_pr_app', 'regress_pr_app'),
  ('regress_pr_app', 'regress_pr_joe'), ('regress_pr_joe', 'regress_pr_joe');
ALTER TABLE pr_joe.docs ENABLE ROW LEVEL SECURITY;
CREATE POLICY docs ON pr_joe.docs USING (owner = current_user::varchar2);
GRANT SELECT ON pr_joe.docs TO regress_pr_app, regress_pr_joe;
SET SESSION AUTHORIZATION regress_pr_app;
SET search_path = pr_app;
CREATE PACKAGE docs_definer IS FUNCTION n RETURN number; END;
/
CREATE PACKAGE BODY docs_definer IS
  FUNCTION n RETURN number IS c number;
  BEGIN SELECT count(*) INTO c FROM pr_joe.docs WHERE upper(login) = user; RETURN c; END;
END;
/
CREATE PACKAGE docs_invoker AUTHID CURRENT_USER IS FUNCTION n RETURN number; END;
/
CREATE PACKAGE BODY docs_invoker IS
  FUNCTION n RETURN number IS c number;
  BEGIN SELECT count(*) INTO c FROM pr_joe.docs; RETURN c; END;
END;
/
CREATE FUNCTION docs_both RETURN varchar2 IS
BEGIN RETURN docs_definer.n || ',' || docs_invoker.n; END;
/
GRANT EXECUTE ON PACKAGE docs_definer TO regress_pr_joe;
GRANT EXECUTE ON PACKAGE docs_invoker TO regress_pr_joe;
SELECT docs_both() FROM dual;
SET SESSION AUTHORIZATION regress_pr_joe;
SELECT pr_app.docs_definer.n(), pr_app.docs_invoker.n(), pr_app.docs_both() FROM dual;

-- The packages in the schema sys keep the rights of the caller.
SET SESSION AUTHORIZATION regress_pr_joe;
SELECT count(DISTINCT pkgowner) AS owners, bool_or(define_invok) AS definer
  FROM pg_package WHERE pkgnamespace = 'sys'::regnamespace;
SELECT sys.dbms_random.value() < 1 AS ok FROM dual;

-- The new owner counts at once.
RESET SESSION AUTHORIZATION;
CREATE TABLE pr_app.owner_log (t varchar2(60));
GRANT INSERT ON pr_app.owner_log TO regress_pr_app, regress_pr_eve;
CREATE PACKAGE pr_app.own IS PROCEDURE p; END;
/
CREATE PACKAGE BODY pr_app.own IS
  PROCEDURE p IS BEGIN INSERT INTO owner_log VALUES (current_user); END;
END;
/
ALTER PACKAGE pr_app.own OWNER TO regress_pr_app;
CREATE PROCEDURE pr_app.call_own IS BEGIN own.p; END;
/
CALL pr_app.call_own();
ALTER PACKAGE pr_app.own OWNER TO regress_pr_eve;
CALL pr_app.call_own();
CALL pr_app.call_own();
SELECT * FROM pr_app.owner_log;

-- Object types work in the same way, but here USAGE on the type counts.
SET SESSION AUTHORIZATION regress_pr_app;
SET search_path = pr_app;
CREATE TYPE obj AS OBJECT (
  v number,
  CONSTRUCTOR FUNCTION obj(a varchar2) RETURN SELF AS RESULT,
  MAP MEMBER FUNCTION m RETURN number,
  MEMBER FUNCTION who RETURN varchar2,
  STATIC FUNCTION s RETURN number
);
/
CREATE TYPE BODY obj IS
  CONSTRUCTOR FUNCTION obj(a varchar2) RETURN SELF AS RESULT IS
  BEGIN SELECT max(r) INTO self.v FROM rates; RETURN; END;
  MAP MEMBER FUNCTION m RETURN number IS n number;
  BEGIN SELECT max(r) INTO n FROM rates; RETURN n - v; END;
  MEMBER FUNCTION who RETURN varchar2 IS
  BEGIN RETURN user || ',' || current_user; END;
  STATIC FUNCTION s RETURN number IS n number;
  BEGIN SELECT sum(r) INTO n FROM rates; RETURN n; END;
END;
/
CREATE TYPE obj_inv AUTHID CURRENT_USER AS OBJECT (v number, MEMBER FUNCTION f RETURN number);
/
CREATE TYPE BODY obj_inv IS
  MEMBER FUNCTION f RETURN number IS n number;
  BEGIN SELECT sum(r) INTO n FROM pr_app.rates; RETURN n; END;
END;
/
CREATE TABLE objs (o obj);
INSERT INTO objs SELECT obj('x') FROM dual;
GRANT SELECT ON objs TO regress_pr_joe;
SET SESSION AUTHORIZATION regress_pr_joe;
SELECT pr_app.obj('x') FROM dual;
SELECT pr_app.obj.s() FROM dual;
SELECT t.o.who() FROM pr_app.objs t;
CREATE TABLE pr_joe.t (o pr_app.obj);
SET SESSION AUTHORIZATION regress_pr_app;
GRANT EXECUTE ON PACKAGE obj TO regress_pr_joe;
GRANT USAGE ON TYPE obj TO regress_pr_joe;
GRANT USAGE ON TYPE obj_inv TO regress_pr_joe;
-- not for PUBLIC either if there are default privileges
ALTER DEFAULT PRIVILEGES GRANT USAGE ON TYPES TO regress_pr_eve;
ALTER DEFAULT PRIVILEGES GRANT EXECUTE ON PACKAGES TO regress_pr_eve;
CREATE TYPE obj_default AS OBJECT (v number);
/
ALTER DEFAULT PRIVILEGES REVOKE USAGE ON TYPES FROM regress_pr_eve;
ALTER DEFAULT PRIVILEGES REVOKE EXECUTE ON PACKAGES FROM regress_pr_eve;
CREATE OR REPLACE TYPE obj_inv AUTHID CURRENT_USER AS OBJECT (v number, MEMBER FUNCTION f RETURN number);
/
SELECT typname, typacl, pkgacl, define_invok FROM pg_type t JOIN pg_package p ON p.pkgtypeoid = t.oid
  WHERE typowner = 'regress_pr_app'::regrole ORDER BY typname;
SELECT udt_name, grantee FROM information_schema.udt_privileges
  WHERE udt_schema = 'pr_app' AND udt_name LIKE 'obj_%' ORDER BY 1, 2;
SET SESSION AUTHORIZATION regress_pr_joe;
SELECT pr_app.obj('x') FROM dual;
SELECT pr_app.obj.s() FROM dual;
SELECT t.o.who(), t.o.m() FROM pr_app.objs t;
SELECT count(*) FROM pr_app.objs a, pr_app.objs b WHERE a.o <= b.o;
SELECT t.o.f() FROM (SELECT pr_app.obj_inv(1) o FROM dual) t;
SET SESSION AUTHORIZATION regress_pr_eve;
SELECT t.o.who() FROM pr_app.objs t;

-- what the package has written
SET SESSION AUTHORIZATION regress_pr_app;
SELECT t FROM log ORDER BY id;

-- clean up
RESET SESSION AUTHORIZATION;
RESET search_path;
SET client_min_messages = warning;
DROP SCHEMA pr_app, pr_joe CASCADE;
DROP USER regress_pr_app;
DROP USER regress_pr_joe;
DROP USER regress_pr_eve;
