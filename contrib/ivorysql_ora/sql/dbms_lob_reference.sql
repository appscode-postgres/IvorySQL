--
-- What DBMS_LOB writes to a LOB of a table must get there, or be an error.  It
-- must not only change the copy of the value that a variable has.
--
-- Each case starts with the row (1, 1, 'abcdefgh') and ends with a line that
-- shows what the table has then, and the variables l1 and l2.  The letters x, y
-- and z are written by the program, mostly in this order.
--
\set VERBOSITY terse
CREATE TABLE lob_ref_t (id integer PRIMARY KEY, n integer, c clob, b blob);
CREATE VIEW lob_ref_v AS SELECT id, c FROM lob_ref_t;
CREATE TYPE lob_ref_o AS OBJECT (id integer, c clob);
/
CREATE PROCEDURE lob_ref_start(l1 OUT clob, l2 OUT clob) IS
BEGIN
  DELETE FROM lob_ref_t;
  INSERT INTO lob_ref_t VALUES (1, 1, 'abcdefgh', hextoraw('0102030405'));
  INSERT INTO lob_ref_t VALUES (2, 1, 'second', hextoraw('0A0B'));
  COMMIT;
END;
/
CREATE PROCEDURE lob_ref_show(what varchar2, l1 clob, l2 clob, error varchar2 DEFAULT NULL) IS
  r varchar2(200) := 'no row';
BEGIN
  FOR i IN (SELECT c FROM lob_ref_t WHERE id = 1) LOOP r := i.c; END LOOP;
  IF error IS NULL THEN
    RAISE INFO '%: % (% / %)', what, r, l1, l2;
  ELSE
    RAISE INFO '%: % ERROR: %', what, r, error;
  END IF;
END;
/
CREATE PROCEDURE lob_ref_w(p IN OUT clob, t varchar2) IS BEGIN DBMS_LOB.WRITEAPPEND(p, 1, t); END;
/
CREATE FUNCTION lob_ref_f(p clob) RETURN clob IS BEGIN RETURN p; END;
/
CREATE FUNCTION lob_ref_k RETURN SYS_REFCURSOR IS
  k SYS_REFCURSOR;
BEGIN
  OPEN k FOR SELECT c FROM lob_ref_t WHERE id = 1 FOR UPDATE;
  RETURN k;
END;
/
CREATE PACKAGE lob_ref_p IS
  g1 clob;
  g2 clob;
  PROCEDURE w(t varchar2);
  FUNCTION g RETURN clob;
END;
/
CREATE PACKAGE BODY lob_ref_p IS
  PROCEDURE w(t varchar2) IS BEGIN DBMS_LOB.WRITEAPPEND(g1, 1, t); END;
  FUNCTION g RETURN clob IS BEGIN RETURN g1; END;
END;
/
CREATE PROCEDURE lob_ref_d(p clob DEFAULT lob_ref_p.g) IS
  q clob;
BEGIN
  q := p;
  DBMS_LOB.WRITEAPPEND(q, 1, 'x');
END;
/

DECLARE
  l1 clob;
  l2 clob;
