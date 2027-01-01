--
-- The limits of a collection type hold for every way to change a column, and
-- a row stays as it was if a limit is exceeded
--
CREATE SCHEMA cli;
SET search_path = cli;
CREATE TYPE three AS VARRAY(3) OF varchar2(3);
/
CREATE TYPE full_t AS TABLE OF number NOT NULL;
/
CREATE TABLE t (id number, v three, n full_t) NESTED TABLE n STORE AS n_store;
INSERT INTO t VALUES (1, three('a', 'b'), full_t(1, 2));
INSERT INTO t VALUES (2, three('c'), full_t());

-- too many elements
INSERT INTO t (id, v) VALUES (3, three('1', '2', '3', '4'));
UPDATE t SET v = three('1', '2', '3', '4');
UPDATE t SET v = CAST(MULTISET(SELECT level FROM dual CONNECT BY level <= 4) AS three);
UPDATE t SET v[4] = 'x' WHERE id = 1;
UPDATE t SET v = '{1,2,3,4}' WHERE id = 1;
MERGE INTO t USING dual ON (t.id = 1)
  WHEN MATCHED THEN UPDATE SET v = three('1', '2', '3', '4');
COPY t (id, v) FROM stdin;
3	{1,2,3,4}
\.
-- an element that is too long
UPDATE t SET v = three('long');
UPDATE t SET v[1] = 'long' WHERE id = 1;
-- NULL as an element
UPDATE t SET n = full_t(1, NULL);
UPDATE t SET n[1] = NULL WHERE id = 1;
UPDATE t SET n = CAST(MULTISET(SELECT v.column_value FROM TABLE(three(NULL)) v) AS full_t);
SELECT * FROM t ORDER BY id;
-- up to the limit
UPDATE t SET v = three('1', '2', '3') WHERE id = 2;
SELECT id, CARDINALITY(v) AS v, CARDINALITY(n) AS n FROM t ORDER BY id;

-- a type can't get other limits while a column has it
CREATE OR REPLACE TYPE three AS VARRAY(2) OF varchar2(3);
/
DROP TYPE three;
SELECT count(*) FROM t;

-- PostgreSQL's composite types and domains can have the name of a function,
-- and a call means the function
CREATE TYPE pair AS (a int);
CREATE FUNCTION pair(x int) RETURNS int LANGUAGE sql AS 'SELECT x + 1';
/
CREATE DOMAIN dom AS int;
CREATE FUNCTION dom(x int) RETURNS int LANGUAGE sql AS 'SELECT x + 2';
/
SELECT pair(1), dom(1) FROM dual;

SET client_min_messages = warning;
DROP SCHEMA cli CASCADE;
RESET client_min_messages;
RESET search_path;
