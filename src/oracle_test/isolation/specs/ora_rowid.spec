# Statements that find rows by Oracle's pseudocolumn ROWID
#
# UPDATE changes the ROWID of a row if the table was not created WITH ROWID.  A
# statement that waited for a concurrent update must still find its rows, and
# no others.

setup
{
  CREATE TABLE t (id int, n int, v varchar2(20));
  INSERT INTO t SELECT i, 0, 'v' || i FROM generate_series(1, 4) i;
  CREATE TABLE saved AS SELECT id, rowid AS r FROM t;
  CREATE TABLE trg (id int, n int);
  INSERT INTO trg VALUES (1, 0);
  CREATE TABLE trg_saved AS SELECT id, rowid AS r FROM trg;
  CREATE TABLE fixed (id int, n int) WITH ROWID;
  INSERT INTO fixed VALUES (1, 0);
  CREATE TABLE fixed_saved AS SELECT id, rowid AS r FROM fixed;
  CREATE TABLE part (id int, k int) PARTITION BY RANGE (k)
    (PARTITION p1 VALUES LESS THAN (10), PARTITION p2 VALUES LESS THAN (20));
  INSERT INTO part VALUES (1, 1);
  CREATE TABLE part_saved AS SELECT id, rowid AS r FROM part;
}
setup
{
  CREATE TRIGGER trg_bu BEFORE UPDATE ON trg FOR EACH ROW
  BEGIN
    :NEW.n := :NEW.n + 100;
  END;
}

teardown
{
  DROP TABLE t, saved, trg, trg_saved, fixed, fixed_saved, part, part_saved;
}

session s1
step b1		{ BEGIN; }
step b1s	{ BEGIN ISOLATION LEVEL SERIALIZABLE; }
step u1		{ UPDATE t SET v = v || ' s1' WHERE rowid = (SELECT r FROM saved WHERE id = 1); }
step u1n	{ UPDATE t SET n = 1 WHERE id = 1; }
step u1all	{ UPDATE t SET v = v || ' s1'; }
step u1twice	{ UPDATE t SET v = v || ' s1'; UPDATE t SET v = v || ' again'; }
step d1		{ DELETE FROM t WHERE rowid = (SELECT r FROM saved WHERE id = 1); }
step save1	{ UPDATE saved SET r = (SELECT rowid FROM t WHERE t.id = saved.id); }
step ut1	{ UPDATE trg SET n = n + 1 WHERE rowid = (SELECT r FROM trg_saved); }
step uf1	{ UPDATE fixed SET n = n + 1 WHERE rowid = (SELECT r FROM fixed_saved); }
step mv1	{ UPDATE part SET k = 11 WHERE rowid = (SELECT r FROM part_saved); }
step i1		{ INSERT INTO t VALUES (5, 0, 'v5'); INSERT INTO saved SELECT id, rowid FROM t WHERE id = 5; }
step r1		{ SELECT n FROM t WHERE rowid = (SELECT r FROM saved WHERE id = 2); }
step w1		{ UPDATE t SET n = 1 WHERE rowid = (SELECT r FROM saved WHERE id = 1); }
step c1		{ COMMIT; }
step a1		{ ROLLBACK; }

