--
-- Oracle's aggregate and analytic functions
--
-- KEEP, MEDIAN, STATS_MODE, RATIO_TO_REPORT, LISTAGG, NTH_VALUE ... FROM LAST,
-- IGNORE NULLS, aggregates with DISTINCT or an order over a partition, RANGE
-- windows over dates
--
CREATE TABLE ora_agg (id number, dept number, sal number, hired date, name varchar2(10), ts timestamp, f binary_double);
INSERT INTO ora_agg SELECT level, mod(level, 3), mod(level * 7, 11), DATE '2024-01-01' + mod(level * 5, 13), 'n' || level,
  TIMESTAMP '2024-01-01 00:00:00' + mod(level * 5, 13), level / 3 FROM dual CONNECT BY level <= 8;
INSERT INTO ora_agg VALUES (9, 3, NULL, NULL, NULL, NULL, NULL);

CREATE VIEW ora_agg_v1 AS SELECT dept,
  max(sal) KEEP (DENSE_RANK FIRST ORDER BY hired DESC NULLS LAST, id) a,
  count(*) KEEP (DENSE_RANK LAST ORDER BY sal) b,
  median(sal) m, median(hired) mh, median(ts) mt, stats_mode(dept) sm, grouping_id(dept) g,
  approx_count_distinct(sal) ac, bit_and_agg(id) ba, bit_or_agg(id) bo, bit_xor_agg(id) bx
  FROM ora_agg GROUP BY ROLLUP(dept);
CREATE VIEW ora_agg_v2 AS SELECT dept,
  listagg(DISTINCT sal, ';') WITHIN GROUP (ORDER BY sal DESC) lb,
  listagg(name, ',' ON OVERFLOW TRUNCATE WITHOUT COUNT) WITHIN GROUP (ORDER BY id) lc,
  listagg(name, '/' ON OVERFLOW TRUNCATE '~' WITH COUNT) WITHIN GROUP (ORDER BY id) ld,
  listagg(name, '/' ON OVERFLOW ERROR) WITHIN GROUP (ORDER BY id) le
  FROM ora_agg GROUP BY dept;
CREATE VIEW ora_agg_v3 AS SELECT id,
  max(sal) KEEP (DENSE_RANK FIRST ORDER BY hired) OVER (PARTITION BY dept) a,
  count(DISTINCT dept) OVER () b,
  listagg(name, ',') WITHIN GROUP (ORDER BY id DESC) OVER (PARTITION BY dept) c,
  median(sal) OVER (PARTITION BY dept) d,
  percentile_cont(0.25) WITHIN GROUP (ORDER BY sal DESC) OVER w e,
  ratio_to_report(sal) OVER (PARTITION BY dept) f
  FROM ora_agg WINDOW w AS (PARTITION BY dept);
CREATE VIEW ora_agg_v4 AS SELECT id,
  nth_value(sal, 2) FROM LAST IGNORE NULLS OVER (ORDER BY id) g,
  nth_value(sal, 2) FROM FIRST OVER (ORDER BY id) g1,
  lag(nvl(sal, 0) IGNORE NULLS) OVER (ORDER BY id) h,
  last_value(sal) IGNORE NULLS OVER (ORDER BY id) h1,
  first_value(sal RESPECT NULLS) OVER (ORDER BY id) i,
  sum(sal) OVER (ORDER BY hired RANGE BETWEEN 2.5 PRECEDING AND INTERVAL '3' HOUR FOLLOWING) j,
  count(DISTINCT sal) FILTER (WHERE id > 2) OVER (PARTITION BY dept) l
  FROM ora_agg;
\d+ ora_agg_v1
\d+ ora_agg_v2
\d+ ora_agg_v3
\d+ ora_agg_v4
SELECT * FROM ora_agg_v1 ORDER BY dept;
SELECT * FROM ora_agg_v2 ORDER BY dept;
SELECT * FROM ora_agg_v3 ORDER BY id;
SELECT * FROM ora_agg_v4 ORDER BY id;
-- the definitions are valid
DO $$
DECLARE
  n number;
