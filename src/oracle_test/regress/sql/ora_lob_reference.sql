--
-- References to LOBs in tables, for clients of Oracle's drivers
--
CREATE USER regress_lob_owner;
CREATE USER regress_lob_user;
CREATE SCHEMA lob_ref;
GRANT ALL ON SCHEMA lob_ref TO PUBLIC;
SET search_path = lob_ref, public;
SET SESSION AUTHORIZATION regress_lob_owner;

CREATE TABLE lt (
  id int PRIMARY KEY,
  st varchar2(20),
  c clob,
  b blob,
  n int GENERATED ALWAYS AS (length(c)) STORED
);
CREATE INDEX lt_c ON lt (substr(c, 1, 10));
INSERT INTO lt (id, st, c, b) VALUES (1, 'a', 'hello', '\x010203'), (2, 'b', 'second', NULL);
CREATE FUNCTION lt_trigger() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  RAISE NOTICE 'trigger % %', TG_OP, TG_LEVEL;
  RETURN new;
END;
$$
/
CREATE TRIGGER lt_row BEFORE UPDATE ON lt FOR EACH ROW EXECUTE FUNCTION lt_trigger();
CREATE TRIGGER lt_stmt AFTER UPDATE ON lt FOR EACH STATEMENT EXECUTE FUNCTION lt_trigger();

-- no references without the setting, which only the client itself can change
ALTER USER regress_lob_owner SET ivorysql.lob_references = on;
SELECT id, c, b FROM lt ORDER BY id \gdesc
SET ivorysql.lob_references = on;
SELECT id, c, b FROM lt ORDER BY id \gdesc
SELECT c, upper(c), length(c) FROM lt \gdesc
EXPLAIN (VERBOSE, COSTS OFF) SELECT c FROM lt ORDER BY id FOR UPDATE;
-- nor where rows don't stand for rows of the table, or in other statements
SELECT DISTINCT c FROM lt \gdesc
SELECT c FROM lt UNION ALL SELECT c FROM lt \gdesc
SELECT c FROM lt GROUP BY c \gdesc
SELECT max(c::text)::clob FROM lt \gdesc
CREATE TABLE lt_copy AS SELECT c FROM lt;
\d lt_copy
COPY (SELECT c FROM lt ORDER BY id) TO STDOUT;
CREATE VIEW lt_view AS SELECT id, c FROM lt;
\d lt_view
DROP TABLE lt_copy;

--
-- The functions
--
BEGIN;
SELECT id, c, b FROM lt WHERE id = 1 FOR UPDATE \gset
SELECT * FROM ora_lob_write(:'lob_ref_2', 1, 'J'::text, false);
SELECT * FROM ora_lob_append(:'lob_ref_2', ' world'::text, false);
SELECT * FROM ora_lob_write(:'lob_ref_2', 15, 'X'::text, false);
SELECT * FROM ora_lob_append(:'lob_ref_3', '\x04'::bytea, false);
SELECT * FROM ora_lob_write(:'lob_ref_3', 6, '\x05'::bytea, false);
SELECT * FROM ora_lob_erase(:'lob_ref_2', 2, 3, false);
SELECT * FROM ora_lob_read_clob(:'lob_ref_2', 1, 100, false);
SELECT * FROM ora_lob_read_clob(:'lob_ref_2', 7, 5, false);
SELECT * FROM ora_lob_read_blob(:'lob_ref_3', 1, 100, false);
SELECT id, st, c::text, b::bytea, n FROM lt ORDER BY id;
SELECT * FROM ora_lob_trim(:'lob_ref_2', 5, false);
SELECT * FROM ora_lob_length(:'lob_ref_2', false);
SELECT * FROM ora_lob_trim(:'lob_ref_3', 0, false);
COMMIT;
SELECT id, st, c::text, b::bytea, b IS NULL AS b_null, n FROM lt ORDER BY id;

