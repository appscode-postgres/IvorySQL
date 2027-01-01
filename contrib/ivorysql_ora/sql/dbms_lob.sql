--
-- DBMS_LOB, EMPTY_CLOB and EMPTY_BLOB
--
CREATE TABLE lob_test (id number PRIMARY KEY, c clob, b blob, n nclob);

-- An empty LOB is not NULL, in contrast to an empty string.
INSERT INTO lob_test VALUES (1, EMPTY_CLOB(), EMPTY_BLOB(), EMPTY_CLOB());
INSERT INTO lob_test (id, c) VALUES (2, '');
SELECT id, CASE WHEN c IS NULL THEN 'null' ELSE 'not null' END AS c,
  CASE WHEN b IS NULL THEN 'null' ELSE 'not null' END AS b,
  DBMS_LOB.GETLENGTH(c) AS lc, DBMS_LOB.GETLENGTH(b) AS lb, DBMS_LOB.GETLENGTH(n) AS ln
  FROM lob_test ORDER BY id;
CREATE TABLE lob_default (id number, c clob DEFAULT EMPTY_CLOB() NOT NULL, b blob DEFAULT EMPTY_BLOB() NOT NULL);
INSERT INTO lob_default (id) VALUES (1);
SELECT count(*) FROM lob_default WHERE c IS NOT NULL AND b IS NOT NULL;
DROP TABLE lob_default;
DECLARE
  c clob := EMPTY_CLOB();
  d clob;
BEGIN
  RAISE INFO 'variable: % %', c IS NULL, d IS NULL;
  c := c || 'x';
  RAISE INFO '%', c;
END;
/

-- functions
UPDATE lob_test SET c = 'Hello, wörld! Hello!', b = hextoraw('00ff0a00ff0b'), n = 'nclob' WHERE id = 1;
SELECT DBMS_LOB.GETLENGTH(c) AS c, DBMS_LOB.GETLENGTH(b) AS b, DBMS_LOB.GETLENGTH(n) AS n, DBMS_LOB.GETLENGTH('literal') AS l, DBMS_LOB.GETLENGTH(NULL) AS x
  FROM lob_test WHERE id = 1;
SELECT DBMS_LOB.SUBSTR(c, 6, 8) AS a, DBMS_LOB.SUBSTR(c) AS b, DBMS_LOB.SUBSTR(c, 5) AS c, DBMS_LOB.SUBSTR(lob_loc => c, offset => 15, amount => 100) AS d,
  DBMS_LOB.SUBSTR(b, 2, 2) AS e FROM lob_test WHERE id = 1;
-- NULL for anything out of range
SELECT DBMS_LOB.SUBSTR(c, 5, 21) AS a, DBMS_LOB.SUBSTR(c, 0, 1) AS b, DBMS_LOB.SUBSTR(c, 5, 0) AS c, DBMS_LOB.SUBSTR(c, -1, 1) AS d,
  DBMS_LOB.SUBSTR(c, 32768, 1) AS e, DBMS_LOB.SUBSTR(c, NULL, 1) AS f, DBMS_LOB.SUBSTR(c, 5, 18446744073709551616) AS g FROM lob_test WHERE id = 1;
SELECT DBMS_LOB.INSTR(c, 'Hello') AS a, DBMS_LOB.INSTR(c, 'Hello', 2) AS b, DBMS_LOB.INSTR(c, 'Hello', 1, 2) AS c, DBMS_LOB.INSTR(c, 'Hello', 1, 3) AS d,
  DBMS_LOB.INSTR(c, 'rld') AS e, DBMS_LOB.INSTR(c, 'l%') AS f, DBMS_LOB.INSTR(c, 'x', 0) AS g, DBMS_LOB.INSTR(c, NULL) AS h,
  DBMS_LOB.INSTR(b, hextoraw('00ff'), 2) AS i, DBMS_LOB.INSTR('aaaa', 'aa', 1, 3) AS j FROM lob_test WHERE id = 1;
