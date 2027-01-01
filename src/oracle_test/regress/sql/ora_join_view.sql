--
-- INSERT, UPDATE and DELETE on views with a join: one key-preserved table can
-- be changed
--
CREATE TABLE jv_b (k number PRIMARY KEY, y number, n number, v varchar2(10) UNIQUE);
CREATE TABLE jv_a (id number PRIMARY KEY, fk number, x number, fv varchar2(10));
CREATE TABLE jv_c (id number, fk int, x number);	-- no key
CREATE TABLE jv_i (k int PRIMARY KEY, z number);
INSERT INTO jv_b VALUES (1, 10, 1, 'a'), (2, 20, 2, 'b'), (3, 30, 3, 'c');
INSERT INTO jv_a VALUES (1, 1, 0, 'b'), (2, 2, 0, 'a'), (3, NULL, 0, 'x');
INSERT INTO jv_c VALUES (1, 1, 0), (1, 1, 5), (2, 2, 0);
INSERT INTO jv_i VALUES (1, 100), (2, 200);

-- inline views
UPDATE (SELECT a.x, b.y FROM jv_a a JOIN jv_b b ON a.fk = b.k) SET x = y;
SELECT id, x FROM jv_a ORDER BY id;
UPDATE (SELECT a.x ax, b.y FROM jv_a a, jv_b b WHERE a.fk = b.k) t SET t.ax = y + ax WHERE t.y = 10;
SELECT id, x FROM jv_a ORDER BY id;
UPDATE (SELECT a.id, a.x, b.y FROM jv_a a, jv_b b WHERE a.fk = b.k(+)) SET x = nvl(y, -1);
SELECT id, x FROM jv_a ORDER BY id;
UPDATE (SELECT a.id, a.x, b.y FROM jv_b b RIGHT JOIN jv_a a ON a.fk = b.k AND b.y > 10) SET x = nvl(y, -2) WHERE id < 3;
SELECT id, x FROM jv_a ORDER BY id;
UPDATE (SELECT a.x, b.y FROM jv_a a JOIN jv_b b ON a.fv = b.v) SET x = y;
SELECT id, x FROM jv_a ORDER BY id;
-- integers and numbers, a table without a key
UPDATE (SELECT a.x, i.z FROM jv_a a JOIN jv_i i ON a.fk = i.k) SET x = z;
SELECT id, x FROM jv_a ORDER BY id;
UPDATE (SELECT c.x, b.y FROM jv_c c JOIN jv_b b ON c.fk = b.k) SET x = x + y;
SELECT id, x FROM jv_c ORDER BY id, x;
-- a chain in any order, a constant
UPDATE (SELECT a.x, i.z FROM jv_i i, jv_b b, jv_a a WHERE i.k = b.n AND a.fk = b.k) SET x = z + 1;
SELECT id, x FROM jv_a ORDER BY id;
UPDATE (SELECT a.x, b.y FROM jv_a a, jv_b b WHERE b.k = 3 AND a.id > 1) SET x = y;
SELECT id, x FROM jv_a ORDER BY id;
-- groups and nested views
UPDATE (SELECT a.x, g.s FROM jv_a a JOIN (SELECT fk, sum(x) s FROM jv_c GROUP BY fk) g ON a.fk = g.fk) SET x = s;
SELECT id, x FROM jv_a ORDER BY id;
UPDATE (SELECT * FROM (SELECT x, fk FROM jv_a WHERE id < 3) q JOIN (SELECT k, y FROM jv_b WHERE y > 10) r ON q.fk = r.k) SET x = y + 5;
SELECT id, x FROM jv_a ORDER BY id;
UPDATE (SELECT x, y FROM (SELECT a.x, b.y FROM jv_a a JOIN jv_b b ON a.fk = b.k) WHERE y = 10) SET x = 77;
SELECT id, x FROM jv_a ORDER BY id;
-- the same table twice, several columns, other tables in a subquery
UPDATE (SELECT e.x, m.x mx FROM jv_a e JOIN jv_a m ON m.id = e.id + 1) SET x = mx;
SELECT id, x FROM jv_a ORDER BY id;
UPDATE (SELECT a.x, a.fk, b.y, b.k FROM jv_a a JOIN jv_b b ON a.fk = b.k) t
  SET (x, fk) = (SELECT t.y + 1, max(k) FROM jv_b WHERE k <= t.k);
