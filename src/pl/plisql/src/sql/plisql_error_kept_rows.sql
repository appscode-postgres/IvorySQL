--
-- What stays after handled errors: batches, transactions of the client, and
-- cursors.  See plisql_statement_rollback for the rules.
--
CREATE SCHEMA regress_kept;
SET search_path = regress_kept;
\set VERBOSITY terse
CREATE TABLE t (id number PRIMARY KEY, v number NOT NULL);

-- FORALL with SAVE EXCEPTIONS keeps every row that is right
DECLARE
  TYPE list IS TABLE OF number;
  ids list := list(1, 2, 1, 3, 2, 4);
BEGIN
  INSERT INTO t VALUES (100, 0);
  FORALL i IN 1 .. 6 SAVE EXCEPTIONS INSERT INTO t VALUES (ids(i), i);
EXCEPTION WHEN OTHERS THEN
  RAISE NOTICE 'errors: %, first at %, code %', SQL%BULK_EXCEPTIONS.COUNT, SQL%BULK_EXCEPTIONS(1).ERROR_INDEX, SQLCODE;
  INSERT INTO t VALUES (101, 0);
END;
/
SELECT * FROM t ORDER BY id;
TRUNCATE t;

-- a batch that goes on after errors and commits every second row
DECLARE
  errors int := 0;
BEGIN
  FOR i IN 1 .. 9 LOOP
    BEGIN
      INSERT INTO t VALUES (i, CASE WHEN MOD(i, 4) = 0 THEN NULL ELSE i END);
    EXCEPTION WHEN OTHERS THEN errors := errors + 1;
    END;
    IF MOD(i, 2) = 0 THEN COMMIT; END IF;
  END LOOP;
  RAISE NOTICE 'errors: %', errors;
  -- only the last row isn't committed yet
  ROLLBACK;
END;
/
SELECT listagg(id, ',') WITHIN GROUP (ORDER BY id) AS ids FROM t;

-- a block in a transaction of the client
BEGIN;
INSERT INTO t VALUES (20, 1);
BEGIN INSERT INTO t VALUES (21, 1); INSERT INTO t VALUES (20, 2); EXCEPTION WHEN DUP_VAL_ON_INDEX THEN NULL; END;
/
SELECT listagg(id, ',') WITHIN GROUP (ORDER BY id) AS ids FROM t WHERE id >= 20;
ROLLBACK;
SELECT COUNT(*) FROM t WHERE id >= 20;

-- errors that aren't from SQL statements
DECLARE
  x number;
  TYPE list IS TABLE OF number;
  l list := list(1);
BEGIN
  INSERT INTO t VALUES (30, 1);
  BEGIN SELECT v INTO x FROM t WHERE id = -1; EXCEPTION WHEN NO_DATA_FOUND THEN INSERT INTO t VALUES (31, 1); END;
  BEGIN SELECT v INTO x FROM t; EXCEPTION WHEN TOO_MANY_ROWS THEN INSERT INTO t VALUES (32, 1); END;
  BEGIN x := 1 / 0; EXCEPTION WHEN ZERO_DIVIDE THEN INSERT INTO t VALUES (33, 1); END;
  BEGIN x := l(2); EXCEPTION WHEN SUBSCRIPT_BEYOND_COUNT THEN INSERT INTO t VALUES (34, 1); END;
  INSERT INTO t VALUES (35, 1);
  x := TO_NUMBER('abc');
EXCEPTION WHEN OTHERS THEN INSERT INTO t VALUES (36, 1);
END;
/
SELECT listagg(id, ',') WITHIN GROUP (ORDER BY id) AS ids FROM t WHERE id >= 30;

-- a cursor FOR UPDATE goes on after an update that fails
DECLARE
  CURSOR c IS SELECT id FROM t WHERE id < 8 ORDER BY id FOR UPDATE;
  x number;
  failed int := 0;
BEGIN
  OPEN c;
  LOOP
    FETCH c INTO x;
    EXIT WHEN c%NOTFOUND;
    BEGIN
      UPDATE t SET v = CASE WHEN id > 2 THEN NULL ELSE v * 10 END WHERE CURRENT OF c;
    EXCEPTION WHEN OTHERS THEN failed := failed + 1;
    END;
  END LOOP;
  RAISE NOTICE 'rows: %, failed: %', c%ROWCOUNT, failed;
  CLOSE c;
END;
/
SELECT * FROM t WHERE id < 8 ORDER BY id;

SET client_min_messages = warning;
DROP SCHEMA regress_kept CASCADE;
RESET client_min_messages;