SELECT DBMS_LOB.COMPARE(c, c) AS a, DBMS_LOB.COMPARE(c, 'Hello') AS b, DBMS_LOB.COMPARE('Hello', c) AS c, DBMS_LOB.COMPARE(c, 'Hello', 5) AS d,
  DBMS_LOB.COMPARE(c, c, 5, 1, 15) AS e, DBMS_LOB.COMPARE(c, NULL) AS f, DBMS_LOB.COMPARE(c, c, 0) AS g, DBMS_LOB.COMPARE(b, b, 2, 1, 4) AS h,
  DBMS_LOB.COMPARE(EMPTY_CLOB(), EMPTY_CLOB()) AS i FROM lob_test WHERE id = 1;

-- procedures with a CLOB
DECLARE
  c clob;
  d clob;
  n number;
  i integer;
  s varchar2(100);
BEGIN
  DBMS_LOB.CREATETEMPORARY(c, TRUE);
  RAISE INFO 'new: % % %', DBMS_LOB.ISTEMPORARY(c), DBMS_LOB.GETLENGTH(c), c IS NULL;
  DBMS_LOB.OPEN(c, DBMS_LOB.LOB_READWRITE);
  s := 'grün';
  DBMS_LOB.WRITEAPPEND(c, length(s), s);
  DBMS_LOB.WRITEAPPEND(c, 2, '12345');
  RAISE INFO 'writeappend: "%"', c;
  DBMS_LOB.WRITE(c, 2, 4, 'ÄÖ');
  RAISE INFO 'write: "%"', c;
  DBMS_LOB.WRITE(c, 1, 10, 'x');
  RAISE INFO 'write beyond the end: "%"', c;
  DBMS_LOB.APPEND(c, '+more');
  RAISE INFO 'append: "%"', c;
  DBMS_LOB.TRIM(c, 5);
  RAISE INFO 'trim: "%"', c;
  n := 2;
  DBMS_LOB.ERASE(c, n, 2);
  RAISE INFO 'erase: "%" %', c, n;
  n := 100;
  DBMS_LOB.ERASE(c, n, 5);
  RAISE INFO 'erase: "%" %', c, n;
  n := 100;
  DBMS_LOB.ERASE(c, n, 50);
  RAISE INFO 'erase: "%" %', c, n;
  DBMS_LOB.COPY(c, 'abcdef', 3, 2, 3);
  RAISE INFO 'copy: "%"', c;
  DBMS_LOB.COPY(c, 'abcdef', DBMS_LOB.LOBMAXSIZE, 8, 1);
  RAISE INFO 'copy: "%"', c;
  i := 4;
  DBMS_LOB.READ(c, i, 2, s);
  RAISE INFO 'read: "%" %', s, i;
  i := 100;
  DBMS_LOB.READ(c, i, 12, s);
  RAISE INFO 'read: "%" %', s, i;
  -- a copy, not a second locator
  d := c;
  DBMS_LOB.TRIM(d, 0);
  RAISE INFO 'copy: % %, original: %', DBMS_LOB.GETLENGTH(d), d IS NULL, DBMS_LOB.GETLENGTH(c);
  DBMS_LOB.CLOSE(c);
  DBMS_LOB.FREETEMPORARY(c);
  RAISE INFO 'free: %', c IS NULL;
END;
/
-- with a BLOB and an NCLOB
DECLARE
  b blob;
  n nclob;
  amount binary_integer := 3;
  r raw(100);
BEGIN
  DBMS_LOB.CREATETEMPORARY(b, FALSE, DBMS_LOB.CALL);
  DBMS_LOB.WRITEAPPEND(b, 3, hextoraw('aabbcc'));
  DBMS_LOB.WRITE(b, 1, 6, hextoraw('dd'));
  RAISE INFO 'write: %', b;
  DBMS_LOB.ERASE(b, amount, 2);
  RAISE INFO 'erase: % %', b, amount;
  DBMS_LOB.APPEND(b, b);
  DBMS_LOB.TRIM(b, 7);
  RAISE INFO 'append, trim: %', b;
  DBMS_LOB.COPY(b, b, 1, 2, 7);
  RAISE INFO 'copy: %', b;
  DBMS_LOB.READ(b, amount, 1, r);
  RAISE INFO 'read: % %', r, amount;
  DBMS_LOB.CREATETEMPORARY(n, TRUE);
  DBMS_LOB.WRITEAPPEND(n, 3, 'äöü');
  RAISE INFO 'nclob: % %', n, DBMS_LOB.GETLENGTH(n);
