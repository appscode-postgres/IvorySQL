--
-- An expression without an alias has no name for ORDER BY, so that the name is
-- the column of the table
--
CREATE TABLE obn (id int, a int);
INSERT INTO obn VALUES (1, 30), (2, 20), (3, 10);
SELECT CASE WHEN id = 1 THEN 9 ELSE id END FROM obn ORDER BY id;
SELECT id, CASE id WHEN 2 THEN NULL ELSE id END FROM obn ORDER BY id;
SELECT id, count(*), CASE id WHEN 2 THEN NULL ELSE id END FROM obn GROUP BY id ORDER BY id;
SELECT CAST(-id AS varchar2(5)), a FROM obn ORDER BY id DESC;
-- an alias counts
SELECT -id AS id, a FROM obn ORDER BY id;
SELECT id, -id AS id FROM obn ORDER BY id;
-- so does the name of an expression if there is no such column
SELECT max(a) FROM obn ORDER BY max;
SELECT CASE WHEN id = 1 THEN 9 ELSE id END FROM obn UNION SELECT 5 FROM dual ORDER BY id;
SELECT DISTINCT CASE WHEN id = 1 THEN 9 ELSE id END FROM obn ORDER BY id;
SELECT DISTINCT CASE WHEN id = 1 THEN 9 ELSE id END FROM obn ORDER BY 1;
-- a view keeps the meaning
CREATE VIEW obn_v AS SELECT CASE WHEN id = 1 THEN 9 ELSE id END FROM obn ORDER BY id;
SELECT pg_get_viewdef('obn_v'::regclass);
SET ivorysql.compatible_mode = pg;
SELECT * FROM obn_v;
SELECT CASE WHEN id = 1 THEN 9 ELSE id END FROM obn ORDER BY id;
RESET ivorysql.compatible_mode;
DROP VIEW obn_v;
DROP TABLE obn;
