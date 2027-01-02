--
-- Expressions with functions of packages that the session keeps in its caches:
-- they are looked up again after the package was replaced or dropped
--
CREATE SCHEMA regress_pc;
SET search_path = regress_pc, public;
CREATE PROCEDURE make(name VARCHAR2, amount NUMBER, params VARCHAR2 DEFAULT NULL) IS
  spec VARCHAR2(200) := 'FUNCTION f(n NUMBER' || params || ') RETURN NUMBER DETERMINISTIC';
BEGIN
  EXECUTE IMMEDIATE 'CREATE OR REPLACE PACKAGE ' || name || ' IS ' || spec || '; END;';
  EXECUTE IMMEDIATE 'CREATE OR REPLACE PACKAGE BODY ' || name || ' IS ' || spec ||
    ' IS BEGIN RETURN n + ' || amount || '; END; END;';
END;
/
CALL make('p_index', 1); CALL make('p_pred', 1); CALL make('p_part', 1); CALL make('p_domain', 1);
CREATE TABLE ti (a NUMBER);
CREATE INDEX ti_f ON ti (p_index.f(a));
CREATE TABLE tp (a NUMBER);
CREATE INDEX tp_f ON tp (a) WHERE p_pred.f(a) > 10;
CREATE TABLE tr (a NUMBER) PARTITION BY RANGE ((p_part.f(a)));
CREATE TABLE tr1 PARTITION OF tr FOR VALUES FROM (0) TO (10);
CREATE TABLE tr2 PARTITION OF tr FOR VALUES FROM (10) TO (1000);
CREATE DOMAIN dom AS NUMBER CHECK (p_domain.f(VALUE) < 10);
CREATE TABLE td (a dom);
CREATE PROCEDURE fill(n NUMBER) IS
  d dom;
BEGIN
  INSERT INTO ti VALUES (n);
  INSERT INTO tp VALUES (n);
  INSERT INTO tr VALUES (n);
  INSERT INTO tr1 VALUES (n);
  INSERT INTO td VALUES (n);
  d := n;
END;
/
CALL fill(1); CALL fill(2);
-- replaced in the same session, with other parameters
CALL make('p_index', 1, ', x NUMBER DEFAULT 1');
CALL make('p_pred', 1, ', x NUMBER DEFAULT 1, y NUMBER DEFAULT 2');
CALL make('p_part', 1, ', x NUMBER DEFAULT 1');
CALL make('p_domain', 1, ', x NUMBER DEFAULT 1');
CALL fill(3); CALL fill(4);
-- by direct statements, too
INSERT INTO ti VALUES (5);
INSERT INTO tp VALUES (5);
INSERT INTO tr VALUES (5);
INSERT INTO tr2 VALUES (20);
INSERT INTO tr1 VALUES (20);
INSERT INTO td VALUES (5);
SELECT 5::dom AS d;
SELECT (SELECT COUNT(*) FROM ti) AS ti, (SELECT COUNT(*) FROM tp) AS tp, (SELECT COUNT(*) FROM tr1) AS tr1,
  (SELECT COUNT(*) FROM tr2) AS tr2, (SELECT COUNT(*) FROM td) AS td;
-- plans still find the index and the partition
SET enable_seqscan = off;
EXPLAIN (COSTS OFF) SELECT a FROM ti WHERE p_index.f(a) = 4;
SELECT a FROM ti WHERE p_index.f(a) = 4;
EXPLAIN (COSTS OFF) SELECT a FROM tp WHERE p_pred.f(a) > 10 AND a = 1;
EXPLAIN (COSTS OFF) SELECT a FROM tr WHERE p_part.f(a) = 20;
RESET enable_seqscan;

-- a change that is undone
BEGIN;
CALL make('p_index', 2, ', y NUMBER DEFAULT 1');
INSERT INTO ti VALUES (6);
ROLLBACK;
INSERT INTO ti VALUES (6);
BEGIN;
SAVEPOINT s;
CALL make('p_domain', 100);
INSERT INTO td VALUES (6);
ROLLBACK TO s;
INSERT INTO td VALUES (6);
COMMIT;
SELECT a, p_index.f(a) FROM ti WHERE a = 6;

-- the state of all packages is discarded
DISCARD PACKAGE;
INSERT INTO ti VALUES (7);
CALL fill(7);
DISCARD ALL;
SET search_path = regress_pc, public;
CALL fill(8);
CALL DBMS_SESSION.RESET_PACKAGE();
CALL fill(8);

-- the new function changes the result
CALL make('p_domain', 100);
INSERT INTO td VALUES (1);
CALL make('p_domain', 1);

-- the package is replaced while the statement runs
CREATE FUNCTION replace_it(name VARCHAR2, n NUMBER) RETURN NUMBER IS
BEGIN
  IF MOD(n, 3) = 0 THEN make(name, 1, ', x' || n || ' NUMBER DEFAULT 1'); END IF;
  RETURN n;