SELECT id, fk, x FROM jv_a ORDER BY id;

-- DELETE and INSERT
BEGIN;
DELETE FROM (SELECT a.id, b.y FROM jv_a a, jv_b b WHERE a.fk = b.k WITH CHECK OPTION) WHERE y = 10 RETURNING id, y;
DELETE (SELECT c.x, b.y, i.z FROM jv_c c JOIN jv_b b ON c.fk = b.k JOIN jv_i i ON b.k = i.k) WHERE z = 100;
SELECT id FROM jv_a ORDER BY id;
SELECT id, x FROM jv_c ORDER BY id, x;
-- only jv_c is key-preserved here, whatever the order
DELETE FROM (SELECT a.x, c.x y FROM jv_a a, jv_c c WHERE a.id = c.id);
SELECT count(*) FROM jv_c;
SELECT count(*) FROM jv_b;
ROLLBACK;
BEGIN;
INSERT INTO (SELECT a.id, a.fk, a.x FROM jv_a a, jv_b b WHERE a.fk = b.k) VALUES (9, 1, 1) RETURNING id, x;
INSERT INTO (SELECT a.id, a.fk, b.y FROM jv_a a, jv_b b WHERE a.fk = b.k) t (id, fk) SELECT id + 10, fk FROM jv_a;
SELECT id, fk, x FROM jv_a ORDER BY id;
ROLLBACK;

-- DELETE takes the first key-preserved table in FROM
BEGIN;
DELETE FROM (SELECT a.id, b.k FROM jv_a a JOIN jv_b b ON a.id = b.k) WHERE id = 1;
SELECT (SELECT count(*) FROM jv_a WHERE id = 1) a, (SELECT count(*) FROM jv_b WHERE k = 1) b FROM dual;
ROLLBACK;
BEGIN;
DELETE FROM (SELECT a.id, b.k FROM jv_b b JOIN jv_a a ON a.id = b.k) WHERE id = 1;
SELECT (SELECT count(*) FROM jv_a WHERE id = 1) a, (SELECT count(*) FROM jv_b WHERE k = 1) b FROM dual;
ROLLBACK;
BEGIN;
DELETE FROM (SELECT a.id, b.k FROM jv_c c, jv_b b, jv_a a WHERE a.id = b.k AND c.fk = b.k) WHERE id = 1;
SELECT (SELECT count(*) FROM jv_a WHERE id = 1) a, (SELECT count(*) FROM jv_b WHERE k = 1) b, (SELECT count(*) FROM jv_c WHERE fk = 1) c FROM dual;
ROLLBACK;

-- the errors of Oracle
UPDATE (SELECT a.x, b.y FROM jv_a a, jv_b b WHERE a.fk = b.k) SET y = x;
UPDATE (SELECT a.x, b.y FROM jv_b b LEFT JOIN jv_a a ON a.fk = b.k) SET x = y;
UPDATE (SELECT a.x, b.y FROM jv_b b, jv_a a WHERE a.fk(+) = b.k) SET x = y;
UPDATE (SELECT a.x, b.y FROM jv_a a FULL JOIN jv_b b ON a.fk = b.k) SET x = y;
UPDATE (SELECT a.x, b.y FROM jv_a a, jv_b b WHERE a.fk = b.n) SET x = y;
UPDATE (SELECT a.x, b.y FROM jv_a a, jv_b b WHERE a.fk = b.k OR b.k = 1) SET x = y;
UPDATE (SELECT a.x, b.y FROM jv_a a, jv_b b WHERE a.fk <= b.k) SET x = y;
UPDATE (SELECT a.x, b.y FROM jv_a a LEFT JOIN jv_b b ON a.id = b.k RIGHT JOIN jv_i i ON a.fk = i.k) SET x = y;
UPDATE (SELECT a.x, g.s FROM jv_a a JOIN (SELECT fk, id, sum(x) s FROM jv_c GROUP BY fk, id) g ON a.fk = g.fk) SET x = s;
UPDATE (SELECT a.x, b.y FROM jv_a a, jv_b b WHERE a.fk = b.k) SET x = 1, y = 1;
UPDATE (SELECT a.x + 1 s, b.y FROM jv_a a, jv_b b WHERE a.fk = b.k) SET s = 1;
UPDATE (SELECT DISTINCT a.x, b.y FROM jv_a a, jv_b b WHERE a.fk = b.k) SET x = 1;
UPDATE (SELECT a.x, b.y FROM jv_a a, jv_b b WHERE a.fk = b.k AND ROWNUM < 2) SET x = 1;
UPDATE (SELECT a.x, b.y FROM jv_a a JOIN jv_b b ON a.fk = b.k WITH READ ONLY) SET x = 1;
DELETE FROM (SELECT 1 FROM jv_c c, jv_c c2);
INSERT INTO (SELECT a.id, b.y FROM jv_a a, jv_b b WHERE a.fk = b.k) VALUES (9, 1);
INSERT INTO (SELECT a.id, b.y FROM jv_a a, jv_b b WHERE a.fk = b.k) (y) VALUES (1);
-- not supported
UPDATE (SELECT a.x, b.y FROM jv_a a JOIN jv_b b ON a.fk = b.k WITH CHECK OPTION) SET x = 1;
INSERT INTO (SELECT a.id, b.y FROM jv_a a, jv_b b WHERE a.fk = b.k) (id) VALUES (9) RETURNING id, y;
CREATE RULE r AS ON INSERT TO jv_c DO ALSO UPDATE (SELECT a.x, b.y FROM jv_a a JOIN jv_b b ON a.fk = b.k) SET x = y;
SELECT id, fk, x FROM jv_a ORDER BY id;

