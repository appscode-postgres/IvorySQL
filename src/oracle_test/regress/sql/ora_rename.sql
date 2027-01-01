--
-- RENAME and NVL2 of Oracle
--
CREATE SCHEMA ora_rename;
SET search_path TO ora_rename, public;

--
-- RENAME works for tables, views and sequences
--
CREATE TABLE rn_tab (id int PRIMARY KEY, name varchar2(10));
INSERT INTO rn_tab VALUES (1, 'one');
CREATE VIEW rn_view AS SELECT name FROM rn_tab;
CREATE SEQUENCE rn_seq;
RENAME rn_tab TO rn_tab2;
RENAME rn_view TO rn_view2;
RENAME rn_seq TO rn_seq2;
SELECT * FROM rn_tab2;
SELECT * FROM rn_view2;
SELECT rn_seq2.nextval FROM dual;
BEGIN
  EXECUTE IMMEDIATE 'RENAME rn_tab2 TO rn_tab3';
END;
/
SELECT * FROM rn_view2;
-- errors
RENAME rn_none TO rn_x;
RENAME rn_tab3 TO rn_view2;
RENAME ora_rename.rn_tab3 TO rn_x;
RENAME rn_tab3 TO ora_rename.rn_x;
CREATE INDEX rn_idx ON rn_tab3 (name);
RENAME rn_idx TO rn_x;
CREATE SYNONYM rn_syn FOR rn_tab3;
RENAME rn_syn TO rn_x;
-- only the owner can do it
CREATE ROLE regress_ora_rename;
GRANT USAGE, CREATE ON SCHEMA ora_rename TO regress_ora_rename;
SET ROLE regress_ora_rename;
RENAME rn_tab3 TO rn_x;
RESET ROLE;
-- RENAME is still a name
CREATE TABLE rn_word (rename int);
SELECT rename FROM rn_word rename;

--
-- NVL2(a, b, c) has the type of b; c is converted to it
--
CREATE TABLE rn_nvl2 (id int, v varchar2(10), n number, d date);
INSERT INTO rn_nvl2 VALUES (1, 'x', 2.5, DATE '2020-01-02');
INSERT INTO rn_nvl2 VALUES (2, NULL, NULL, NULL);
SELECT NVL2(v, v, 5) a, NVL2(v, 'has', id) b, NVL2(n, id, n) c,
       NVL2(n, 1, '7') e, NVL2(d, 'set', d) f
  FROM rn_nvl2 ORDER BY id;
SELECT NVL2('', 1, 2) a, NVL2(NULL, 'x', 2) b, NVL2('x', NULL, 2) c FROM dual;
SELECT NVL2(v, sum(n), 0) FROM rn_nvl2 GROUP BY v ORDER BY 1;
-- of several numeric types, the one with the highest precedence is used
CREATE TABLE rn_num (id int, n number, f binary_float, d binary_double);
INSERT INTO rn_num VALUES (1, 2.5, 1.5, 1.25);
SELECT pg_typeof(NVL2(id, id, n)) a, pg_typeof(NVL2(id, n, d)) b,
       pg_typeof(NVL2(id, d, n)) c, pg_typeof(NVL(n, d)) d,
       pg_typeof(DECODE(id, 1, n, d)) e, NVL2(id, n, d) f, NVL2(NULL, n, d) g
  FROM rn_num;
-- a number has to be one
SELECT NVL2(v, 1, 'x') FROM rn_nvl2;
SELECT NVL2(v, d, 5) FROM rn_nvl2;
-- bind variables are numbered in the order of the text
DECLARE
  r varchar2(10);
BEGIN
  EXECUTE IMMEDIATE 'SELECT NVL2(:a, :b, :c) FROM dual' INTO r USING 'a', 'b', 'c';
  RAISE NOTICE '%', r;
  EXECUTE IMMEDIATE 'SELECT NVL2(:a, :b, NVL2(:c, :d, :e)) FROM dual'
    INTO r USING '', 'b', '', 'd', 'e';
  RAISE NOTICE '%', r;
END;
/
CREATE VIEW rn_nvl2_view AS SELECT NVL2(v, v, 5) a FROM rn_nvl2;
SELECT pg_get_viewdef('rn_nvl2_view'::regclass);

SET client_min_messages TO warning;
DROP SCHEMA ora_rename CASCADE;
DROP ROLE regress_ora_rename;