END;
/
-- the usual loop over a LOB, and a big one
DECLARE
  c clob;
  amount integer;
  pos integer := 1;
  chunks integer := 0;
  buf varchar2(32767);
  total integer := 0;
BEGIN
  DBMS_LOB.CREATETEMPORARY(c, TRUE);
  FOR i IN 1 .. 100 LOOP
    DBMS_LOB.WRITEAPPEND(c, 32000, rpad('x', 32000, 'y'));
  END LOOP;
  LOOP
    BEGIN
      amount := 32767;
      DBMS_LOB.READ(c, amount, pos, buf);
      pos := pos + amount;
      total := total + length(buf);
      chunks := chunks + 1;
    EXCEPTION WHEN NO_DATA_FOUND THEN
      EXIT;
    END;
  END LOOP;
  RAISE INFO '% characters in % pieces', total, chunks;
END;
/

-- errors
CREATE PROCEDURE lob_error(what varchar2) IS
  c clob := 'abc';
  x clob;
  n number := 1;
  s varchar2(10);
BEGIN
  CASE what
    WHEN 'null lob' THEN DBMS_LOB.WRITEAPPEND(x, 1, 'a');
    WHEN 'null source' THEN DBMS_LOB.APPEND(c, x);
    WHEN 'null buffer' THEN DBMS_LOB.WRITEAPPEND(c, 1, NULL);
    WHEN 'null amount' THEN DBMS_LOB.WRITEAPPEND(c, NULL, 'a');
    WHEN 'amount 0' THEN DBMS_LOB.WRITEAPPEND(c, 0, 'a');
    WHEN 'short buffer' THEN DBMS_LOB.WRITE(c, 5, 1, 'abc');
    WHEN 'offset 0' THEN DBMS_LOB.WRITE(c, 1, 0, 'abc');
    WHEN 'big amount' THEN n := 32768; DBMS_LOB.READ(c, n, 1, s);
    WHEN 'end' THEN DBMS_LOB.READ(c, n, 4, s);
    WHEN 'trim' THEN DBMS_LOB.TRIM(c, 4);
    WHEN 'trim empty' THEN x := EMPTY_CLOB(); DBMS_LOB.TRIM(x, 4);
    WHEN 'copy' THEN DBMS_LOB.COPY(c, 'abc', 1, 1, 4);
    WHEN 'size' THEN DBMS_LOB.WRITE(c, 1, 2000000000, 'a');
    WHEN 'open mode' THEN DBMS_LOB.OPEN(c, 2);
  END CASE;
  RAISE INFO '%: ok', what;
EXCEPTION
  WHEN DBMS_LOB.INVALID_ARGVAL THEN RAISE INFO '%: INVALID_ARGVAL % %', what, SQLCODE, SQLERRM;
  WHEN DBMS_LOB.ACCESS_ERROR THEN RAISE INFO '%: ACCESS_ERROR % %', what, SQLCODE, SQLERRM;
  WHEN VALUE_ERROR THEN RAISE INFO '%: VALUE_ERROR % %', what, SQLCODE, SQLERRM;
  WHEN NO_DATA_FOUND THEN RAISE INFO '%: NO_DATA_FOUND % %', what, SQLCODE, SQLERRM;
  WHEN OTHERS THEN RAISE INFO '%: % %', what, SQLCODE, SQLERRM;
END;
/
BEGIN
  lob_error('null lob'); lob_error('null source'); lob_error('null buffer'); lob_error('null amount'); lob_error('amount 0');
  lob_error('short buffer'); lob_error('offset 0'); lob_error('big amount'); lob_error('end'); lob_error('trim');
  lob_error('trim empty'); lob_error('copy'); lob_error('size'); lob_error('open mode');
END;
/
DROP PROCEDURE lob_error;

-- conversion
SELECT NLS_CHARSET_ID('AL32UTF8') AS a, NLS_CHARSET_ID('we8iso8859p1') AS b, NLS_CHARSET_ID('CHAR_CS') AS c, NLS_CHARSET_ID('nothing') AS d, NLS_CHARSET_NAME(2000) AS e FROM dual;
CREATE PROCEDURE lob_convert(src clob, csid number, amount number := NULL) IS
  b blob;
  c clob;
  d integer := 1;
  s integer := 1;
  l integer := 0;
  w integer;
