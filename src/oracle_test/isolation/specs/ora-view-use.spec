# Two sessions use an invalid view at the same time: the second one waits until
# the first one has compiled it, and then finds it valid, or compiles it itself.

setup
{
	CREATE TABLE use_base (a int, b int);
	INSERT INTO use_base VALUES (1, 7);
	CREATE VIEW use_v1 AS SELECT * FROM use_base;
	CREATE VIEW use_v2 AS SELECT b FROM use_v1;
	ALTER TABLE use_base ALTER COLUMN b TYPE varchar2(10);
}

teardown
{
	DROP TABLE use_base CASCADE;
	DROP VIEW IF EXISTS use_v2;
	DROP VIEW IF EXISTS use_v1;
}

session s1
step s1b	{ BEGIN; }
step s1s	{ SELECT * FROM use_v2; }
step s1u	{ UPDATE use_v1 SET b = 'x'; }
step s1a	{ ALTER TABLE use_base ALTER COLUMN b TYPE numeric USING 3; }
step s1c	{ COMMIT; }
step s1r	{ ROLLBACK; }

session s2
step s2s	{ SELECT * FROM use_v2; }
step s2n	{ SELECT count(*) AS invalid FROM pg_force_view JOIN pg_class c ON c.oid = fvoid WHERE relname IN ('use_v1', 'use_v2'); }

permutation s1b s1s s2s s1c s2n
permutation s1b s1s s2s s1r s2n
permutation s1b s1u s2s s1c s2n
permutation s2s s1b s1a s2s s1c s2n