BEGIN
  FOR i IN 1 .. 4 LOOP
    EXECUTE IMMEDIATE 'CREATE VIEW ora_agg_copy AS ' || pg_get_viewdef('ora_agg_v' || i);
    EXECUTE IMMEDIATE 'SELECT count(*) FROM (SELECT * FROM ora_agg_v' || i || ' MINUS SELECT * FROM ora_agg_copy)' INTO n;
    RAISE NOTICE 'view %: % rows differ', i, n;
    EXECUTE IMMEDIATE 'DROP VIEW ora_agg_copy';
  END LOOP;
END $$;
/
-- the name of the column
SELECT nth_value(sal, 1) FROM LAST OVER (ORDER BY id) FROM ora_agg WHERE id = 1;
-- no rows
SELECT max(sal) KEEP (DENSE_RANK FIRST ORDER BY id), median(sal), stats_mode(sal), listagg(name), bit_or_agg(id), approx_count_distinct(id)
  FROM ora_agg WHERE id < 0;
-- a null can be first or last
SELECT count(sal) KEEP (DENSE_RANK LAST ORDER BY hired) a, count(*) KEEP (DENSE_RANK LAST ORDER BY hired) b,
  max(id) KEEP (DENSE_RANK FIRST ORDER BY sal NULLS FIRST) c FROM ora_agg;
-- the sum is zero
SELECT x, ratio_to_report(x) OVER () r FROM (SELECT 1 x FROM dual UNION ALL SELECT -1 FROM dual) ORDER BY x;

-- LISTAGG is limited to 4000 bytes
SELECT listagg(rpad('x', 1000, 'x'), ',') WITHIN GROUP (ORDER BY level) FROM dual CONNECT BY level <= 10;
SELECT length(x), substr(x, -12) FROM (SELECT listagg(rpad('x', 1000, 'x'), ',' ON OVERFLOW TRUNCATE) WITHIN GROUP (ORDER BY level) x FROM dual CONNECT BY level <= 10);
SELECT length(x), substr(x, -12) FROM (SELECT listagg(rpad('x', 1000, 'x'), ',' ON OVERFLOW TRUNCATE '##' WITHOUT COUNT) WITHIN GROUP (ORDER BY level) x FROM dual CONNECT BY level <= 10);

-- errors
SELECT listagg(name, ',') WITHIN GROUP (ORDER BY id) OVER (PARTITION BY dept ORDER BY id) FROM ora_agg;
SELECT count(DISTINCT sal) OVER (w) FROM ora_agg WINDOW w AS (ORDER BY id);
SELECT max(sal) KEEP (DENSE_RANK FIRST ORDER BY id) OVER (ROWS UNBOUNDED PRECEDING) FROM ora_agg;
SELECT median(DISTINCT sal) FROM ora_agg;
SELECT median(sal) KEEP (DENSE_RANK FIRST ORDER BY id) FROM ora_agg;
SELECT lower(name) KEEP (DENSE_RANK FIRST ORDER BY id) FROM ora_agg;
SELECT row_number() KEEP (DENSE_RANK FIRST ORDER BY id) OVER (PARTITION BY dept) FROM ora_agg;
SELECT max(sal) FROM LAST OVER (ORDER BY id) FROM ora_agg;
SELECT listagg(name, ',' ON OVERFLOW foo) FROM ora_agg;
SELECT sum(sal) OVER (ORDER BY hired RANGE -1 PRECEDING) FROM ora_agg;

-- the words are still names
CREATE TABLE ora_agg_k (keep number, median number, overflow number);
INSERT INTO ora_agg_k VALUES (1, 2, 3);
SELECT max(keep) keep, max(median) median FROM ora_agg_k keep;
SELECT max(overflow) FROM ora_agg_k last;
-- a function of the user
CREATE FUNCTION median(a number, b number) RETURN number IS BEGIN RETURN a + b; END;
/
SELECT median(1, 2), median(median) FROM ora_agg_k;
DROP FUNCTION median(number, number);

-- bind variables in the clauses
DECLARE
  a number;
  b varchar2(100);
BEGIN
  EXECUTE IMMEDIATE 'SELECT max(sal + :1) KEEP (DENSE_RANK FIRST ORDER BY id + :2), listagg(name, '','') WITHIN GROUP (ORDER BY id * :3)
    FROM ora_agg WHERE id < :4' INTO a, b USING 100, 1, -1, 5;
  RAISE NOTICE '% %', a, b;
  EXECUTE IMMEDIATE 'SELECT max(x), max(y) FROM (SELECT count(DISTINCT sal + :1) OVER (PARTITION BY mod(id, :2)) x,
    nth_value(sal, :3) FROM LAST OVER (ORDER BY id) y FROM ora_agg WHERE id < :4)' INTO a, b USING 100, 2, 1, 6;
  RAISE NOTICE '% %', a, b;