BEGIN
  DBMS_LOB.CREATETEMPORARY(b, TRUE);
  DBMS_LOB.CONVERTTOBLOB(b, src, NVL(amount, DBMS_LOB.LOBMAXSIZE), d, s, csid, l, w);
  RAISE INFO 'to blob: % dest_offset % src_offset % warning %', b, d, s, w;
  d := 1; s := 1;
  DBMS_LOB.CREATETEMPORARY(c, TRUE);
  DBMS_LOB.CONVERTTOCLOB(c, b, DBMS_LOB.LOBMAXSIZE, d, s, csid, l, w);
  RAISE INFO 'to clob: % dest_offset % src_offset % warning %', c, d, s, w;
END;
/
CALL lob_convert('a€ü', 0);
CALL lob_convert('a€ü', 873, 2);
CALL lob_convert('a€ü', 31);
CALL lob_convert('a€ü', NLS_CHARSET_ID('WE8MSWIN1252'));
CALL lob_convert('a€ü😀', 2000);
CALL lob_convert('a€ü😀', 2002);
CALL lob_convert('a€ü', 1);
CALL lob_convert('abc', 0, 4);
CALL lob_convert('abc', 12345);
CALL lob_convert(EMPTY_CLOB(), 873);
DROP PROCEDURE lob_convert;
-- bytes that are not valid, and a part of a character at the end
DECLARE
  c clob := 'x';
  d integer := 3;
  s integer := 1;
  l integer := 0;
  w integer;
BEGIN
  DBMS_LOB.CONVERTTOCLOB(c, hextoraw('61ff00c3a4'), DBMS_LOB.LOBMAXSIZE, d, s, 873, l, w);
  RAISE INFO '"%" dest_offset % src_offset % warning %', c, d, s, w;
  s := 1;
  DBMS_LOB.CONVERTTOCLOB(c, hextoraw('61c3a4'), 2, d, s, 873, l, w);
  RAISE INFO '"%" dest_offset % src_offset % warning %', c, d, s, w;
  s := 1;
  DBMS_LOB.CONVERTTOCLOB(c, hextoraw('0061d83dde'), DBMS_LOB.LOBMAXSIZE, d, s, 2000, l, w);
  RAISE INFO '"%" dest_offset % src_offset % warning %', c, d, s, w;
END;
/

-- These change the LOB in the table, see also dbms_lob_table.
CREATE PROCEDURE lob_append(l IN OUT NOCOPY clob, s varchar2) IS
BEGIN DBMS_LOB.WRITEAPPEND(l, length(s), s); END;
/
CREATE PROCEDURE lob_get(i number, l OUT clob) IS
BEGIN SELECT c INTO l FROM lob_test WHERE id = i FOR UPDATE; END;
/
CREATE FUNCTION lob_find(i number) RETURN clob IS l clob;
BEGIN SELECT c INTO l FROM lob_test WHERE id = i FOR UPDATE; RETURN l; END;
/
DECLARE v clob;
BEGIN
  INSERT INTO lob_test (id, c) VALUES (10, EMPTY_CLOB()) RETURNING c INTO v;
  DBMS_LOB.WRITEAPPEND(v, 4, 'text');
END;
/
DECLARE v clob;
BEGIN
  SELECT c INTO v FROM lob_test WHERE id = 1 FOR UPDATE;
  DBMS_LOB.OPEN(v, DBMS_LOB.LOB_READWRITE);
  DBMS_LOB.WRITE(v, 4, 1, 'text');
END;
/
DECLARE v blob;
BEGIN
  UPDATE lob_test SET b = EMPTY_BLOB() WHERE id = 1 RETURNING b INTO v;
  DBMS_LOB.APPEND(v, hextoraw('aa'));
END;
/
DECLARE r lob_test%ROWTYPE;
BEGIN
  SELECT * INTO r FROM lob_test WHERE id = 1 FOR UPDATE;
  DBMS_LOB.TRIM(r.c, 1);
END;
/
DECLARE
  CURSOR cur IS SELECT id, c FROM lob_test WHERE id = 1 FOR UPDATE;
  i number;
  v clob;
