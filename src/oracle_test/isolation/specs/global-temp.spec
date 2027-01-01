# Global temporary tables: each session has its own rows, and the definition
# can't be changed while a session uses the table

setup
{
  CREATE GLOBAL TEMPORARY TABLE gt_del (id int PRIMARY KEY, v int) ON COMMIT DELETE ROWS;
  CREATE GLOBAL TEMPORARY TABLE gt_keep (id int PRIMARY KEY, v int) ON COMMIT PRESERVE ROWS;
}

teardown
{
  DROP TABLE gt_del;
  DROP TABLE gt_keep;
}

session s1
step s1_begin	{ BEGIN; }
step s1_del		{ INSERT INTO gt_del VALUES (1, 10); }
step s1_keep	{ INSERT INTO gt_keep VALUES (1, 10); }
step s1_show	{ SELECT 'del' AS t, id, v FROM gt_del UNION ALL SELECT 'keep', id, v FROM gt_keep ORDER BY 1, 2; }
step s1_find	{ SELECT /* by index */ v FROM gt_keep WHERE id + 1 = 2; }
step s1_truncate	{ TRUNCATE TABLE gt_keep; }
step s1_unlock	{ SELECT pg_advisory_unlock_all(); }
step s1_commit	{ COMMIT; }
step s1_rollback	{ ROLLBACK; }
teardown		{ TRUNCATE TABLE gt_keep; }

session s2
step s2_begin	{ BEGIN; }
step s2_del		{ INSERT INTO gt_del VALUES (1, 20), (2, 20); }
step s2_keep	{ INSERT INTO gt_keep VALUES (1, 20), (2, 20); }
step s2_update	{ UPDATE gt_keep SET v = v + 1; }
step s2_show	{ SELECT 'del' AS t, id, v FROM gt_del UNION ALL SELECT 'keep', id, v FROM gt_keep ORDER BY 1, 2; }
step s2_truncate	{ TRUNCATE TABLE gt_keep; }
step s2_add_del	{ ALTER TABLE gt_del ADD x int; }
step s2_add_keep	{ ALTER TABLE gt_keep ADD x int DEFAULT 7; }
step s2_index	{ CREATE INDEX gt_keep_x ON gt_keep ((id + 1)); }
step s2_dropindex	{ DROP INDEX gt_keep_x; }
step s2_drop	{ DROP TABLE gt_keep; }
step s2_commit	{ COMMIT; }
step s2_rollback	{ ROLLBACK; }
teardown		{ TRUNCATE TABLE gt_keep; }

# the same keys at the same time, nobody waits, nobody sees the other's rows
permutation s1_begin s2_begin s1_del s1_keep s2_del s2_keep s2_update s1_show s2_show s1_commit s2_rollback s1_show s2_show
permutation s1_begin s1_keep s2_keep s2_truncate s1_show s1_commit s2_show s1_show
# DELETE ROWS: in use until the end of the transaction
permutation s1_begin s1_del s2_add_del s1_commit s2_add_del s1_del s1_show
# PRESERVE ROWS: until TRUNCATE or the end of the session
permutation s1_keep s2_add_keep s2_index s2_drop s1_unlock s2_add_keep s1_truncate s2_add_keep s1_keep s1_show
permutation s1_begin s1_keep s1_rollback s2_add_keep s1_keep s1_show
permutation s1_keep s1_begin s1_truncate s2_add_keep s1_rollback s2_add_keep s1_show
# looking at the table doesn't count as use
permutation s1_begin s1_show s1_commit s2_add_keep s1_show
# a new index is there for the sessions that come after it
permutation s2_begin s2_index s1_keep s2_commit s1_find s1_truncate s2_dropindex
permutation s2_begin s2_index s1_keep s2_rollback s1_find
