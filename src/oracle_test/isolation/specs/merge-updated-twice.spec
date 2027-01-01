# MERGE UPDATED TWICE
#
# MERGE must go on with the last version of a row that another transaction
# has updated more than once, or fail under REPEATABLE READ

setup
{
  CREATE TABLE target (key int primary key, val int);
  INSERT INTO target VALUES (1, 10);
}

teardown
{
  DROP TABLE target;
}

session "s1"
step "b1" { BEGIN; }
step "update1" { UPDATE target SET val = val + 100; }
step "update2" { UPDATE target SET val = val + 1000; }
step "c1" { COMMIT; }

session "s2"
step "b2" { BEGIN ISOLATION LEVEL READ COMMITTED; }
step "b2r" { BEGIN ISOLATION LEVEL REPEATABLE READ; }
step "r2" { SELECT * FROM target; }
step "merge2" { MERGE INTO target t USING (SELECT 1 AS key) s ON (s.key = t.key) WHEN MATCHED THEN UPDATE SET val = t.val + 1; }
step "c2" { COMMIT; }

permutation "b1" "update1" "update2" "b2" "merge2" "c1" "r2" "c2"
permutation "b1" "update1" "update2" "b2r" "r2" "merge2" "c1" "c2"
