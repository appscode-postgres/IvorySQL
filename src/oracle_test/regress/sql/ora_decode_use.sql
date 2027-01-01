--
-- DECODE in all the places where an expression can be
--
CREATE SCHEMA dcu;
SET search_path = dcu;
CREATE TABLE emp (id number, name varchar2(10), job varchar2(10), sal number);
INSERT INTO emp VALUES (1, 'ann', 'boss', 50);
INSERT INTO emp VALUES (2, 'bob', NULL, 20);
INSERT INTO emp VALUES (3, 'cy', 'clerk', 10);
INSERT INTO emp VALUES (4, 'di', 'clerk', 15);

-- indexes, with the parentheses of an expression and without them
CREATE INDEX emp_d1 ON emp (DECODE(job, 'boss', 1, NULL, 2, 3));
CREATE UNIQUE INDEX emp_d2 ON emp ((DECODE(job, 'boss', 'only one', 'n' || id)));
INSERT INTO emp VALUES (5, 'ed', 'boss', 60);
SET enable_seqscan = off;
EXPLAIN (COSTS OFF)
SELECT name FROM emp WHERE DECODE(job, 'boss', 1, NULL, 2, 3) = 2;
SELECT name FROM emp WHERE DECODE(job, 'boss', 1, NULL, 2, 3) = 2;
RESET enable_seqscan;

-- constraints, default values, and a value that is assigned
CREATE TABLE chk (
  a number,
  b varchar2(5) CHECK (DECODE(b, 'x', 0, 1) = 1),
  c varchar2(5) DEFAULT DECODE(1, 1, 'one', 'more')
);
INSERT INTO chk (a, b) VALUES (1, 'y');
INSERT INTO chk (a, b) VALUES (2, 'x');
UPDATE chk SET a = DECODE(a, 1, 5, a), b = DECODE(b, 'y', 'z');
SELECT * FROM chk;

-- groups: the NULL of a total matches NULL, GROUPING tells it from the others
SELECT DECODE(GROUPING(job), 1, 'total', NVL(job, 'none')) AS who, sum(sal) AS sal
  FROM emp
  GROUP BY ROLLUP (job)
  ORDER BY GROUPING(job), who;
-- the usual way to turn rows into columns
SELECT sum(DECODE(job, 'clerk', sal, 0)) AS clerk,
       sum(DECODE(job, NULL, sal, 0)) AS none,
       count(DECODE(job, 'boss', 1)) AS bosses
  FROM emp;

-- the order of rows, a join, and one DECODE in another one
SELECT name FROM emp ORDER BY DECODE(job, NULL, 1, 'clerk', 2, 3), id;
SELECT a.name, b.name AS other
  FROM emp a JOIN emp b ON DECODE(a.id, 1, 2, 2, 3) = b.id
  ORDER BY a.id;
SELECT id,
       DECODE(job, NULL, DECODE(MOD(id, 2), 0, 'even', 'odd'),
                   'clerk', DECODE(id, 3, 'three')) AS d
  FROM emp ORDER BY id;

-- a default or a result that isn't needed is not evaluated
SELECT DECODE(id, 1, 'ok', TO_CHAR(6 / (id - 1))) AS d FROM emp ORDER BY id;
SELECT DECODE(id, 1, 1 / id, 2, 1 / (id - 1), 0) AS d FROM emp ORDER BY id;

-- too few arguments
SELECT DECODE(1) FROM dual;
SELECT DECODE(1, 2) FROM dual;

SET client_min_messages = warning;
DROP SCHEMA dcu CASCADE;
RESET client_min_messages;
RESET search_path;
