--
-- Conditions with package functions, methods of object types, functions of a WITH
-- clause and nested functions are evaluated after those of a view with
-- security_barrier and after policies, like conditions with other functions.
--
CREATE ROLE regress_qo_reader;
CREATE SCHEMA regress_qo;
SET search_path = regress_qo, public;

-- The views and policies below only have the rows with a < 100.
CREATE TABLE doc (a int, own varchar2(10));
INSERT INTO doc SELECT i, CASE WHEN i >= 100 THEN 'other' ELSE 'reader' END
  FROM generate_series(81, 120) i;
CREATE INDEX doc_a ON doc (a);
CREATE TABLE perm (own varchar2(10), usr varchar2(30));
INSERT INTO perm VALUES ('reader', 'regress_qo_reader');
CREATE TABLE num (a int, one int);
INSERT INTO num SELECT i, 1 FROM generate_series(1, 200) i;
ANALYZE doc, perm, num;

-- note() is called for each row, and result() says for which ones it was.
CREATE PACKAGE qo IS
  PROCEDURE note(n int);
  FUNCTION f(n int) RETURN int;
  FUNCTION result RETURN varchar2;
END;
/
CREATE PACKAGE BODY qo IS
  calls int := 0;
  others int := 0;
  PROCEDURE note(n int) IS
  BEGIN
    calls := calls + 1;
    IF n >= 100 THEN others := others + 1; END IF;
  END;
  FUNCTION f(n int) RETURN int IS
  BEGIN
    note(n);
    RETURN 1;
  END;
  FUNCTION result RETURN varchar2 IS
    r varchar2(100);
  BEGIN
    r := CASE WHEN calls = 0 THEN 'not called'
              WHEN others = 0 THEN 'only for its rows'
              ELSE 'also for other rows' END;
    calls := 0;
    others := 0;
    RETURN r;
  END;
END;
/
CREATE TYPE qo_obj AS OBJECT (n int, MEMBER FUNCTION m RETURN int);
/
CREATE TYPE BODY qo_obj AS
  MEMBER FUNCTION m RETURN int IS
  BEGIN
    qo.note(self.n);
    RETURN 1;
  END;
END;
/

CREATE VIEW v_join WITH (security_barrier) AS
  SELECT d.a, d.own FROM doc d JOIN perm p ON p.own = d.own
  WHERE p.usr = 'regress_qo_reader';
CREATE VIEW v_sub WITH (security_barrier) AS
  SELECT a, own FROM doc WHERE own IN (SELECT own FROM perm WHERE usr = 'regress_qo_reader');
CREATE VIEW v_group WITH (security_barrier) AS
  SELECT a, max(own) AS own FROM doc GROUP BY a HAVING max(own) = 'reader';
CREATE VIEW v_outer AS SELECT a FROM v_join WHERE a > 0;
CREATE VIEW v_outer_barrier WITH (security_barrier) AS SELECT a FROM v_outer;
GRANT USAGE ON SCHEMA regress_qo TO regress_qo_reader;
GRANT SELECT ON v_join, v_sub, v_group, v_outer, v_outer_barrier, num TO regress_qo_reader;
GRANT EXECUTE ON PACKAGE qo TO regress_qo_reader;
GRANT USAGE ON TYPE qo_obj TO regress_qo_reader;

SET ROLE regress_qo_reader;

-- The condition stays above the join.
EXPLAIN (COSTS OFF) SELECT count(*) FROM v_join WHERE qo.f(a) = 1;

-- package function
SELECT count(*) FROM v_join WHERE qo.f(a) = 1;
SELECT qo.result FROM dual;
SELECT count(*) FROM v_sub WHERE qo.f(a) = 1;
SELECT qo.result FROM dual;
SELECT count(*) FROM v_group WHERE qo.f(a) = 1;
SELECT qo.result FROM dual;
SELECT count(*) FROM v_outer WHERE qo.f(a) = 1;
SELECT qo.result FROM dual;
SELECT count(*) FROM v_outer_barrier WHERE qo.f(a) = 1;
SELECT qo.result FROM dual;

