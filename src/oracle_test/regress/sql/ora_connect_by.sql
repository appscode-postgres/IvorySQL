--
-- Hierarchical queries: START WITH, CONNECT BY, ORDER SIBLINGS BY
--
\set VERBOSITY terse
CREATE TABLE cb_emp (id int, name varchar2(20), mgr int, sal number, dept int);
INSERT INTO cb_emp VALUES
  (1, 'king', NULL, 5000, 10),
  (2, 'blake', 1, 2850, 30),
  (3, 'clark', 1, 2450, 10),
  (4, 'jones', 1, 2975, 20),
  (5, 'scott', 4, 3000, 20),
  (6, 'ford', 4, 3000, 20),
  (7, 'smith', 6, 800, 20),
  (8, 'allen', 2, 1600, 30),
  (9, 'ward', 2, 1250, 30),
  (10, 'miller', 3, 1300, 10),
  (11, 'adams', 5, 1100, 20);
CREATE TABLE cb_dept (id int, dname varchar2(20));
INSERT INTO cb_dept VALUES (10, 'accounting'), (20, 'research'), (30, 'sales');

-- everything at once
SELECT LEVEL, LPAD(' ', 2*(LEVEL-1)) || name AS tree, SYS_CONNECT_BY_PATH(name, '/') AS path,
       CONNECT_BY_ROOT name AS root, CONNECT_BY_ISLEAF AS leaf, CONNECT_BY_ISCYCLE AS cycle,
       PRIOR name AS boss
  FROM cb_emp START WITH mgr IS NULL CONNECT BY NOCYCLE PRIOR id = mgr
  ORDER SIBLINGS BY name;
-- START WITH after CONNECT BY, PRIOR on the other side
SELECT level, name FROM cb_emp CONNECT BY mgr = PRIOR id START WITH id = 4
  ORDER SIBLINGS BY name DESC;
-- without START WITH every row is a root
SELECT CONNECT_BY_ROOT name AS root, count(*), sum(sal) FROM cb_emp
  CONNECT BY PRIOR id = mgr GROUP BY CONNECT_BY_ROOT name ORDER BY 1;
-- upwards
SELECT level, name FROM cb_emp START WITH name = 'smith' CONNECT BY id = PRIOR mgr;
-- several conditions, LEVEL in one of them, a condition without PRIOR
SELECT level, name, PRIOR sal - sal AS diff FROM cb_emp START WITH mgr IS NULL
  CONNECT BY PRIOR id = mgr AND PRIOR dept = dept AND LEVEL <= 2 AND sal > 100;
SELECT level, name FROM cb_emp START WITH id = 1
  CONNECT BY PRIOR id = mgr AND PRIOR (sal + 0) > sal ORDER SIBLINGS BY sal DESC, name;
-- each sort key has a collation of its own
SELECT level, name FROM cb_emp START WITH id = 4 CONNECT BY PRIOR id = mgr
  ORDER SIBLINGS BY dept, name COLLATE "C" DESC, name COLLATE "POSIX";

-- WHERE is applied after the hierarchy was built, except for joins
SELECT level, name FROM cb_emp WHERE name <> 'jones' AND level > 1
  START WITH mgr IS NULL CONNECT BY PRIOR id = mgr ORDER SIBLINGS BY name;
SELECT level, e.name, d.dname FROM cb_emp e, cb_dept d
  WHERE e.dept = d.id AND d.dname <> 'research'
  START WITH e.mgr IS NULL CONNECT BY PRIOR e.id = e.mgr ORDER SIBLINGS BY e.name;
SELECT level, e.name, d.dname FROM cb_emp e JOIN cb_dept d ON e.dept = d.id AND d.dname <> 'sales'
  START WITH e.mgr IS NULL CONNECT BY PRIOR e.id = e.mgr ORDER SIBLINGS BY e.name;