BEGIN
  OPEN cur;
  FETCH cur INTO i, v;
  CLOSE cur;
  DBMS_LOB.COPY(v, 'abc', 3);
END;
/
DECLARE v clob;
BEGIN
  FOR r IN (SELECT id, c FROM lob_test WHERE id = 1 FOR UPDATE) LOOP
    v := r.c;
    DBMS_LOB.WRITEAPPEND(v, 1, 'x');
  END LOOP;
END;
/
DECLARE v clob;
BEGIN
  EXECUTE IMMEDIATE 'SELECT c FROM lob_test WHERE id = 1 FOR UPDATE' INTO v;
  DBMS_LOB.WRITEAPPEND(v, 1, 'x');
END;
/
DECLARE v clob;
BEGIN
  SELECT c INTO v FROM lob_test WHERE id = 1 FOR UPDATE;
  lob_append(v, 'x');
END;
/
DECLARE v clob;
BEGIN
  lob_get(1, v);
  DBMS_LOB.WRITEAPPEND(v, 1, 'x');
END;
/
DECLARE v clob;
BEGIN
  v := lob_find(1);
  DBMS_LOB.WRITEAPPEND(v, 1, 'x');
END;
/
SELECT id, c, b FROM lob_test ORDER BY id;
-- These don't: a new value, another LOB, only reading.
DECLARE
  v clob;
  w clob;
  n integer := 5;
  s varchar2(10);
BEGIN
  SELECT c INTO v FROM lob_test WHERE id = 1 FOR UPDATE;
  DBMS_LOB.READ(v, n, 1, s);
  DBMS_LOB.CREATETEMPORARY(w, TRUE);
  DBMS_LOB.COPY(w, v, DBMS_LOB.LOBMAXSIZE);
  lob_append(w, '?');
  v := v || '+';
  lob_append(v, '!');
  UPDATE lob_test SET c = v WHERE id = 1;
  INSERT INTO lob_test (id, c) VALUES (11, w) RETURNING c || '+' INTO v;
  DBMS_LOB.WRITEAPPEND(v, 1, '+');
  RAISE INFO '% %', s, v;
END;
/
SELECT id, c FROM lob_test ORDER BY id;
DROP PROCEDURE lob_append;
DROP PROCEDURE lob_get;
DROP FUNCTION lob_find;

CREATE TABLE lob_elem (id number, c clob);
INSERT INTO lob_elem SELECT level, 'row' || level FROM dual CONNECT BY level <= 3;
-- elements of collections and fields of nested records
CREATE PACKAGE lob_types IS
  TYPE clobs IS TABLE OF clob;
  TYPE rec IS RECORD (id number, c clob);
  TYPE recs IS TABLE OF rec;
  TYPE outer_rec IS RECORD (n number, x rec, list recs);
  TYPE nested IS TABLE OF clobs;
  calls number := 0;
  FUNCTION next RETURN number;
END;
/
CREATE PACKAGE BODY lob_types IS
  FUNCTION next RETURN number IS BEGIN calls := calls + 1; RETURN calls; END;
END;
/
-- a temporary LOB: only this element changes, and the subscript is evaluated once
DECLARE
  a lob_types.clobs := lob_types.clobs('a', 'b', 'c');
  n lob_types.nested := lob_types.nested(lob_types.clobs('p', 'q'), lob_types.clobs('r', 's'));
  r lob_types.outer_rec;
  k lob_types.recs := lob_types.recs();
BEGIN
  DBMS_LOB.WRITEAPPEND(a(lob_types.next()), 1, '1');
  DBMS_LOB.WRITEAPPEND(a(lob_types.next()), 1, '2');
  RAISE INFO '% % % calls %', a(1), a(2), a(3), lob_types.calls;
  DBMS_LOB.WRITEAPPEND(n(2)(1), 1, '!');
  RAISE INFO '% % % %', n(1)(1), n(1)(2), n(2)(1), n(2)(2);
  r.x.id := 7;
  r.x.c := 'x';
  DBMS_LOB.WRITEAPPEND(r.x.c, 1, '+');
  r.list := lob_types.recs();
  r.list.EXTEND(2);
  r.list(1).c := 'l1';
  r.list(2).c := 'l2';
  DBMS_LOB.WRITEAPPEND(r.list(2).c, 1, '+');
  RAISE INFO '% % % %', r.x.id, r.x.c, r.list(1).c, r.list(2).c;
  k.EXTEND(2);
  k(1).id := 1;
  k(1).c := 'k';
  DBMS_LOB.WRITEAPPEND(k(1).c, 1, '+');
  DBMS_LOB.TRIM(k(1).c, 1);
  DBMS_LOB.WRITEAPPEND(k(1).c, 1, '-');
  RAISE INFO '% % %', k(1).id, k(1).c, k(2).c;
