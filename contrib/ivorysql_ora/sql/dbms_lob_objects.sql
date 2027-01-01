--
-- LOBs in objects and collections that come from a query
--
-- The server doesn't know which LOB of a table such a one is.  So writing to it is
-- an error, and doesn't change only the copy in the variable.
--
CREATE TYPE lob_obj AS OBJECT (n int, c clob);
/
CREATE TYPE lob_objs AS TABLE OF lob_obj;
/
CREATE TYPE lob_list AS TABLE OF clob;
/
CREATE TABLE lob_obj_t (id int, o lob_obj, c clob, l lob_list);
INSERT INTO lob_obj_t VALUES (1, lob_obj(1, 'abc'), 'top', lob_list('e1', 'e2'));
CREATE FUNCTION lob_obj_of_table RETURN lob_obj IS
  v lob_obj;
BEGIN
  SELECT o INTO v FROM lob_obj_t WHERE id = 1;
  RETURN v;
END;
/
CREATE FUNCTION lob_obj_new RETURN lob_obj IS BEGIN RETURN lob_obj(5, 'new'); END;
/
-- run a block, and show what the table has then
CREATE PROCEDURE lob_obj_run(what varchar2, block varchar2) IS
  r lob_obj_t%ROWTYPE;
BEGIN
  EXECUTE IMMEDIATE block;
  SELECT * INTO r FROM lob_obj_t;
  RAISE INFO '%: no error, table: % % %', what, r.o.c, r.c, r.l(1);
EXCEPTION WHEN OTHERS THEN
  RAISE INFO '%: %', what, SQLERRM;
END;
/