SELECT level, e.name, d.dname FROM cb_emp e, cb_dept d
  WHERE e.dept = d.id(+) AND d.id(+) <> 30
  START WITH e.mgr IS NULL CONNECT BY PRIOR e.id = e.mgr ORDER SIBLINGS BY d.dname NULLS FIRST, e.name;
EXPLAIN (COSTS OFF) SELECT level, name FROM cb_emp WHERE sal > 1000
  START WITH mgr IS NULL CONNECT BY NOCYCLE PRIOR id = mgr AND level < 9 ORDER SIBLINGS BY name DESC;

-- row generators
SELECT LEVEL FROM dual CONNECT BY LEVEL <= 5;
SELECT LEVEL / 2 AS half, CONNECT_BY_ISLEAF FROM dual CONNECT BY LEVEL <= 3;
SELECT count(*), min(LEVEL), max(LEVEL), sum(LEVEL) FROM dual CONNECT BY LEVEL <= 100000;
SELECT ROWNUM FROM dual CONNECT BY ROWNUM <= 3;
SELECT LEVEL FROM dual CONNECT BY 1 = 1 FETCH FIRST 3 ROWS ONLY;
SELECT LEVEL FROM dual WHERE ROWNUM <= 3 CONNECT BY 1 = 1;
SELECT LEVEL FROM dual CONNECT BY LEVEL <= 0;
SELECT to_date('2024-02-28', 'yyyy-mm-dd') + LEVEL - 1 AS d FROM dual CONNECT BY LEVEL <= 3;
SELECT regexp_substr('a,b,c', '[^,]+', 1, LEVEL) AS item FROM dual
  CONNECT BY regexp_substr('a,b,c', '[^,]+', 1, LEVEL) IS NOT NULL;
SELECT chr(64 + LEVEL) AS c FROM dual CONNECT BY LEVEL <= 3;
CREATE TABLE cb_two (x int);
INSERT INTO cb_two VALUES (1), (2);
SELECT LEVEL, x, SYS_CONNECT_BY_PATH(x, '-') AS path FROM cb_two CONNECT BY LEVEL <= 2 ORDER SIBLINGS BY x;
-- Oracle programmers repeat each row with this idiom
SELECT x, LEVEL FROM cb_two CONNECT BY PRIOR x = x AND PRIOR sys_guid() IS NOT NULL AND LEVEL <= 2;

-- grouping, window functions, DISTINCT, ROWNUM, ORDER BY
SELECT level, count(*), sum(sal) FROM cb_emp START WITH mgr IS NULL CONNECT BY PRIOR id = mgr
  GROUP BY level HAVING count(*) > 1 ORDER BY level;
SELECT level, name, row_number() OVER (PARTITION BY level ORDER BY name) AS n FROM cb_emp
  START WITH mgr IS NULL CONNECT BY PRIOR id = mgr AND level < 4 ORDER BY level, n;
SELECT DISTINCT level FROM cb_emp START WITH mgr IS NULL CONNECT BY PRIOR id = mgr ORDER BY level DESC;
SELECT ROWNUM, name FROM cb_emp WHERE ROWNUM <= 4 START WITH mgr IS NULL
  CONNECT BY PRIOR id = mgr ORDER SIBLINGS BY name;
SELECT name, level FROM cb_emp START WITH id = 4 CONNECT BY PRIOR id = mgr ORDER BY level DESC, name;

-- subqueries, CTEs, set operations, INSERT
SELECT dname, (SELECT count(*) FROM cb_emp e START WITH e.dept = d.id AND e.mgr = 1
                 CONNECT BY PRIOR e.id = e.mgr) AS n
  FROM cb_dept d ORDER BY dname;
SELECT d.dname, x.* FROM cb_dept d,
       LATERAL (SELECT level AS lv, name FROM cb_emp e WHERE e.dept = d.id
                  START WITH mgr IS NULL CONNECT BY PRIOR id = mgr) x
  WHERE lv < 3 ORDER BY 1, 2, 3;