session s2
setup		{ SET client_min_messages = notice; }
step b2rr	{ BEGIN ISOLATION LEVEL REPEATABLE READ; SELECT count(*) FROM saved; }
step b2s	{ BEGIN ISOLATION LEVEL SERIALIZABLE; }
step u2		{ UPDATE t SET v = v || ' s2' WHERE rowid = (SELECT r FROM saved WHERE id = 1); }
step u2n	{ UPDATE t SET v = v || ' s2' WHERE rowid = (SELECT r FROM saved WHERE id = 1) AND n = 0; }
step u2join	{ UPDATE t SET v = v || ' s2' FROM saved s WHERE t.rowid = s.r AND s.id < 3; }
step u2in	{ UPDATE t SET v = v || ' s2' WHERE rowid IN (SELECT rowid FROM t WHERE id < 3); }
step u2self	{ UPDATE t SET v = t.v || ' s2' FROM t o WHERE t.rowid = o.rowid AND o.id < 3; }
step u2merge	{ MERGE INTO t USING saved s ON (t.rowid = s.r) WHEN MATCHED THEN UPDATE SET v = t.v || ' s2'; }
step d2notin	{ DELETE FROM t WHERE rowid NOT IN (SELECT min(r) FROM saved WHERE id < 3 GROUP BY id); }
step d2dup	{ DELETE FROM t WHERE rowid NOT IN (SELECT min(rowid) FROM t GROUP BY id); }
step d2		{ DELETE FROM t WHERE rowid = (SELECT r FROM saved WHERE id = 1); }
step ut2	{ UPDATE trg SET n = n + 10 WHERE rowid = (SELECT r FROM trg_saved); }
step uf2	{ UPDATE fixed SET n = n + 10 WHERE rowid = (SELECT r FROM fixed_saved); }
step up2	{ UPDATE part SET id = 2 WHERE rowid = (SELECT r FROM part_saved); }
step s2		{ SELECT * FROM t WHERE rowid = (SELECT r FROM saved WHERE id = 1); }
step s2new	{ SELECT * FROM t WHERE rowid IN (SELECT r FROM saved WHERE id = 5); }
step r2		{ SELECT n FROM t WHERE rowid = (SELECT r FROM saved WHERE id = 1); }
step w2		{ UPDATE t SET n = 1 WHERE rowid = (SELECT r FROM saved WHERE id = 2); }
step lock2	{
  DECLARE
    found_r ROWID;
    matches int;
  BEGIN
    SELECT rowid INTO found_r FROM t WHERE id = 1 FOR UPDATE;
    -- the strings are equal if this is the ROWID of the locked version
    SELECT count(*) INTO matches FROM t
      WHERE ROWIDTOCHAR(rowid) = ROWIDTOCHAR(found_r);
    RAISE NOTICE 'locked version: %', matches;
    UPDATE t SET v = v || ' locked' WHERE rowid = found_r;
    RAISE NOTICE 'updated: %', SQL%ROWCOUNT;
  END;
}
step c2		{ COMMIT; }

session s3
step show	{ SELECT * FROM t ORDER BY id; }
step showtrg	{ SELECT * FROM trg; }
step showfixed	{ SELECT * FROM fixed; }
step showpart	{ SELECT * FROM part; }
step late	{ SELECT * FROM t WHERE rowid = (SELECT r FROM saved WHERE id = 1); }

# READ COMMITTED: the update of the first transaction must not get lost
permutation b1 u1 u2 c1 show late
permutation b1 u1 u2 a1 show
permutation b1 u1twice u2 c1 show
permutation b1 u1all u2join c1 show
permutation b1 u1all u2in c1 show
permutation b1 u1all u2self c1 show
permutation b1 u1all u2merge c1 show
permutation b1 ut1 ut2 c1 showtrg
permutation b1 uf1 uf2 c1 showfixed
# the other conditions are checked again for the new version
permutation b1 u1n u2n c1 show
permutation b1 d1 u2 c1 show
# rows that must not be deleted
permutation b1 u1all d2notin c1 show
permutation b1 u1all d2dup c1 show
permutation b1 u1all d2 c1 show
# a row that moves to another partition can't be followed
permutation b1 mv1 up2 c1 showpart
# the ROWID that SELECT ... FOR UPDATE returns is the one of the locked version
permutation b1 u1 lock2 c1 show
# uncommitted and new rows
permutation b1 i1 s2new c1 s2new
permutation b2rr b1 i1 c1 s2new c2
# REPEATABLE READ: the snapshot sees the old version, and can't update it
permutation b2rr b1 u1 c1 s2 u2 c2 show
permutation b2rr b1 u1 u2 c1 c2 show
permutation b2rr b1 d1 c1 s2 d2 c2 show
# a transaction that starts later can use the old ROWID and the new one
permutation b1 u1 c1 b2rr s2 c2
permutation b1 u1 save1 c1 b2rr s2 c2
# SERIALIZABLE: reading by ROWID takes part in the detection of conflicts
permutation b1s b2s r1 r2 w1 w2 c1 c2
permutation b1s b2s r1 r2 w1 c1 w2 c2
