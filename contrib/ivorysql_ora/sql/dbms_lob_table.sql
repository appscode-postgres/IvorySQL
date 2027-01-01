--
-- DBMS_LOB with LOBs of tables
--
\set VERBOSITY terse
CREATE TABLE lob_tab (id int primary key, name varchar2(20), c clob, b blob, c2 clob);
INSERT INTO lob_tab VALUES (1, 'one', 'hello', hextoraw('0102'), 'second'), (2, 'two', 'world', null, null), (3,'three','x','','');

-- basics, several statements between
DECLARE v CLOB; n int;
BEGIN
  SELECT c INTO v FROM lob_tab WHERE id = 1 FOR UPDATE;
  DBMS_LOB.WRITEAPPEND(v, 4, ' abc');
  SELECT length(c) INTO n FROM lob_tab WHERE id = 1;
  RAISE INFO 'len % v=%', n, v;
  DBMS_LOB.WRITEAPPEND(v, 1, '!');
  DBMS_LOB.WRITE(v, 1, 1, 'H');
  RAISE INFO 'v=%', v;
END;
/
SELECT id, c FROM lob_tab WHERE id = 1;
-- insert returning empty_clob, loop
DECLARE v CLOB;
BEGIN
  INSERT INTO lob_tab (id, c) VALUES (4, EMPTY_CLOB()) RETURNING c INTO v;
  FOR i IN 1..5 LOOP DBMS_LOB.WRITEAPPEND(v, 2, 'r' || i); END LOOP;
END;
/
SELECT id, c FROM lob_tab WHERE id = 4;
-- no lock
DECLARE v CLOB;
BEGIN
  SELECT c INTO v FROM lob_tab WHERE id = 1;
  DBMS_LOB.WRITEAPPEND(v, 4, ' abc');
END;
/
-- record, cursor loop, %ROWTYPE
DECLARE CURSOR cur IS SELECT * FROM lob_tab WHERE id < 4 ORDER BY id FOR UPDATE;
  r lob_tab%ROWTYPE;
BEGIN
  FOR x IN cur LOOP
    DBMS_LOB.WRITEAPPEND(x.c, 2, '-' || x.id);
    RAISE INFO '% %', x.id, x.c;
  END LOOP;
  OPEN cur; FETCH cur INTO r;
  DBMS_LOB.TRIM(r.c, 3);
  DBMS_LOB.WRITEAPPEND(r.b, 1, hextoraw('FF'));
  FETCH cur INTO r;
  DBMS_LOB.WRITE(r.c, 2, 10, 'zz');
  CLOSE cur;
END;
/
SELECT id, c, b FROM lob_tab ORDER BY id;
-- bulk collect, records in collections
DECLARE TYPE t IS TABLE OF lob_tab%ROWTYPE; a t; TYPE tc IS TABLE OF CLOB; l tc;
  r lob_tab%ROWTYPE;
BEGIN
  SELECT * BULK COLLECT INTO a FROM lob_tab WHERE id < 4 ORDER BY id FOR UPDATE;
  FOR i IN 1..a.count LOOP DBMS_LOB.WRITEAPPEND(a(i).c, 1, 'B'); END LOOP;
  r := a(2); DBMS_LOB.WRITEAPPEND(r.c, 1, 'R');
  a(1).name := 'changed'; DBMS_LOB.WRITEAPPEND(a(1).c, 1, 'N');
  SELECT c BULK COLLECT INTO l FROM lob_tab WHERE id < 4 ORDER BY id FOR UPDATE;
  DBMS_LOB.WRITEAPPEND(l(3), 1, 'L');
END;
/
SELECT id, c, b FROM lob_tab ORDER BY id;
-- procedures and functions
CREATE OR REPLACE PROCEDURE add_to(p IN OUT NOCOPY CLOB, s varchar2) IS BEGIN DBMS_LOB.WRITEAPPEND(p, length(s), s); END;
/
CREATE OR REPLACE PROCEDURE add_in(p IN CLOB, s varchar2) IS l CLOB := p; BEGIN DBMS_LOB.WRITEAPPEND(l, length(s), s); END;
/
CREATE OR REPLACE FUNCTION get_lob(i int) RETURN CLOB IS l CLOB; BEGIN SELECT c INTO l FROM lob_tab WHERE id = i FOR UPDATE; RETURN l; END;
/
CREATE OR REPLACE FUNCTION add_fn(p IN CLOB, s varchar2) RETURN int IS l CLOB := p; BEGIN DBMS_LOB.WRITEAPPEND(l, length(s), s); RETURN DBMS_LOB.GETLENGTH(l); END;
/
CREATE OR REPLACE PROCEDURE get_row(i int, r OUT lob_tab%ROWTYPE) IS BEGIN SELECT * INTO r FROM lob_tab WHERE id = i FOR UPDATE; END;
/
DECLARE v CLOB; n int; r lob_tab%ROWTYPE;
BEGIN
  v := get_lob(1); add_to(v, '[to]'); add_in(v, '[in]');
  RAISE INFO 'v=%', v;
  n := add_fn(v, '[fn]'); RAISE INFO 'n=% v=%', n, v;
  add_to(v, '[end]'); RAISE INFO 'v=%', v;
  get_row(2, r); add_to(r.c, '[row]');
  v := upper(get_lob(1)); add_to(v, '[copy]'); RAISE INFO 'v=%', v;