WITH t AS (SELECT level AS lv, name FROM cb_emp START WITH mgr IS NULL CONNECT BY PRIOR id = mgr),
     m AS (SELECT 4 AS n FROM dual)
  SELECT name FROM t WHERE lv >= (SELECT n FROM m) ORDER BY 1;
SELECT name FROM cb_emp START WITH id IN (SELECT mgr FROM cb_emp WHERE id = 11)
  CONNECT BY PRIOR id = mgr;
SELECT level, x FROM (SELECT level AS x FROM dual CONNECT BY level <= 3)
  START WITH x = 1 CONNECT BY PRIOR x + 1 = x;
SELECT LEVEL FROM dual CONNECT BY LEVEL <= 2 UNION ALL SELECT -LEVEL FROM dual CONNECT BY LEVEL <= 2;
CREATE TABLE cb_copy AS SELECT level AS lv, SYS_CONNECT_BY_PATH(name, '/') AS path
  FROM cb_emp START WITH id = 2 CONNECT BY PRIOR id = mgr;
INSERT INTO cb_copy SELECT level, 'gen' || level FROM dual CONNECT BY level <= 2;
SELECT * FROM cb_copy ORDER BY lv, path;
\d cb_copy
PREPARE cb_prep(int, int) AS SELECT level, name FROM cb_emp START WITH id = $1
  CONNECT BY PRIOR id = mgr AND level <= $2 ORDER SIBLINGS BY name;
SET plan_cache_mode = force_generic_plan;
EXPLAIN (COSTS OFF) EXECUTE cb_prep(4, 2);
-- psql takes a line that starts with EXECUTE for a procedure call
SELECT 1 \; EXECUTE cb_prep(4, 2);
SELECT 1 \; EXECUTE cb_prep(2, 9);
RESET plan_cache_mode;
BEGIN;
DECLARE cb_cur SCROLL CURSOR FOR SELECT level FROM dual CONNECT BY level <= 4;
FETCH 3 FROM cb_cur;
FETCH PRIOR FROM cb_cur;
FETCH FIRST FROM cb_cur;
COMMIT;

-- NULLs and duplicate keys
CREATE TABLE cb_dup (id int, pid int, tag varchar2(5));
INSERT INTO cb_dup VALUES (1, NULL, 'a'), (1, NULL, 'b'), (2, 1, NULL), (NULL, 2, 'c'), (3, NULL, 'd');
SELECT level, id, tag, SYS_CONNECT_BY_PATH(tag, '/') AS path, CONNECT_BY_ISLEAF AS leaf FROM cb_dup
  START WITH pid IS NULL CONNECT BY PRIOR id = pid ORDER SIBLINGS BY tag;

-- loops
CREATE TABLE cb_loop (id int, pid int);
INSERT INTO cb_loop VALUES (1, 3), (2, 1), (3, 2), (4, 2), (5, 5);
SELECT level, id FROM cb_loop START WITH id = 1 CONNECT BY PRIOR id = pid;
SELECT level, id, CONNECT_BY_ISCYCLE AS cycle, CONNECT_BY_ISLEAF AS leaf FROM cb_loop
  START WITH id = 1 CONNECT BY NOCYCLE PRIOR id = pid ORDER SIBLINGS BY id;
SELECT level, id, CONNECT_BY_ISCYCLE AS cycle FROM cb_loop
  START WITH id = 5 CONNECT BY NOCYCLE PRIOR id = pid;
-- a loop that is not reached is no error
SELECT level, id FROM cb_loop START WITH id = 1 CONNECT BY PRIOR id = pid AND level < 4;
SELECT level, id FROM cb_loop START WITH id = 1 CONNECT BY PRIOR id = pid FETCH FIRST 3 ROWS ONLY;