BEGIN
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; l2 := l1;
    DBMS_LOB.WRITEAPPEND(l1, 1, 'x'); DBMS_LOB.WRITEAPPEND(l2, 1, 'y');
    lob_ref_show('assign, append', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('assign, append', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; l2 := l1;
    DBMS_LOB.WRITEAPPEND(l1, 1, 'x'); DBMS_LOB.WRITEAPPEND(l2, 1, 'y');
    DBMS_LOB.WRITEAPPEND(l1, 1, 'z');
    lob_ref_show('assign, append 3', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('assign, append 3', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE;
    SELECT c INTO l2 FROM lob_ref_t WHERE id = 1 FOR UPDATE; DBMS_LOB.WRITEAPPEND(l1, 1, 'x');
    DBMS_LOB.WRITEAPPEND(l2, 1, 'y');
    lob_ref_show('two selects, append', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('two selects, append', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; DBMS_LOB.WRITEAPPEND(l1, 1, 'x');
    l2 := l1; DBMS_LOB.WRITEAPPEND(l2, 1, 'y'); DBMS_LOB.WRITEAPPEND(l1, 1, 'z');
    lob_ref_show('assign after write', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('assign after write', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; l2 := l1;
    DBMS_LOB.WRITEAPPEND(l1, 1, 'x');
    lob_ref_show('value of other', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('value of other', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; l2 := l1;
    DBMS_LOB.WRITE(l1, 2, 1, 'XX'); DBMS_LOB.WRITE(l2, 2, 5, 'YY');
    lob_ref_show('assign, write', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('assign, write', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; l2 := l1;
    DBMS_LOB.WRITE(l1, 2, 12, 'XX'); DBMS_LOB.WRITE(l2, 2, 16, 'YY');
    lob_ref_show('assign, write beyond', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('assign, write beyond', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; l2 := l1; DBMS_LOB.TRIM(l1, 4);
    DBMS_LOB.WRITEAPPEND(l2, 1, 'y');
    lob_ref_show('assign, trim append', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('assign, trim append', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; l2 := l1;
    DBMS_LOB.WRITEAPPEND(l1, 1, 'x'); DBMS_LOB.TRIM(l2, 9);
    lob_ref_show('assign, append trim', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('assign, append trim', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; l2 := l1;
    DBMS_LOB.COPY(l1, to_clob('XX'), 2, 1, 1); DBMS_LOB.COPY(l2, to_clob('YY'), 2, 5, 1);
    lob_ref_show('assign, copy', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('assign, copy', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; l2 := l1;
    DBMS_LOB.APPEND(l1, to_clob('XX')); DBMS_LOB.APPEND(l2, to_clob('YY'));
    lob_ref_show('assign, append lob', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('assign, append lob', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE;
    SELECT c INTO l2 FROM lob_ref_t WHERE id = 1 FOR UPDATE; DBMS_LOB.WRITE(l1, 2, 1, 'XX');
    DBMS_LOB.WRITE(l2, 2, 5, 'YY');
    lob_ref_show('two selects, write', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('two selects, write', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE;
    SELECT c INTO l2 FROM lob_ref_t WHERE id = 1 FOR UPDATE; DBMS_LOB.WRITE(l1, 2, 12, 'XX');
    DBMS_LOB.WRITE(l2, 2, 16, 'YY');
    lob_ref_show('two selects, write beyond', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('two selects, write beyond', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE;
    SELECT c INTO l2 FROM lob_ref_t WHERE id = 1 FOR UPDATE; DBMS_LOB.TRIM(l1, 4);
    DBMS_LOB.WRITEAPPEND(l2, 1, 'y');
    lob_ref_show('two selects, trim append', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('two selects, trim append', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE;
    SELECT c INTO l2 FROM lob_ref_t WHERE id = 1 FOR UPDATE; DBMS_LOB.WRITEAPPEND(l1, 1, 'x');
    DBMS_LOB.TRIM(l2, 9);
    lob_ref_show('two selects, append trim', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('two selects, append trim', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE;
    SELECT c INTO l2 FROM lob_ref_t WHERE id = 1 FOR UPDATE;
    DBMS_LOB.COPY(l1, to_clob('XX'), 2, 1, 1); DBMS_LOB.COPY(l2, to_clob('YY'), 2, 5, 1);
    lob_ref_show('two selects, copy', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('two selects, copy', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE;
    SELECT c INTO l2 FROM lob_ref_t WHERE id = 1 FOR UPDATE; DBMS_LOB.APPEND(l1, to_clob('XX'));
    DBMS_LOB.APPEND(l2, to_clob('YY'));
    lob_ref_show('two selects, append lob', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('two selects, append lob', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; l2 := l1;
    DBMS_LOB.WRITEAPPEND(l1, 1, 'x'); DBMS_LOB.APPEND(l1, l2);
    lob_ref_show('append other', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('append other', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; lob_ref_p.g1 := l1; lob_ref_p.g2 := l1;
    DBMS_LOB.WRITEAPPEND(lob_ref_p.g1, 1, 'x'); DBMS_LOB.WRITEAPPEND(lob_ref_p.g2, 1, 'y');
    DBMS_LOB.WRITEAPPEND(l1, 1, 'z'); l2 := lob_ref_p.g1;
    lob_ref_show('package variables', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('package variables', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO lob_ref_p.g1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; lob_ref_p.g2 := lob_ref_p.g1; lob_ref_p.w('x');
    DBMS_LOB.WRITEAPPEND(lob_ref_p.g2, 1, 'y'); lob_ref_p.w('z'); l1 := lob_ref_p.g1; l2 := lob_ref_p.g2;
    lob_ref_show('package select', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('package select', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    FOR r IN (SELECT c FROM lob_ref_t WHERE id = 1 FOR UPDATE) LOOP l1 := r.c; l2 := r.c;
    DBMS_LOB.WRITEAPPEND(l1, 1, 'x'); DBMS_LOB.WRITEAPPEND(l2, 1, 'y'); END LOOP;
    lob_ref_show('cursor loop', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('cursor loop', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    UPDATE lob_ref_t SET c = 'new' WHERE id = 1 RETURNING c INTO l1; l2 := l1;
    DBMS_LOB.WRITEAPPEND(l1, 1, 'x'); DBMS_LOB.WRITEAPPEND(l2, 1, 'y');
    lob_ref_show('returning', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('returning', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    EXECUTE IMMEDIATE 'SELECT c FROM lob_ref_t WHERE id = 1 FOR UPDATE' INTO l1; l2 := l1;
    DBMS_LOB.WRITEAPPEND(l1, 1, 'x'); DBMS_LOB.WRITEAPPEND(l2, 1, 'y');
    lob_ref_show('dynamic select', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('dynamic select', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; l2 := l1;
    EXECUTE IMMEDIATE 'BEGIN DBMS_LOB.WRITEAPPEND(:1, 1, ''x''); END;' USING IN OUT l1;
    DBMS_LOB.WRITEAPPEND(l2, 1, 'y'); DBMS_LOB.WRITEAPPEND(l1, 1, 'z');
    lob_ref_show('dynamic block', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('dynamic block', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; DBMS_LOB.WRITEAPPEND(l1, 1, 'x');
    UPDATE lob_ref_t SET c = 'new' WHERE id = 1; DBMS_LOB.WRITEAPPEND(l1, 1, 'y');
    lob_ref_show('update between', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('update between', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; DBMS_LOB.WRITEAPPEND(l1, 1, 'x');
    UPDATE lob_ref_t SET c = c || 'U' WHERE id = 1; DBMS_LOB.WRITEAPPEND(l1, 1, 'y');
    lob_ref_show('update itself between', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('update itself between', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; l2 := l1;
    DBMS_LOB.WRITEAPPEND(l1, 1, 'x'); UPDATE lob_ref_t SET c = l1 WHERE id = 1;
    DBMS_LOB.WRITEAPPEND(l2, 1, 'y');
    lob_ref_show('update with variable', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('update with variable', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; l2 := l1;
    DBMS_LOB.WRITEAPPEND(l1, 1, 'x'); UPDATE lob_ref_t SET c = l2 WHERE id = 1;
    lob_ref_show('update from old copy', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('update from old copy', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; l2 := l1;
    DBMS_LOB.WRITEAPPEND(l1, 1, 'x'); UPDATE lob_ref_t SET n = 2 WHERE id = 1;
    DBMS_LOB.WRITEAPPEND(l2, 1, 'y');
    lob_ref_show('update other column', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('update other column', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; UPDATE lob_ref_t SET c = 'new' WHERE id = 1;
    DBMS_LOB.WRITEAPPEND(l1, 1, 'y');
    lob_ref_show('update first', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('update first', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; DELETE FROM lob_ref_t WHERE id = 1;
    DBMS_LOB.WRITEAPPEND(l1, 1, 'y');
    lob_ref_show('row deleted', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('row deleted', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; l2 := l1;
    DBMS_LOB.WRITEAPPEND(l1, 1, 'x'); SAVEPOINT s; DBMS_LOB.WRITEAPPEND(l2, 1, 'y');
    ROLLBACK TO s; DBMS_LOB.WRITEAPPEND(l1, 1, 'z');
    lob_ref_show('savepoint', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('savepoint', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; l2 := l1;
    DBMS_LOB.OPEN(l1, DBMS_LOB.LOB_READWRITE); DBMS_LOB.WRITEAPPEND(l1, 1, 'x');
    DBMS_LOB.WRITEAPPEND(l2, 1, 'y'); DBMS_LOB.CLOSE(l1);
    lob_ref_show('open close', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('open close', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; l2 := l1 || 'q';
    DBMS_LOB.WRITEAPPEND(l2, 1, 'x'); DBMS_LOB.WRITEAPPEND(l1, 1, 'y');
    lob_ref_show('concat breaks', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('concat breaks', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE;
    SELECT c INTO l2 FROM lob_ref_t WHERE id = 2 FOR UPDATE; DBMS_LOB.WRITEAPPEND(l1, 1, 'x');
    DBMS_LOB.WRITEAPPEND(l2, 1, 'y'); DBMS_LOB.WRITEAPPEND(l1, 1, 'z');
    lob_ref_show('two rows', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('two rows', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1; l2 := l1; DBMS_LOB.WRITEAPPEND(l1, 1, 'x');
    DBMS_LOB.WRITEAPPEND(l2, 1, 'y');
    lob_ref_show('no lock', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('no lock', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; l2 := l1;
    DBMS_LOB.WRITEAPPEND(l1, 1, 'x'); COMMIT; DBMS_LOB.WRITEAPPEND(l2, 1, 'y');
    lob_ref_show('commit between', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('commit between', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; l2 := l1;
    DBMS_LOB.WRITEAPPEND(l1, 1, 'x'); COMMIT;
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; DBMS_LOB.WRITEAPPEND(l2, 1, 'y');
    DBMS_LOB.WRITEAPPEND(l1, 1, 'z');
    lob_ref_show('commit, locked again', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('commit, locked again', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; l2 := l1;
    EXECUTE IMMEDIATE 'BEGIN DBMS_LOB.WRITEAPPEND(:1, 1, ''x''); END;' USING IN OUT l1;
    lob_ref_show('block in out', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('block in out', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; l2 := l1;
    EXECUTE IMMEDIATE 'BEGIN DBMS_LOB.WRITEAPPEND(:1, 1, ''x''); END;' USING IN OUT l1;
    DBMS_LOB.WRITEAPPEND(l1, 1, 'z');
    lob_ref_show('block in out, then write', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('block in out, then write', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; l2 := l1;
    EXECUTE IMMEDIATE 'DECLARE q clob := :1; BEGIN DBMS_LOB.WRITEAPPEND(q, 1, ''x''); END;' USING l1;
    DBMS_LOB.WRITEAPPEND(l1, 1, 'z');
    lob_ref_show('block in, local copy', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('block in, local copy', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; l2 := l1;
    EXECUTE IMMEDIATE 'BEGIN :1 := :1; END;' USING IN OUT l1; DBMS_LOB.WRITEAPPEND(l1, 1, 'z');
    lob_ref_show('block in out unchanged', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('block in out unchanged', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; l2 := l1;
    EXECUTE IMMEDIATE 'BEGIN lob_ref_w(:1, ''x''); END;' USING IN OUT l1;
    DBMS_LOB.WRITEAPPEND(l1, 1, 'z');
    lob_ref_show('block calls procedure', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('block calls procedure', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; l2 := l1;
    EXECUTE IMMEDIATE 'CALL lob_ref_w(:1, ''x'')' USING IN OUT l1; DBMS_LOB.WRITEAPPEND(l1, 1, 'z');
    lob_ref_show('dynamic call', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('dynamic call', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    EXECUTE IMMEDIATE 'BEGIN SELECT c INTO :1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; END;' USING OUT l1;
    DBMS_LOB.WRITEAPPEND(l1, 1, 'z');
    lob_ref_show('block out', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('block out', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE;
    EXECUTE IMMEDIATE 'SELECT :1 FROM dual' INTO l2 USING l1; DBMS_LOB.WRITEAPPEND(l2, 1, 'x');
    DBMS_LOB.WRITEAPPEND(l1, 1, 'z');
    lob_ref_show('dynamic select of bind', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('dynamic select of bind', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    EXECUTE IMMEDIATE 'UPDATE lob_ref_t SET n = 3 WHERE id = 1 RETURNING c INTO :1' RETURNING INTO l1;
    DBMS_LOB.WRITEAPPEND(l1, 1, 'z');
    lob_ref_show('dynamic returning', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('dynamic returning', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; l2 := l1; lob_ref_w(l1, 'x');
    DBMS_LOB.WRITEAPPEND(l1, 1, 'z');
    lob_ref_show('stored procedure', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('stored procedure', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; l2 := lob_ref_f(l1);
    DBMS_LOB.WRITEAPPEND(l2, 1, 'x'); DBMS_LOB.WRITEAPPEND(l1, 1, 'z');
    lob_ref_show('function result', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('function result', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; SELECT lob_ref_f(l1) INTO l2 FROM dual;
    DBMS_LOB.WRITEAPPEND(l2, 1, 'x'); DBMS_LOB.WRITEAPPEND(l1, 1, 'z');
    lob_ref_show('select function', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('select function', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; SELECT l1 INTO l2 FROM dual;
    DBMS_LOB.WRITEAPPEND(l2, 1, 'x'); DBMS_LOB.WRITEAPPEND(l1, 1, 'z');
    lob_ref_show('select variable', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('select variable', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; l2 := NVL(l1, 'q');
    DBMS_LOB.WRITEAPPEND(l2, 1, 'x'); DBMS_LOB.WRITEAPPEND(l1, 1, 'z');
    lob_ref_show('nvl', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('nvl', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; l2 := COALESCE(l2, l1);
    DBMS_LOB.WRITEAPPEND(l2, 1, 'x'); DBMS_LOB.WRITEAPPEND(l1, 1, 'z');
    lob_ref_show('coalesce', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('coalesce', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE;
    l2 := CASE WHEN l2 IS NULL THEN l1 ELSE l2 END; DBMS_LOB.WRITEAPPEND(l2, 1, 'x');
    DBMS_LOB.WRITEAPPEND(l1, 1, 'z');
    lob_ref_show('case', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('case', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE;
    SELECT DECODE(1, 1, l1, l2) INTO l2 FROM dual; DBMS_LOB.WRITEAPPEND(l2, 1, 'x');
    DBMS_LOB.WRITEAPPEND(l1, 1, 'z');
    lob_ref_show('decode', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('decode', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; l2 := TO_CLOB(l1);
    DBMS_LOB.WRITEAPPEND(l2, 1, 'x'); DBMS_LOB.WRITEAPPEND(l1, 1, 'z');
    lob_ref_show('to_clob', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('to_clob', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; l2 := CAST(l1 AS clob);
    DBMS_LOB.WRITEAPPEND(l2, 1, 'x'); DBMS_LOB.WRITEAPPEND(l1, 1, 'z');
    lob_ref_show('cast', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('cast', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT NVL(c, 'q') INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE;
    DBMS_LOB.WRITEAPPEND(l1, 1, 'x');
    lob_ref_show('query with nvl', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('query with nvl', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT CASE WHEN n = 1 THEN c END INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE;
    DBMS_LOB.WRITEAPPEND(l1, 1, 'x');
    lob_ref_show('query with case', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('query with case', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_v WHERE id = 1 FOR UPDATE; DBMS_LOB.WRITEAPPEND(l1, 1, 'x');
    lob_ref_show('query of view', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('query of view', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM (SELECT id, c FROM lob_ref_t) WHERE id = 1 FOR UPDATE;
    DBMS_LOB.WRITEAPPEND(l1, 1, 'x');
    lob_ref_show('subquery', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('subquery', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE;
    SELECT (SELECT c FROM lob_ref_t WHERE id = 1) INTO l2 FROM dual;
    DBMS_LOB.WRITEAPPEND(l2, 1, 'x'); DBMS_LOB.WRITEAPPEND(l1, 1, 'z');
    lob_ref_show('scalar subquery', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('scalar subquery', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE;
    WITH w AS (SELECT c FROM lob_ref_t WHERE id = 1) SELECT c INTO l2 FROM w;
    DBMS_LOB.WRITEAPPEND(l2, 1, 'x'); DBMS_LOB.WRITEAPPEND(l1, 1, 'z');
    lob_ref_show('with', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('with', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE;
    SELECT c INTO l2 FROM (SELECT c FROM lob_ref_t WHERE id = 1 UNION ALL SELECT c FROM lob_ref_t WHERE id = 7);
    DBMS_LOB.WRITEAPPEND(l2, 1, 'x'); DBMS_LOB.WRITEAPPEND(l1, 1, 'z');
    lob_ref_show('union all', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('union all', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; DECLARE q clob := l1;
    BEGIN DBMS_LOB.WRITEAPPEND(q, 1, 'x'); END; DBMS_LOB.WRITEAPPEND(l1, 1, 'z');
    lob_ref_show('initial value', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('initial value', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    INSERT INTO lob_ref_t VALUES (3, 1, 'third', NULL) RETURNING c INTO l1;
    DBMS_LOB.WRITEAPPEND(l1, 1, 'x');
    UPDATE lob_ref_t SET c = (SELECT c FROM lob_ref_t WHERE id = 3) WHERE id = 1;
    lob_ref_show('insert returning', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('insert returning', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    UPDATE lob_ref_t SET c = EMPTY_CLOB() WHERE id = 1 RETURNING c INTO l1;
    DBMS_LOB.WRITEAPPEND(l1, 1, 'x'); DBMS_LOB.WRITEAPPEND(l1, 1, 'y');
    lob_ref_show('empty_clob', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('empty_clob', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; l2 := l1;
    DBMS_LOB.WRITEAPPEND(l1, 1, 'x');
    MERGE INTO lob_ref_t t USING dual ON (t.id = 1) WHEN MATCHED THEN UPDATE SET t.n = 9;
    DBMS_LOB.WRITEAPPEND(l2, 1, 'y');
    lob_ref_show('merge between', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('merge between', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; l2 := lob_ref_f(lob_ref_f(l1));
    DBMS_LOB.WRITEAPPEND(l2, 1, 'x'); DBMS_LOB.WRITEAPPEND(l1, 1, 'z');
    lob_ref_show('function of function', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('function of function', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO lob_ref_p.g1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; COMMIT;
    DBMS_LOB.WRITEAPPEND(lob_ref_p.g1, 1, 'x');
    lob_ref_show('package after commit', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('package after commit', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO lob_ref_p.g1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; COMMIT;
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; DBMS_LOB.WRITEAPPEND(lob_ref_p.g1, 1, 'x');
    DBMS_LOB.WRITEAPPEND(l1, 1, 'z');
    lob_ref_show('package after commit, lock', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('package after commit, lock', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE;
    EXECUTE IMMEDIATE 'CALL DBMS_LOB.WRITEAPPEND(:1, 1, ''x'')' USING IN OUT l1;
    DBMS_LOB.WRITEAPPEND(l1, 1, 'z');
    lob_ref_show('dynamic call dbms_lob', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('dynamic call dbms_lob', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO lob_ref_p.g1 FROM lob_ref_t WHERE id = 1 FOR UPDATE;
    EXECUTE IMMEDIATE 'BEGIN DBMS_LOB.WRITEAPPEND(:1, 1, ''x''); END;' USING IN OUT lob_ref_p.g1;
    DBMS_LOB.WRITEAPPEND(lob_ref_p.g1, 1, 'z');
    lob_ref_show('block, package variable', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('block, package variable', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; l2 := l1;
    EXECUTE IMMEDIATE 'BEGIN DBMS_LOB.WRITEAPPEND(:1, 1, ''x''); DBMS_LOB.WRITEAPPEND(:2, 1, ''y''); END;' USING IN OUT l1, IN OUT l2;
    DBMS_LOB.WRITEAPPEND(l1, 1, 'z');
    lob_ref_show('block, two binds', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('block, two binds', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE;
    EXECUTE IMMEDIATE 'BEGIN :1 := :2; END;' USING OUT l2, IN l1;
    DBMS_LOB.WRITEAPPEND(l2, 1, 'x'); DBMS_LOB.WRITEAPPEND(l1, 1, 'z');
    lob_ref_show('block assigns other', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('block assigns other', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE;
    EXECUTE IMMEDIATE 'BEGIN :1 := :1 || ''q''; END;' USING IN OUT l1;
    DBMS_LOB.WRITEAPPEND(l1, 1, 'z');
    lob_ref_show('block makes temporary', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('block makes temporary', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE;
    BEGIN EXECUTE IMMEDIATE 'BEGIN DBMS_LOB.WRITEAPPEND(:1, 1, ''x''); RAISE NO_DATA_FOUND; END;' USING IN OUT l1;
    EXCEPTION WHEN NO_DATA_FOUND THEN NULL; END; DBMS_LOB.WRITEAPPEND(l1, 1, 'z');
    lob_ref_show('block error handled', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('block error handled', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE;
    EXECUTE IMMEDIATE 'SELECT lob_ref_f(:1) FROM dual' INTO l2 USING l1;
    DBMS_LOB.WRITEAPPEND(l2, 1, 'x'); DBMS_LOB.WRITEAPPEND(l1, 1, 'z');
    lob_ref_show('query bind in procedure', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('query bind in procedure', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE;
    INSERT INTO lob_ref_t VALUES (3, 1, l1, NULL) RETURNING c INTO l2;
    DBMS_LOB.WRITEAPPEND(l2, 1, 'x'); DBMS_LOB.WRITEAPPEND(l1, 1, 'z');
    lob_ref_show('insert of variable', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('insert of variable', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; l2 := NVL2(l1, l1, l2);
    DBMS_LOB.WRITEAPPEND(l2, 1, 'x'); DBMS_LOB.WRITEAPPEND(l1, 1, 'z');
    lob_ref_show('nvl2', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('nvl2', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT COALESCE(c, 'q') INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE;
    DBMS_LOB.WRITEAPPEND(l1, 1, 'x');
    lob_ref_show('query with coalesce', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('query with coalesce', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT DECODE(n, 1, c) INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE;
    DBMS_LOB.WRITEAPPEND(l1, 1, 'x');
    lob_ref_show('query with decode', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('query with decode', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT NVL2(c, c, 'q') INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE;
    DBMS_LOB.WRITEAPPEND(l1, 1, 'x');
    lob_ref_show('query with nvl2', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('query with nvl2', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT TO_CLOB(c) INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE;
    DBMS_LOB.WRITEAPPEND(l1, 1, 'x');
    lob_ref_show('query with to_clob', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('query with to_clob', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT CAST(c AS clob) INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE;
    DBMS_LOB.WRITEAPPEND(l1, 1, 'x');
    lob_ref_show('query with cast', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('query with cast', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; l1 := l1 || 'q';
    DBMS_LOB.WRITEAPPEND(l1, 1, 'x');
    lob_ref_show('temp: concat', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('temp: concat', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; l2 := SUBSTR(l1, 2);
    DBMS_LOB.WRITEAPPEND(l2, 1, 'x');
    lob_ref_show('temp: substr', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('temp: substr', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; l2 := DBMS_LOB.SUBSTR(l1, 3, 1);
    DBMS_LOB.WRITEAPPEND(l2, 1, 'x');
    lob_ref_show('temp: dbms_lob.substr', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('temp: dbms_lob.substr', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; l2 := UPPER(l1);
    DBMS_LOB.WRITEAPPEND(l2, 1, 'x');
    lob_ref_show('temp: upper', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('temp: upper', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; l2 := REPLACE(l1, 'a', 'b');
    DBMS_LOB.WRITEAPPEND(l2, 1, 'x');
    lob_ref_show('temp: replace', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('temp: replace', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; DBMS_LOB.CREATETEMPORARY(l1, TRUE);
    DBMS_LOB.WRITEAPPEND(l1, 1, 'x');
    lob_ref_show('temp: createtemporary', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('temp: createtemporary', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; DBMS_LOB.CREATETEMPORARY(l2, TRUE);
    DBMS_LOB.APPEND(l2, l1); DBMS_LOB.WRITEAPPEND(l2, 1, 'x');
    lob_ref_show('temp: copied', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('temp: copied', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c || 'q', SUBSTR(c, 2) INTO l1, l2 FROM lob_ref_t WHERE id = 1;
    DBMS_LOB.WRITEAPPEND(l1, 1, 'x'); DBMS_LOB.WRITEAPPEND(l2, 1, 'y');
    lob_ref_show('temp: in query', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('temp: in query', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE;
    EXECUTE IMMEDIATE 'DECLARE q clob := :1 || ''q''; BEGIN DBMS_LOB.WRITEAPPEND(q, 1, ''x''); :2 := q; END;' USING l1, OUT l2;
    DBMS_LOB.WRITEAPPEND(l2, 1, 'y');
    lob_ref_show('temp: block', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('temp: block', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    l1 := NULL; l1 := 'q'; DBMS_LOB.WRITEAPPEND(l1, 1, 'x');
    lob_ref_show('temp: null', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('temp: null', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; l2 := lob_ref_f(lob_ref_f(lob_ref_f(l1)));
    DBMS_LOB.WRITEAPPEND(l2, 1, 'x'); DBMS_LOB.WRITEAPPEND(l1, 1, 'z');
    lob_ref_show('nested calls', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('nested calls', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO lob_ref_p.g1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; lob_ref_d;
    DBMS_LOB.WRITEAPPEND(lob_ref_p.g1, 1, 'z');
    lob_ref_show('default, stored', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('default, stored', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO lob_ref_p.g1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; lob_ref_d(lob_ref_f(lob_ref_p.g1));
    DBMS_LOB.WRITEAPPEND(lob_ref_p.g1, 1, 'z');
    lob_ref_show('default, function', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('default, function', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO lob_ref_p.g1 FROM lob_ref_t WHERE id = 1 FOR UPDATE;
    DECLARE TYPE r_t IS RECORD (a clob := lob_ref_p.g1, n integer); r r_t;
    BEGIN DBMS_LOB.WRITEAPPEND(r.a, 1, 'x'); END; DBMS_LOB.WRITEAPPEND(lob_ref_p.g1, 1, 'z');
    lob_ref_show('default of a field', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('default of a field', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO lob_ref_p.g1 FROM lob_ref_t WHERE id = 1 FOR UPDATE;
    DECLARE TYPE r_t IS RECORD (a clob := lob_ref_p.g1, n integer); TYPE t_t IS TABLE OF r_t;
    t t_t := t_t(); BEGIN t.EXTEND; DBMS_LOB.WRITEAPPEND(t(1).a, 1, 'x'); END;
    DBMS_LOB.WRITEAPPEND(lob_ref_p.g1, 1, 'z');
    lob_ref_show('default of an element', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('default of an element', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO lob_ref_p.g1 FROM lob_ref_t WHERE id = 1 FOR UPDATE;
    DECLARE TYPE r_t IS RECORD (a clob := lob_ref_p.g1, n integer);
    TYPE t_t IS TABLE OF r_t INDEX BY BINARY_INTEGER; t t_t; BEGIN t(1).n := 1;
    DBMS_LOB.WRITEAPPEND(t(1).a, 1, 'x'); END; DBMS_LOB.WRITEAPPEND(lob_ref_p.g1, 1, 'z');
    lob_ref_show('default, other field set', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('default, other field set', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO lob_ref_p.g1 FROM lob_ref_t WHERE id = 1 FOR UPDATE;
    DECLARE CURSOR k(p clob DEFAULT lob_ref_p.g1) IS SELECT p FROM dual; BEGIN OPEN k;
    FETCH k INTO l1; CLOSE k; DBMS_LOB.WRITEAPPEND(l1, 1, 'x'); END;
    DBMS_LOB.WRITEAPPEND(lob_ref_p.g1, 1, 'z');
    lob_ref_show('default of a cursor', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('default of a cursor', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE;
    EXECUTE IMMEDIATE 'SELECT :1 || ''q'' FROM dual' INTO l2 USING l1;
    DBMS_LOB.WRITEAPPEND(l2, 1, 'x'); DBMS_LOB.WRITEAPPEND(l1, 1, 'z');
    lob_ref_show('temp: dynamic function', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('temp: dynamic function', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE;
    EXECUTE IMMEDIATE 'BEGIN lob_ref_d(:1); END;' USING l1; DBMS_LOB.WRITEAPPEND(l1, 1, 'z');
    lob_ref_show('dynamic function writes', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('dynamic function writes', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE;
    EXECUTE IMMEDIATE 'CALL lob_ref_d(:1)' USING l1; DBMS_LOB.WRITEAPPEND(l1, 1, 'z');
    lob_ref_show('dynamic call writes', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('dynamic call writes', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO lob_ref_p.g1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; SELECT lob_ref_p.g1 INTO l1 FROM dual;
    DBMS_LOB.WRITEAPPEND(l1, 1, 'x'); DBMS_LOB.WRITEAPPEND(lob_ref_p.g1, 1, 'z');
    lob_ref_show('package variable in query', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('package variable in query', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO lob_ref_p.g1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; l1 := lob_ref_p.g;
    DBMS_LOB.WRITEAPPEND(l1, 1, 'x'); DBMS_LOB.WRITEAPPEND(lob_ref_p.g1, 1, 'z');
    lob_ref_show('package function', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('package function', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO lob_ref_p.g1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; SELECT lob_ref_p.g INTO l1 FROM dual;
    DBMS_LOB.WRITEAPPEND(l1, 1, 'x'); DBMS_LOB.WRITEAPPEND(lob_ref_p.g1, 1, 'z');
    lob_ref_show('package function in query', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('package function in query', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; l2 := GREATEST(l1, l1);
    DBMS_LOB.WRITEAPPEND(l2, 1, 'x'); DBMS_LOB.WRITEAPPEND(l1, 1, 'z');
    lob_ref_show('nullif', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('nullif', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE;
    BEGIN EXECUTE IMMEDIATE 'BEGIN DBMS_LOB.WRITEAPPEND(:1, 1, ''x''); END;' USING IN OUT l1;
    RAISE NO_DATA_FOUND; EXCEPTION WHEN NO_DATA_FOUND THEN NULL; END;
    SELECT lob_ref_f(l1) INTO l2 FROM dual; DBMS_LOB.WRITEAPPEND(l1, 1, 'z');
    lob_ref_show('exception after block', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('exception after block', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    EXECUTE IMMEDIATE 'BEGIN UPDATE lob_ref_t SET n = 2 WHERE id = 1 RETURNING c INTO :1; END;' USING OUT l1;
    DBMS_LOB.WRITEAPPEND(l1, 1, 'z');
    lob_ref_show('returning in block', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('returning in block', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    l2 := (SELECT c FROM lob_ref_t WHERE id = 1); DBMS_LOB.WRITEAPPEND(l2, 1, 'x');
    lob_ref_show('subquery in expression', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('subquery in expression', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    l2 := (SELECT c || 'q' FROM lob_ref_t WHERE id = 1); DBMS_LOB.WRITEAPPEND(l2, 1, 'x');
    lob_ref_show('temp: subquery in expression', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('temp: subquery in expression', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    l2 := lob_ref_f((SELECT c FROM lob_ref_t WHERE id = 1)); DBMS_LOB.WRITEAPPEND(l2, 1, 'x');
    lob_ref_show('function of subquery', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('function of subquery', l1, l2, SQLERRM); END;
END;
/

DECLARE
  l1 clob;
  l2 clob;
  n integer := 2;
BEGIN
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; l2 := l1; DBMS_LOB.ERASE(l1, n, 1);
    DBMS_LOB.ERASE(l2, n, 5);
    lob_ref_show('assign, erase', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('assign, erase', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE;
    SELECT c INTO l2 FROM lob_ref_t WHERE id = 1 FOR UPDATE; DBMS_LOB.ERASE(l1, n, 1);
    DBMS_LOB.ERASE(l2, n, 5);
    lob_ref_show('two selects, erase', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('two selects, erase', l1, l2, SQLERRM); END;
END;
/

DECLARE
  l1 clob;
  l2 clob;
  PROCEDURE w(p IN OUT clob, t varchar2) IS BEGIN DBMS_LOB.WRITEAPPEND(p, 1, t); END;
BEGIN
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; l2 := l1; w(l1, 'x');
    DBMS_LOB.WRITEAPPEND(l1, 1, 'y'); DBMS_LOB.WRITEAPPEND(l2, 1, 'z');
    lob_ref_show('in out, caller', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('in out, caller', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; l2 := l1; w(l1, 'x'); w(l2, 'y');
    w(l1, 'z');
    lob_ref_show('in out, twice', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('in out, twice', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; l2 := l1;
    DBMS_LOB.WRITEAPPEND(l2, 1, 'x'); w(l1, 'y'); DBMS_LOB.WRITEAPPEND(l2, 1, 'z');
    lob_ref_show('in out, caller first', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('in out, caller first', l1, l2, SQLERRM); END;
END;
/

DECLARE
  l1 clob;
  l2 clob;
  PROCEDURE w(p IN OUT NOCOPY clob, t varchar2) IS BEGIN DBMS_LOB.WRITEAPPEND(p, 1, t); END;
BEGIN
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; l2 := l1; w(l1, 'x');
    DBMS_LOB.WRITEAPPEND(l1, 1, 'y'); DBMS_LOB.WRITEAPPEND(l2, 1, 'z');
    lob_ref_show('nocopy, caller', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('nocopy, caller', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; l2 := l1; w(l1, 'x'); w(l2, 'y');
    w(l1, 'z');
    lob_ref_show('nocopy, twice', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('nocopy, twice', l1, l2, SQLERRM); END;
END;
/

DECLARE
  l1 clob;
  l2 clob;
  PROCEDURE w(p IN clob, t varchar2) IS q clob; BEGIN q := p; DBMS_LOB.WRITEAPPEND(q, 1, t);
  END;
BEGIN
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; l2 := l1; w(l1, 'x');
    DBMS_LOB.WRITEAPPEND(l1, 1, 'y'); DBMS_LOB.WRITEAPPEND(l2, 1, 'z');
    lob_ref_show('in, copy, caller', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('in, copy, caller', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; l2 := l1; w(l1, 'x'); w(l2, 'y');
    w(l1, 'z');
    lob_ref_show('in, copy, twice', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('in, copy, twice', l1, l2, SQLERRM); END;
END;
/

DECLARE
  l1 clob;
  l2 clob;
  PROCEDURE w(p IN OUT clob, q IN OUT clob) IS BEGIN DBMS_LOB.WRITEAPPEND(p, 1, 'x');
  DBMS_LOB.WRITEAPPEND(q, 1, 'y'); DBMS_LOB.WRITEAPPEND(p, 1, 'z'); END;
BEGIN
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; l2 := l1; w(l1, l2);
    lob_ref_show('in out, two names', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('in out, two names', l1, l2, SQLERRM); END;
END;
/

DECLARE
  l1 clob;
  l2 clob;
  FUNCTION f(p clob) RETURN clob IS BEGIN RETURN p; END;
BEGIN
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; l2 := f(l1);
    DBMS_LOB.WRITEAPPEND(l1, 1, 'x'); DBMS_LOB.WRITEAPPEND(l2, 1, 'y');
    lob_ref_show('function', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('function', l1, l2, SQLERRM); END;
END;
/

DECLARE
  l1 clob;
  l2 clob;
  FUNCTION f RETURN clob IS q clob; BEGIN SELECT c INTO q FROM lob_ref_t WHERE id = 1 FOR UPDATE;
  RETURN q; END;
BEGIN
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; l2 := f;
    DBMS_LOB.WRITEAPPEND(l1, 1, 'x'); DBMS_LOB.WRITEAPPEND(l2, 1, 'y');
    lob_ref_show('function selects', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('function selects', l1, l2, SQLERRM); END;
END;
/

DECLARE
  l1 clob;
  l2 clob;
  TYPE r_t IS RECORD (a clob, b clob);
  r r_t;
BEGIN
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; r.a := l1; r.b := l1;
    DBMS_LOB.WRITEAPPEND(r.a, 1, 'x'); DBMS_LOB.WRITEAPPEND(r.b, 1, 'y'); l1 := r.a; l2 := r.b;
    lob_ref_show('record fields', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('record fields', l1, l2, SQLERRM); END;
END;
/

DECLARE
  l1 clob;
  l2 clob;
  TYPE r_t IS RECORD (a clob, b clob);
  r r_t;
  s r_t;
BEGIN
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c, c INTO r FROM lob_ref_t WHERE id = 1 FOR UPDATE; s := r;
    DBMS_LOB.WRITEAPPEND(r.a, 1, 'x'); DBMS_LOB.WRITEAPPEND(r.b, 1, 'y');
    DBMS_LOB.WRITEAPPEND(s.a, 1, 'z'); l1 := r.a; l2 := s.a;
    lob_ref_show('record copied', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('record copied', l1, l2, SQLERRM); END;
END;
/

DECLARE
  l1 clob;
  l2 clob;
  r lob_ref_t%ROWTYPE;
BEGIN
  BEGIN
    lob_ref_start(l1, l2);
    SELECT * INTO r FROM lob_ref_t WHERE id = 1 FOR UPDATE; l2 := r.c;
    DBMS_LOB.WRITEAPPEND(r.c, 1, 'x'); DBMS_LOB.WRITEAPPEND(l2, 1, 'y'); l1 := r.c;
    lob_ref_show('rowtype', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('rowtype', l1, l2, SQLERRM); END;
END;
/

DECLARE
  l1 clob;
  l2 clob;
  TYPE t_t IS TABLE OF clob INDEX BY BINARY_INTEGER;
  t t_t;
BEGIN
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; t(1) := l1; t(2) := l1;
    DBMS_LOB.WRITEAPPEND(t(1), 1, 'x'); DBMS_LOB.WRITEAPPEND(t(2), 1, 'y'); l1 := t(1);
    l2 := t(2);
    lob_ref_show('elements', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('elements', l1, l2, SQLERRM); END;
END;
/

DECLARE
  l1 clob;
  l2 clob;
  TYPE t_t IS TABLE OF clob;
  t t_t;
  u t_t;
BEGIN
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c BULK COLLECT INTO t FROM lob_ref_t WHERE id = 1 FOR UPDATE; u := t;
    DBMS_LOB.WRITEAPPEND(t(1), 1, 'x'); DBMS_LOB.WRITEAPPEND(u(1), 1, 'y'); l1 := t(1);
    l2 := u(1);
    lob_ref_show('bulk collect', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('bulk collect', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; l2 := l1; t := t_t(l1, l2);
    DBMS_LOB.WRITEAPPEND(t(1), 1, 'x'); DBMS_LOB.WRITEAPPEND(t(2), 1, 'y');
    DBMS_LOB.WRITEAPPEND(l1, 1, 'z');
    lob_ref_show('constructor, both', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('constructor, both', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; t := t_t('q', l1, NULL);
    DBMS_LOB.WRITEAPPEND(t(2), 1, 'x'); DBMS_LOB.WRITEAPPEND(l1, 1, 'z');
    DBMS_LOB.WRITEAPPEND(t(1), 1, 'w'); l2 := t(1);
    lob_ref_show('constructor, mixed', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('constructor, mixed', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; t := t_t(l1, 'q'); u := t_t(t(2), t(1));
    DBMS_LOB.WRITEAPPEND(u(2), 1, 'x'); DBMS_LOB.WRITEAPPEND(l1, 1, 'z');
    lob_ref_show('constructor of elements', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('constructor of elements', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; t := t_t(lob_ref_f(l1));
    DBMS_LOB.WRITEAPPEND(t(1), 1, 'x'); DBMS_LOB.WRITEAPPEND(l1, 1, 'z');
    lob_ref_show('constructor of function', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('constructor of function', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE;
    t := t_t(CASE WHEN 1 = 1 THEN l1 ELSE l2 END); DBMS_LOB.WRITEAPPEND(t(1), 1, 'x');
    DBMS_LOB.WRITEAPPEND(l1, 1, 'z');
    lob_ref_show('constructor of case', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('constructor of case', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; t := t_t(l1); t.EXTEND; t(2) := t(1);
    t.EXTEND(1, 1); DBMS_LOB.WRITEAPPEND(t(2), 1, 'x'); DBMS_LOB.WRITEAPPEND(t(3), 1, 'y');
    DBMS_LOB.WRITEAPPEND(l1, 1, 'z');
    lob_ref_show('extend', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('extend', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; t := t_t(l1); u := t_t('q');
    t := t MULTISET UNION ALL u; DBMS_LOB.WRITEAPPEND(t(1), 1, 'x');
    DBMS_LOB.WRITEAPPEND(l1, 1, 'z');
    lob_ref_show('multiset', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('multiset', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    UPDATE lob_ref_t SET n = 2 WHERE id = 1 RETURNING c BULK COLLECT INTO t;
    DBMS_LOB.WRITEAPPEND(t(1), 1, 'x');
    lob_ref_show('bulk returning', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('bulk returning', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; t := t_t(l1);
    DBMS_LOB.WRITEAPPEND(t(1), 1, 'x');
    FORALL i IN 1 .. 1 UPDATE lob_ref_t SET c = t(i) WHERE id = 2; DBMS_LOB.WRITEAPPEND(l1, 1, 'z');
    lob_ref_show('forall update', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('forall update', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; t := t_t(l1);
    EXECUTE IMMEDIATE 'BEGIN DBMS_LOB.WRITEAPPEND(:1, 1, ''x''); END;' USING IN OUT t(1);
    DBMS_LOB.WRITEAPPEND(t(1), 1, 'z');
    lob_ref_show('block, element', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('block, element', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; t := t_t(l1 || 'q', SUBSTR(l1, 2), 'r');
    DBMS_LOB.WRITEAPPEND(t(1), 1, 'x'); DBMS_LOB.WRITEAPPEND(t(2), 1, 'y');
    DBMS_LOB.WRITEAPPEND(t(3), 1, 'w'); l2 := t(1);
    lob_ref_show('temp: constructor', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('temp: constructor', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; t := t_t(l1); u := t_t(t(1) || 'q');
    DBMS_LOB.WRITEAPPEND(u(1), 1, 'x'); l2 := u(1);
    lob_ref_show('temp: element', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('temp: element', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; t := t_t(l1);
    t := t MULTISET UNION ALL t_t('q'); DBMS_LOB.WRITEAPPEND(t(2), 1, 'x');
    DBMS_LOB.WRITEAPPEND(l1, 1, 'z');
    lob_ref_show('set', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('set', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE;
    t := t_t('q') MULTISET UNION ALL t_t(l1); DBMS_LOB.WRITEAPPEND(t(2), 1, 'x');
    DBMS_LOB.WRITEAPPEND(l1, 1, 'z');
    lob_ref_show('multiset of constructors', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('multiset of constructors', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE;
    t := t_t('q') MULTISET UNION ALL t_t('r'); DBMS_LOB.WRITEAPPEND(t(2), 1, 'x');
    DBMS_LOB.WRITEAPPEND(l1, 1, 'z');
    lob_ref_show('temp: multiset', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('temp: multiset', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; t := t_t(l1, l1);
    FOR i IN 1 .. t.COUNT LOOP DBMS_LOB.WRITEAPPEND(t(i), 1, 'x'); END LOOP;
    DBMS_LOB.WRITEAPPEND(l1, 1, 'z');
    lob_ref_show('loop over elements', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('loop over elements', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; l2 := 'q'; t := t_t(l1, l2);
    DBMS_LOB.WRITEAPPEND(t(2), 1, 'x'); DBMS_LOB.WRITEAPPEND(l2, 1, 'y');
    DBMS_LOB.WRITEAPPEND(l1, 1, 'z');
    lob_ref_show('temp: from two', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('temp: from two', l1, l2, SQLERRM); END;
END;
/

DECLARE
  l1 clob;
  l2 clob;
  CURSOR k IS SELECT c FROM lob_ref_t WHERE id = 1 FOR UPDATE;
BEGIN
  BEGIN
    lob_ref_start(l1, l2);
    OPEN k; FETCH k INTO l1; l2 := l1; DBMS_LOB.WRITEAPPEND(l1, 1, 'x');
    DBMS_LOB.WRITEAPPEND(l2, 1, 'y'); CLOSE k;
    lob_ref_show('cursor', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('cursor', l1, l2, SQLERRM); END;
END;
/

DECLARE
  l1 clob;
  l2 clob;
  n integer := 0;
BEGIN
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; l2 := l1;
    DBMS_LOB.WRITEAPPEND(l1, 1, 'x'); BEGIN DBMS_LOB.WRITEAPPEND(l2, 1, 'y'); n := 1 / n;
    EXCEPTION WHEN ZERO_DIVIDE THEN NULL; END; DBMS_LOB.WRITEAPPEND(l2, 1, 'z');
    lob_ref_show('handled error', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('handled error', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; l2 := l1;
    DBMS_LOB.WRITEAPPEND(l1, 1, 'x'); BEGIN DBMS_LOB.WRITEAPPEND(l2, 1, 'y');
    n := MOD(1, n) + to_number('q'); EXCEPTION WHEN OTHERS THEN NULL; END;
    DBMS_LOB.WRITEAPPEND(l2, 1, 'z');
    lob_ref_show('handled error', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('handled error', l1, l2, SQLERRM); END;
END;
/

DECLARE
  l1 clob;
  l2 clob;
  k SYS_REFCURSOR;
BEGIN
  BEGIN
    lob_ref_start(l1, l2);
    OPEN k FOR SELECT c FROM lob_ref_t WHERE id = 1 FOR UPDATE; FETCH k INTO l1; l2 := l1; CLOSE k;
    DBMS_LOB.WRITEAPPEND(l1, 1, 'x'); DBMS_LOB.WRITEAPPEND(l2, 1, 'y');
    lob_ref_show('ref cursor', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('ref cursor', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    k := lob_ref_k; FETCH k INTO l1; CLOSE k; DBMS_LOB.WRITEAPPEND(l1, 1, 'x');
    lob_ref_show('ref cursor of function', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('ref cursor of function', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    OPEN k FOR 'SELECT c FROM lob_ref_t WHERE id = :1 FOR UPDATE' USING 1; FETCH k INTO l1; l2 := l1;
    CLOSE k; DBMS_LOB.WRITEAPPEND(l1, 1, 'x'); DBMS_LOB.WRITEAPPEND(l2, 1, 'y');
    lob_ref_show('ref cursor, text', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('ref cursor, text', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE;
    OPEN k FOR 'SELECT :1 FROM dual' USING l1; FETCH k INTO l2; CLOSE k;
    DBMS_LOB.WRITEAPPEND(l2, 1, 'x'); DBMS_LOB.WRITEAPPEND(l1, 1, 'z');
    lob_ref_show('cursor bind', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('cursor bind', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE;
    OPEN k FOR 'SELECT lob_ref_f(:1) FROM dual' USING l1; FETCH k INTO l2; CLOSE k;
    DBMS_LOB.WRITEAPPEND(l2, 1, 'x');
    lob_ref_show('cursor with function', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('cursor with function', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    l1 := 'q'; OPEN k FOR 'SELECT lob_ref_f(:1) FROM dual' USING l1; FETCH k INTO l2; CLOSE k;
    DBMS_LOB.WRITEAPPEND(l2, 1, 'x');
    lob_ref_show('temp: cursor with function', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('temp: cursor with function', l1, l2, SQLERRM); END;
END;
/

DECLARE
  l1 clob;
  l2 clob;
  CURSOR k IS SELECT c FROM lob_ref_t WHERE id = 1 FOR UPDATE;
  TYPE t_t IS TABLE OF clob;
  t t_t;
BEGIN
  BEGIN
    lob_ref_start(l1, l2);
    OPEN k; FETCH k BULK COLLECT INTO t; CLOSE k; DBMS_LOB.WRITEAPPEND(t(1), 1, 'x');
    l1 := t(1); DBMS_LOB.WRITEAPPEND(l1, 1, 'y');
    lob_ref_show('fetch bulk', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('fetch bulk', l1, l2, SQLERRM); END;
END;
/

DECLARE
  l1 clob;
  l2 clob;
  TYPE t_t IS TABLE OF lob_ref_t%ROWTYPE;
  t t_t;
  r lob_ref_t%ROWTYPE;
BEGIN
  BEGIN
    lob_ref_start(l1, l2);
    SELECT * BULK COLLECT INTO t FROM lob_ref_t WHERE id = 1 FOR UPDATE;
    DBMS_LOB.WRITEAPPEND(t(1).c, 1, 'x'); r := t(1); DBMS_LOB.WRITEAPPEND(r.c, 1, 'y');
    l1 := r.c; DBMS_LOB.WRITEAPPEND(l1, 1, 'z');
    lob_ref_show('table of records', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('table of records', l1, l2, SQLERRM); END;
END;
/

DECLARE
  l1 clob;
  l2 clob;
  PROCEDURE w IS BEGIN DBMS_LOB.WRITEAPPEND(l1, 1, 'x'); END;
BEGIN
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; w; DBMS_LOB.WRITEAPPEND(l1, 1, 'z');
    lob_ref_show('nested subprogram', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('nested subprogram', l1, l2, SQLERRM); END;
END;
/

DECLARE
  l1 clob;
  l2 clob;
  r lob_ref_t%ROWTYPE;
  PROCEDURE w(p IN OUT lob_ref_t%ROWTYPE) IS BEGIN DBMS_LOB.WRITEAPPEND(p.c, 1, 'x'); END;
BEGIN
  BEGIN
    lob_ref_start(l1, l2);
    SELECT * INTO r FROM lob_ref_t WHERE id = 1 FOR UPDATE; w(r); DBMS_LOB.WRITEAPPEND(r.c, 1, 'z');
    lob_ref_show('record argument', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('record argument', l1, l2, SQLERRM); END;
END;
/

DECLARE
  l1 clob;
  l2 clob;
  TYPE t_t IS TABLE OF clob;
  t t_t;
  PROCEDURE w(p IN OUT t_t) IS BEGIN DBMS_LOB.WRITEAPPEND(p(1), 1, 'x'); END;
BEGIN
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c BULK COLLECT INTO t FROM lob_ref_t WHERE id = 1 FOR UPDATE; w(t);
    DBMS_LOB.WRITEAPPEND(t(1), 1, 'z');
    lob_ref_show('table argument', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('table argument', l1, l2, SQLERRM); END;
END;
/

DECLARE
  l1 clob;
  l2 clob;
  TYPE t_t IS TABLE OF clob;
  t t_t;
BEGIN
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; t := t_t(l1, l1);
    DBMS_LOB.WRITEAPPEND(t(1), 1, 'x'); DBMS_LOB.WRITEAPPEND(t(2), 1, 'y');
    DBMS_LOB.WRITEAPPEND(l1, 1, 'z');
    lob_ref_show('constructor', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('constructor', l1, l2, SQLERRM); END;
END;
/

DECLARE
  l1 clob;
  l2 clob;
  PROCEDURE w(p OUT clob) IS BEGIN SELECT c INTO p FROM lob_ref_t WHERE id = 1 FOR UPDATE; END;
BEGIN
  BEGIN
    lob_ref_start(l1, l2);
    w(l1); DBMS_LOB.WRITEAPPEND(l1, 1, 'z');
    lob_ref_show('out parameter', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('out parameter', l1, l2, SQLERRM); END;
END;
/

DECLARE
  l1 clob;
  l2 clob;
  n integer;
BEGIN
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; DBMS_LOB.WRITEAPPEND(l1, 1, 'x');
    SELECT DBMS_LOB.GETLENGTH(c) INTO n FROM lob_ref_t WHERE id = 1; l2 := n;
    lob_ref_show('write, then SQL reads', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('write, then SQL reads', l1, l2, SQLERRM); END;
END;
/

DECLARE
  l1 clob;
  l2 clob;
  TYPE t_t IS TABLE OF clob;
  t t_t;
  u t_t;
  TYPE r_t IS RECORD (a clob, n integer, b clob);
  r r_t;
  s r_t;
BEGIN
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; r.a := l1; t := t_t(r.a);
    DBMS_LOB.WRITEAPPEND(t(1), 1, 'x'); DBMS_LOB.WRITEAPPEND(l1, 1, 'z');
    lob_ref_show('constructor of field', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('constructor of field', l1, l2, SQLERRM); END;
END;
/

DECLARE
  l1 clob;
  l2 clob;
  TYPE t_t IS TABLE OF clob;
  TYPE n_t IS TABLE OF t_t;
  n n_t;
  t t_t;
BEGIN
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; n := n_t(t_t(l1), t_t('q'));
    DBMS_LOB.WRITEAPPEND(n(1)(1), 1, 'x'); DBMS_LOB.WRITEAPPEND(l1, 1, 'z');
    lob_ref_show('nested constructor', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('nested constructor', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; t := t_t(l1); n := n_t(t);
    DBMS_LOB.WRITEAPPEND(n(1)(1), 1, 'x'); DBMS_LOB.WRITEAPPEND(l1, 1, 'z');
    lob_ref_show('nested assignment', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('nested assignment', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; n := n_t(t_t('q')); n(1) := t_t(l1);
    DBMS_LOB.WRITEAPPEND(n(1)(1), 1, 'x'); DBMS_LOB.WRITEAPPEND(l1, 1, 'z');
    lob_ref_show('nested element', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('nested element', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; n := n_t(t_t('q', l1), t_t(l1));
    t := n(1); DBMS_LOB.WRITEAPPEND(t(2), 1, 'x'); DBMS_LOB.WRITEAPPEND(l1, 1, 'z');
    lob_ref_show('nested elements', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('nested elements', l1, l2, SQLERRM); END;
END;
/

DECLARE
  l1 clob;
  l2 clob;
  TYPE r_t IS RECORD (a clob, n integer);
  TYPE t_t IS TABLE OF r_t;
  t t_t;
  r r_t;
BEGIN
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; r.a := l1; t := t_t(r);
    DBMS_LOB.WRITEAPPEND(t(1).a, 1, 'x'); DBMS_LOB.WRITEAPPEND(l1, 1, 'z');
    lob_ref_show('table of records', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('table of records', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; r.a := l1; r.n := 1; t := t_t(r, r);
    DBMS_LOB.WRITEAPPEND(t(2).a, 1, 'x'); DBMS_LOB.WRITEAPPEND(l1, 1, 'z');
    lob_ref_show('record variable in table', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('record variable in table', l1, l2, SQLERRM); END;
END;
/

DECLARE
  l1 clob;
  l2 clob;
  TYPE r_t IS RECORD (a clob, n integer, b clob);
  r r_t;
  s r_t;
BEGIN
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; r.b := l1; s := r;
    DBMS_LOB.WRITEAPPEND(s.b, 1, 'x'); DBMS_LOB.WRITEAPPEND(r.b, 1, 'y');
    DBMS_LOB.WRITEAPPEND(l1, 1, 'z');
    lob_ref_show('record assigned', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('record assigned', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; r.a := l1;
    EXECUTE IMMEDIATE 'BEGIN DBMS_LOB.WRITEAPPEND(:1, 1, ''x''); END;' USING IN OUT r.a;
    DBMS_LOB.WRITEAPPEND(r.a, 1, 'z');
    lob_ref_show('block, record field', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('block, record field', l1, l2, SQLERRM); END;
END;
/

DECLARE
  l1 clob;
  l2 clob;
  o lob_ref_o;
BEGIN
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; o := lob_ref_o(1, l1);
    DBMS_LOB.WRITEAPPEND(o.c, 1, 'x'); DBMS_LOB.WRITEAPPEND(l1, 1, 'z');
    lob_ref_show('object', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('object', l1, l2, SQLERRM); END;
END;
/

DECLARE
  l1 clob;
  l2 clob;
  TYPE t_t IS TABLE OF clob;
  t t_t;
  u t_t;
  FUNCTION f(p clob) RETURN t_t IS BEGIN RETURN t_t(p); END;
BEGIN
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; t := f(l1);
    DBMS_LOB.WRITEAPPEND(t(1), 1, 'x'); DBMS_LOB.WRITEAPPEND(l1, 1, 'z');
    lob_ref_show('function returns table', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('function returns table', l1, l2, SQLERRM); END;
END;
/

DECLARE
  l1 clob;
  l2 clob;
  TYPE r_t IS RECORD (a clob, n integer, b clob);
  r r_t;
  s r_t;
  FUNCTION f(p clob) RETURN r_t IS q r_t; BEGIN q.a := p; RETURN q; END;
BEGIN
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; r := f(l1);
    DBMS_LOB.WRITEAPPEND(r.a, 1, 'x'); DBMS_LOB.WRITEAPPEND(l1, 1, 'z');
    lob_ref_show('function returns record', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('function returns record', l1, l2, SQLERRM); END;
END;
/

DECLARE
  l1 clob;
  l2 clob;
  TYPE t_t IS TABLE OF clob;
  t t_t;
  u t_t;
  PROCEDURE w(p t_t) IS q t_t; BEGIN q := p; DBMS_LOB.WRITEAPPEND(q(1), 1, 'x'); END;
BEGIN
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; w(t_t(l1));
    DBMS_LOB.WRITEAPPEND(l1, 1, 'z');
    lob_ref_show('constructor as argument', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('constructor as argument', l1, l2, SQLERRM); END;
END;
/

DECLARE
  l1 clob;
  l2 clob;
  TYPE t_t IS TABLE OF clob;
  t t_t;
  u t_t;
  PROCEDURE w(p IN OUT clob) IS BEGIN DBMS_LOB.WRITEAPPEND(p, 1, 'x'); END;
BEGIN
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; t := t_t(l1); w(t(1));
    DBMS_LOB.WRITEAPPEND(l1, 1, 'z');
    lob_ref_show('element as argument', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('element as argument', l1, l2, SQLERRM); END;
END;
/

DECLARE
  l1 clob;
  l2 clob;
  PROCEDURE w(p clob DEFAULT lob_ref_p.g1) IS q clob; BEGIN q := p;
  DBMS_LOB.WRITEAPPEND(q, 1, 'x'); END;
BEGIN
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO lob_ref_p.g1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; w;
    DBMS_LOB.WRITEAPPEND(lob_ref_p.g1, 1, 'z');
    lob_ref_show('default value', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('default value', l1, l2, SQLERRM); END;
END;
/

DECLARE
  l1 clob;
  l2 clob;
  TYPE t_t IS TABLE OF clob;
  t t_t;
  u t_t;
  TYPE k_t IS TABLE OF integer;
  k k_t;
BEGIN
  BEGIN
    lob_ref_start(l1, l2);
    k := k_t(1);
    FORALL i IN 1 .. 1 UPDATE lob_ref_t SET n = 2 WHERE id = k(i) RETURNING c BULK COLLECT INTO t;
    DBMS_LOB.WRITEAPPEND(t(1), 1, 'x');
    lob_ref_show('forall returning', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('forall returning', l1, l2, SQLERRM); END;
END;
/

DECLARE
  l1 clob;
  l2 clob;
  TYPE r_t IS RECORD (a clob, n integer, b clob);
  r r_t;
  s r_t;
  k SYS_REFCURSOR;
BEGIN
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; r.a := l1;
    OPEN k FOR 'SELECT :1 FROM dual' USING r.a; FETCH k INTO l2; CLOSE k;
    DBMS_LOB.WRITEAPPEND(l2, 1, 'x'); DBMS_LOB.WRITEAPPEND(l1, 1, 'z');
    lob_ref_show('cursor bind, field', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('cursor bind, field', l1, l2, SQLERRM); END;
END;
/

DECLARE
  l1 clob;
  l2 clob;
  v varchar2(100);
BEGIN
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; v := l1; l2 := v;
    DBMS_LOB.WRITEAPPEND(l2, 1, 'x');
    lob_ref_show('temp: varchar2', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('temp: varchar2', l1, l2, SQLERRM); END;
END;
/

DECLARE
  l1 clob;
  l2 clob;
  FUNCTION f(p clob) RETURN clob IS q clob; BEGIN q := p || 'q'; RETURN q; END;
BEGIN
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; l2 := f(l1);
    DBMS_LOB.WRITEAPPEND(l2, 1, 'x'); DBMS_LOB.WRITEAPPEND(l1, 1, 'z');
    lob_ref_show('temp: function', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('temp: function', l1, l2, SQLERRM); END;
END;
/

DECLARE
  l1 clob;
  l2 clob;
  PROCEDURE w(p clob) IS q clob; BEGIN q := p; DBMS_LOB.WRITEAPPEND(q, 1, 'x'); END;
BEGIN
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; w(lob_ref_f(l1));
    DBMS_LOB.WRITEAPPEND(l1, 1, 'z');
    lob_ref_show('call with call', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('call with call', l1, l2, SQLERRM); END;
END;
/

DECLARE
  l1 clob;
  l2 clob;
  TYPE t_t IS TABLE OF clob;
  t t_t;
  u t_t;
  PROCEDURE w(p clob) IS q clob; BEGIN q := p; DBMS_LOB.WRITEAPPEND(q, 1, 'x'); END;
BEGIN
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; t := t_t(l1); w(t(1));
    DBMS_LOB.WRITEAPPEND(l1, 1, 'z');
    lob_ref_show('call with element', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('call with element', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; t := t_t(l1);
    w(CASE WHEN 1 = 1 THEN t(1) ELSE l2 END); DBMS_LOB.WRITEAPPEND(l1, 1, 'z');
    lob_ref_show('call with case of element', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('call with case of element', l1, l2, SQLERRM); END;
END;
/

DECLARE
  l1 clob;
  l2 clob;
  FUNCTION f(p clob) RETURN clob IS BEGIN RETURN p || 'q'; END; PROCEDURE w(p clob) IS q clob;
  BEGIN q := p; DBMS_LOB.WRITEAPPEND(q, 1, 'x'); l2 := q; END;
BEGIN
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; w(f(lob_ref_f(l1)));
    DBMS_LOB.WRITEAPPEND(l1, 1, 'z');
    lob_ref_show('temp: call with call', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('temp: call with call', l1, l2, SQLERRM); END;
END;
/

DECLARE
  l1 clob;
  l2 clob;
  TYPE t_t IS TABLE OF clob;
  t t_t;
  u t_t;
  PROCEDURE w(p clob) IS q clob; BEGIN q := p; DBMS_LOB.WRITEAPPEND(q, 1, 'x'); l2 := q; END;
BEGIN
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; t := t_t(l1); w(t(1) || lob_ref_f(l1));
    DBMS_LOB.WRITEAPPEND(l1, 1, 'z');
    lob_ref_show('temp: call with expression', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('temp: call with expression', l1, l2, SQLERRM); END;
END;
/

DECLARE
  l1 clob;
  l2 clob;
  TYPE t_t IS TABLE OF clob;
  t t_t;
  u t_t;
  PROCEDURE w(p t_t) IS q clob; BEGIN q := p(1); DBMS_LOB.WRITEAPPEND(q, 1, 'x'); END;
BEGIN
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; t := t_t(l1); w(t);
    DBMS_LOB.WRITEAPPEND(l1, 1, 'z');
    lob_ref_show('table argument, IN', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('table argument, IN', l1, l2, SQLERRM); END;
END;
/

DECLARE
  l1 clob;
  l2 clob;
  TYPE r_t IS RECORD (a clob);
  r r_t;
  k SYS_REFCURSOR;
BEGIN
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; r.a := l1;
    OPEN k FOR 'SELECT lob_ref_f(:1) FROM dual' USING r.a; FETCH k INTO l2; CLOSE k;
    DBMS_LOB.WRITEAPPEND(l2, 1, 'x');
    lob_ref_show('cursor with function of field', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('cursor with function of field', l1, l2, SQLERRM); END;
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE; r.a := l1;
    OPEN k FOR SELECT lob_ref_f(r.a) FROM dual; FETCH k INTO l2; CLOSE k;
    DBMS_LOB.WRITEAPPEND(l2, 1, 'x');
    lob_ref_show('static cursor with function of field', l1, l2);
  EXCEPTION WHEN OTHERS THEN lob_ref_show('static cursor with function of field', l1, l2, SQLERRM); END;
END;
/

-- BLOBs
DECLARE
  b1 blob;
  b2 blob;
  PROCEDURE start_case IS
  BEGIN
    UPDATE lob_ref_t SET b = hextoraw('0102030405') WHERE id = 1;
    SELECT b INTO b1 FROM lob_ref_t WHERE id = 1 FOR UPDATE;
    b2 := b1;
  END;
  PROCEDURE show(what varchar2) IS
    r blob;
  BEGIN
    SELECT b INTO r FROM lob_ref_t WHERE id = 1;
    RAISE INFO '%: % (% / %)', what, rawtohex(r), rawtohex(b1), rawtohex(b2);
  END;
BEGIN
  start_case;
  DBMS_LOB.WRITEAPPEND(b1, 1, hextoraw('AA')); DBMS_LOB.WRITEAPPEND(b2, 1, hextoraw('BB'));
  show('append');
  start_case;
  DBMS_LOB.WRITE(b1, 1, 1, hextoraw('AA')); DBMS_LOB.WRITE(b2, 1, 4, hextoraw('BB'));
  show('write');
  start_case;
  DBMS_LOB.TRIM(b1, 2); DBMS_LOB.WRITEAPPEND(b2, 1, hextoraw('BB'));
  show('trim append');
  start_case;
  EXECUTE IMMEDIATE 'BEGIN DBMS_LOB.WRITEAPPEND(:1, 1, hextoraw(''AA'')); END;' USING IN OUT b1;
  DBMS_LOB.WRITEAPPEND(b2, 1, hextoraw('BB'));
  show('block');
END;
/

-- queries in which a column of the result isn't simply a column of the table
CREATE TABLE lob_ref_ot (o lob_ref_o);
INSERT INTO lob_ref_ot VALUES (lob_ref_o(1, 'attribute'));
DECLARE
  l1 clob;
  l2 clob;
  TYPE list IS TABLE OF varchar2(200) INDEX BY varchar2(40);
  q list;
  name varchar2(40);
BEGIN
  -- the LOB of the table, but we can't tell
  q('a union all, case') := 'SELECT CASE WHEN n = 1 THEN c END FROM lob_ref_t WHERE id = 1 UNION ALL SELECT to_clob(''q'') FROM dual WHERE 1 = 2';
  q('b union all, coalesce') := 'SELECT to_clob(''q'') FROM dual WHERE 1 = 2 UNION ALL SELECT COALESCE(c, ''q'') FROM lob_ref_t WHERE id = 1';
  q('c distinct, case') := 'SELECT DISTINCT CASE WHEN n = 1 THEN c END FROM lob_ref_t WHERE id = 1';
  q('d group by, function') := 'SELECT lob_ref_f(c) FROM lob_ref_t WHERE id = 1 GROUP BY c';
  q('e values') := 'SELECT x.c FROM lob_ref_t t, LATERAL (VALUES (t.c)) x(c) WHERE id = 1';
  q('f attribute') := 'SELECT (o).c FROM lob_ref_ot';
  q('g with, distinct') := 'WITH d AS (UPDATE lob_ref_t SET n = 1 WHERE id = 1 RETURNING c) SELECT DISTINCT c FROM d';
  q('k analytic function') := 'SELECT LAG(c, 0) OVER (ORDER BY id) FROM lob_ref_t WHERE id = 1';
  q('l connect by root') := 'SELECT CONNECT_BY_ROOT c FROM lob_ref_t WHERE id = 1 START WITH id = 1 CONNECT BY PRIOR id = -id';
  q('m aggregate') := 'SELECT ANY_VALUE(c) FROM lob_ref_t WHERE id = 1';
  -- new ones
  q('h union all, new') := 'SELECT c || ''q'' FROM lob_ref_t WHERE id = 1 UNION ALL SELECT to_clob(''q'') FROM dual WHERE 1 = 2';
  q('i group by, new') := 'SELECT UPPER(c) FROM lob_ref_t WHERE id = 1 GROUP BY c';
  q('j to_clob of a function') := 'SELECT TO_CLOB(lob_ref_f(c)) FROM lob_ref_t WHERE id = 1';
  q('n cast') := 'SELECT CAST(TO_CHAR(id) AS clob) FROM lob_ref_t WHERE id = 1';
  q('o json') := 'SELECT JSON_ARRAY(c RETURNING clob) FROM lob_ref_t WHERE id = 1';
  name := q.FIRST;
  WHILE name IS NOT NULL LOOP
    lob_ref_start(l1, l2);
    BEGIN
      EXECUTE IMMEDIATE q(name) INTO l1;
      DBMS_LOB.WRITEAPPEND(l1, 1, 'x');
      lob_ref_show('query, ' || name, l1, l2);
    EXCEPTION WHEN OTHERS THEN
      lob_ref_show('query, ' || name, l1, l2, SQLERRM);
    END;
    name := q.NEXT(name);
  END LOOP;
END;
/
DROP TABLE lob_ref_ot;

-- long ones, which are stored out of line
DECLARE
  l1 clob;
  l2 clob;
  r clob;
BEGIN
  lob_ref_start(l1, l2);
  UPDATE lob_ref_t SET c = RPAD(to_clob('L'), 50000, 'l') WHERE id = 1 RETURNING c INTO l1;
  l2 := l1;
  DBMS_LOB.WRITEAPPEND(l1, 1, 'x');
  EXECUTE IMMEDIATE 'BEGIN DBMS_LOB.WRITEAPPEND(:1, 1, ''y''); END;' USING IN OUT l2;
  DBMS_LOB.WRITEAPPEND(l1, 1, 'z');
  SELECT c INTO r FROM lob_ref_t WHERE id = 1;
  RAISE INFO 'long: % %', length(r), DBMS_LOB.SUBSTR(r, 5, 49999);
END;
/

-- An autonomous block gets the LOB of the table, but not the lock of the caller.
-- So it can only write to a row that it has locked itself.
DECLARE
  l1 clob;
  l2 clob;
  a varchar2(100) := 'DECLARE PRAGMA AUTONOMOUS_TRANSACTION; BEGIN ';
  PROCEDURE start_case IS
  BEGIN
    lob_ref_start(l1, l2);
    SELECT c INTO l1 FROM lob_ref_t WHERE id = 1;
  END;
BEGIN
  start_case;
  BEGIN
    EXECUTE IMMEDIATE a || 'lob_ref_w(:1, ''x''); COMMIT; END;' USING IN OUT l1;
    lob_ref_show('autonomous, nobody has the lock', l1, l2);
  EXCEPTION WHEN OTHERS THEN
    lob_ref_show('autonomous, nobody has the lock', l1, l2, SQLERRM);
  END;

  start_case;
  SELECT c INTO l1 FROM lob_ref_t WHERE id = 1 FOR UPDATE;
  BEGIN
    EXECUTE IMMEDIATE a || 'lob_ref_w(:1, ''x''); COMMIT; END;' USING IN OUT l1;
    lob_ref_show('autonomous, the caller has the lock', l1, l2);
  EXCEPTION WHEN OTHERS THEN
    lob_ref_show('autonomous, the caller has the lock', l1, l2, SQLERRM);
  END;

  start_case;
  EXECUTE IMMEDIATE a || 'SELECT c INTO :1 FROM lob_ref_t WHERE id = 1 FOR UPDATE;
    lob_ref_w(:1, ''x''); COMMIT; END;' USING IN OUT l1;
  lob_ref_show('autonomous, the block has the lock', l1, l2);
  -- the lock is gone with the COMMIT
  BEGIN
    lob_ref_w(l1, 'y');
    lob_ref_show('afterwards without a lock', l1, l2);
  EXCEPTION WHEN OTHERS THEN
    lob_ref_show('afterwards without a lock', l1, l2, SQLERRM);
  END;

  start_case;
  l1 := 'temporary';
  EXECUTE IMMEDIATE a || 'lob_ref_w(:1, ''x''); COMMIT; END;' USING IN OUT l1;
  lob_ref_show('autonomous, temporary LOB', l1, l2);
END;
/

-- A package with the rights of the caller is used by two users in a transaction.
-- This replaces the plans of its expressions, and the next transaction must get the
-- new ones.
CREATE PACKAGE lob_ref_i AUTHID CURRENT_USER IS
  FUNCTION f(p clob) RETURN clob;
  FUNCTION g(p clob) RETURN clob;
END;
/
CREATE PACKAGE BODY lob_ref_i IS
  FUNCTION g(p clob) RETURN clob IS BEGIN RETURN p; END;
  FUNCTION f(p clob) RETURN clob IS BEGIN RETURN g(p); END;
END;
/
CREATE FUNCTION lob_ref_i2(p clob) RETURN clob AUTHID DEFINER IS BEGIN RETURN lob_ref_i.f(p); END;
/
CREATE USER lob_ref_u;
GRANT EXECUTE ON PACKAGE lob_ref_i TO lob_ref_u;
GRANT EXECUTE ON FUNCTION lob_ref_i2(clob) TO lob_ref_u;
GRANT SELECT, UPDATE ON lob_ref_t TO lob_ref_u;
SET SESSION AUTHORIZATION lob_ref_u;
DECLARE
  l clob; m clob;
BEGIN
  FOR i IN 1 .. 4 LOOP
    l := lob_ref_i2('x') || lob_ref_i.f('y');
    COMMIT;
    FOR j IN 1 .. 20 LOOP
      EXECUTE IMMEDIATE 'DECLARE n number := ' || j || '; BEGIN n := n + 1; END;';
    END LOOP;
    SELECT c INTO l FROM lob_ref_t WHERE id = 1 FOR UPDATE;
    m := lob_ref_i.f(l);
    DBMS_LOB.WRITEAPPEND(m, 1, 'z');
    COMMIT;
  END LOOP;
  SELECT c INTO l FROM lob_ref_t WHERE id = 1;
  RAISE INFO '%', l;
END;
/
RESET SESSION AUTHORIZATION;
DROP FUNCTION lob_ref_i2;
DROP PACKAGE lob_ref_i;

DROP PROCEDURE lob_ref_d;
DROP PACKAGE lob_ref_p;
DROP FUNCTION lob_ref_k;
DROP FUNCTION lob_ref_f;
DROP PROCEDURE lob_ref_w;
DROP PROCEDURE lob_ref_show;
DROP PROCEDURE lob_ref_start;
DROP TYPE lob_ref_o;
DROP VIEW lob_ref_v;
DROP TABLE lob_ref_t;
DROP USER lob_ref_u CASCADE;
