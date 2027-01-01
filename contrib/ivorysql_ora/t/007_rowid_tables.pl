# Copyright (c) 2026, IvorySQL Global Development Team

# Tables WITH ROWID as the target of logical replication, and REPACK
# (CONCURRENTLY) of such a table while another session changes it.  In both
# cases rows are stored without the executor.

use strict;
use warnings FATAL => 'all';

use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More;

my %ora = (connect_to_oraport => 1);

my $publisher = PostgreSQL::Test::Cluster->new('publisher');
$publisher->init(
	allows_streaming => 'logical',
	extra => [ '-m', 'oracle', '-C', 'interchange' ]);
$publisher->start;
my $subscriber = PostgreSQL::Test::Cluster->new('subscriber');
$subscriber->init(extra => [ '-m', 'oracle', '-C', 'interchange' ]);
$subscriber->start;

# Logical replication
my $tables = q{
	CREATE TABLE r1 (id int PRIMARY KEY, t varchar2(4000)) WITH ROWID;
	CREATE TABLE r2 (id int PRIMARY KEY, b int) PARTITION BY RANGE (id) WITH ROWID;
	CREATE TABLE r2a PARTITION OF r2 FOR VALUES FROM (0) TO (100);
	CREATE TABLE r2b PARTITION OF r2 FOR VALUES FROM (100) TO (200);
};
$publisher->safe_psql('postgres', $tables, %ora);
$subscriber->safe_psql('postgres', $tables, %ora);
$publisher->safe_psql('postgres', "INSERT INTO r1 VALUES (1, 'first')", %ora);

my $connstr = $publisher->connstr . ' dbname=postgres';
$publisher->safe_psql('postgres',
	'CREATE PUBLICATION p FOR TABLE r1, r2 WITH (publish_via_partition_root = true)'
);
$subscriber->safe_psql('postgres',
	"CREATE SUBSCRIPTION s CONNECTION '$connstr' PUBLICATION p");
$subscriber->wait_for_subscription_sync($publisher, 's');

$publisher->safe_psql(
	'postgres', q{
	INSERT INTO r1 SELECT i, rpad('x', i * 100, 'y') FROM generate_series(2, 30) i;
	INSERT INTO r1 VALUES (31, NULL);
	INSERT INTO r2 VALUES (5, 5), (150, NULL);
	UPDATE r1 SET t = 'new' WHERE id < 4;
	UPDATE r2 SET id = 160 WHERE id = 5;
	DELETE FROM r1 WHERE id = 10;
}, %ora);
$publisher->wait_for_catchup('s');

my $contents = q{
	SELECT count(*), count(t), sum(id), sum(length(t)) FROM r1;
	SELECT * FROM r2 ORDER BY id;
};
my $expected = $publisher->safe_psql('postgres', $contents, %ora);
is($expected, "30|29|486|44909\n150|\n160|5", 'contents of the publisher');
is($subscriber->safe_psql('postgres', $contents, %ora),
	$expected, 'contents of the subscriber');
is( $subscriber->safe_psql(
		'postgres', q{
	SELECT count(DISTINCT (rowid).rowno), min((rowid).rowno) > 0 FROM r1;
	SELECT count(DISTINCT (rowid).rowno), min((rowid).rowno) > 0 FROM r2b;
}, %ora),
	"30|t\n2|t",
	'each row of the subscriber has a number');

# The index on ROWID has the replicated rows
is( $subscriber->safe_psql(
		'postgres', q{
	SET enable_seqscan = off;
	SELECT id FROM r1 WHERE rowid = (SELECT rowid FROM r1 WHERE id = 31);
}, %ora),
	'31',
	'a replicated row is found by its ROWID');

# REPACK (CONCURRENTLY).  The writer has a lock on the table, so REPACK waits
# for it before the last round of changes, and the writer can go on.
$publisher->safe_psql(
	'postgres', q{
	CREATE TABLE big (a int PRIMARY KEY, dropped int, d text, n int) WITH ROWID;
	ALTER TABLE big ALTER d SET STORAGE EXTERNAL;
	CREATE VIEW big_view AS SELECT a, d FROM big;
	INSERT INTO big SELECT i, i, rpad('x', i * 10, 'y'), i FROM generate_series(1, 1000) i;
	DELETE FROM big WHERE a <= 10;
	ALTER TABLE big DROP COLUMN dropped;
	CREATE TABLE before AS SELECT a, (rowid).rowno AS rowno FROM big;
}, %ora);

my $writer = $publisher->background_psql('postgres', %ora);
$writer->query_safe('BEGIN');
$writer->query_safe('SELECT count(*) FROM big');
my $repack = $publisher->background_psql('postgres');
$repack->query_until(
	qr/start/, q(
\echo start
REPACK (CONCURRENTLY) big;
\echo finished
));
$publisher->poll_query_until(
	'postgres', q{
	SELECT count(*) = 1 FROM pg_locks WHERE relation = 'big'::regclass
	   AND mode = 'AccessExclusiveLock' AND NOT granted
}) or die 'REPACK does not wait for the lock';
$writer->query_safe(q{INSERT INTO big VALUES (2001, 'inserted', NULL)});
$writer->query_safe(
	q{INSERT INTO big_view VALUES (2002, rpad('v', 9000, 'w'))});
$writer->query_safe(q{UPDATE big SET n = -n WHERE a BETWEEN 20 AND 29});
$writer->query_safe(
	q{UPDATE big SET d = rpad('u', 9000, 'w') WHERE a BETWEEN 30 AND 39});
$writer->query_safe(q{UPDATE big SET a = a + 5000 WHERE a BETWEEN 40 AND 49});
$writer->query_safe(q{DELETE FROM big WHERE a BETWEEN 50 AND 59});
$writer->query_safe('COMMIT');
$writer->quit;
$repack->query_until(qr/finished/, '');
ok($repack->quit, 'REPACK (CONCURRENTLY)');

is( $publisher->safe_psql(
		'postgres', q{
	SELECT count(*), count(DISTINCT (rowid).rowno), min((rowid).rowno), sum(length(d)) FROM big;
	SELECT count(*) FROM big g JOIN before b ON b.a = CASE WHEN g.a > 5000 THEN g.a - 5000 ELSE g.a END
	  WHERE (g.rowid).rowno = b.rowno;
	SELECT a, (rowid).rowno, length(d), n FROM big WHERE a > 2000 AND a < 5000 ORDER BY a;
	SELECT sum(n) FROM big WHERE a BETWEEN 20 AND 29;
}, %ora),
	join("\n",
		'982|982|11|5094558', '980', '2001|1001|8|', '2002|1002|9000|', '-245'),
	'rows keep their numbers, and the changes are there');

# Look up each row with the index on ROWID
is( $publisher->safe_psql(
		'postgres', q{
	SET enable_seqscan = off;
	SET enable_hashjoin = off;
	SET enable_mergejoin = off;
	SELECT count(*) FROM (SELECT rowid AS r FROM big) k JOIN big g ON g.rowid = k.r;
}, %ora),
	'982',
	'all rows are found by their ROWID');

$subscriber->stop;
$publisher->stop;

done_testing();