-- views
CREATE VIEW cb_v1 AS
  SELECT level AS lv, e.name, d.dname, CONNECT_BY_ROOT (e.name || 'x') AS root, PRIOR e.sal + 1 AS psal,
         SYS_CONNECT_BY_PATH(e.name, '/') AS path, CONNECT_BY_ISLEAF AS leaf, CONNECT_BY_ISCYCLE AS cycle
    FROM cb_emp e, cb_dept d WHERE e.dept = d.id AND level < 4
    START WITH e.mgr IS NULL
    CONNECT BY NOCYCLE PRIOR e.id = e.mgr AND (PRIOR e.sal > e.sal OR level < 5)
    ORDER SIBLINGS BY e.name DESC NULLS LAST, d.id;
CREATE VIEW cb_v2 AS
  SELECT level, PRIOR (id + 1) AS p1, -(PRIOR id) AS p2, PRIOR id::text AS p3, (PRIOR id)::text AS p4,
         PRIOR CASE WHEN id > 1 THEN 1 END AS p5, count(*) AS n
    FROM cb_emp CONNECT BY PRIOR id = mgr
    GROUP BY level, PRIOR (id + 1), -(PRIOR id), PRIOR id::text, (PRIOR id)::text, PRIOR CASE WHEN id > 1 THEN 1 END;
CREATE VIEW cb_v3 AS SELECT a.x, (SELECT max(level) FROM dual CONNECT BY level <= a.x + 1) AS m
  FROM (SELECT level AS x FROM dual CONNECT BY level <= 3) a;
\d+ cb_v1
\d+ cb_v2
\d+ cb_v3
SELECT * FROM cb_v1;
SELECT * FROM cb_v3 ORDER BY x;
-- the printed definition must be good for making the same view again
DO $$
DECLARE
  v text;
  pretty boolean;
  again text;
BEGIN
  FOREACH v IN ARRAY ARRAY['cb_v1', 'cb_v2', 'cb_v3'] LOOP
    FOREACH pretty IN ARRAY ARRAY[true, false] LOOP
      EXECUTE 'CREATE VIEW cb_again AS ' || pg_get_viewdef(v::regclass, pretty);
      again := pg_get_viewdef('cb_again'::regclass, true);
      IF again <> pg_get_viewdef(v::regclass, true) THEN
        RAISE NOTICE 'definition of % changed to %', v, again;
      END IF;
      EXECUTE 'DROP VIEW cb_again';
    END LOOP;
  END LOOP;
END $$ LANGUAGE plpgsql;
UPDATE cb_v1 SET name = 'x';
-- it depends on all columns that it uses
SELECT a.attname FROM pg_depend d
  JOIN pg_rewrite r ON r.oid = d.objid AND d.classid = 'pg_rewrite'::regclass
  JOIN pg_attribute a ON a.attrelid = d.refobjid AND a.attnum = d.refobjsubid
  WHERE d.refobjid = 'cb_emp'::regclass AND r.ev_class = 'cb_v1'::regclass ORDER BY a.attnum;
-- columns with the names of operators must be quoted
CREATE VIEW cb_v4 AS SELECT "prior" - 1 AS a, -"connect_by_root" AS b, "prior" + 1 AS c
  FROM (SELECT PRIOR id, CONNECT_BY_ROOT id FROM cb_emp START WITH id = 4 CONNECT BY PRIOR id = mgr AND level < 3) q
  WHERE "prior" - 1 > 0;
\d+ cb_v4
SELECT * FROM cb_v4;
DO $$
BEGIN
  EXECUTE 'CREATE OR REPLACE VIEW cb_v4 AS ' || pg_get_viewdef('cb_v4'::regclass);
END $$ LANGUAGE plpgsql;
SELECT * FROM cb_v4;
DROP VIEW cb_v4;
-- a synonym in place of the table
CREATE SYNONYM cb_syn FOR cb_emp;
SELECT level, cb_syn.name FROM cb_syn START WITH cb_syn.id = 2 CONNECT BY PRIOR cb_syn.id = mgr ORDER SIBLINGS BY name;
DROP SYNONYM cb_syn;

-- PL/iSQL
CREATE FUNCTION cb_depth(root int) RETURN number IS
  n number;
  level number := 100;	-- the pseudocolumn wins inside the query