-- an object
CALL lob_obj_run('object', 'DECLARE v lob_obj; BEGIN
  SELECT o INTO v FROM lob_obj_t; DBMS_LOB.WRITEAPPEND(v.c, 1, ''x''); END;');
CALL lob_obj_run('list', 'DECLARE v lob_obj; i int; BEGIN
  SELECT id, o INTO i, v FROM lob_obj_t; DBMS_LOB.WRITEAPPEND(v.c, 1, ''x''); END;');
CALL lob_obj_run('fetch', 'DECLARE v lob_obj; CURSOR q IS SELECT o FROM lob_obj_t; BEGIN
  OPEN q; FETCH q INTO v; CLOSE q; DBMS_LOB.WRITEAPPEND(v.c, 1, ''x''); END;');
CALL lob_obj_run('returning', 'DECLARE v lob_obj; BEGIN
  UPDATE lob_obj_t SET id = id RETURNING o INTO v; DBMS_LOB.WRITEAPPEND(v.c, 1, ''x''); END;');
CALL lob_obj_run('dynamic', 'DECLARE v lob_obj; BEGIN
  EXECUTE IMMEDIATE ''SELECT o FROM lob_obj_t'' INTO v; DBMS_LOB.WRITEAPPEND(v.c, 1, ''x''); END;');
CALL lob_obj_run('attribute', 'DECLARE v clob; BEGIN
  SELECT t.o.c INTO v FROM lob_obj_t t; DBMS_LOB.WRITEAPPEND(v, 1, ''x''); END;');
-- in a record for the row, or a collection
CALL lob_obj_run('row', 'DECLARE r lob_obj_t%ROWTYPE; BEGIN
  SELECT * INTO r FROM lob_obj_t; DBMS_LOB.WRITEAPPEND(r.o.c, 1, ''x''); END;');
CALL lob_obj_run('element of a row', 'DECLARE r lob_obj_t%ROWTYPE; BEGIN
  SELECT * INTO r FROM lob_obj_t FOR UPDATE; DBMS_LOB.WRITEAPPEND(r.l(1), 1, ''x''); END;');
CALL lob_obj_run('loop', 'DECLARE c clob; BEGIN
  FOR r IN (SELECT o, id FROM lob_obj_t) LOOP c := r.o.c; DBMS_LOB.WRITEAPPEND(c, 1, ''x''); END LOOP; END;');
CALL lob_obj_run('collection', 'DECLARE v lob_list; BEGIN
  SELECT l INTO v FROM lob_obj_t; DBMS_LOB.WRITEAPPEND(v(1), 1, ''x''); END;');
CALL lob_obj_run('bulk collect', 'DECLARE v lob_objs; BEGIN
  SELECT o BULK COLLECT INTO v FROM lob_obj_t; DBMS_LOB.WRITEAPPEND(v(1).c, 1, ''x''); END;');
-- an object that the query makes of a column, or a function of a row
CALL lob_obj_run('constructor', 'DECLARE v lob_obj; BEGIN
  SELECT lob_obj(2, c) INTO v FROM lob_obj_t; DBMS_LOB.WRITEAPPEND(v.c, 1, ''x''); END;');
CALL lob_obj_run('function', 'DECLARE v lob_obj; BEGIN
  SELECT lob_obj_of_table() INTO v FROM dual; DBMS_LOB.WRITEAPPEND(v.c, 1, ''x''); END;');
CALL lob_obj_run('variable', 'DECLARE w lob_obj; v lob_obj; BEGIN
  SELECT o INTO w FROM lob_obj_t; SELECT w INTO v FROM dual; DBMS_LOB.WRITEAPPEND(v.c, 1, ''x''); END;');
-- a cast is the same LOB
CALL lob_obj_run('cast', 'DECLARE v nclob; BEGIN
  SELECT DISTINCT CAST(c AS nclob) INTO v FROM lob_obj_t; DBMS_LOB.WRITEAPPEND(v, 1, ''x''); END;');
CALL lob_obj_run('cast twice', 'DECLARE v clob; BEGIN
  SELECT DISTINCT CAST(CAST(c AS nclob) AS clob) INTO v FROM lob_obj_t; DBMS_LOB.WRITEAPPEND(v, 1, ''x''); END;');

-- new LOBs can be written to, which doesn't change the table
CALL lob_obj_run('new, function', 'DECLARE v lob_obj; BEGIN
  SELECT lob_obj_new() INTO v FROM dual; DBMS_LOB.WRITEAPPEND(v.c, 1, ''x''); RAISE INFO ''%'', v.c; END;');
CALL lob_obj_run('new, constructor', 'DECLARE v lob_obj; BEGIN
  SELECT lob_obj(2, ''n'') INTO v FROM dual; DBMS_LOB.WRITEAPPEND(v.c, 1, ''x''); RAISE INFO ''%'', v.c; END;');
CALL lob_obj_run('new, collection', 'DECLARE v lob_list; BEGIN
  SELECT lob_list(''a'', ''b'') INTO v FROM dual; DBMS_LOB.WRITEAPPEND(v(2), 1, ''x''); RAISE INFO ''%'', v(2); END;');
CALL lob_obj_run('new, no LOB yet', 'DECLARE v lob_objs; BEGIN
  SELECT lob_obj(id, NULL) BULK COLLECT INTO v FROM lob_obj_t; v(1).c := ''x'';
  DBMS_LOB.WRITEAPPEND(v(1).c, 1, ''x''); RAISE INFO ''%'', v(1).c; END;');
CALL lob_obj_run('new, variable', 'DECLARE w lob_obj := lob_obj(1, ''w''); v lob_obj; BEGIN
  SELECT w INTO v FROM dual; DBMS_LOB.WRITEAPPEND(v.c, 1, ''x''); RAISE INFO ''%'', v.c; END;');
CALL lob_obj_run('new, analytic', 'DECLARE v clob; BEGIN
  SELECT FIRST_VALUE(c || ''q'') OVER (ORDER BY id) INTO v FROM lob_obj_t;
  DBMS_LOB.WRITEAPPEND(v, 1, ''x''); RAISE INFO ''%'', v; END;');
-- the column itself is written to the table
CALL lob_obj_run('column of a row', 'DECLARE r lob_obj_t%ROWTYPE; BEGIN
  SELECT * INTO r FROM lob_obj_t FOR UPDATE; DBMS_LOB.WRITEAPPEND(r.c, 1, ''x''); END;');

-- the way to change a LOB in an object
DECLARE
  v lob_obj;
  c clob;
BEGIN
  SELECT o INTO v FROM lob_obj_t WHERE id = 1 FOR UPDATE;
  DBMS_LOB.CREATETEMPORARY(c, TRUE);
  DBMS_LOB.COPY(c, v.c, DBMS_LOB.GETLENGTH(v.c));
  DBMS_LOB.WRITEAPPEND(c, 4, ' def');
  v.c := c;
  UPDATE lob_obj_t SET o = v WHERE id = 1;
END;
/
SELECT * FROM lob_obj_t;

DROP PROCEDURE lob_obj_run;
DROP FUNCTION lob_obj_new;
DROP FUNCTION lob_obj_of_table;
DROP TABLE lob_obj_t;
DROP TYPE lob_list;
DROP TYPE lob_objs;
DROP TYPE lob_obj;