END;
/
SELECT id, c, b FROM lob_tab ORDER BY id;
-- dynamic
DECLARE v CLOB; cur SYS_REFCURSOR;
BEGIN
  EXECUTE IMMEDIATE 'SELECT c FROM lob_tab WHERE id = :1 FOR UPDATE' INTO v USING 1;
  DBMS_LOB.TRIM(v, 2);
  OPEN cur FOR 'SELECT c FROM lob_tab WHERE id = 2 FOR UPDATE'; FETCH cur INTO v; CLOSE cur;
  DBMS_LOB.TRIM(v, 1);
  EXECUTE IMMEDIATE 'UPDATE lob_tab SET name = ''x'' WHERE id = 3 RETURNING c INTO :1' RETURNING INTO v;
  DBMS_LOB.WRITEAPPEND(v, 3, 'dyn');
END;
/
SELECT id, c, b FROM lob_tab ORDER BY id;
-- savepoints and exceptions
UPDATE lob_tab SET c = 'base' WHERE id = 1;
DECLARE v CLOB; w CLOB;
BEGIN
  SELECT c INTO v FROM lob_tab WHERE id = 1 FOR UPDATE;
  w := v;
  DBMS_LOB.WRITEAPPEND(v, 1, '1');
  BEGIN
    DBMS_LOB.WRITEAPPEND(v, 1, '2');
    DBMS_LOB.WRITEAPPEND(w, 1, '3');
    RAISE INFO 'in v=% w=%', v, w;
    RAISE_APPLICATION_ERROR(-20001, 'x');
  EXCEPTION WHEN OTHERS THEN RAISE INFO 'after v=% w=%', v, w;
  END;
  SAVEPOINT s;
  DBMS_LOB.WRITEAPPEND(v, 1, '4');
  ROLLBACK TO s;
  RAISE INFO 'rb v=%', v;
  DBMS_LOB.WRITEAPPEND(w, 1, '5');
  RAISE INFO 'w=%', w;
END;
/
SELECT c FROM lob_tab WHERE id = 1;
-- lock taken in the subtransaction
DECLARE v CLOB;
BEGIN
  BEGIN
    SELECT c INTO v FROM lob_tab WHERE id = 1 FOR UPDATE;
    DBMS_LOB.WRITEAPPEND(v, 1, 'x');
    RAISE_APPLICATION_ERROR(-20001, 'x');
  EXCEPTION WHEN OTHERS THEN RAISE INFO 'after v=%', v;
  END;
  DBMS_LOB.WRITEAPPEND(v, 1, 'y');
END;
/
-- full rollback and commit
DECLARE v CLOB; r lob_tab%ROWTYPE; TYPE t IS TABLE OF CLOB; a t := t(); TYPE tr IS TABLE OF lob_tab%ROWTYPE; b tr;
BEGIN
  SELECT c INTO v FROM lob_tab WHERE id = 1 FOR UPDATE;
  SELECT * INTO r FROM lob_tab WHERE id = 2 FOR UPDATE;
  SELECT c BULK COLLECT INTO a FROM lob_tab WHERE id = 3 FOR UPDATE;
  SELECT * BULK COLLECT INTO b FROM lob_tab WHERE id = 3 FOR UPDATE;
  DBMS_LOB.WRITEAPPEND(v, 1, 'R'); DBMS_LOB.WRITEAPPEND(r.c, 1, 'R'); DBMS_LOB.WRITEAPPEND(a(1), 1, 'R'); DBMS_LOB.WRITEAPPEND(b(1).c, 1, 'S');
  RAISE INFO '% % % %', v, r.c, a(1), b(1).c;
  ROLLBACK;
  RAISE INFO '% % % %', v, r.c, a(1), b(1).c;
  SELECT c INTO v FROM lob_tab WHERE id = 1 FOR UPDATE;
  DBMS_LOB.WRITEAPPEND(v, 1, 'C');
  COMMIT;
  RAISE INFO '%', v;
  DBMS_LOB.WRITEAPPEND(v, 1, 'D');
END;
/
SELECT id, c FROM lob_tab ORDER BY id;
-- package variable, rollback outside
CREATE OR REPLACE PACKAGE lob_pkg IS v CLOB; PROCEDURE ld(i int); PROCEDURE ad(s varchar2); PROCEDURE sh; END;
/
CREATE OR REPLACE PACKAGE BODY lob_pkg IS
 PROCEDURE ld(i int) IS BEGIN SELECT c INTO v FROM lob_tab WHERE id = i FOR UPDATE; END;
 PROCEDURE ad(s varchar2) IS BEGIN DBMS_LOB.WRITEAPPEND(v, length(s), s); END;
 PROCEDURE sh IS BEGIN RAISE INFO 'pkg %', v; END;