END;
/
-- a large partition, with the rows on disk
SET work_mem = '64kB';
SELECT count(*), max(length(a)), min(b), min(c) FROM (
  SELECT listagg(mod(level, 10), ',' ON OVERFLOW TRUNCATE) WITHIN GROUP (ORDER BY level) OVER () a,
    count(DISTINCT level) OVER (PARTITION BY mod(level, 2)) b, median(level) OVER () c FROM dual CONNECT BY level <= 10000);
RESET work_mem;

-- PL/iSQL
DECLARE
  x number;
  y varchar2(100);
BEGIN
  SELECT max(sal) KEEP (DENSE_RANK LAST ORDER BY id), listagg(name, ',' ON OVERFLOW TRUNCATE) WITHIN GROUP (ORDER BY id)
    INTO x, y FROM ora_agg WHERE id < 9;
  RAISE NOTICE '% %', x, y;
END;
/

--
-- Compare with other ways to write the same
--
CREATE TABLE ora_agg_r (id number, g number, k number, k2 number, v number, d date, s varchar2(10));
INSERT INTO ora_agg_r SELECT level, mod(level * 7919, 17), CASE WHEN mod(level, 11) = 0 THEN NULL ELSE mod(level * 104729, 23) END,
  mod(level * 31, 5), CASE WHEN mod(level, 7) = 0 THEN NULL ELSE mod(level * 48271, 1009) / 10 END,
  DATE '2020-01-01' + mod(level * 911, 100) + mod(level, 24) / 24, 's' || mod(level * 17, 97) FROM dual CONNECT BY level <= 500;
INSERT INTO ora_agg_r SELECT 500 + level, 100, NULL, NULL, NULL, NULL, NULL FROM dual CONNECT BY level < 4;
ANALYZE ora_agg_r;
CREATE FUNCTION ora_agg_same(q1 varchar2, q2 varchar2) RETURN varchar2 IS
  n number;
BEGIN
  EXECUTE IMMEDIATE 'select count(*) from (((' || q1 || ') minus (' || q2 || ')) union all ((' || q2 || ') minus (' || q1 || ')))' INTO n;
  RETURN CASE WHEN n = 0 THEN 'same' ELSE n || ' differences' END;
