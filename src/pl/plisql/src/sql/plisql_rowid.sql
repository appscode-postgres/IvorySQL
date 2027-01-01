--
-- ROWID and UROWID variables
--
-- They take the value of a query with one column
CREATE TABLE rowid_var(id INT) WITH ROWID;
INSERT INTO rowid_var VALUES (1), (2);
CREATE TABLE rowid_log(r ROWID, u UROWID);
DECLARE
  r ROWID;
  u UROWID;
  CURSOR c IS SELECT rowid AS other FROM rowid_var ORDER BY id;
  PROCEDURE show(what VARCHAR2) IS
  BEGIN
    RAISE NOTICE '%: row % %', what, rowno(r), r IS NULL;
  END;
BEGIN
  SELECT rowid INTO r FROM rowid_var WHERE id = 1;
  show('same name');
  SELECT rowid AS x INTO r FROM rowid_var WHERE id = 2;
  show('other name');
  u := r;
  INSERT INTO rowid_log VALUES (r, u), (NULL, NULL);
  SELECT l.u INTO r FROM rowid_log l WHERE l.u IS NOT NULL;
  show('UROWID');
  SELECT l.r INTO r FROM rowid_log l WHERE l.r IS NULL;
  show('null');
  SELECT '(5,6)' INTO r FROM dual;
  show('string');
  EXECUTE IMMEDIATE 'SELECT rowid AS y FROM rowid_var WHERE id = 1' INTO r;
  show('dynamic');
  OPEN c;
  FETCH c INTO r;
  FETCH c INTO r;
  CLOSE c;
  show('cursor');
  BEGIN
    SELECT rowid INTO r FROM rowid_var WHERE id = 3;
  EXCEPTION WHEN NO_DATA_FOUND THEN
    show('no row');
  END;
  BEGIN
    SELECT ctid INTO r FROM rowid_var WHERE id = 1;
  EXCEPTION WHEN OTHERS THEN
    RAISE NOTICE '%', SQLERRM;
  END;
  BEGIN
    SELECT rowid, id INTO r FROM rowid_var WHERE id = 1;
  EXCEPTION WHEN OTHERS THEN
    RAISE NOTICE '%', SQLERRM;
  END;
  UPDATE rowid_var SET id = 4 WHERE id = 1 RETURNING rowid INTO r;
  show('returning');
  DELETE FROM rowid_var WHERE id = 5 RETURNING rowid INTO r;
  show('nothing returned');
END;
/
DROP TABLE rowid_var, rowid_log;

--
-- Autonomous transactions number the rows in the same sequence, and find a row
-- by its ROWID in the version that they can see
--
CREATE TABLE rowid_auto (id int, v int);
INSERT INTO rowid_auto VALUES (1, 0), (2, 0);
CREATE PROCEDURE rowid_auto_ins(p int, ok boolean) AS
  PRAGMA AUTONOMOUS_TRANSACTION;
  r rowid;
BEGIN
  INSERT INTO rowid_auto VALUES (p, -1) RETURNING rowid INTO r;
  UPDATE rowid_auto SET v = -2 WHERE rowid = r;
  RAISE NOTICE 'changed %', SQL%ROWCOUNT;
  IF ok THEN COMMIT; ELSE ROLLBACK; END IF;
END;
/
CREATE PROCEDURE rowid_auto_see(r rowid) AS
  PRAGMA AUTONOMOUS_TRANSACTION;
  n int;
BEGIN
  SELECT v INTO n FROM rowid_auto WHERE rowid = r;
  RAISE NOTICE 'inner sees %', n;
  COMMIT;
END;
/
CREATE PROCEDURE rowid_auto_upd(r rowid) AS
  PRAGMA AUTONOMOUS_TRANSACTION;
BEGIN
  UPDATE rowid_auto SET v = v + 1000 WHERE rowid = r;
  COMMIT;
END;
/
BEGIN;
INSERT INTO rowid_auto VALUES (10, 1);
CALL rowid_auto_ins(11, true);
INSERT INTO rowid_auto VALUES (12, 1);
CALL rowid_auto_ins(13, false);
INSERT INTO rowid_auto VALUES (14, 1);
SELECT id, v, (rowid).rowno FROM rowid_auto ORDER BY id;
ROLLBACK;
INSERT INTO rowid_auto VALUES (15, 1);
SELECT id, v, (rowid).rowno FROM rowid_auto ORDER BY id;
DECLARE
  r rowid;
  n int;
BEGIN
  SELECT rowid INTO r FROM rowid_auto WHERE id = 1;
  UPDATE rowid_auto SET v = 99 WHERE rowid = r;
  rowid_auto_see(r);
  SELECT v INTO n FROM rowid_auto WHERE rowid = r;
  RAISE NOTICE 'outer sees %', n;
  SELECT rowid INTO r FROM rowid_auto WHERE id = 2;
  rowid_auto_upd(r);
  rowid_auto_upd(r);
  UPDATE rowid_auto SET v = v + 1 WHERE rowid = r;
  RAISE NOTICE 'changed %', SQL%ROWCOUNT;
END;
/
SELECT id, v, (rowid).rowno FROM rowid_auto ORDER BY id;
DROP PROCEDURE rowid_auto_ins(int, boolean);
DROP PROCEDURE rowid_auto_see(rowid);
DROP PROCEDURE rowid_auto_upd(rowid);
DROP TABLE rowid_auto;