END;
/
BEGIN;
CALL lob_pkg.ld(1); CALL lob_pkg.ad('P');
SAVEPOINT a;
CALL lob_pkg.ad('Q'); CALL lob_pkg.sh();
ROLLBACK TO a;
CALL lob_pkg.sh();
CALL lob_pkg.ad('S'); CALL lob_pkg.sh();
SELECT c FROM lob_tab WHERE id = 1;
ROLLBACK;
CALL lob_pkg.sh();
CALL lob_pkg.ad('S');
SELECT c FROM lob_tab WHERE id = 1;
-- arguments that call others
CREATE OR REPLACE FUNCTION side(s varchar2) RETURN varchar2 IS v CLOB; BEGIN SELECT c INTO v FROM lob_tab WHERE id = 2 FOR UPDATE; DBMS_LOB.WRITEAPPEND(v, 1, 's'); RETURN s; END;
/
DECLARE v CLOB;
BEGIN
  SELECT c INTO v FROM lob_tab WHERE id = 1 FOR UPDATE;
  DBMS_LOB.WRITEAPPEND(v, 1, side('T')); RAISE INFO '%', v;
END;
/
SELECT id, c FROM lob_tab ORDER BY id;
-- view, expression, union
CREATE VIEW lob_view AS SELECT * FROM lob_tab;
DECLARE v CLOB; BEGIN SELECT c INTO v FROM lob_view WHERE id = 1 FOR UPDATE; DBMS_LOB.WRITEAPPEND(v, 1, 'V'); END;
/
DECLARE v CLOB; BEGIN SELECT c || 'x' INTO v FROM lob_tab WHERE id = 1 FOR UPDATE; DBMS_LOB.WRITEAPPEND(v, 1, 'V'); RAISE INFO '%', v; END;
/
CREATE TABLE lob_elem(id number, c clob);
INSERT INTO lob_elem SELECT level, 'r'||level FROM dual CONNECT BY level<=4;
CREATE OR REPLACE PROCEDURE p_in(x clob, y clob) IS a clob := x; b clob := y; BEGIN
 DBMS_LOB.WRITEAPPEND(a,1,'x'); DBMS_LOB.WRITEAPPEND(b,1,'y'); END;
/
CREATE OR REPLACE FUNCTION f_in(x clob, y clob) RETURN number IS a clob := x; b clob := y; BEGIN
 DBMS_LOB.WRITEAPPEND(a,1,'X'); DBMS_LOB.WRITEAPPEND(b,1,'Y'); RETURN 1; END;
/
DECLARE TYPE t IS TABLE OF clob; a t; TYPE rt IS TABLE OF lob_elem%ROWTYPE; r rt; n number; j int := 2;
BEGIN
 SELECT c BULK COLLECT INTO a FROM lob_elem ORDER BY id FOR UPDATE;
 p_in(a(1), a(j));
 n := f_in(a(3), a(1+j+1));
 SELECT * BULK COLLECT INTO r FROM lob_elem ORDER BY id FOR UPDATE;
 p_in(r(1).c, r(j).c);
 a.EXTEND(1, 1);
 DBMS_LOB.WRITEAPPEND(a(5), 1, 'E');
 a.DELETE; a.EXTEND; a(1) := 'tmp'; p_in(a(1), a(1));
 RAISE INFO '%', a(1);
END;
/
SELECT * FROM lob_elem ORDER BY id;
-- in place: aliases and errors
DECLARE a clob := 'abc'; b clob; n int := 3;
BEGIN
 b := a;
 DBMS_LOB.WRITEAPPEND(a, 1, 'd'); DBMS_LOB.WRITE(a, 1, 2, 'B'); DBMS_LOB.APPEND(a, a); DBMS_LOB.COPY(a, a, 2, 10, 1);
 RAISE INFO '[%] [%]', a, b;
 BEGIN DBMS_LOB.TRIM(a, 100); EXCEPTION WHEN OTHERS THEN RAISE INFO '% [%]', SQLERRM, a; END;
 DBMS_LOB.TRIM(a, 4); DBMS_LOB.ERASE(a, n, 2); RAISE INFO '[%] %', a, n;
 DBMS_LOB.WRITE(a, 1, 6, 'ä'); DBMS_LOB.WRITE(a, 1, 7, 'z'); DBMS_LOB.WRITE(a, 1, 6, 'o'); DBMS_LOB.WRITE(a, 2, 7, 'öü'); RAISE INFO '[%] %', a, length(a);
 a := 'new'; DBMS_LOB.WRITEAPPEND(a, 1, '1'); b := a; DBMS_LOB.WRITEAPPEND(a, 1, '2'); RAISE INFO '% %', a, b;
 DBMS_LOB.FREETEMPORARY(a);
 DBMS_LOB.CREATETEMPORARY(a, TRUE); DBMS_LOB.WRITEAPPEND(a, 2, 'zz'); RAISE INFO '%', a;
