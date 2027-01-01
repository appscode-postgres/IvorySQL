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