END;
/
-- LOBs of a table
CREATE PROCEDURE lob_elem_test(what number) IS
  a lob_types.clobs := lob_types.clobs('a', 'b');
  b lob_types.clobs;
  k lob_types.recs := lob_types.recs();
  n lob_types.nested := lob_types.nested(lob_types.clobs('p'));
  r lob_types.outer_rec;
  q lob_types.rec;
  v clob;
  CURSOR cur IS SELECT c FROM lob_elem FOR UPDATE;
  TYPE ids IS TABLE OF number;
  i ids := ids(1, 2);
BEGIN
  k.EXTEND;
  r.list := lob_types.recs();
  r.list.EXTEND(2);
  CASE what
  WHEN 1 THEN
    SELECT c INTO a(1) FROM lob_elem WHERE id = 1 FOR UPDATE;
    DBMS_LOB.WRITEAPPEND(a(2), 1, '+');
    RAISE INFO '% %', a(1), a(2);
    DBMS_LOB.WRITEAPPEND(a(1), 1, '+');
  WHEN 2 THEN
    INSERT INTO lob_elem VALUES (4, EMPTY_CLOB()) RETURNING c INTO r.list(2).c;
    DBMS_LOB.WRITEAPPEND(r.list(2).c, 1, '+');
  WHEN 3 THEN
    SELECT c INTO r.x.c FROM lob_elem WHERE id = 1 FOR UPDATE;
    DBMS_LOB.WRITEAPPEND(r.x.c, 1, '+');
  WHEN 4 THEN
    SELECT c BULK COLLECT INTO a FROM lob_elem FOR UPDATE;
    DBMS_LOB.WRITEAPPEND(a(2), 1, '+');
  WHEN 5 THEN
    SELECT id, c BULK COLLECT INTO k FROM lob_elem FOR UPDATE;
    k(2).id := 8;
    DBMS_LOB.WRITEAPPEND(k(2).c, 1, '+');
  WHEN 6 THEN
    OPEN cur;
    FETCH cur BULK COLLECT INTO a LIMIT 2;
    DBMS_LOB.WRITEAPPEND(a(2), 1, '+');
  WHEN 7 THEN
    EXECUTE IMMEDIATE 'SELECT c FROM lob_elem FOR UPDATE' BULK COLLECT INTO a;
    DBMS_LOB.WRITEAPPEND(a(2), 1, '+');
  WHEN 8 THEN
    UPDATE lob_elem SET id = id RETURNING c BULK COLLECT INTO a;
    DBMS_LOB.WRITEAPPEND(a(1), 1, '+');
  WHEN 9 THEN
    FORALL j IN 1 .. 2 UPDATE lob_elem SET id = id WHERE id = i(j) RETURNING c BULK COLLECT INTO a;
    DBMS_LOB.WRITEAPPEND(a(2), 1, '+');
  WHEN 10 THEN
    SELECT c BULK COLLECT INTO a FROM lob_elem FOR UPDATE;
    v := a(1);
    DBMS_LOB.WRITEAPPEND(v, 1, '+');
  WHEN 11 THEN
    SELECT c BULK COLLECT INTO a FROM lob_elem FOR UPDATE;
    b := a;
    DBMS_LOB.WRITEAPPEND(b(1), 1, '+');
  WHEN 12 THEN
    SELECT c INTO n(1)(1) FROM lob_elem WHERE id = 1 FOR UPDATE;
    DBMS_LOB.WRITEAPPEND(n(1)(1), 1, '+');
  WHEN 13 THEN
    SELECT id, c INTO k(1) FROM lob_elem WHERE id = 1 FOR UPDATE;
    DBMS_LOB.WRITEAPPEND(k(1).c, 1, '+');
  WHEN 14 THEN
    SELECT id, c INTO q FROM lob_elem WHERE id = 1 FOR UPDATE;
    k(1) := q;
    q := k(1);
    DBMS_LOB.WRITEAPPEND(q.c, 1, '+');
  WHEN 15 THEN
    SELECT id, c INTO q FROM lob_elem WHERE id = 1 FOR UPDATE;
    r.x := q;
    v := r.x.c;
    DBMS_LOB.WRITEAPPEND(v, 1, '+');
  WHEN 16 THEN
    SELECT c INTO v FROM lob_elem WHERE id = 1 FOR UPDATE;
    a(2) := v;
    DBMS_LOB.WRITEAPPEND(a(2), 1, '+');
  WHEN 17 THEN
    SELECT c BULK COLLECT INTO a FROM lob_elem FOR UPDATE;
    n(1) := a;
    DBMS_LOB.WRITEAPPEND(n(1)(3), 1, '+');
  WHEN 18 THEN
    FOR x IN (SELECT id, c FROM lob_elem WHERE id = 2 FOR UPDATE) LOOP
      k(1).c := x.c;
    END LOOP;
    DBMS_LOB.WRITEAPPEND(k(1).c, 1, '+');
  END CASE;