END;
/
CREATE OR REPLACE FUNCTION f_mod RETURN clob IS v clob := 'q'; BEGIN FOR i IN 1..3 LOOP DBMS_LOB.WRITEAPPEND(v, 1, 'm'); END LOOP; RETURN v; END;
/
SELECT f_mod() FROM dual;
CREATE OR REPLACE PACKAGE lob_tmp_pkg IS v clob; PROCEDURE add(s varchar2); END;
/
CREATE OR REPLACE PACKAGE BODY lob_tmp_pkg IS PROCEDURE add(s varchar2) IS BEGIN DBMS_LOB.WRITEAPPEND(v, length(s), s); END; END;
/
BEGIN lob_tmp_pkg.v := 'P'; lob_tmp_pkg.add('1'); lob_tmp_pkg.add('2'); DBMS_LOB.WRITEAPPEND(lob_tmp_pkg.v, 1, '3'); DBMS_LOB.APPEND(lob_tmp_pkg.v, lob_tmp_pkg.v); RAISE INFO '%', lob_tmp_pkg.v; END;
/
DECLARE v clob := 'outer'; PROCEDURE n IS BEGIN DBMS_LOB.WRITEAPPEND(v, 1, '+'); END; BEGIN n; n; RAISE INFO '%', v; END;
/
-- Ways of a LOB to another variable: the write is right, or an error, but never lost
CREATE TABLE lob_ways(id number, c clob); INSERT INTO lob_ways SELECT level, 'g'||level FROM dual CONNECT BY level<=6;
CREATE OR REPLACE PACKAGE lob_ways_pkg IS TYPE cl IS TABLE OF clob; TYPE rc IS RECORD (id number, c clob); TYPE rcl IS TABLE OF rc;
 PROCEDURE pc(a cl); PROCEDURE pio(a IN OUT cl); FUNCTION fc RETURN cl; PROCEDURE pr(r rc); PROCEDURE prio(r IN OUT rc); FUNCTION fr RETURN rc; PROCEDURE prl(r rcl); END;
/
CREATE OR REPLACE PACKAGE BODY lob_ways_pkg IS
 PROCEDURE pc(a cl) IS v clob := a(1); BEGIN DBMS_LOB.WRITEAPPEND(v, 2, 'pc'); END;
 PROCEDURE pio(a IN OUT cl) IS BEGIN DBMS_LOB.WRITEAPPEND(a(1), 3, 'pio'); END;
 FUNCTION fc RETURN cl IS a cl; BEGIN SELECT c BULK COLLECT INTO a FROM lob_ways WHERE id = 2 FOR UPDATE; RETURN a; END;
 PROCEDURE pr(r rc) IS v clob := r.c; BEGIN DBMS_LOB.WRITEAPPEND(v, 2, 'pr'); END;
 PROCEDURE prio(r IN OUT rc) IS BEGIN DBMS_LOB.WRITEAPPEND(r.c, 4, 'prio'); END;
 FUNCTION fr RETURN rc IS r rc; BEGIN SELECT id, c INTO r FROM lob_ways WHERE id = 4 FOR UPDATE; RETURN r; END;
 PROCEDURE prl(r rcl) IS v clob := r(1).c; BEGIN DBMS_LOB.WRITEAPPEND(v, 3, 'prl'); END;
END;
/
DECLARE a lob_ways_pkg.cl; BEGIN SELECT c BULK COLLECT INTO a FROM lob_ways WHERE id = 1 FOR UPDATE; lob_ways_pkg.pc(a); END;
/
DECLARE a lob_ways_pkg.cl; BEGIN SELECT c BULK COLLECT INTO a FROM lob_ways WHERE id = 1 FOR UPDATE; lob_ways_pkg.pio(a); DBMS_LOB.WRITEAPPEND(a(1), 1, '.'); END;
/
DECLARE a lob_ways_pkg.cl; v clob; BEGIN a := lob_ways_pkg.fc; DBMS_LOB.WRITEAPPEND(a(1), 2, 'fc'); v := lob_ways_pkg.fc()(1); DBMS_LOB.WRITEAPPEND(v, 2, 'f1'); END;
/
DECLARE r lob_ways_pkg.rc; BEGIN SELECT id, c INTO r FROM lob_ways WHERE id = 3 FOR UPDATE; lob_ways_pkg.pr(r); lob_ways_pkg.prio(r); DBMS_LOB.WRITEAPPEND(r.c, 1, '.'); END;
/
DECLARE r lob_ways_pkg.rc; v clob; BEGIN r := lob_ways_pkg.fr; DBMS_LOB.WRITEAPPEND(r.c, 2, 'fr'); v := lob_ways_pkg.fr().c; DBMS_LOB.WRITEAPPEND(v, 2, 'f.'); END;
/
DECLARE r lob_ways_pkg.rcl; BEGIN SELECT id, c BULK COLLECT INTO r FROM lob_ways WHERE id = 5 FOR UPDATE; lob_ways_pkg.prl(r); END;
/
DECLARE v clob; w clob; BEGIN SELECT c INTO v FROM lob_ways WHERE id = 6 FOR UPDATE; SELECT v INTO w FROM dual; DBMS_LOB.WRITEAPPEND(w, 3, 'sel'); END;
/
DECLARE v clob; w clob; BEGIN SELECT c INTO v FROM lob_ways WHERE id = 6 FOR UPDATE; w := CASE WHEN 1 = 1 THEN v END; DBMS_LOB.WRITEAPPEND(w, 4, 'case'); w := nvl(v, 'x'); DBMS_LOB.WRITEAPPEND(w, 3, 'nvl'); RAISE INFO '%', w; END;
/
SELECT * FROM lob_ways ORDER BY id;
UPDATE lob_ways SET c = 'g' || id;
DECLARE v clob; w clob; BEGIN SELECT c INTO v FROM lob_ways WHERE id = 1 FOR UPDATE; SELECT v INTO w FROM dual; DBMS_LOB.WRITEAPPEND(w, 3, 'sel'); END;
/
DECLARE v clob := 'tmp'; w clob; BEGIN SELECT v INTO w FROM dual; DBMS_LOB.WRITEAPPEND(w, 3, 'sel'); RAISE INFO '%', w; END;
/
DECLARE v clob; x clob := 'x'; n clob; w clob; BEGIN SELECT c INTO v FROM lob_ways WHERE id = 2 FOR UPDATE;
 w := CASE WHEN length(x) = 1 THEN v ELSE x END; DBMS_LOB.WRITEAPPEND(w, 4, 'case');
 w := CASE WHEN length(x) = 2 THEN v ELSE x END; DBMS_LOB.WRITEAPPEND(w, 4, 'else'); RAISE INFO '%', w;
 w := nvl(n, v); DBMS_LOB.WRITEAPPEND(w, 3, 'nvl'); w := decode(length(x), 1, v, x); DBMS_LOB.WRITEAPPEND(w, 3, 'dec'); RAISE INFO '%', w; END;