END;
/
CREATE TABLE ora_agg_chk (n number, q1 varchar2(2000), q2 varchar2(2000));
INSERT INTO ora_agg_chk VALUES (1, 'select g, max(v) keep (dense_rank first order by k) x, sum(v) keep (dense_rank last order by k) y, count(*) keep (dense_rank last order by k nulls first) z, min(s) keep (dense_rank first order by k desc, k2) w, count(v) keep (dense_rank first order by k nulls first) c from ora_agg_r group by g',
'select g, max(case when r1=1 then v end), sum(case when r2=1 then v end), count(case when r3=1 then 1 end), min(case when r4=1 then s end), count(case when r5=1 then v end) from (select ora_agg_r.*, rank() over (partition by g order by k) r1, rank() over (partition by g order by k desc nulls first) r2, rank() over (partition by g order by k desc nulls last) r3, rank() over (partition by g order by k desc, k2) r4, rank() over (partition by g order by k nulls first) r5 from ora_agg_r) a group by g');
INSERT INTO ora_agg_chk VALUES (2, 'select id, max(v) keep (dense_rank first order by k) over (partition by g) x, count(distinct k) over (partition by g) y, listagg(s, '','') within group (order by id) over (partition by g) z, median(v) over (partition by g) m, percentile_disc(0.3) within group (order by v desc) over (partition by g) p, sum(distinct k2) over () q from ora_agg_r where id < 200',
'select id, x,y,z,m,p,q from ora_agg_r join (select g gg, max(v) keep (dense_rank first order by k) x, count(distinct k) y, listagg(s, '','') within group (order by id) z, median(v) m, percentile_disc(0.3) within group (order by v desc) p from ora_agg_r where id < 200 group by g) b on g = gg cross join (select sum(distinct k2) q from ora_agg_r where id < 200) c where id < 200');
INSERT INTO ora_agg_chk VALUES (3, 'select g, median(v) m from ora_agg_r group by g', 'select g, avg(v) from (select g, v, row_number() over (partition by g order by v) rn, count(v) over (partition by g) c from ora_agg_r where v is not null) a where rn in (floor((c+1)/2), ceil((c+1)/2)) group by g union all select 100, null from dual');
INSERT INTO ora_agg_chk VALUES (4, 'select g, count(distinct v) keep (dense_rank last order by k2) x, avg(distinct v) keep (dense_rank first order by k2) y from ora_agg_r group by g',
'select g, count(distinct case when r2=1 then v end), avg(distinct case when r1=1 then v end) from (select ora_agg_r.*, rank() over (partition by g order by k2) r1, rank() over (partition by g order by k2 desc nulls first) r2 from ora_agg_r) a group by g');
INSERT INTO ora_agg_chk VALUES (5, 'select g, k2, max(v) keep (dense_rank last order by d) x, stats_mode(k2) m, sum(v) s from ora_agg_r group by grouping sets ((g),(k2),(g,k2),())',
'select g, null, max(v) keep (dense_rank last order by d), stats_mode(k2), sum(v) from ora_agg_r group by g union all select null, k2, max(v) keep (dense_rank last order by d), stats_mode(k2), sum(v) from ora_agg_r group by k2 union all select g, k2, max(v) keep (dense_rank last order by d), stats_mode(k2), sum(v) from ora_agg_r group by g, k2 union all select null, null, max(v) keep (dense_rank last order by d), stats_mode(k2), sum(v) from ora_agg_r');
INSERT INTO ora_agg_chk VALUES (6, 'select id, round(ratio_to_report(v) over (partition by g), 20) x from ora_agg_r', 'select id, round(v / sum(v) over (partition by g), 20) from ora_agg_r');
INSERT INTO ora_agg_chk VALUES (7, 'select id, sum(v) over (order by d range between 3 preceding and 2 following) x, count(*) over (order by d desc range between 1.5 preceding and current row) y, sum(v) over (order by d range between interval ''30'' day preceding and interval ''36'' hour following) z from ora_agg_r where id <= 150',
'select id, (select sum(v) from ora_agg_r b where id <= 150 and b.d between a.d-3 and a.d+2), (select count(*) from ora_agg_r b where id <= 150 and b.d between a.d and a.d+1.5), (select sum(v) from ora_agg_r b where id <= 150 and b.d between a.d - interval ''30'' day and a.d+1.5) from ora_agg_r a where id <= 150');
INSERT INTO ora_agg_chk VALUES (8, 'select id, nth_value(v, 2) from last over (partition by g order by id rows between 3 preceding and current row) x, last_value(v ignore nulls) over (partition by g order by id) y, lag(v ignore nulls, 2, -1) over (partition by g order by id) z from ora_agg_r where id < 150',
'select id, (select v from (select v, row_number() over (order by id desc) rn from (select * from (select b.*, row_number() over (order by id desc) q from ora_agg_r b where b.g=a.g and b.id<=a.id and b.id < 150) where q <= 4)) where rn = 2), (select v from (select v, row_number() over (order by id desc) rn from ora_agg_r b where b.g=a.g and b.id<=a.id and v is not null) where rn=1), nvl((select v from (select v, row_number() over (order by id desc) rn from ora_agg_r b where b.g=a.g and b.id<a.id and v is not null) where rn=2), -1) from ora_agg_r a where id < 150');
INSERT INTO ora_agg_chk VALUES (9, 'select g, bit_and_agg(id) a, bit_or_agg(id) b, bit_xor_agg(id) c from ora_agg_r group by g', 'select g, bit_and(id::int8), bit_or(id::int8), bit_xor(id::int8) from ora_agg_r group by g');
INSERT INTO ora_agg_chk VALUES (10, 'select g, listagg(distinct k, '','') within group (order by k) x, listagg(distinct s, '';'') within group (order by s desc) y from ora_agg_r group by g', 'select g, listagg(k, '','') within group (order by k), (select listagg(s, '';'') within group (order by s desc) from (select distinct s from ora_agg_r c where c.g=a.g) x) from (select distinct g, k from ora_agg_r) a group by g');
INSERT INTO ora_agg_chk VALUES (11, 'select a.id, x, y from ora_agg_r a, lateral (select max(b.v + a.k2) keep (dense_rank first order by b.k + a.k2) x from ora_agg_r b where b.g = a.g) l, lateral (select max(m) y from (select count(distinct b.v + a.k2) over (partition by b.k2) m from ora_agg_r b where b.g = a.k)) l2 where a.id < 100', 'select a.id, (select max(v) + a.k2 from ora_agg_r b where b.g=a.g and b.k = (select min(k) from ora_agg_r c where c.g = a.g)), (select max(c) from (select count(distinct v) c from ora_agg_r b where b.g = a.k group by k2)) from ora_agg_r a where a.id < 100');
SELECT n, ora_agg_same(q1, q2) FROM ora_agg_chk ORDER BY n;
SET enable_hashagg = off;
SET enable_presorted_aggregate = off;
SELECT n, ora_agg_same(q1, q2) FROM ora_agg_chk WHERE ora_agg_same(q1, q2) <> 'same';
RESET enable_hashagg;
RESET enable_presorted_aggregate;
SET work_mem = '64kB';
SET parallel_setup_cost = 0;
SET parallel_tuple_cost = 0;
SET min_parallel_table_scan_size = 0;
SELECT n, ora_agg_same(q1, q2) FROM ora_agg_chk WHERE ora_agg_same(q1, q2) <> 'same';
RESET work_mem;
RESET parallel_setup_cost;
RESET parallel_tuple_cost;
RESET min_parallel_table_scan_size;