-- bad arguments
BEGIN;
SELECT c, b FROM lt WHERE id = 1 FOR UPDATE \gset
SAVEPOINT s;
SELECT * FROM ora_lob_write(:'lob_ref_1', 0, 'x'::text, false);
ROLLBACK TO s;
SELECT * FROM ora_lob_write(:'lob_ref_1', 1, ''::text, false);
ROLLBACK TO s;
SELECT * FROM ora_lob_write(:'lob_ref_1', 1, '\x00'::bytea, false);
ROLLBACK TO s;
SELECT * FROM ora_lob_read_blob(:'lob_ref_1', 1, 1, false);
ROLLBACK TO s;
SELECT * FROM ora_lob_trim(:'lob_ref_1', 100, false);
ROLLBACK TO s;
SELECT * FROM ora_lob_append(NULL, 'x'::text, false);
ROLLBACK TO s;
SELECT * FROM ora_lob_append('00', 'x'::text, false);
ROLLBACK TO s;
-- a reference that was changed
SELECT overlay(:'lob_ref_1' placing '01' from 65 for 2) AS forged \gset
SELECT * FROM ora_lob_append(:'forged', 'x'::text, false);
ROLLBACK TO s;
SELECT * FROM ora_lob_read_clob(:'forged', 1, 1, false);
ROLLBACK;

-- positions in UTF-16
BEGIN;
UPDATE lt SET c = U&'a\+01F600b\00E4c' WHERE id = 1 AND getdatabaseencoding() = 'UTF8';
SELECT c FROM lt WHERE id = 1 FOR UPDATE \gset
SELECT length FROM ora_lob_length(:'lob_ref_1', false);
SELECT length FROM ora_lob_length(:'lob_ref_1', true);
SELECT data FROM ora_lob_read_clob(:'lob_ref_1', 4, 2, true);
SELECT length FROM ora_lob_write(:'lob_ref_1', 4, 'B'::text, true);
SELECT length FROM ora_lob_write(:'lob_ref_1', 8, 'z'::text, true);
SAVEPOINT s;
SELECT data FROM ora_lob_read_clob(:'lob_ref_1', 3, 2, true);
ROLLBACK TO s;
SELECT length FROM ora_lob_write(:'lob_ref_1', 2, 'x'::text, true);
ROLLBACK TO s;
SELECT length FROM ora_lob_write(:'lob_ref_1', 2, 'xy'::text, true);
SELECT c::text FROM lt WHERE id = 1;
ROLLBACK;

--
-- Locks and the end of the transaction
--
BEGIN;
SELECT c FROM lt WHERE id = 1 \gset
SELECT * FROM ora_lob_append(:'lob_ref_1', 'x'::text, false);
ROLLBACK;
BEGIN;
SELECT c FROM lt WHERE id = 1 \gset
SELECT id FROM lt WHERE id = 1 FOR UPDATE;
SELECT length FROM ora_lob_append(:'lob_ref_1', '+'::text, false);
COMMIT;
SELECT * FROM ora_lob_append(:'lob_ref_1', 'x'::text, false);
SELECT * FROM ora_lob_read_clob(:'lob_ref_1', 1, 10, false);

-- two references, savepoints, updates of other columns
BEGIN;
SELECT c FROM lt WHERE id = 1 FOR UPDATE \gset
SELECT c FROM lt WHERE id = 1 \gset p_
SELECT length, is_current FROM ora_lob_append(:'lob_ref_1', ' one'::text, false);
-- it still has what was selected, but writes to the current value
SELECT data FROM ora_lob_read_clob(:'p_lob_ref_1', 1, 100, false);
SAVEPOINT s;
SELECT length, is_current FROM ora_lob_append(:'p_lob_ref_1', ' two'::text, false);
SELECT data FROM ora_lob_read_clob(:'p_lob_ref_1', 1, 100, false);
SELECT c::text, n FROM lt WHERE id = 1;
SELECT length, is_current FROM ora_lob_append(:'p_lob_ref_1', ' three'::text, false);
ROLLBACK TO s;
SELECT c::text, n FROM lt WHERE id = 1;
SELECT length FROM ora_lob_append(:'lob_ref_1', ' four'::text, false);
SELECT length FROM ora_lob_append(:'p_lob_ref_1', ' five'::text, false);
ALTER TABLE lt DISABLE TRIGGER USER;
UPDATE lt SET st = 'changed' WHERE id = 1;
ALTER TABLE lt ENABLE TRIGGER USER;
SELECT length FROM ora_lob_append(:'lob_ref_1', ' six'::text, false);
COMMIT;
SELECT id, st, c::text, n FROM lt WHERE id = 1;