/
DECLARE w clob; BEGIN SELECT c INTO w FROM lob_ways WHERE id = 1 UNION ALL SELECT c FROM lob_ways WHERE id = 100; DBMS_LOB.WRITEAPPEND(w, 5, 'union'); END;
/
DECLARE w clob; BEGIN FOR r IN (SELECT id, c FROM lob_ways UNION ALL SELECT 2, c FROM lob_ways ORDER BY 1 DESC, 2) LOOP RAISE INFO '%', r.c; w := r.c; END LOOP; DBMS_LOB.WRITEAPPEND(w, 5, 'union'); END;
/
DECLARE w clob; BEGIN SELECT 'a' || c INTO w FROM lob_ways WHERE id = 1 UNION ALL SELECT to_clob('x') FROM lob_ways WHERE id = 100; DBMS_LOB.WRITEAPPEND(w, 5, 'union'); RAISE INFO '%', w; END;
/
DECLARE w clob; BEGIN SELECT DISTINCT c INTO w FROM lob_ways WHERE id = 1; DBMS_LOB.WRITEAPPEND(w, 5, 'disti'); END;
/
DECLARE w clob; n int; BEGIN SELECT c, count(*) INTO w, n FROM lob_ways WHERE id = 1 GROUP BY c; RAISE INFO '%', w; DBMS_LOB.WRITEAPPEND(w, 5, 'group'); END;
/
DECLARE v clob; w clob; BEGIN SELECT c INTO v FROM lob_ways WHERE id = 1 FOR UPDATE; EXECUTE IMMEDIATE 'SELECT :1 FROM dual' INTO w USING v; DBMS_LOB.WRITEAPPEND(w, 3, 'dyn'); END;
/
SELECT * FROM lob_ways ORDER BY id;
DROP PACKAGE lob_ways_pkg;
DROP TABLE lob_ways;
-- a write that fails leaves the variable as it was
DECLARE v clob;
BEGIN
  SELECT c INTO v FROM lob_elem WHERE id = 1;
  BEGIN
    DBMS_LOB.WRITEAPPEND(v, 1, '?');
  EXCEPTION WHEN OTHERS THEN
    RAISE INFO '% %', SQLCODE, v;
  END;
  UPDATE lob_elem SET c = 'other' WHERE id = 1;
  RAISE INFO '%', v;
  DBMS_LOB.WRITEAPPEND(v, 1, '?');
END;
/
-- LOBs are written to the table when the buffers are full
SET ivorysql.lob_write_buffers = '64kB';
CREATE TABLE lob_many (id number, c clob);
INSERT INTO lob_many SELECT level, 'x' FROM dual CONNECT BY level <= 20;
CREATE PROCEDURE write_many(n number) IS
  TYPE clobs IS TABLE OF clob;
  a clobs;
BEGIN
  SELECT c BULK COLLECT INTO a FROM lob_many ORDER BY id FOR UPDATE;
  FOR j IN 1 .. n LOOP
    FOR i IN 1 .. a.COUNT LOOP
      DBMS_LOB.WRITEAPPEND(a(i), 5000, rpad(chr(64 + i), 5000, chr(64 + i)));
    END LOOP;
  END LOOP;
  FOR i IN 1 .. a.COUNT LOOP
    IF mod(length(a(i)), 5000) <> 1 THEN
      RAISE INFO 'wrong length % of %', length(a(i)), i;
    END IF;
  END LOOP;