BEGIN
  SELECT max(level) INTO n FROM cb_emp START WITH id = root CONNECT BY PRIOR id = mgr;
  RETURN n + level;
END;
/
SELECT name, cb_depth(id) FROM cb_emp ORDER BY id;
DECLARE
  root int := 4;
  depth int := 2;
  n int;
  CURSOR c(r int) IS SELECT level AS lv, name FROM cb_emp START WITH id = r
    CONNECT BY PRIOR id = mgr AND level <= depth ORDER SIBLINGS BY name;
  rec record;
BEGIN
  FOR r IN (SELECT level AS lv, SYS_CONNECT_BY_PATH(name, '/') AS path FROM cb_emp START WITH id = root
              CONNECT BY PRIOR id = mgr ORDER SIBLINGS BY name) LOOP
    RAISE NOTICE '% %', r.lv, r.path;
  END LOOP;
  OPEN c(2);
  LOOP
    FETCH c INTO rec;
    EXIT WHEN c%NOTFOUND;
    RAISE NOTICE 'cursor % %', rec.lv, rec.name;
  END LOOP;
  CLOSE c;
  FOR i IN 1..3 LOOP
    SELECT max(level) INTO n FROM dual CONNECT BY level <= i;
    RAISE NOTICE 'max %', n;
  END LOOP;
  BEGIN
    SELECT count(*) INTO n FROM cb_loop CONNECT BY PRIOR id = pid;
  EXCEPTION WHEN OTHERS THEN
    RAISE NOTICE '% %', SQLCODE, SQLERRM;
  END;
END;
/
-- bind variables are numbered in the order of the text, wherever START WITH is
DECLARE
  n int;
  names varchar2(100);
BEGIN
  EXECUTE IMMEDIATE 'SELECT max(SYS_CONNECT_BY_PATH(name || :s, ''/'')), count(PRIOR :x) FROM cb_emp
    WHERE id > :a START WITH id = :r CONNECT BY PRIOR id = mgr AND level < :n'
    INTO names, n USING '!', 1, 0, 4, 3;
  RAISE NOTICE '% %', names, n;
  EXECUTE IMMEDIATE 'SELECT listagg(name, '','') WITHIN GROUP (ORDER BY name) FROM cb_emp
    CONNECT BY PRIOR id = mgr AND level <= :n START WITH id = :r'
    INTO names USING 2, 1;
  RAISE NOTICE '%', names;
  EXECUTE IMMEDIATE 'SELECT id FROM (SELECT id, level AS lv FROM cb_emp START WITH id = :r
    CONNECT BY PRIOR id = mgr ORDER SIBLINGS BY id * :s) WHERE lv = :n FETCH FIRST 1 ROW ONLY'
    INTO n USING 1, -1, 2;
  RAISE NOTICE '%', n;
END;
/

-- the new words are still good as names
CREATE TABLE cb_names (connect int, prior int, level int, siblings int, start int, connect_by_root int);
INSERT INTO cb_names VALUES (1, 2, 3, 4, 5, 6);
SELECT connect, prior, level, siblings, start, connect_by_root FROM cb_names;
SELECT prior x, level y, siblings FROM cb_names start;
SELECT t.level, level AS lv, t.prior, PRIOR t.prior AS pp FROM cb_names t CONNECT BY level < 3;
SELECT (SELECT max(level) FROM cb_names) AS inside FROM dual CONNECT BY level < 3;
DROP TABLE cb_names;