-- a write that is rolled back before it is stored
BEGIN;
SELECT c FROM lt WHERE id = 1 FOR UPDATE \gset
SAVEPOINT s;
SELECT length FROM ora_lob_append(:'lob_ref_1', ' lost'::text, false);
ROLLBACK TO s;
SELECT data FROM ora_lob_read_clob(:'lob_ref_1', 1, 100, false);
COMMIT;
SELECT c::text FROM lt WHERE id = 1;

-- RETURNING
SET client_min_messages = warning;
BEGIN;
INSERT INTO lt (id, c, b) VALUES (3, EMPTY_CLOB(), EMPTY_BLOB()) RETURNING c, b \gset
SELECT length FROM ora_lob_append(:'lob_ref_1', 'inserted'::text, false);
SELECT length FROM ora_lob_append(:'lob_ref_2', '\xff'::bytea, false);
UPDATE lt SET c = EMPTY_CLOB() WHERE id = 2 RETURNING id, c \gset u_
SELECT length FROM ora_lob_append(:'u_lob_ref_2', 'updated'::text, false);
SELECT id, c::text, b::bytea FROM lt ORDER BY id;
MERGE INTO lt USING dual ON (id = 2) WHEN MATCHED THEN UPDATE SET st = 'merged' RETURNING c \gset m_
SELECT length FROM ora_lob_append(:'m_lob_ref_1', '+merged'::text, false);
SELECT id, st, c::text, b::bytea FROM lt ORDER BY id;
ROLLBACK;

-- the LOB is not the one that was selected any more
BEGIN;
SELECT c FROM lt WHERE id = 1 FOR UPDATE \gset
SAVEPOINT s;
UPDATE lt SET c = 'new' WHERE id = 1;
SELECT data FROM ora_lob_read_clob(:'lob_ref_1', 1, 5, false);
SELECT * FROM ora_lob_append(:'lob_ref_1', 'x'::text, false);
ROLLBACK TO s;
DELETE FROM lt WHERE id = 1;
SELECT * FROM ora_lob_append(:'lob_ref_1', 'x'::text, false);
ROLLBACK TO s;
SELECT length FROM ora_lob_append(:'lob_ref_1', '!'::text, false);
UPDATE lt SET c = c || '?' WHERE id = 1;
SELECT * FROM ora_lob_append(:'lob_ref_1', 'x'::text, false);
ROLLBACK;

-- DDL
BEGIN;
SELECT c, b FROM lt WHERE id = 1 FOR UPDATE \gset
SAVEPOINT s;
ALTER TABLE lt RENAME COLUMN c TO d;
ALTER TABLE lt ADD COLUMN c clob;
ALTER TABLE lt RENAME TO lt2;
SELECT length FROM ora_lob_append(:'lob_ref_1', ' ddl'::text, false);
SELECT d::text, c::text, n FROM lt2 WHERE id = 1;
ROLLBACK TO s;
SELECT length FROM ora_lob_append(:'lob_ref_1', ' ddl2'::text, false);
ALTER TABLE lt DROP COLUMN b;
SELECT c::text FROM lt WHERE id = 1;
SELECT * FROM ora_lob_append(:'lob_ref_2', '\x01'::bytea, false);
ROLLBACK TO s;
ALTER TABLE lt ALTER COLUMN b TYPE clob USING 'x';
SELECT * FROM ora_lob_append(:'lob_ref_2', '\x01'::bytea, false);
ROLLBACK TO s;
TRUNCATE lt;
SELECT * FROM ora_lob_append(:'lob_ref_1', 'x'::text, false);
ROLLBACK TO s;
DROP TABLE lt CASCADE;
CREATE TABLE lt (id int, st varchar2(20), c clob, b blob);
INSERT INTO lt VALUES (1, 'x', 'y', NULL);
SELECT * FROM ora_lob_append(:'lob_ref_1', 'x'::text, false);
ROLLBACK;