END;
/
BEGIN;
CALL write_many(3);
SAVEPOINT s;
CALL write_many(1);
ROLLBACK TO s;
CALL write_many(2);
COMMIT;
SELECT count(*), min(length(c)), max(length(c)),
       sum(CASE WHEN c = 'x' || rpad(chr(64 + id), 25000, chr(64 + id)) THEN 1 ELSE 0 END) AS good
  FROM lob_many;
RESET ivorysql.lob_write_buffers;
DROP PROCEDURE write_many;
DROP TABLE lob_many;
-- with the ROWID of the row
CREATE TABLE lob_rowid (id number, c clob);
INSERT INTO lob_rowid VALUES (1, 'a');
DECLARE
  r rowid;
  v clob;
BEGIN
  SELECT rowid INTO r FROM lob_rowid WHERE id = 1;
  SELECT c INTO v FROM lob_rowid WHERE rowid = r FOR UPDATE;
  DBMS_LOB.WRITEAPPEND(v, 1, 'b');
  UPDATE lob_rowid SET id = 2 WHERE rowid = r;
  RAISE INFO '%', SQL%ROWCOUNT;
  DBMS_LOB.WRITEAPPEND(v, 1, 'c');
END;
/
SELECT id, c FROM lob_rowid;
DROP TABLE lob_rowid;
-- the same if the ROWID changes with each update
CREATE TABLE lob_rowid (id number, c clob) WITHOUT ROWID;
INSERT INTO lob_rowid VALUES (1, 'a');
DECLARE
  r rowid;
  v clob;
BEGIN
  SELECT rowid INTO r FROM lob_rowid WHERE id = 1;
  SELECT c INTO v FROM lob_rowid WHERE rowid = r FOR UPDATE;
  DBMS_LOB.WRITEAPPEND(v, 1, 'b');
  UPDATE lob_rowid SET id = 2 WHERE rowid = r;
  RAISE INFO '%', SQL%ROWCOUNT;
  DBMS_LOB.WRITEAPPEND(v, 1, 'c');
END;
/
SELECT id, c FROM lob_rowid;
DROP TABLE lob_rowid;
-- a cursor for the client has no additional columns unless it asks for them
CREATE FUNCTION lob_cursor RETURN SYS_REFCURSOR IS
  cur SYS_REFCURSOR := 'mycur';
BEGIN
  OPEN cur FOR SELECT id, c, b FROM lob_tab WHERE id < 3 ORDER BY id FOR UPDATE;
  RETURN cur;
END;
/
CREATE PROCEDURE lob_fetch(cur SYS_REFCURSOR) IS
  i int;
  l clob;
  m blob;
BEGIN
  FETCH cur INTO i, l, m;
  DBMS_LOB.WRITEAPPEND(l, 4, 'PL/i');
END;
/
BEGIN;
SELECT lob_cursor() FROM dual;
FETCH 1 FROM mycur;
CALL lob_fetch('mycur');
CLOSE mycur;
SELECT lob_cursor() FROM dual;
SET ivorysql.lob_references = on;
FETCH 1 FROM mycur \gset
SELECT length FROM ora_lob_append(:'lob_ref_2', 'client', false);
COMMIT;
RESET ivorysql.lob_references;
SELECT id, c FROM lob_tab ORDER BY id;
DROP FUNCTION lob_cursor;
DROP PROCEDURE lob_fetch;
DROP PROCEDURE p_in;
DROP FUNCTION f_in;
DROP FUNCTION f_mod;
DROP PACKAGE lob_tmp_pkg;
DROP PACKAGE lob_pkg;
DROP FUNCTION side;
DROP FUNCTION get_lob;
DROP FUNCTION add_fn;
DROP PROCEDURE add_to;
DROP PROCEDURE add_in;
DROP PROCEDURE get_row;
DROP TABLE lob_elem;
DROP TABLE lob_tab CASCADE;

-- a collection in a record: a copy must not lose writes silently
CREATE TABLE lob_rec (id int primary key, c clob);
INSERT INTO lob_rec SELECT g, 'row' || g FROM generate_series(1, 3) g;
DECLARE
  TYPE tc IS TABLE OF CLOB;
  TYPE tr IS RECORD (n number, l tc, x clob);
  TYPE ta IS TABLE OF tr INDEX BY BINARY_INTEGER;
  r tr; r2 tr; l2 tc; a ta; v clob;
  PROCEDURE w(what varchar2, p IN OUT NOCOPY clob) IS
  BEGIN
    DBMS_LOB.WRITEAPPEND(p, 1, '+');
    RAISE NOTICE '%: written', what;
  EXCEPTION WHEN OTHERS THEN RAISE NOTICE '%: %', what, SQLERRM;
  END;
  PROCEDURE in_record(p tr) IS
    q tr := p;
  BEGIN
    w('element of a record argument', q.l(1));
  END;
  FUNCTION f RETURN tr IS
  BEGIN
    RETURN r;
  END;
