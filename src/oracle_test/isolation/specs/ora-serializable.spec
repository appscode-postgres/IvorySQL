# SET TRANSACTION ISOLATION LEVEL SERIALIZABLE behaves as in Oracle, which allows
# a write skew but no lost update.  BEGIN ISOLATION LEVEL SERIALIZABLE is the
# strict level.

setup
{
  CREATE TABLE doctors (name text PRIMARY KEY, on_call boolean);
  INSERT INTO doctors VALUES ('Alice', true), ('Bob', true);
}

teardown
{
  DROP TABLE doctors;
}

session s1
step b1		{ BEGIN; SET TRANSACTION ISOLATION LEVEL SERIALIZABLE; }
step bs1	{ BEGIN ISOLATION LEVEL SERIALIZABLE; SET TRANSACTION ISOLATION LEVEL SERIALIZABLE; }
step l1		{ SHOW transaction_isolation; }
step r1		{ SELECT count(*) FROM doctors WHERE on_call; }
step w1		{ UPDATE doctors SET on_call = false WHERE name = 'Alice'; }
step c1		{ COMMIT; }

session s2
step b2		{ BEGIN; SET TRANSACTION ISOLATION LEVEL SERIALIZABLE; }
step bs2	{ BEGIN ISOLATION LEVEL SERIALIZABLE; }
step r2		{ SELECT count(*) FROM doctors WHERE on_call; }
step w2		{ UPDATE doctors SET on_call = false WHERE name = 'Bob'; }
step u2		{ UPDATE doctors SET on_call = false WHERE name = 'Alice'; }
step c2		{ COMMIT; }

# write skew
permutation b1 b2 l1 r1 r2 w1 w2 c1 c2 r1
# the same row
permutation b1 b2 r1 r2 w1 u2 c1 c2
# the strict level
permutation bs1 bs2 l1 r1 r2 w1 w2 c1 c2 r1
