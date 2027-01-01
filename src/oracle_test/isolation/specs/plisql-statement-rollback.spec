# Blocks of PL/iSQL with exception handlers
#
# The work of a statement is handed over to the transaction when the statement
# is done, see KeepSubTransactionWork().  Another session that waits for a row
# must not notice when that happens: it has to wait for the end of the
# transaction.  But if the statement fails, the row is free at once.

setup
{
 CREATE TABLE sr (a int PRIMARY KEY, b int);
 INSERT INTO sr VALUES (1, 0), (2, 0);
 -- stop until the controller lets us go on
 CREATE FUNCTION pause(n int) RETURNS bool LANGUAGE sql VOLATILE AS
 $$ SELECT pg_advisory_lock_shared(n); SELECT pg_advisory_unlock_shared(n) $$;
}

teardown
{
 DROP FUNCTION pause(int);
 DROP TABLE sr;
}

session control
setup		{ SELECT pg_advisory_lock(1), pg_advisory_lock(2); }
step go1	{ SELECT pg_advisory_unlock(1); }
step go2	{ SELECT pg_advisory_unlock(2); }
teardown	{ SELECT pg_advisory_unlock_all(); }

session s1
setup		{ BEGIN; }
# Row 1 is changed when the statement stops.  Then it is done, the work is
# handed over, and the block stops again.  At last, a statement fails.
step work
{
 DO $$
 BEGIN
  UPDATE sr SET b = b + 10 WHERE a = 1 OR pause(1);
  INSERT INTO sr VALUES (3, 0);
  PERFORM pause(2);
  UPDATE sr SET b = b / (a - 2);
 EXCEPTION WHEN division_by_zero THEN
  INSERT INTO sr VALUES (4, 0);
 END $$ LANGUAGE plisql;
}
# The statement that has changed row 1 fails.
step fail
{
 DO $$
 BEGIN
  INSERT INTO sr VALUES (3, 0);
  UPDATE sr SET b = (b + 10) / (2 - a) WHERE a = 1 OR pause(1);
 EXCEPTION WHEN division_by_zero THEN
  PERFORM pause(2);
 END $$ LANGUAGE plisql;
}
# Rows are locked, which makes a multixact with the lock of the other session.
step lock
{
 DO $$
 DECLARE n int;
 BEGIN
  SELECT b INTO n FROM sr WHERE a = 1 FOR SHARE;
  PERFORM pause(1);
  SELECT b INTO n FROM sr WHERE a = 2 FOR SHARE;
  UPDATE sr SET b = b / (a - 2) WHERE a = 2;
 EXCEPTION WHEN division_by_zero THEN
  PERFORM pause(2);
 END $$ LANGUAGE plisql;
}
# Notifications belong to the statement as well
step notify
{
 DO $$
 BEGIN
  PERFORM pg_notify('sr', 'kept');
  PERFORM pg_notify('sr', 'undone ' || b) FROM sr WHERE 1 / (2 - a) > 0;
 EXCEPTION WHEN division_by_zero THEN
  PERFORM pg_notify('sr', 'handler');
 END $$ LANGUAGE plisql;
}
step c1		{ COMMIT; }
step r1		{ ROLLBACK; }

session s2
step upd	{ UPDATE sr SET b = b + 1 WHERE a = 1 RETURNING b; }
step upd2	{ UPDATE sr SET b = b + 1 WHERE a = 2 RETURNING b; }
step ins	{ INSERT INTO sr VALUES (3, 5); }
step share	{ BEGIN; SELECT a FROM sr WHERE a = 1 FOR SHARE; }
step c2		{ COMMIT; }

session s3
step listen	{ LISTEN sr; }
step unlisten	{ UNLISTEN sr; }
step sel	{ SELECT * FROM sr ORDER BY a; }

# waits for the XID from before it was handed over
permutation work upd go1 sel go2 c1 sel
permutation work upd go1 go2 r1 sel
# waits after that
permutation work go1 upd go2 c1 sel
permutation work go1 upd go2 r1 sel
permutation work go1 upd2 go2 c1 sel
permutation work go1 ins go2 c1 sel
permutation work go1 ins go2 r1 sel
# goes on when the statement has failed, before the transaction ends
permutation fail upd go1 go2 c1 sel
permutation fail go1 upd ins go2 c1 sel
# multixacts
permutation lock share c2 upd go1 go2 c1 sel
permutation lock go1 share c2 upd2 go2 c1 sel
permutation share lock c2 upd go1 go2 r1 sel
# notifications
permutation listen notify sel c1 sel unlisten
permutation listen notify r1 sel unlisten