BEGIN
  UPDATE lob_rec SET c = 'row' || id;
  r.l := tc();
  r.l.EXTEND(3);
  FOR i IN 1..3 LOOP
    SELECT c INTO v FROM lob_rec WHERE id = i FOR UPDATE;
    r.l(i) := v;
  END LOOP;
  w('element', r.l(1));
  DBMS_LOB.WRITEAPPEND(r.l(2), 2, '++');
  r.n := 5;
  w('after a change of another field', r.l(2));
  r.l(3) := 'copy';
  w('element with a copy', r.l(3));
  SELECT c INTO r.x FROM lob_rec WHERE id = 3 FOR UPDATE;
  w('field', r.x);
  r2 := r;
  w('field of a copied record', r2.x);
  w('element of a copied record', r2.l(1));
  l2 := r.l;
  w('element of a copied field', l2(1));
  a(1) := r;
  w('element of a record in a collection', a(1).l(1));
  in_record(r);
  r2 := f();
  w('element of a returned record', r2.l(1));
  r2.l := tc('new');
  w('new collection', r2.l(1));
  w('element, again', r.l(1));
END;
/
SELECT id, c::text FROM lob_rec ORDER BY id;
DROP TABLE lob_rec;

-- the LOB of a deleted row can be read, but there is nothing to write to
CREATE TABLE lob_del (id int, c clob);
INSERT INTO lob_del SELECT g, 'row' || g FROM generate_series(1, 4) g;
DECLARE
  TYPE tc IS TABLE OF CLOB;
  v clob;
  l tc;
BEGIN
  DELETE FROM lob_del WHERE id = 1 RETURNING c INTO v;
  RAISE NOTICE '%', v;
  BEGIN
    DBMS_LOB.WRITEAPPEND(v, 1, '!');
    RAISE NOTICE 'written';
  EXCEPTION WHEN OTHERS THEN RAISE NOTICE '%', SQLERRM;
  END;
  DELETE FROM (SELECT c AS d, id FROM lob_del) WHERE id = 2 RETURNING d INTO v;
  BEGIN
    DBMS_LOB.WRITEAPPEND(v, 1, '!');
    RAISE NOTICE 'written';
  EXCEPTION WHEN OTHERS THEN RAISE NOTICE 'inline view: %', SQLERRM;
  END;
  EXECUTE IMMEDIATE 'DELETE FROM lob_del WHERE id = 3 RETURNING c INTO :1' RETURNING INTO v;
  BEGIN
    DBMS_LOB.WRITEAPPEND(v, 1, '!');
    RAISE NOTICE 'written';
  EXCEPTION WHEN OTHERS THEN RAISE NOTICE 'dynamic: %', SQLERRM;
  END;
  DELETE FROM lob_del RETURNING c BULK COLLECT INTO l;
  BEGIN
    DBMS_LOB.WRITEAPPEND(l(1), 1, '!');
    RAISE NOTICE 'written';
  EXCEPTION WHEN OTHERS THEN RAISE NOTICE 'bulk collect: %', SQLERRM;
  END;
  -- a copy is a new LOB
  v := v || '';
  DBMS_LOB.WRITEAPPEND(v, 1, '!');
  RAISE NOTICE '%', v;
END;
/
DROP TABLE lob_del;

-- CASE, COALESCE and DECODE return the LOB of the table, and NVL a copy.  LOBs
-- from functions and subqueries can be those of a table, too.
CREATE TABLE regress_lob_case (id NUMBER PRIMARY KEY, c CLOB, c2 CLOB);
INSERT INTO regress_lob_case VALUES (1, 'abcdefghij', 'second');
SELECT pg_typeof(COALESCE(c, c2)), pg_typeof(DECODE(id, 1, c)), pg_typeof(CASE WHEN id = 1 THEN c ELSE 'x' END),
  pg_typeof(NVL(c, 'x')), pg_typeof(COALESCE(TO_NCLOB('x'), NULL)) FROM regress_lob_case;
CREATE FUNCTION regress_lob_same(p CLOB) RETURN CLOB IS BEGIN RETURN p; END;
/
CREATE FUNCTION regress_lob_get(n NUMBER) RETURN CLOB IS v CLOB; BEGIN SELECT c INTO v FROM regress_lob_case WHERE id = n; RETURN v; END;
/
CREATE FUNCTION regress_lob_new(p CLOB) RETURN CLOB IS v CLOB := p || '-'; BEGIN DBMS_LOB.WRITEAPPEND(v, 1, 'n'); RETURN v; END;
/
CREATE FUNCTION regress_lob_change(p CLOB) RETURN CLOB IS v CLOB := p; BEGIN DBMS_LOB.WRITEAPPEND(v, 1, 'n'); RETURN v; END;
/
DECLARE
  v CLOB; w CLOB;
  PROCEDURE ck(name VARCHAR2, p IN OUT CLOB) IS r VARCHAR2(100);
  BEGIN
    DBMS_LOB.WRITEAPPEND(p, 1, '!');
    SELECT c INTO r FROM regress_lob_case WHERE id = 1;
    RAISE NOTICE '% table: % variable: %', name, r, p;
  EXCEPTION WHEN OTHERS THEN RAISE NOTICE '% %', name, SQLERRM;
  END;
