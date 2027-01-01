--
-- DECODE, and that arguments of it and similar functions are evaluated once
--
CREATE SEQUENCE decode_seq;
CREATE TABLE decode_tab (id number, c char(5), v varchar2(5), d date, r raw(3)) WITH ROWID;
INSERT INTO decode_tab VALUES (1, 'ab', 'ab', DATE '2024-01-01', 'AB');
INSERT INTO decode_tab (id) VALUES (NULL);
CREATE FUNCTION decode_f(x number) RETURN number IS
BEGIN
  RAISE NOTICE 'evaluated %', x;
  RETURN x;
END;
/

-- subqueries, as in the query of the JDBC driver for columns
SELECT DECODE((SELECT 1 FROM DUAL), 1, 'a', 'b') FROM DUAL;
SELECT DECODE(1, (SELECT 1 FROM DUAL), 'a', 'b') FROM DUAL;
SELECT DECODE(1, 2, (SELECT 'x' FROM DUAL), (SELECT 'y' FROM DUAL)) FROM DUAL;
SELECT id, DECODE((SELECT COUNT(*) FROM decode_tab i WHERE i.id = o.id), 0, 'no', 1, 'one') n
  FROM decode_tab o ORDER BY id;

-- NULL matches NULL
SELECT DECODE(NULL, NULL, 'y', 'n') a, DECODE(1, NULL, 'y', 'n') b,
  DECODE(NULL, 1, 'y', 'n') c, DECODE('', NULL, 'y', 'n') d,
  DECODE(1, 2, 'x') e, DECODE(1, 2, 1 / 0, 5) f FROM DUAL;
SELECT id, DECODE(id, NULL, 'null', 1, 'one') a, DECODE(v, 'ab', 'AB', NULL, 'null') b,
  DECODE(id, (SELECT MAX(id) FROM decode_tab WHERE id > 5), 'null', 'not') c
  FROM decode_tab ORDER BY id;

-- types
SELECT DECODE(c, 'ab', 'y', 'n') a, DECODE(v, 'ab ', 'y', 'n') b, DECODE(id, '1', 'y', 'n') c,
  DECODE(r, 'ab', 'y', 'n') d, DECODE(r, NULL, 'y', 'n') e, DECODE(v, r, 'y', 'n') f,
  DECODE(d, DATE '2024-01-01', 'y', 'n') g, DECODE(rowid, rowid, 'y', 'n') h
  FROM decode_tab WHERE id = 1;
SELECT DECODE(id, DATE '2024-01-01', 'y', 'n') FROM decode_tab;

-- the first search value determines the type, and strings are not padded
SELECT DECODE(1, '01', 'y', 'n') a, DECODE(1, '1', 'y', 'n') b, DECODE('01', 1, 'y', 'n') c,
  DECODE(CAST('ab' AS char(5)), 'ab', 'y', 'n') d, DECODE(CAST('ab' AS char(5)), 'ab   ', 'y', 'n') e,
  DECODE(DATE '2024-01-01', '2024-01-01', 'y', 'n') f, DECODE(0.5, NULL, 1, 0.50, 2) g,
  DECODE(HEXTORAW('ab'), 'AB', 'y', 'n') h FROM DUAL;

-- aggregates and window functions
SELECT DECODE(COUNT(*), 0, 'none', 2, 'two', 'x') a, DECODE(MAX(id), 1, 'one') b FROM decode_tab;
SELECT id, DECODE(ROW_NUMBER() OVER (ORDER BY id), 1, 'first', 'other') p FROM decode_tab ORDER BY id;
SELECT DECODE(id, 1, 'x', 'y') k, COUNT(*) FROM decode_tab GROUP BY DECODE(id, 1, 'x', 'y') ORDER BY 1;

-- each argument is evaluated once, and not if it isn't needed
SELECT DECODE(decode_f(2), 1, 'a', 2, 'b', 3, 'c', 'd') FROM DUAL;
SELECT DECODE(decode_f(5), decode_f(4), 'a', decode_f(5), 'b', decode_f(6), 'c', 'd') FROM DUAL;
SELECT DECODE(decode_f(NULL), decode_f(4), 'a', decode_f(NULL), 'b', 'd') FROM DUAL;
SELECT NVL(decode_f(1), decode_f(2)) FROM DUAL;
SELECT NVL2(decode_f(1), decode_f(2), decode_f(3)) FROM DUAL;
SELECT COALESCE(decode_f(NULL), decode_f(7), decode_f(8)) FROM DUAL;
SELECT NULLIF(decode_f(1), decode_f(2)) FROM DUAL;
SELECT GREATEST(decode_f(1), decode_f(2)), LEAST(decode_f(3), decode_f(4)) FROM DUAL;
SELECT CASE decode_f(2) WHEN 1 THEN 'a' WHEN 2 THEN 'b' WHEN 3 THEN 'c' END FROM DUAL;
SELECT DECODE(decode_seq.NEXTVAL, 5, 'a', 6, 'b', 7, 'c', 'd') a, NVL(decode_seq.NEXTVAL, 0) b FROM DUAL;
SELECT DECODE(decode_seq.NEXTVAL, 1, 'a', 2, 'b', 3, 'c', 'd') a FROM DUAL;
SELECT HEXTORAW('ab') || decode_seq.NEXTVAL a FROM DUAL;
SELECT decode_seq.CURRVAL FROM DUAL;

