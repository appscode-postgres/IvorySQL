--
-- ANALYZE and VACUUM of tables with objects that can't be compared, or not always
--
CREATE SCHEMA ao;
SET search_path = ao;
CREATE TYPE ao_plain AS OBJECT (a NUMBER, b VARCHAR2(10));
/
CREATE TYPE ao_map AS OBJECT (a NUMBER, b VARCHAR2(10), MAP MEMBER FUNCTION m RETURN NUMBER);
/
CREATE TYPE BODY ao_map AS MAP MEMBER FUNCTION m RETURN NUMBER IS BEGIN RETURN a; END; END;
/
CREATE TYPE ao_order AS OBJECT (a NUMBER, ORDER MEMBER FUNCTION o (x ao_order) RETURN INTEGER);
/
CREATE TYPE BODY ao_order AS ORDER MEMBER FUNCTION o (x ao_order) RETURN INTEGER IS BEGIN RETURN SELF.a - x.a; END; END;
/
CREATE TYPE ao_bad AS OBJECT (a NUMBER, MAP MEMBER FUNCTION m RETURN NUMBER);
/
CREATE TYPE BODY ao_bad AS MAP MEMBER FUNCTION m RETURN NUMBER IS BEGIN RETURN 1 / a; END; END;
/
CREATE TYPE ao_outer AS OBJECT (p ao_plain, n NUMBER);
/
CREATE TYPE ao_list AS TABLE OF ao_plain;
/
CREATE TYPE ao_array AS VARRAY(5) OF ao_plain;
/
CREATE TYPE ao_numbers AS TABLE OF NUMBER;
/
CREATE VIEW ao_stats AS SELECT tablename AS t, attname AS c, null_frac AS nulls, avg_width > 0 AS width, n_distinct AS d,
  most_common_vals IS NOT NULL AS mcv, histogram_bounds IS NOT NULL AS hist, correlation IS NOT NULL AS corr
  FROM pg_stats WHERE schemaname = 'ao';
CREATE TABLE ao_tab (id NUMBER, p ao_plain, m ao_map, o ao_order, u ao_outer, l ao_list, v ao_array, n ao_numbers, name VARCHAR2(20));
ALTER TABLE ao_tab SET (autovacuum_enabled = off);
INSERT INTO ao_tab SELECT level, ao_plain(MOD(level, 5), 'x'), ao_map(MOD(level, 7), 'y'), ao_order(MOD(level, 9)), ao_outer(ao_plain(level, 'z'), level),
  ao_list(ao_plain(level, 'l')), ao_array(ao_plain(MOD(level, 2), 'v'), NULL), ao_numbers(level, MOD(level, 3)), 'name ' || MOD(level, 10) FROM dual CONNECT BY level <= 100;