-- only a unique index that is valid for all rows at any time counts
CREATE TABLE jv_u (d number UNIQUE DEFERRABLE, p number, e number, n1 number, n2 number, y number);
CREATE UNIQUE INDEX jv_u_p ON jv_u (p) WHERE p > 0;
CREATE UNIQUE INDEX jv_u_e ON jv_u (e + 0);
CREATE UNIQUE INDEX jv_u_n ON jv_u (n1, n2);
INSERT INTO jv_u VALUES (1, 1, 1, 1, 1, 5);
UPDATE (SELECT a.x, u.y FROM jv_a a, jv_u u WHERE a.fk = u.d) SET x = y;
UPDATE (SELECT a.x, u.y FROM jv_a a, jv_u u WHERE a.fk = u.p) SET x = y;
UPDATE (SELECT a.x, u.y FROM jv_a a, jv_u u WHERE a.fk = u.e) SET x = y;
UPDATE (SELECT a.x, u.y FROM jv_a a, jv_u u WHERE a.fk = u.n1) SET x = y;
UPDATE (SELECT a.x, u.y FROM jv_a a, jv_u u WHERE a.fk = u.n1 AND a.id = u.n2) SET x = y;
SELECT id, x FROM jv_a ORDER BY id;
DROP TABLE jv_u;
CREATE TABLE jv_parent (k number PRIMARY KEY, y number);
UPDATE (SELECT a.x, p.y FROM jv_a a, jv_parent p WHERE a.fk = p.k) SET x = y;
CREATE TABLE jv_child () INHERITS (jv_parent);
UPDATE (SELECT a.x, p.y FROM jv_a a, jv_parent p WHERE a.fk = p.k) SET x = y;
DROP TABLE jv_parent, jv_child;