-- subqueries in the others
SELECT NVL((SELECT NULL FROM DUAL), 'x') a, NVL2((SELECT 1 FROM DUAL), 'x', 'y') b,
  COALESCE((SELECT NULL FROM DUAL), (SELECT 'z' FROM DUAL)) c, NULLIF((SELECT 1 FROM DUAL), 1) d,
  GREATEST((SELECT 1 FROM DUAL), (SELECT 2 FROM DUAL)) e,
  CASE (SELECT 1 FROM DUAL) WHEN (SELECT 1 FROM DUAL) THEN 'f' END f,
  HEXTORAW((SELECT 'ab' FROM DUAL)) || (SELECT 'cd' FROM DUAL) g FROM DUAL;

-- bind variables
SELECT DECODE($1, '1', 'a', 'b') a, DECODE(id, $2, 'a', 'b') b, DECODE(1, 2, 3, $3) c
  FROM decode_tab ORDER BY id \bind 1 1 4 \g

-- PL/iSQL
DECLARE
  n number := 2;
  s varchar2(10);
BEGIN
  s := DECODE(n, 1, 'one', 2, 'two');
  RAISE NOTICE '%', s;
  SELECT DECODE(n, (SELECT MAX(id) FROM decode_tab), 'max', 'other') INTO s FROM DUAL;
  RAISE NOTICE '%', s;
END;
/

-- views
CREATE VIEW decode_view AS
  SELECT DECODE(id, 1, 'one', NULL, 'null', 'other') a, DECODE((SELECT 1 FROM DUAL), id, 'y') b,
    DECODE('ab', v, 1, 2) c, DECODE(r, v, 1, 2) d, CASE v WHEN r THEN 1 ELSE 2 END e FROM decode_tab;
\d+ decode_view
SELECT * FROM decode_view ORDER BY a;
EXPLAIN (VERBOSE, COSTS OFF) SELECT DECODE(id, 1, 'a', NULL, 'b', 'c') FROM decode_tab WHERE DECODE(1, 1, 2, 3) = 2;

-- indexes on expressions need no parentheses
CREATE INDEX decode_i1 ON decode_tab (DECODE(id, 1, 'one', 'more'));
CREATE INDEX decode_i2 ON decode_tab (NVL(id, 1) DESC);
CREATE INDEX decode_i3 ON decode_tab (NVL2(id, 1, 2), NULLIF(id, 1) ASC, COALESCE(id, 2) DESC NULLS LAST);
CREATE INDEX decode_i4 ON decode_tab (id + 1, id * 2 + id DESC, (id - 1), 0);
CREATE INDEX decode_i5 ON decode_tab (UPPER(v) || 'x', v COLLATE "C" DESC);
CREATE INDEX decode_i6 ON decode_tab (v COLLATE "C" text_ops, (c));
CREATE INDEX decode_i7 ON decode_tab (CASE WHEN id = 1 THEN 1 END, -id);
SELECT indexdef FROM pg_indexes WHERE indexname LIKE 'decode_i%' ORDER BY indexname;
SET enable_seqscan = off;
EXPLAIN (COSTS OFF) SELECT * FROM decode_tab WHERE NVL(id, 1) = 1;
EXPLAIN (COSTS OFF) SELECT * FROM decode_tab WHERE DECODE(id, 1, 'one', 'more') = 'one';
-- an index that is made again from its definition has the same constants
SELECT indexdef AS def FROM pg_indexes WHERE indexname = 'decode_i1' \gset
DROP INDEX decode_i1;
:def;
EXPLAIN (COSTS OFF) SELECT * FROM decode_tab WHERE DECODE(id, 1, 'one', 'more') = 'one';
RESET enable_seqscan;
CREATE INDEX decode_i8 ON decode_tab (SUM(id));
CREATE INDEX decode_i8 ON decode_tab ((SELECT 1 FROM DUAL));

-- errors
SELECT DECODE(generate_series(1, 2), 1, 'a', 'b') FROM DUAL;
SELECT DECODE(1, 'x', 'a', 'b') FROM DUAL;

DROP VIEW decode_view;
DROP TABLE decode_tab;
DROP SEQUENCE decode_seq;
DROP FUNCTION decode_f(number);