-- a CHECK constraint and a unique index are checked when the LOB is stored
CREATE TABLE lt_check (id int, c clob CONSTRAINT short CHECK (length(c) < 10), b clob NOT NULL);
CREATE UNIQUE INDEX lt_unique ON lt_check (substr(c, 1, 20));
INSERT INTO lt_check VALUES (1, 'a', 'b'), (2, 'ab', 'b');
BEGIN;
SELECT c, b FROM lt_check WHERE id = 1 FOR UPDATE \gset
SAVEPOINT s;
SELECT length FROM ora_lob_append(:'lob_ref_1', '1234567890'::text, false);
SELECT 1 AS other_statement;
ROLLBACK TO s;
SELECT length FROM ora_lob_append(:'lob_ref_1', 'b'::text, false);
SELECT length FROM ora_lob_append(:'lob_ref_1', 'c'::text, false);
SELECT id, c::text, b::text FROM lt_check ORDER BY id;
ROLLBACK TO s;
SELECT length FROM ora_lob_append(:'lob_ref_1', 'b'::text, false);
-- then the COMMIT is a ROLLBACK
COMMIT;
SELECT id, c::text, b::text FROM lt_check ORDER BY id;
-- two LOBs of a row, and a deferred constraint trigger
CREATE CONSTRAINT TRIGGER lt_deferred AFTER UPDATE ON lt_check DEFERRABLE INITIALLY DEFERRED
  FOR EACH ROW EXECUTE FUNCTION lt_trigger();
SET client_min_messages = notice;
BEGIN;
SELECT c, b FROM lt_check WHERE id = 1 FOR UPDATE \gset
SELECT length FROM ora_lob_append(:'lob_ref_1', '1'::text, false);
SELECT length FROM ora_lob_append(:'lob_ref_2', '2'::text, false);
COMMIT;
SELECT id, c::text, b::text FROM lt_check ORDER BY id;

-- a rule for UPDATE, and a view
CREATE RULE lt_rule AS ON UPDATE TO lt_check DO INSTEAD NOTHING;
BEGIN;
SELECT c FROM lt_check WHERE id = 1 FOR UPDATE \gset
SELECT * FROM ora_lob_append(:'lob_ref_1', '1'::text, false);
ROLLBACK;
-- the reference is NULL
SELECT id, c FROM lt_view WHERE id = 1 \gset view_
\echo :{?view_lob_ref_2}
DROP TABLE lt_check;

--
-- Partitions with another order of the columns
--
CREATE TABLE pt (k int, x int, c clob) PARTITION BY LIST (k);
CREATE TABLE pt1 (c clob, old int, x int, k int);
ALTER TABLE pt1 DROP COLUMN old;
ALTER TABLE pt ATTACH PARTITION pt1 FOR VALUES IN (1);
CREATE TABLE pt2 PARTITION OF pt FOR VALUES IN (2);
INSERT INTO pt VALUES (1, 10, 'one'), (2, 20, 'two');
BEGIN;
SELECT c FROM pt WHERE k = 1 FOR UPDATE \gset
SELECT c FROM pt1 \gset p_
SELECT length FROM ora_lob_append(:'lob_ref_1', '+parent'::text, false);
SELECT length FROM ora_lob_append(:'p_lob_ref_1', '+part'::text, false);
SELECT k, x, c::text FROM pt ORDER BY k;
SAVEPOINT s;
UPDATE pt SET k = 2 WHERE k = 1;
SELECT * FROM ora_lob_append(:'lob_ref_1', 'x'::text, false);
ROLLBACK TO s;
SELECT length FROM ora_lob_append(:'lob_ref_1', '.'::text, false);
COMMIT;
SELECT tableoid::regclass, k, x, c::text FROM pt ORDER BY k;
DROP TABLE pt;

--
-- Rights
--
CREATE TABLE secret (id int, owner name, c clob, b blob);
INSERT INTO secret VALUES (1, 'regress_lob_user', 'mine', '\x01'), (2, 'regress_lob_owner', 'not yours', '\x02');
GRANT SELECT ON secret TO regress_lob_user;
-- a routine with the rights of its owner gives a cursor to others
CREATE FUNCTION leak RETURN sys_refcursor AUTHID DEFINER AS
  cur sys_refcursor := 'cur';