END;
/
DECLARE
  s varchar2(100);
BEGIN
  FOR i IN 1 .. 18 LOOP
    SAVEPOINT sp;
    BEGIN
      lob_elem_test(i);
      SELECT LISTAGG(c, ' ') WITHIN GROUP (ORDER BY c) INTO s FROM lob_elem;
      RAISE INFO '%: %', i, s;
    EXCEPTION WHEN OTHERS THEN
      RAISE INFO '%: %', i, SQLERRM;
    END;
    ROLLBACK TO sp;
  END LOOP;
END;
/
-- a new value is no LOB of the table any more
DECLARE
  a lob_types.clobs;
  k lob_types.recs;
BEGIN
  SELECT c BULK COLLECT INTO a FROM lob_elem WHERE id < 3 FOR UPDATE;
  SELECT id, c BULK COLLECT INTO k FROM lob_elem WHERE id < 3 FOR UPDATE;
  a(1) := 'new';
  DBMS_LOB.WRITEAPPEND(a(1), 1, '+');
  k(2).c := 'new';
  DBMS_LOB.WRITEAPPEND(k(2).c, 1, '+');
  k(1).c := k(2).c;
  DBMS_LOB.WRITEAPPEND(k(1).c, 1, '-');
  DBMS_LOB.CREATETEMPORARY(a(2), TRUE);
  DBMS_LOB.WRITEAPPEND(a(2), 1, '*');
  RAISE INFO '% % % %', a(1), a(2), k(1).c, k(2).c;
  a.DELETE;
  a.EXTEND;
  a(1) := 'x';
  DBMS_LOB.WRITEAPPEND(a(1), 1, '+');
  RAISE INFO '%', a(1);
END;
/
SELECT id, c FROM lob_elem ORDER BY id;
DROP PROCEDURE lob_elem_test;
DROP PACKAGE lob_types;
DROP TABLE lob_elem;

-- every user may use it, and it has the rights of the caller
CREATE ROLE regress_lob_user;
SET SESSION AUTHORIZATION regress_lob_user;
SELECT DBMS_LOB.SUBSTR('abc', 2, 2) AS a, DBMS_LOB.GETLENGTH(EMPTY_BLOB()) AS b FROM dual;
RESET SESSION AUTHORIZATION;
DROP ROLE regress_lob_user;
DROP TABLE lob_test;

-- the source of a copy can be the destination, too
DECLARE
  c clob := 'abc';
  d clob := rpad('x', 9000, 'y');
BEGIN
  DBMS_LOB.APPEND(c, c);
  DBMS_LOB.APPEND(c, c);
  RAISE INFO 'append: %', c;
  DBMS_LOB.COPY(c, c, 3, 13, 2);
  RAISE INFO 'copy: %', c;
  DBMS_LOB.APPEND(d, d);
  RAISE INFO 'long: % %', length(d), DBMS_LOB.SUBSTR(d, 3, 9000);
END;
/