-- stored views
CREATE VIEW jv_v AS SELECT a.id, a.x, a.fk, b.y, b.k FROM jv_a a, jv_b b WHERE a.fk = b.k(+);
CREATE VIEW jv_v2 AS SELECT id, x xx, y + 1 y1 FROM jv_v WHERE id < 3;
CREATE VIEW jv_g AS SELECT fk, max(x) mx FROM jv_c GROUP BY fk;
CREATE VIEW jv_v3 AS SELECT v.id, v.x, g.mx FROM jv_v v JOIN jv_g g ON g.fk = v.id;
UPDATE jv_v SET x = nvl(y, 5) WHERE id > 1;
UPDATE jv_v2 SET xx = y1 WHERE id = 1 RETURNING id, xx, y1;
SELECT id, x, y FROM jv_v ORDER BY id;
UPDATE jv_v3 SET x = mx;
SELECT id, x FROM jv_a ORDER BY id;
UPDATE jv_v SET y = 1;
UPDATE jv_v SET x = 1, y = 1;
UPDATE jv_v2 SET y1 = 1;
BEGIN;
INSERT INTO jv_v (id, x) VALUES (4, 4);
DELETE FROM jv_v WHERE y = 10;
DELETE FROM jv_v3;
SELECT id, x FROM jv_a ORDER BY id;
ROLLBACK;
INSERT INTO jv_v VALUES (5, 5, 5, 5, 5);
MERGE INTO jv_v USING dual ON (id = 1) WHEN MATCHED THEN UPDATE SET x = 1;
CREATE VIEW jv_v4 AS SELECT id, x FROM jv_v WHERE x < 100 WITH CHECK OPTION;
UPDATE jv_v4 SET x = 1;
DROP VIEW jv_v4;
CREATE VIEW jv_v4 WITH (security_barrier) AS SELECT id, x FROM jv_v WHERE x < 100;
UPDATE jv_v4 SET x = 1;
DROP VIEW jv_v4;
SELECT table_name, is_updatable, is_insertable_into FROM information_schema.views WHERE table_name LIKE 'jv%' ORDER BY table_name;
SELECT table_name, column_name, is_updatable FROM information_schema.columns WHERE table_name IN ('jv_v', 'jv_v3') ORDER BY table_name, ordinal_position;
-- triggers on the table see the change, INSTEAD OF triggers go first
CREATE TRIGGER jv_tr BEFORE UPDATE ON jv_a FOR EACH ROW BEGIN :new.x := :new.x + 0.5; END;
/
UPDATE jv_v SET x = y WHERE id = 1 RETURNING id, x, y;
DROP TRIGGER jv_tr;
CREATE TRIGGER jv_tr INSTEAD OF UPDATE ON jv_v FOR EACH ROW BEGIN RAISE NOTICE 'instead: % %', :new.id, :new.y; END;
/
UPDATE jv_v SET y = 1, x = 3 WHERE id = 1;
DROP TRIGGER jv_tr;

-- a plan is made again if the index isn't there anymore
CREATE PROCEDURE jv_p(n number) IS
BEGIN
  UPDATE (SELECT a.x, b.y FROM jv_a a, jv_b b WHERE a.fk = b.k) SET x = y + n;
  RAISE NOTICE 'inline view: %', SQL%ROWCOUNT;
  UPDATE jv_v SET x = x + n WHERE y > 0;
  RAISE NOTICE 'view: %', SQL%ROWCOUNT;
END;
/
BEGIN
  FOR i IN 1 .. 7 LOOP
    jv_p(i);
  END LOOP;
END;
/
SELECT id, x FROM jv_a ORDER BY id;
PREPARE jv_s AS UPDATE jv_v SET x = y WHERE id = 1;
ALTER TABLE jv_b DROP CONSTRAINT jv_b_pkey;
CALL jv_p(1);
UPDATE jv_v SET x = y WHERE id = 1;
DEALLOCATE jv_s;
INSERT INTO jv_b VALUES (1, 11, 9, 'z');
CALL jv_p(1);
DELETE FROM jv_b WHERE y = 11;
CREATE UNIQUE INDEX jv_b_k ON jv_b (k);
CALL jv_p(1);
SELECT id, x FROM jv_a ORDER BY id;

-- privileges: those of the user, or of the owner of the view
CREATE ROLE regress_jv_user;
GRANT SELECT, UPDATE (x) ON jv_v TO regress_jv_user;
GRANT SELECT, UPDATE (x) ON jv_a TO regress_jv_user;
SET ROLE regress_jv_user;
UPDATE jv_v SET x = y WHERE id = 1;
UPDATE jv_v SET fk = y WHERE id = 1;
UPDATE (SELECT a.x, b.y FROM jv_a a, jv_b b WHERE a.fk = b.k) SET x = y;
RESET ROLE;
GRANT SELECT (k, y) ON jv_b TO regress_jv_user;
ALTER TABLE jv_b ENABLE ROW LEVEL SECURITY;
CREATE POLICY p ON jv_b USING (y = 20);
SET ROLE regress_jv_user;
UPDATE (SELECT a.id, a.x, b.y FROM jv_a a, jv_b b WHERE a.fk = b.k) SET x = y RETURNING id, x, y;
RESET ROLE;
SET client_min_messages = warning;	-- an event trigger of another test reports it
DROP POLICY p ON jv_b;
RESET client_min_messages;
ALTER TABLE jv_b DISABLE ROW LEVEL SECURITY;
DROP OWNED BY regress_jv_user;
DROP ROLE regress_jv_user;