INSERT INTO ao_tab (id) SELECT 100 + level FROM dual CONNECT BY level <= 100;
ANALYZE ao_tab;
SELECT * FROM ao_stats ORDER BY t, c;
-- the planner uses them
EXPLAIN (COSTS OFF) SELECT id FROM ao_tab WHERE p = ao_plain(1, 'x');
SELECT COUNT(*) FROM ao_tab WHERE p = ao_plain(1, 'x');
SELECT COUNT(*) FROM ao_tab WHERE m < ao_map(2, 'q');
-- queries that need an order still get the error
SELECT id FROM ao_tab ORDER BY p;
CREATE INDEX ao_error ON ao_tab (p);
CREATE INDEX ao_map_i ON ao_tab (m);
-- a table of a PostgreSQL row type, a table of objects, and a partitioned table
CREATE TABLE ao_row (r ao_tab, id NUMBER);
ALTER TABLE ao_row SET (autovacuum_enabled = off);
INSERT INTO ao_row SELECT t, t.id FROM ao_tab t;
CREATE TABLE ao_objects OF ao_plain;
ALTER TABLE ao_objects SET (autovacuum_enabled = off);
INSERT INTO ao_objects SELECT ao_plain(level, 'o') FROM dual CONNECT BY level <= 20;
CREATE TABLE ao_refs (r REF ao_plain, id NUMBER);
ALTER TABLE ao_refs SET (autovacuum_enabled = off);
INSERT INTO ao_refs SELECT REF(x), x.a FROM ao_objects x;
CREATE TABLE ao_part (id NUMBER, p ao_plain) PARTITION BY RANGE (id);
CREATE TABLE ao_part1 PARTITION OF ao_part FOR VALUES FROM (0) TO (50);
ALTER TABLE ao_part1 SET (autovacuum_enabled = off);
CREATE TABLE ao_part2 PARTITION OF ao_part FOR VALUES FROM (50) TO (1000);
ALTER TABLE ao_part2 SET (autovacuum_enabled = off);
INSERT INTO ao_part SELECT id, p FROM ao_tab;
ANALYZE ao_row, ao_objects, ao_refs, ao_part;
SELECT * FROM ao_stats WHERE t <> 'ao_tab' ORDER BY t, c;
-- a method that fails: a warning, and all other statistics
CREATE TABLE ao_fails (id NUMBER, x ao_bad, name VARCHAR2(20));
ALTER TABLE ao_fails SET (autovacuum_enabled = off);
INSERT INTO ao_fails SELECT level, ao_bad(level - 1), 'n' || MOD(level, 3) FROM dual CONNECT BY level <= 30;
ANALYZE ao_fails;
SELECT * FROM ao_stats WHERE t = 'ao_fails' ORDER BY c;
DELETE FROM ao_fails WHERE id = 1;
ANALYZE ao_fails;
SELECT * FROM ao_stats WHERE t = 'ao_fails' ORDER BY c;
-- expressions in indexes, and extended statistics
CREATE FUNCTION ao_make (n NUMBER) RETURN ao_plain DETERMINISTIC IS BEGIN RETURN ao_plain(n, 'f'); END;
/
CREATE FUNCTION ao_make_bad (n NUMBER) RETURN ao_bad DETERMINISTIC IS BEGIN RETURN ao_bad(n); END;
/
CREATE INDEX ao_partial ON ao_tab (id) WHERE p IS NOT NULL;
CREATE FUNCTION ao_make_map (n NUMBER) RETURN ao_map DETERMINISTIC IS BEGIN RETURN ao_map(n, 'f'); END;
/
CREATE INDEX ao_expr ON ao_tab (ao_make_map(id));
CREATE INDEX ao_expr_bad ON ao_fails (ao_make_bad(id), name);
CREATE STATISTICS ao_s1 ON p, id FROM ao_tab;
CREATE STATISTICS ao_s2 ON m, id FROM ao_tab;
CREATE STATISTICS ao_s3 ON (ao_make(id)) FROM ao_tab;
CREATE STATISTICS ao_s4 ON x, id FROM ao_fails;
CREATE STATISTICS ao_s5 ON (ao_make_bad(id - 1)), (id * 2) FROM ao_fails;
INSERT INTO ao_fails VALUES (1, ao_bad(0), 'zero');
ANALYZE ao_tab;
ANALYZE ao_fails;
SELECT * FROM ao_stats WHERE t IN ('ao_expr', 'ao_expr_bad') ORDER BY t, c;
SELECT statistics_name, n_distinct IS NOT NULL AS nd, dependencies IS NOT NULL AS dep, most_common_vals IS NOT NULL AS mcv FROM pg_stats_ext WHERE schemaname = 'ao' ORDER BY 1;
SELECT statistics_name, expr, null_frac, n_distinct, most_common_vals IS NOT NULL AS mcv FROM pg_stats_ext_exprs WHERE schemaname = 'ao' ORDER BY 1, expr COLLATE "C";
-- the methods run as the owner of the table, who may not be allowed to
CREATE USER regress_ao_user;
GRANT USAGE ON SCHEMA ao TO regress_ao_user;
GRANT CREATE ON SCHEMA ao TO regress_ao_user;
REVOKE ALL ON TYPE ao_map FROM PUBLIC;
CREATE TABLE ao_owned (id NUMBER, m ao_map);
ALTER TABLE ao_owned SET (autovacuum_enabled = off);
INSERT INTO ao_owned SELECT id, m FROM ao_tab WHERE id <= 20;
ALTER TABLE ao_owned OWNER TO regress_ao_user;
ANALYZE ao_owned;
SELECT * FROM ao_stats WHERE t = 'ao_owned' ORDER BY c;
GRANT USAGE ON TYPE ao_map TO PUBLIC;
-- attributes that can't be compared at all
CREATE TYPE ao_json AS OBJECT (a NUMBER, j JSON);
/
CREATE TYPE ao_json_list AS TABLE OF ao_json;
/
CREATE TABLE ao_nothing (x ao_json, l ao_json_list, id NUMBER);
ALTER TABLE ao_nothing SET (autovacuum_enabled = off);
INSERT INTO ao_nothing SELECT ao_json(level, '{}'), ao_json_list(ao_json(level, '{}')), level FROM dual CONNECT BY level <= 20;
ANALYZE ao_nothing;
SELECT * FROM ao_stats WHERE t = 'ao_nothing' ORDER BY c;
-- VACUUM doesn't compare anything
DELETE FROM ao_tab WHERE id > 190;
VACUUM (FREEZE, ANALYZE) ao_tab;
VACUUM (FREEZE) ao_row, ao_objects, ao_refs, ao_fails, ao_part;
VACUUM FULL ao_tab;
VACUUM (FREEZE) ao_tab;
SELECT relname, age(relfrozenxid) < 1000 AS frozen, reltuples FROM pg_class
  WHERE relnamespace = 'ao'::regnamespace AND relkind = 'r' AND relname IN ('ao_tab', 'ao_row', 'ao_objects', 'ao_refs', 'ao_part1') ORDER BY relname;
-- PostgreSQL mode
SET ivorysql.compatible_mode = pg;
ANALYZE ao_tab, ao_fails;
SET ivorysql.compatible_mode = oracle;
RESET search_path;
SET client_min_messages = warning;
DROP SCHEMA ao CASCADE;
DROP USER regress_ao_user;
