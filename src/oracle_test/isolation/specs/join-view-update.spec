# UPDATE and DELETE on views with a join while others change the same rows, or
# the index that the command relies on

setup
{
  CREATE TABLE jv_b (k int PRIMARY KEY, y int);
  CREATE TABLE jv_a (id int PRIMARY KEY, fk int, x int);
  INSERT INTO jv_b VALUES (1, 10), (2, 20);
  INSERT INTO jv_a VALUES (1, 1, 0), (2, 2, 0);
  CREATE VIEW jv AS SELECT a.id, a.x, b.y FROM jv_a a, jv_b b WHERE a.fk = b.k(+);
}

teardown
{
  DROP VIEW jv;
  DROP TABLE jv_a, jv_b;
}

session s1
step s1_begin	{ BEGIN; }
step s1_x		{ UPDATE jv_a SET x = 100 WHERE id = 1; }
step s1_fk		{ UPDATE jv_a SET fk = 2 WHERE id = 1; }
step s1_null	{ UPDATE jv_a SET fk = NULL WHERE id = 1; }
step s1_key		{ ALTER TABLE jv_b DROP CONSTRAINT jv_b_pkey; }
step s1_dup		{ INSERT INTO jv_b VALUES (1, 11); }
step s1_commit	{ COMMIT; }

session s2
step s2_view	{ UPDATE jv SET x = x + y; }
step s2_inline	{ UPDATE (SELECT a.x, b.y FROM jv_a a JOIN jv_b b ON a.fk = b.k) SET x = x + y; }
step s2_delete	{ DELETE FROM jv WHERE y = 10; }
step s2_prepare	{ PREPARE p AS UPDATE jv SET x = x + y; }
step s2_execute	{ EXECUTE p; }
step s2_show	{ SELECT id, fk, x FROM jv_a ORDER BY id; }

# the new value of the row is used
permutation s1_begin s1_x s2_view s1_commit s2_show
permutation s1_begin s1_x s2_inline s1_commit s2_show
# and the row of the other table that now belongs to it
permutation s1_begin s1_fk s2_view s1_commit s2_show
permutation s1_begin s1_fk s2_inline s1_commit s2_show
permutation s1_begin s1_null s2_view s1_commit s2_show
permutation s1_begin s1_null s2_inline s1_commit s2_show
permutation s1_begin s1_fk s2_delete s1_commit s2_show
# without the key, the table isn't key-preserved anymore
permutation s1_begin s1_key s1_dup s2_view s1_commit s2_show
permutation s1_begin s1_key s1_dup s2_inline s1_commit s2_show
permutation s2_prepare s2_execute s1_begin s1_key s1_dup s2_execute s1_commit s2_show
