--
-- The sequence that numbers the rows of a table WITH ROWID
--
CREATE TABLE rs_a (id int) WITH ROWID;
INSERT INTO rs_a VALUES (1), (2);
-- a renamed table goes on with its own sequence
ALTER TABLE rs_a RENAME TO rs_b;
INSERT INTO rs_b VALUES (3), (4);
SELECT (rowid).rowno, id FROM rs_b ORDER BY id;
-- another table with the old name has its own
CREATE TABLE rs_a (id int) WITH ROWID;
INSERT INTO rs_a VALUES (10);
INSERT INTO rs_b VALUES (5);
SELECT (rowid).rowno, id FROM rs_a ORDER BY id;
SELECT (rowid).rowno, id FROM rs_b ORDER BY id;
-- and takes only its own along
ALTER TABLE rs_a SET WITHOUT ROWID;
INSERT INTO rs_b VALUES (6);
SELECT (rowid).rowno, id FROM rs_b WHERE id = 6;
SELECT relname FROM pg_class WHERE relname LIKE 'rs_%seq%' ORDER BY 1;
SELECT count(*) FROM pg_sequence s WHERE NOT EXISTS (SELECT 1 FROM pg_class c WHERE c.oid = s.seqrelid);
DROP TABLE rs_a, rs_b;
SELECT count(*) FROM pg_class WHERE relname LIKE 'rs_%seq%';