BEGIN
  SELECT COALESCE(c, c2) INTO v FROM regress_lob_case WHERE id = 1 FOR UPDATE; ck('COALESCE in SQL', v);
  SELECT DECODE(id, 1, c, c2) INTO v FROM regress_lob_case WHERE id = 1 FOR UPDATE; ck('DECODE in SQL', v);
  SELECT CASE WHEN id = 1 THEN c END INTO v FROM regress_lob_case WHERE id = 1 FOR UPDATE; ck('CASE in SQL', v);
  SELECT CASE id WHEN 2 THEN c ELSE COALESCE(NULL, c2, c) END INTO v FROM regress_lob_case WHERE id = 1 FOR UPDATE; ck('other column', v);
  SELECT c2 INTO v FROM regress_lob_case; RAISE NOTICE 'c2: %', v;
  SELECT NVL(c, c2) INTO v FROM regress_lob_case WHERE id = 1 FOR UPDATE; ck('NVL in SQL', v);
  SELECT CASE WHEN id = 1 THEN c || '' ELSE c END INTO v FROM regress_lob_case WHERE id = 1 FOR UPDATE; ck('copy in CASE', v);
  SELECT CASE WHEN random() >= 0 THEN c END INTO v FROM regress_lob_case WHERE id = 1 FOR UPDATE; ck('volatile condition', v);
  UPDATE regress_lob_case SET id = 1 WHERE id = 1 RETURNING COALESCE(c, c2) INTO v; ck('RETURNING', v);
  WITH x AS (SELECT c || '' AS d FROM regress_lob_case) SELECT d INTO v FROM x; ck('copy in WITH', v);
  WITH x AS (SELECT c AS d FROM regress_lob_case) SELECT d INTO v FROM x; ck('WITH', v);
  SELECT NVL2(id, c, c2) INTO v FROM regress_lob_case WHERE id = 1 FOR UPDATE; ck('NVL2 in SQL', v);
  SELECT c INTO w FROM regress_lob_case WHERE id = 1 FOR UPDATE; v := NVL(w, 'x'); ck('NVL in PL/SQL', v);
  SELECT c INTO w FROM regress_lob_case WHERE id = 1 FOR UPDATE; v := NVL(w, TO_CLOB('x')); ck('NVL in PL/SQL', v);
  SELECT c INTO w FROM regress_lob_case WHERE id = 1 FOR UPDATE; v := COALESCE(w, TO_CLOB('x')); ck('COALESCE in PL/SQL', v);
  SELECT c INTO w FROM regress_lob_case WHERE id = 1 FOR UPDATE; v := CASE WHEN 1 = 1 THEN w ELSE NULL END; ck('CASE in PL/SQL', v);
  SELECT regress_lob_same(c) INTO v FROM regress_lob_case WHERE id = 1 FOR UPDATE; ck('function in SQL', v);
  SELECT regress_lob_get(1) INTO v FROM dual; ck('function that reads the table', v);
  SELECT (SELECT c FROM regress_lob_case WHERE id = 1) INTO v FROM regress_lob_case WHERE id = 1 FOR UPDATE; ck('scalar subquery', v);
  SELECT regress_lob_new(c) INTO v FROM regress_lob_case; ck('new', v);
  SELECT regress_lob_same(c || '#') INTO v FROM regress_lob_case; ck('same of copy', v);
  SELECT regress_lob_same(w) INTO v FROM dual; ck('same of variable', v);
  w := 'temp'; SELECT regress_lob_same(w) INTO v FROM dual; ck('same of temporary', v);
  SELECT regress_lob_change(w) INTO v FROM dual; ck('change of temporary', v);
  BEGIN SELECT regress_lob_change(c) INTO v FROM regress_lob_case; ck('change', v); EXCEPTION WHEN OTHERS THEN RAISE NOTICE 'change %', SQLERRM; END;
  FOR q IN (SELECT regress_lob_get(1) AS x, regress_lob_new(c) AS y FROM regress_lob_case) LOOP v := q.x; ck('loop x', v); v := q.y; ck('loop y', v); END LOOP;
  FOR q IN (SELECT regress_lob_new(c) AS y FROM regress_lob_case) LOOP v := q.y; ck('loop y2', v); END LOOP;
  EXECUTE IMMEDIATE 'SELECT regress_lob_get(1) FROM dual' INTO v; ck('dynamic', v);
  SELECT TO_CLOB('a') INTO v FROM dual; ck('to_clob', v);
END;
/
DROP FUNCTION regress_lob_same(CLOB); DROP FUNCTION regress_lob_get(NUMBER); DROP FUNCTION regress_lob_new(CLOB); DROP FUNCTION regress_lob_change(CLOB);
DROP TABLE regress_lob_case;