DROP TABLE ora_agg_chk;
DROP FUNCTION ora_agg_same(varchar2, varchar2);
DROP TABLE ora_agg_r;
DROP TABLE ora_agg_k;
DROP VIEW ora_agg_v1, ora_agg_v2, ora_agg_v3, ora_agg_v4;
DROP TABLE ora_agg;

-- Only NULL or a string in quotes as the argument, as generated SQL has it
SELECT SUM(NULL), AVG(NULL), MIN(NULL), MAX(NULL), COUNT(NULL), MEDIAN(NULL), STDDEV(NULL), VARIANCE(NULL) FROM dual;
SELECT SUM(DISTINCT NULL), COUNT(DISTINCT NULL), SUM(NULL) OVER (), SUM(''), SUM('12'), AVG('3'), MAX('abc'), -NULL, -'5' FROM dual;
SELECT NVL(NULL, NULL), NVL2(NULL, NULL, NULL), COALESCE(NULL, NULL), DECODE(NULL, NULL, NULL), GREATEST(NULL, NULL), NULLIF(NULL, NULL) FROM dual;
SELECT NVL(SUM(NULL), 0), NVL(MAX(NULL), 5), NVL(LISTAGG(dummy, ','), 5), NVL(UPPER('a'), 5), NVL(5, UPPER('7')) FROM dual;
SELECT SUM('abc') FROM dual;
CREATE TABLE ora_agg_null AS SELECT SUM(NULL) a, AVG(NULL) b, MAX(NULL) c, MIN('x') d, NVL(NULL, NULL) e FROM dual;
SELECT attname::text, format_type(atttypid, atttypmod) FROM pg_attribute WHERE attrelid = 'ora_agg_null'::regclass AND attnum > 0 ORDER BY attnum;
DROP TABLE ora_agg_null;

--
-- ivorysql.allow_functional_grouping: other columns with a grouped primary key
--
CREATE ROLE regress_grouping;
CREATE TABLE grouping_test (id int PRIMARY KEY, v int, w int UNIQUE);
GRANT SELECT ON grouping_test TO regress_grouping;
INSERT INTO grouping_test VALUES (1, 10, 100), (2, 20, 200);
SELECT id, v FROM grouping_test GROUP BY id;
SET ROLE regress_grouping;
SET ivorysql.allow_functional_grouping = on;
SELECT id, v, count(*) FROM grouping_test GROUP BY id ORDER BY id;
-- these are still wrong
SELECT w, v FROM grouping_test GROUP BY w;
SELECT id, count(*) FROM grouping_test;
RESET ivorysql.allow_functional_grouping;
RESET ROLE;
DROP TABLE grouping_test;
DROP ROLE regress_grouping;