-- permissions and row level security
CREATE USER regress_cb_user;
CREATE TABLE cb_sec (id int, mgr int, secret text);
INSERT INTO cb_sec VALUES (1, NULL, 'a'), (2, 1, 'b'), (3, 2, 'c'), (4, 1, 'd');
GRANT SELECT (id, mgr) ON cb_sec TO regress_cb_user;
SET ROLE regress_cb_user;
SELECT id, level FROM cb_sec START WITH id = 1 CONNECT BY PRIOR id = mgr ORDER SIBLINGS BY id;
SELECT id FROM cb_sec START WITH id = 1 CONNECT BY PRIOR id = mgr AND secret = 'b';
SELECT id, PRIOR secret FROM cb_sec START WITH id = 1 CONNECT BY PRIOR id = mgr;
SELECT id FROM cb_sec START WITH id = 1 CONNECT BY PRIOR id = mgr ORDER SIBLINGS BY secret;
RESET ROLE;
GRANT SELECT ON cb_sec TO regress_cb_user;
ALTER TABLE cb_sec ENABLE ROW LEVEL SECURITY;
CREATE POLICY cb_policy ON cb_sec USING (id <> 2);
SET ROLE regress_cb_user;
SELECT id, level, secret FROM cb_sec START WITH id = 1 CONNECT BY PRIOR id = mgr;
RESET ROLE;
DROP TABLE cb_sec;
DROP USER regress_cb_user;

-- errors
SELECT level FROM cb_emp;
SELECT PRIOR id FROM cb_emp;
SELECT CONNECT_BY_ROOT id FROM cb_emp;
SELECT CONNECT_BY_ISLEAF FROM cb_emp;
SELECT SYS_CONNECT_BY_PATH(name, '/') FROM cb_emp;
SELECT id FROM cb_emp ORDER SIBLINGS BY id;
SELECT id FROM cb_emp START WITH id = 1;
SELECT CONNECT_BY_ISCYCLE FROM cb_emp CONNECT BY PRIOR id = mgr;
SELECT id FROM cb_emp START WITH level = 1 CONNECT BY PRIOR id = mgr;
SELECT id FROM cb_emp START WITH PRIOR id = 1 CONNECT BY PRIOR id = mgr;
SELECT id FROM cb_emp START WITH ROWNUM = 1 CONNECT BY PRIOR id = mgr;
SELECT id FROM cb_emp CONNECT BY CONNECT_BY_ROOT id = mgr;
SELECT id FROM cb_emp CONNECT BY SYS_CONNECT_BY_PATH(id, '/') = '/1';
SELECT id FROM cb_emp CONNECT BY CONNECT_BY_ISLEAF = 0;
SELECT id FROM cb_emp CONNECT BY count(*) = 1;
SELECT PRIOR level FROM cb_emp CONNECT BY PRIOR id = mgr;
SELECT PRIOR PRIOR id FROM cb_emp CONNECT BY PRIOR id = mgr;
SELECT PRIOR count(*) FROM cb_emp CONNECT BY PRIOR id = mgr;
SELECT SYS_CONNECT_BY_PATH(name) FROM cb_emp CONNECT BY PRIOR id = mgr;
SELECT SYS_CONNECT_BY_PATH(name, name) FROM cb_emp CONNECT BY PRIOR id = mgr;
SELECT SYS_CONNECT_BY_PATH(name, 'l') FROM cb_emp START WITH id = 2 CONNECT BY PRIOR id = mgr;
SELECT id FROM cb_emp CONNECT BY PRIOR id = mgr ORDER SIBLINGS BY id ORDER BY id;
SELECT id FROM cb_emp CONNECT BY PRIOR id = mgr ORDER SIBLINGS BY count(*);
SELECT id FROM cb_emp CONNECT BY PRIOR id = mgr FOR UPDATE;
CREATE VIEW cb_lock AS SELECT id, level AS lv FROM cb_emp START WITH mgr IS NULL CONNECT BY PRIOR id = mgr;
SELECT * FROM cb_lock FOR UPDATE;
SELECT v.id FROM cb_lock v JOIN cb_dept d ON v.id = d.id FOR UPDATE OF d;
DROP VIEW cb_lock;
SELECT level, count(*) FROM cb_emp CONNECT BY PRIOR id = mgr;

-- more rows than fit into work_mem
CREATE TABLE cb_big AS SELECT g AS id, nullif(trunc(g / 10), 0) AS pid, 'node' || g AS name FROM generate_series(1, 20000) g;
CREATE FUNCTION cb_digest() RETURN text IS
  r text;
