# Oracle's interval partitioning: several sessions need a new partition

setup
{
  CREATE TABLE ivp_cust (id int PRIMARY KEY);
  CREATE TABLE ivp (a int, cust int REFERENCES ivp_cust) PARTITION BY RANGE (a) INTERVAL (10)
    (PARTITION p0 VALUES LESS THAN (10));
  INSERT INTO ivp_cust VALUES (0);
}

teardown
{
  DROP TABLE ivp;
  DROP TABLE IF EXISTS ivp_sys_p1;
  DROP TABLE ivp_cust;
}

session s1
step b1		{ BEGIN; }
step br1	{ BEGIN ISOLATION LEVEL REPEATABLE READ; SELECT count(*) FROM ivp; }
step cust1	{ INSERT INTO ivp_cust VALUES (1); }
step new1	{ INSERT INTO ivp VALUES (15, 0); }
step c1		{ COMMIT; }
step r1		{ ROLLBACK; }

session s2
step b2		{ BEGIN; }
step br2	{ BEGIN ISOLATION LEVEL REPEATABLE READ; SELECT count(*) FROM ivp; }
step cust2	{ INSERT INTO ivp_cust VALUES (2); }
step same2	{ INSERT INTO ivp VALUES (16, 0); }
step other2	{ INSERT INTO ivp VALUES (25, 0); }
step old2	{ INSERT INTO ivp VALUES (5, 0); }
step sel2	{ SELECT tableoid::regclass, a FROM ivp ORDER BY a; }
step c2		{ COMMIT; }

session s3
step lock3	{ BEGIN; LOCK TABLE ivp_sys_p1; }
step unlock3	{ COMMIT; }
step detach3	{ ALTER TABLE ivp DETACH PARTITION ivp_sys_p1 CONCURRENTLY; }
step sel3	{ SELECT tableoid::regclass, a FROM ivp ORDER BY a; }
step del3	{ DELETE FROM ivp_cust WHERE id = 0; }
step drop3	{ ALTER TABLE ivp DROP PARTITION FOR (15); }
step alter3	{ ALTER TABLE ivp ADD COLUMN x int; }

# the same partition: the second one uses that of the first
permutation b1 new1 same2 c1 sel2
# or creates it, if the first one is rolled back
permutation b1 new1 same2 r1 sel2
# another partition
permutation b1 new1 other2 c1 sel2
# others don't wait
permutation b1 new1 old2 sel2 c1 sel2
# writers of the referenced table don't get in the way
permutation b1 b2 cust1 cust2 new1 other2 c1 c2 sel3
# a row that is referenced in the new partition can't be deleted
permutation b1 new1 del3 c1 sel3
# snapshots from before the partition was there
permutation br2 b1 new1 c1 same2 sel2 c2 sel3
permutation br1 br2 new1 same2 c1 sel2 c2 sel3
# a command that waits for the insertion doesn't cause a deadlock
permutation b1 old2 b2 old2 alter3 other2 c2 sel3 c1
# dropping the partition while somebody wants to insert into it
permutation new1 b2 old2 drop3 same2 c2 sel3
# a lock on the last partition doesn't matter for a new one
permutation new1 lock3 other2 unlock3 sel3
# a partition that is being detached is still there, so its range isn't free
permutation new1 b2 sel2 detach3(c2) same2 c2 sel3