BEGIN
  OPEN cur FOR SELECT c FROM secret WHERE id = 2 FOR UPDATE;
  RETURN cur;
END;
/
-- this one writes through a reference that it gets
CREATE FUNCTION write_it(text) RETURNS bigint LANGUAGE sql SECURITY DEFINER
RETURN (SELECT length FROM ora_lob_append($1::ora_lob_ref, '!'::text, false))
/
SELECT c FROM secret WHERE id = 2 \gset owner_

SET SESSION AUTHORIZATION regress_lob_user;
BEGIN;
SELECT c, b FROM secret WHERE id = 1 \gset
SAVEPOINT s;
SELECT * FROM ora_lob_append(:'lob_ref_1', 'x'::text, false);
ROLLBACK TO s;
SET LOCAL SESSION AUTHORIZATION regress_lob_owner;
GRANT UPDATE (c) ON secret TO regress_lob_user;
SET LOCAL SESSION AUTHORIZATION regress_lob_user;
SELECT id FROM secret WHERE id = 1 FOR UPDATE;
SELECT length FROM ora_lob_append(:'lob_ref_1', ' +'::text, false);
SELECT * FROM ora_lob_append(:'lob_ref_2', '\x00'::bytea, false);
ROLLBACK TO s;
-- somebody else's references
SELECT * FROM ora_lob_read_clob(:'owner_lob_ref_1', 1, 10, false);
ROLLBACK TO s;
SELECT leak() FROM dual;
SET LOCAL ivorysql.lob_references = off;
FETCH cur;
ROLLBACK TO s;
SELECT leak() FROM dual;
FETCH cur \gset leak_
SELECT data FROM ora_lob_read_clob(:'leak_lob_ref_1', 1, 10, false);
SELECT * FROM ora_lob_append(:'leak_lob_ref_1', 'x'::text, false);
ROLLBACK;
-- a reference made for this user can be read only by this user
BEGIN;
SELECT c FROM secret WHERE id = 1 \gset
SET LOCAL SESSION AUTHORIZATION regress_lob_owner;
SELECT data FROM ora_lob_read_clob(:'lob_ref_1', 1, 10, false);
ROLLBACK;

-- row-level security
SET SESSION AUTHORIZATION regress_lob_owner;
GRANT UPDATE ON secret TO regress_lob_user;
ALTER TABLE secret ENABLE ROW LEVEL SECURITY;
CREATE POLICY see ON secret FOR SELECT USING (owner = current_user OR c LIKE '%public%');
CREATE POLICY change ON secret FOR UPDATE USING (owner = current_user)
  WITH CHECK (length(c) < 10);
SET SESSION AUTHORIZATION regress_lob_user;
BEGIN;
SELECT c FROM secret FOR UPDATE \gset
SELECT length FROM ora_lob_append(:'lob_ref_1', '123'::text, false);
SELECT c::text FROM secret;
SAVEPOINT s;
SELECT length FROM ora_lob_append(:'lob_ref_1', '456'::text, false);
SELECT c::text FROM secret;
ROLLBACK TO s;
SELECT leak() FROM dual;
FETCH cur \gset leak_
SELECT * FROM ora_lob_append(:'leak_lob_ref_1', 'x'::text, false);
ROLLBACK TO s;
-- what the owner writes after us is only readable if the policies allow it
SELECT length FROM ora_lob_append(:'lob_ref_1', '4'::text, false);
SELECT write_it(:'lob_ref_1');
SELECT data FROM ora_lob_read_clob(:'lob_ref_1', 1, 10, false);
SET LOCAL SESSION AUTHORIZATION regress_lob_owner;
UPDATE secret SET owner = 'nobody' WHERE id = 1;
SELECT write_it(:'lob_ref_1');
SET LOCAL SESSION AUTHORIZATION regress_lob_user;
SELECT data FROM ora_lob_read_clob(:'lob_ref_1', 1, 20, false);
ROLLBACK;

-- functions of the table's owner don't run with other rights than the user's
SET SESSION AUTHORIZATION regress_lob_owner;
CREATE FUNCTION who(text) RETURNS text LANGUAGE plpgsql IMMUTABLE AS $$
BEGIN
  RAISE NOTICE 'index function as %', current_user;
  RETURN $1;