BEGIN
  SELECT count(*) || ' ' || max(lv) || ' ' || md5(string_agg(path, ',' ORDER BY rn)) INTO r
    FROM (SELECT level AS lv, ROWNUM AS rn, SYS_CONNECT_BY_PATH(name, '/') AS path FROM cb_big
            START WITH pid IS NULL CONNECT BY PRIOR id = pid ORDER SIBLINGS BY name);
  RETURN r;
END;
/
CREATE TABLE cb_digests (d text);
INSERT INTO cb_digests SELECT cb_digest() FROM dual;
SET work_mem = '64kB';
SET hash_mem_multiplier = 1;
INSERT INTO cb_digests SELECT cb_digest() FROM dual;
RESET work_mem;
RESET hash_mem_multiplier;
SELECT count(DISTINCT d), min(split_part(d, ' ', 1)) AS nrows, min(split_part(d, ' ', 2)) AS depth FROM cb_digests;
-- hashing must not leak memory for each row
BEGIN;
DECLARE cb_cur CURSOR FOR SELECT id FROM (SELECT id::number AS id, pid::number AS pid FROM cb_big)
  START WITH pid IS NULL CONNECT BY PRIOR id = pid;
MOVE 19000 FROM cb_cur;
SELECT max(used_bytes) < 500000 AS ok FROM pg_backend_memory_contexts WHERE name = 'ExecutorState';
COMMIT;

--
-- Compare random forests, with loops, NULLs and duplicate keys, with
-- recursive queries.
--
CREATE TABLE cb_t (rid int, id int, pid int, v int, w int);
CREATE TABLE cb_res (who int, ord int, rid int, lvl int, path text, root int, leaf int, cyc int, pv int);
CREATE FUNCTION cb_compare(testcase int) RETURNS text LANGUAGE plpgsql AS $f$
DECLARE
  -- START WITH and WHERE conditions
  starts text[] := ARRAY['pid IS NULL', 'id = 1', 'v < 5', '1 = 1', 'pid IS NULL OR w = 1'];
  filters text[] := ARRAY['1 = 1', 'v > 3', 'level >= 2', 'w IS NULL', 'level <> 2 AND v < 8'];
  -- additional CONNECT BY conditions, in both languages, and the additional
  -- column that defines a loop
  conds text[] := ARRAY['1 = 1', 'PRIOR v <= v', 'w <> 2', 'level < 5', 'PRIOR v <> w'];
  rconds text[] := ARRAY['1 = 1', 'p.v <= c.v', 'c.w <> 2', 'p.level < 4', 'p.v <> c.w'];
  loopcols text[] := ARRAY['', ', v', '', '', ', v'];
  s int;
  c int;
  f int;
  n int;
  range int;
  acyclic boolean;
  pkey text;
  ckey text;
  bad int;
  loops boolean;
  failed boolean := false;