-- in other places of a condition
SELECT count(*) FROM v_join WHERE CASE WHEN a > 0 THEN qo.f(a) ELSE 0 END = 1;
SELECT qo.result FROM dual;
SELECT count(*) FROM v_join WHERE qo.f(a) IN (1, 2, 3);
SELECT qo.result FROM dual;
SELECT count(*) FROM v_join WHERE NOT (qo.f(a) = 2 OR qo.f(a) IS NULL);
SELECT qo.result FROM dual;
SELECT count(*) FROM v_join v JOIN num n ON n.a = v.a AND qo.f(v.a) = n.one;
SELECT qo.result FROM dual;
SELECT count(*) FROM num n LEFT JOIN v_join v ON n.a = v.a AND qo.f(v.a) = 1;
SELECT qo.result FROM dual;
SELECT count(*) FROM (SELECT a FROM v_join GROUP BY a HAVING qo.f(a) = 1) s;
SELECT qo.result FROM dual;

-- method of an object type
SELECT count(*) FROM v_join WHERE qo_obj(a).m() = 1;
SELECT qo.result FROM dual;

-- function of a WITH clause
WITH FUNCTION w(n int) RETURN int IS BEGIN qo.note(n); RETURN 1; END;
SELECT count(*) FROM v_join WHERE w(a) = 1;
/
SELECT qo.result FROM dual;

-- nested function
DO $$
DECLARE
  c int;
  FUNCTION l(n int) RETURN int IS
  BEGIN
    qo.note(n);
    RETURN 1;
  END;
BEGIN
  SELECT count(*) INTO c FROM v_join WHERE l(a) = 1;
  RAISE NOTICE '%', c;
END $$;
/
SELECT qo.result FROM dual;

-- prepared statement
SET plan_cache_mode = force_generic_plan;
SELECT count(*) FROM v_join WHERE qo.f(a) = $1 \parse qo_p
\bind_named qo_p 1 \g
SELECT qo.result FROM dual;
DEALLOCATE qo_p;
RESET plan_cache_mode;
RESET ROLE;

-- policies
ALTER TABLE doc ENABLE ROW LEVEL SECURITY;
GRANT SELECT, UPDATE, DELETE ON doc TO regress_qo_reader;
GRANT SELECT ON perm TO regress_qo_reader;
CREATE POLICY doc_policy ON doc USING (own = 'reader');
SET ROLE regress_qo_reader;
SELECT count(*) FROM doc WHERE qo.f(a) = 1;
SELECT qo.result FROM dual;
SET enable_seqscan = off;
SELECT count(*) FROM doc WHERE qo.f(a) = 1 AND a BETWEEN 90 AND 110;
SELECT qo.result FROM dual;
RESET enable_seqscan;
SELECT count(*) FROM doc d JOIN num n ON n.a = d.a AND qo.f(d.a) = n.one;
SELECT qo.result FROM dual;
SELECT count(*) FROM num WHERE a IN (SELECT a FROM doc WHERE qo.f(a) = 1);
SELECT qo.result FROM dual;
WITH FUNCTION w(n int) RETURN int IS BEGIN qo.note(n); RETURN 1; END;
SELECT count(*) FROM doc WHERE w(a) = 1;
/
SELECT qo.result FROM dual;
RESET ROLE;

ALTER POLICY doc_policy ON doc
  USING (own IN (SELECT own FROM perm WHERE usr = 'regress_qo_reader'));
SET ROLE regress_qo_reader;
SELECT count(*) FROM doc WHERE qo.f(a) = 1;
SELECT qo.result FROM dual;
BEGIN;
UPDATE doc SET own = own WHERE qo.f(a) = 1;
SELECT qo.result FROM dual;
DELETE FROM doc WHERE qo.f(a) = 1;
SELECT qo.result FROM dual;
ROLLBACK;

-- also if the planner wants parallel plans
SET debug_parallel_query = on;
SET min_parallel_table_scan_size = 0;
SET parallel_setup_cost = 0;
SET parallel_tuple_cost = 0;
SELECT count(*) FROM doc WHERE qo.f(a) = 1;
SELECT qo.result FROM dual;
SELECT count(*) FROM v_join WHERE qo.f(a) = 1;
SELECT qo.result FROM dual;
RESET debug_parallel_query;
RESET min_parallel_table_scan_size;
RESET parallel_setup_cost;
RESET parallel_tuple_cost;
RESET ROLE;

DROP VIEW v_outer_barrier, v_outer, v_group, v_sub, v_join;
DROP TABLE doc, perm, num;
DROP TYPE qo_obj;
DROP PACKAGE qo;
DROP SCHEMA regress_qo;
DROP ROLE regress_qo_reader;