END;
$$
/
CREATE TABLE trap (c clob);
INSERT INTO trap VALUES ('x');
CREATE INDEX trap_who ON trap (who(c::text));
GRANT ALL ON trap TO regress_lob_user;
SET SESSION AUTHORIZATION regress_lob_user;
BEGIN;
SELECT c FROM trap FOR UPDATE \gset
SELECT length FROM ora_lob_append(:'lob_ref_1', '1'::text, false);
SET LOCAL SESSION AUTHORIZATION regress_lob_owner;
SELECT length FROM ora_lob_append(:'lob_ref_1', '2'::text, false);
COMMIT;
SELECT c::text FROM trap;
SET SESSION AUTHORIZATION regress_lob_owner;

--
-- Errors while a LOB is stored
--
CREATE FUNCTION fail(text) RETURNS text LANGUAGE plpgsql IMMUTABLE AS $$
BEGIN
  IF $1 LIKE '%slow%' THEN PERFORM pg_sleep(100); END IF;
  IF $1 LIKE '%fail%' THEN RAISE EXCEPTION 'failed for %', $1; END IF;
  RETURN $1;
END;
$$
/
CREATE TABLE ft (id int, c clob);
INSERT INTO ft VALUES (1, 'one'), (2, 'two');
CREATE INDEX ft_fail ON ft (fail(c::text));
BEGIN;
SELECT c FROM ft WHERE id = 1 FOR UPDATE \gset
SELECT c FROM ft WHERE id = 2 FOR UPDATE \gset two_
SELECT length FROM ora_lob_append(:'two_lob_ref_1', '+'::text, false);
SAVEPOINT s;
SELECT length FROM ora_lob_append(:'lob_ref_1', ' fail'::text, false);
SELECT id, c::text FROM ft ORDER BY id;
ROLLBACK TO s;
SET LOCAL statement_timeout = 100;
SELECT length FROM ora_lob_append(:'lob_ref_1', ' slow'::text, false);
SELECT id, c::text FROM ft ORDER BY id;
ROLLBACK TO s;
SELECT length FROM ora_lob_append(:'lob_ref_1', ' ok'::text, false);
COMMIT;
SELECT id, c::text FROM ft ORDER BY id;
BEGIN;
SELECT c FROM ft WHERE id = 1 FOR UPDATE \gset
SELECT length FROM ora_lob_append(:'lob_ref_1', ' fail'::text, false);
COMMIT;
SELECT id, c::text FROM ft ORDER BY id;
DROP TABLE ft;

--
-- Cursors, prepared statements, and two-phase commit
--
BEGIN;
DECLARE cur CURSOR FOR SELECT id, c FROM lt ORDER BY id;
FETCH cur \gset
SELECT id FROM lt WHERE id = 1 FOR UPDATE;
SELECT length FROM ora_lob_trim(:'lob_ref_2', 5, false);
-- it has the snapshot of when it was opened
DECLARE cur2 CURSOR FOR SELECT c FROM lt WHERE id = 1;
MOVE ABSOLUTE 0 cur;
FETCH cur \gset again_
\echo :again_c
FETCH cur2 \gset
\echo :c
ROLLBACK;
BEGIN;
DECLARE cur CURSOR WITH HOLD FOR SELECT c FROM lt WHERE id = 1;
COMMIT;
FETCH cur \gset
SELECT * FROM ora_lob_append(:'lob_ref_1', 'x'::text, false);
CLOSE cur;
SELECT c FROM lt WHERE id = $1 FOR UPDATE \bind 1 \gdesc
BEGIN;
SELECT c FROM lt WHERE id = $1 FOR UPDATE \bind 1 \gset
SELECT length FROM ora_lob_append($1, $2::text, false) \bind :lob_ref_1 ' bound' \g
SELECT c::text FROM lt WHERE id = 1;
ROLLBACK;

SET ivorysql.lob_references = off;
SELECT c FROM lt WHERE id = 1;

RESET SESSION AUTHORIZATION;
RESET client_min_messages;
DROP SCHEMA lob_ref CASCADE;
DROP USER regress_lob_owner;
DROP USER regress_lob_user;