BEGIN
  PERFORM setseed(testcase / 1000.0);
  DELETE FROM cb_t;
  DELETE FROM cb_res;
  n := 1 + floor(random() * 25)::int;
  range := greatest(2, floor(n * (0.6 + random()))::int);
  acyclic := random() < 0.5;
  INSERT INTO cb_t
    SELECT g, i,
           CASE WHEN random() < 0.2 THEN NULL
                WHEN acyclic THEN floor(random() * i)::int
                ELSE 1 + floor(random() * range)::int END,
           CASE WHEN random() >= 0.1 THEN floor(random() * 10)::int END,
           CASE WHEN random() >= 0.2 THEN floor(random() * 4)::int END
      FROM (SELECT g, CASE WHEN random() >= 0.05 THEN 1 + floor(random() * range)::int END AS i
              FROM generate_series(1, n) g) x;
  s := 1 + floor(random() * 5)::int;
  c := 1 + floor(random() * 5)::int;
  f := 1 + floor(random() * 5)::int;
  pkey := 'ROW(id' || loopcols[c] || ')::text';
  ckey := 'ROW(c.id' || replace(loopcols[c], 'v', 'c.v') || ')::text';

  EXECUTE format($q$
    WITH RECURSIVE h(rid, id, v, w, level, path, root, pv, ord, keys) AS (
      SELECT rid, id, v, w, 1, '/' || coalesce(id::text, ''), id, NULL::int,
             ARRAY[coalesce(v, 99), rid], ARRAY[%1$s]
        FROM cb_t WHERE %2$s
      UNION ALL
      SELECT c.rid, c.id, c.v, c.w, p.level + 1, p.path || '/' || coalesce(c.id::text, ''), p.root, p.v,
             p.ord || ARRAY[coalesce(c.v, 99), c.rid], p.keys || %3$s
        FROM h p, cb_t c WHERE c.pid = p.id AND %4$s AND NOT %3$s = ANY (p.keys)),
    x AS (
      SELECT p.*,
             NOT EXISTS (SELECT 1 FROM cb_t c WHERE c.pid = p.id AND %4$s AND NOT %3$s = ANY (p.keys)) AS leaf,
             EXISTS (SELECT 1 FROM cb_t c WHERE c.pid = p.id AND %4$s AND %3$s = ANY (p.keys)) AS cyc
        FROM h p)
    INSERT INTO cb_res
      SELECT 1, row_number() OVER (ORDER BY ord), rid, x.level, path, root, leaf::int4, cyc::int4, pv
        FROM x WHERE %5$s $q$,
    pkey, starts[s], ckey, rconds[c], replace(filters[f], 'level', 'x.level'));
  EXECUTE format($q$
    INSERT INTO cb_res
      SELECT 2, ROWNUM, rid, level, SYS_CONNECT_BY_PATH(id, '/'), CONNECT_BY_ROOT id,
             CONNECT_BY_ISLEAF, CONNECT_BY_ISCYCLE, PRIOR v
        FROM cb_t WHERE %s START WITH %s CONNECT BY NOCYCLE PRIOR id = pid AND %s
        ORDER SIBLINGS BY v NULLS LAST, rid $q$,
    filters[f], starts[s], conds[c]);
  SELECT count(*) INTO bad FROM (
    SELECT ord, rid, lvl, path, root, leaf, cyc, pv FROM cb_res
      GROUP BY ord, rid, lvl, path, root, leaf, cyc, pv
      HAVING count(*) <> 2 OR count(DISTINCT who) <> 2);

  -- without NOCYCLE there must be an error if and only if there is a loop
  EXECUTE format($q$
    SELECT count(*) > 0 FROM (SELECT CONNECT_BY_ISCYCLE AS cyc FROM cb_t
      START WITH %s CONNECT BY NOCYCLE PRIOR id = pid AND %s) WHERE cyc = 1 $q$, starts[s], conds[c])
    INTO loops;
  BEGIN
    EXECUTE format('SELECT count(*) FROM (SELECT level FROM cb_t START WITH %s CONNECT BY PRIOR id = pid AND %s)',
                   starts[s], conds[c]) INTO n;
  EXCEPTION WHEN OTHERS THEN
    failed := SQLERRM LIKE 'ORA-01436:%';
  END;
  RETURN CASE WHEN bad > 0 THEN 'different' WHEN loops <> failed THEN 'wrong error' ELSE 'same' END
    || CASE WHEN loops THEN ', loops' ELSE '' END;
END $f$;
/
SELECT cb_compare(g) AS result, count(*) > 30 AS many FROM generate_series(1, 300) g GROUP BY 1 ORDER BY 1;

DROP FUNCTION cb_compare, cb_digest;
DROP FUNCTION cb_depth;
DROP VIEW cb_v1, cb_v2, cb_v3;
DROP TABLE cb_t, cb_res, cb_big, cb_digests, cb_copy, cb_loop, cb_dup, cb_two, cb_emp, cb_dept;