-- partitions: rows can move
CREATE TABLE jv_part (id number, fk number, x number) PARTITION BY RANGE (id);
CREATE TABLE jv_part1 PARTITION OF jv_part FOR VALUES FROM (0) TO (2);
CREATE TABLE jv_part2 PARTITION OF jv_part FOR VALUES FROM (2) TO (4);
INSERT INTO jv_part VALUES (1, 1, 0), (2, 2, 0);
UPDATE (SELECT p.id, p.x, b.y FROM jv_part p JOIN jv_b b ON p.fk = b.k) SET x = y, id = 3 - id;
SELECT tableoid::regclass, * FROM jv_part ORDER BY id;
DROP TABLE jv_part;

-- LOBs that are returned can be written, also those of an inline view without
-- a join
CREATE TABLE jv_lob (id number PRIMARY KEY, fk number, c clob, b blob);
INSERT INTO jv_lob VALUES (1, 1, 'one', hextoraw('01')), (2, 2, 'two', hextoraw('02'));
DECLARE
  c clob;
  b blob;
  TYPE t IS TABLE OF clob;
  cs t;
BEGIN
  UPDATE (SELECT l.c, l.b, b.y FROM jv_lob l JOIN jv_b b ON l.fk = b.k) SET c = c || y WHERE y = 10 RETURNING c, b INTO c, b;
  DBMS_LOB.WRITEAPPEND(c, 5, '-join');
  DBMS_LOB.WRITEAPPEND(b, 1, HEXTORAW('ff'));
  INSERT INTO (SELECT c d, id x FROM jv_lob) (x, d) VALUES (3, 'three') RETURNING d INTO c;
  DBMS_LOB.WRITEAPPEND(c, 7, '-insert');
  UPDATE (SELECT d, x FROM (SELECT c d, id x FROM jv_lob WHERE id > 1) WHERE x < 10) v SET d = 'new' WHERE v.x = 2 RETURNING v.d INTO c;
  DBMS_LOB.WRITE(c, 1, 1, 'N');
  UPDATE (SELECT c d, id FROM jv_lob) SET d = d || '.' RETURNING d BULK COLLECT INTO cs;
  FOR i IN 1 .. cs.count LOOP
    c := cs(i);
    DBMS_LOB.WRITEAPPEND(c, 1, '#');
  END LOOP;
  EXECUTE IMMEDIATE 'UPDATE (SELECT c d, id FROM jv_lob) SET d = :1 WHERE id = :2 RETURNING d INTO :3' USING 'dynamic', 3 RETURNING INTO c;
  DBMS_LOB.WRITEAPPEND(c, 1, '$');
END;
/
SELECT * FROM jv_lob ORDER BY id;
DROP TABLE jv_lob;

-- compare with a correlated subquery
CREATE TABLE jv_big (k1 number, k2 int, y number, PRIMARY KEY (k1, k2));
INSERT INTO jv_big SELECT mod(level, 20), trunc(level / 20), level FROM dual CONNECT BY level < 300;
CREATE TABLE jv_t (id number, a number, b number, x number, x2 number);
INSERT INTO jv_t SELECT level, mod(level * 7, 23), mod(level * 11, 17), 0, 0 FROM dual CONNECT BY level <= 1000;
UPDATE jv_t t SET x2 = (SELECT y FROM jv_big WHERE k1 = t.a AND k2 = t.b) WHERE EXISTS (SELECT 1 FROM jv_big WHERE k1 = t.a AND k2 = t.b);
UPDATE (SELECT t.x, g.y FROM jv_t t, jv_big g WHERE g.k1 = t.a AND g.k2 = t.b) SET x = y;
SELECT count(*), sum(x) > 0 FROM jv_t WHERE x = x2;
UPDATE jv_t t SET x2 = (SELECT y FROM jv_big WHERE k1 = t.a AND k2 = t.b);
UPDATE (SELECT t.x, g.y FROM jv_t t, jv_big g WHERE g.k1(+) = t.a AND g.k2(+) = t.b) SET x = y;
SELECT count(*), count(x) FROM jv_t WHERE decode(x, x2, 1, 0) = 1;

DROP TABLE jv_big, jv_t;
DROP PROCEDURE jv_p(number);
DROP VIEW jv_v, jv_v2, jv_v3, jv_g;
DROP TABLE jv_a, jv_b, jv_c, jv_i;