END;
/
CREATE FUNCTION replace_auto(name VARCHAR2, n NUMBER) RETURN NUMBER IS
  PRAGMA AUTONOMOUS_TRANSACTION;
BEGIN
  make(name, 1, ', z' || n || ' NUMBER DEFAULT 1');
  COMMIT;
  RETURN n;
END;
/
INSERT INTO ti SELECT replace_it('p_index', i) FROM generate_series(1, 9) i;
INSERT INTO tp SELECT replace_it('p_pred', i) FROM generate_series(1, 9) i;
INSERT INTO tr SELECT replace_it('p_part', i) FROM generate_series(1, 8) i;
INSERT INTO td SELECT replace_it('p_domain', i) FROM generate_series(1, 8) i;
INSERT INTO ti SELECT replace_auto('p_index', i) FROM generate_series(1, 3) i;
INSERT INTO td SELECT replace_auto('p_domain', i) FROM generate_series(1, 3) i;
-- which a program can handle
DECLARE
  discarded EXCEPTION;
  PRAGMA EXCEPTION_INIT(discarded, -4068);
BEGIN
  INSERT INTO ti SELECT replace_it('p_index', i) FROM generate_series(1, 9) i;
EXCEPTION WHEN discarded THEN
  RAISE NOTICE '% %', SQLCODE, SQLERRM;
  INSERT INTO ti VALUES (9);
END;
/
CREATE TRIGGER tg BEFORE INSERT ON ti FOR EACH ROW BEGIN make('p_index', 1, ', t NUMBER DEFAULT 1'); END;
/
INSERT INTO ti SELECT i FROM generate_series(1, 3) i;
DROP TRIGGER tg ON ti;
-- a cursor that is open, and a block that commits
DECLARE
  CURSOR c IS SELECT p_index.f(a) AS x, CAST(a AS dom) AS d FROM ti WHERE a < 4 ORDER BY a;
  n NUMBER := 0;
  d dom;
BEGIN
  FOR r IN c LOOP
    make('p_index', 1, ', c' || n || ' NUMBER DEFAULT 1');
    make('p_domain', 1, ', c' || n || ' NUMBER DEFAULT 1');
    COMMIT;
    d := r.d;
    INSERT INTO ti VALUES (r.x);
    n := n + 1;
  END LOOP;
  RAISE NOTICE '% rows', n;
END;
/

-- cursors that stay open when the transaction ends
CREATE FUNCTION same(n NUMBER) RETURN NUMBER IS BEGIN RETURN n; END;
/
BEGIN;
DECLARE held CURSOR WITH HOLD FOR
  SELECT p_index.f(a) AS x, CAST(a AS dom) AS d FROM ti WHERE a < 4 ORDER BY p_index.f(a), a FETCH FIRST 4 ROWS ONLY;
FETCH 1 FROM held;
COMMIT;
CALL make('p_index', 1, ', h NUMBER DEFAULT 1');
CALL make('p_domain', 1, ', h NUMBER DEFAULT 1');
FETCH ALL FROM held;
CLOSE held;
SHOW ivorysql.ddl_commit;
SET ivorysql.ddl_commit = on;
DECLARE
  CURSOR c IS SELECT p_index.f(same(a)) AS x, CAST(same(a) AS dom) AS d FROM ti WHERE a < 4 ORDER BY a FETCH FIRST 5 ROWS ONLY;
  r c%ROWTYPE;
  total NUMBER := 0;
BEGIN
  OPEN c;
  FETCH c INTO r;
  LOOP
    EXIT WHEN c%NOTFOUND;
    total := total + r.x + r.d;
    make('p_index', 1, ', d' || c%ROWCOUNT || ' NUMBER DEFAULT 1');
    make('p_domain', 1, ', d' || c%ROWCOUNT || ' NUMBER DEFAULT 1');
    INSERT INTO ti VALUES (100);
    INSERT INTO td VALUES (r.d);
    FETCH c INTO r;
  END LOOP;
  CLOSE c;
  RAISE NOTICE 'total %', total;
END;
/
RESET ivorysql.ddl_commit;

-- functions that are gone or have changed too much
CREATE OR REPLACE PACKAGE p_index IS FUNCTION f(n NUMBER) RETURN VARCHAR2 DETERMINISTIC; END;
/
INSERT INTO ti VALUES (9);
CREATE OR REPLACE PACKAGE p_index IS FUNCTION g(n NUMBER) RETURN NUMBER DETERMINISTIC; END;
/
INSERT INTO ti VALUES (9);
DROP PACKAGE BODY p_domain;
INSERT INTO td VALUES (9);
DROP PACKAGE p_domain;
DROP PACKAGE p_pred CASCADE;
INSERT INTO tp VALUES (9);
CALL make('p_index', 1);
INSERT INTO ti VALUES (9);
REINDEX TABLE ti;
ANALYZE ti;

SET client_min_messages = error;
DROP SCHEMA regress_pc CASCADE;
