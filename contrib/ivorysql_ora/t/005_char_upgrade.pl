# Copyright (c) 2026, IvorySQL Global Development Team

# Since version 1.2 of the extension, CHAR values keep their trailing blanks
# when they are converted to another string type.  The update has to rebuild the
# indexes that contain such values.

use strict;
use warnings FATAL => 'all';

use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More;

my $node = PostgreSQL::Test::Cluster->new('char_upgrade');
$node->init(extra => [ '-m', 'oracle', '-C', 'interchange' ]);
$node->start;

sub ora_sql
{
	my ($sql) = @_;
	return $node->safe_psql('postgres', $sql, connect_to_oraport => 1);
}

# Count by a sequential scan and by the given index, which must be used.
sub check_index
{
	my ($view, $index, $expected) = @_;
	my $query = "SELECT count(*) FROM $view";
	my $set = 'SET enable_bitmapscan = off; SET enable_indexonlyscan = off;';

	is(ora_sql("$set SET enable_indexscan = off; $query"),
		$expected, "$view by a sequential scan");
	is(ora_sql("$set SET enable_seqscan = off; $query"),
		$expected, "$view by an index scan");
	like(
		ora_sql("$set SET enable_seqscan = off; EXPLAIN (COSTS OFF) $query"),
		qr/Index Scan using \Q$index\E/,
		"$view uses $index");
}

# Rebuild the extension at the old version.  The views keep the expressions
# that the parser makes for its casts.
ora_sql(q{
	DROP EXTENSION ivorysql_ora CASCADE;
	CREATE EXTENSION ivorysql_ora VERSION '1.1';
	CREATE TABLE t (id int, c char(5), b char(5 byte));
	INSERT INTO t SELECT g, 'k' || g, 'k' || g FROM generate_series(1, 1000) g;
	INSERT INTO t VALUES (2000, 'ab', 'ab'), (2001, 'abcde', 'abcde');
	CREATE INDEX t_upper ON t (upper(c::text));
	CREATE INDEX t_concat ON t ((c || 'x'));
	CREATE INDEX t_varchar ON t ((b::varchar2(10)));
	CREATE UNIQUE INDEX t_unique ON t ((b || '|'));
	CREATE INDEX t_partial ON t (id) WHERE c || '|' = 'ab   |';
	CREATE VIEW v_upper AS SELECT * FROM t WHERE upper(c::text) = 'AB';
	CREATE VIEW v_upper5 AS SELECT * FROM t WHERE upper(c::text) = 'AB   ';
	CREATE VIEW v_concat AS SELECT * FROM t WHERE c || 'x' = 'abx';
	CREATE VIEW v_concat5 AS SELECT * FROM t WHERE c || 'x' = 'ab   x';
	CREATE VIEW v_varchar AS SELECT * FROM t WHERE b::varchar2(10) = 'ab   '::varchar2(10);
	CREATE VIEW v_unique AS SELECT * FROM t WHERE b || '|' = 'ab   |';
	CREATE VIEW v_partial AS SELECT * FROM t WHERE c || '|' = 'ab   |' AND id > 0;

	CREATE TABLE p (id int, c char(5)) PARTITION BY RANGE (id);
	CREATE TABLE p1 PARTITION OF p FOR VALUES FROM (0) TO (1000);
	CREATE TABLE p2 PARTITION OF p FOR VALUES FROM (1000) TO (2000) PARTITION BY RANGE (id);
	CREATE TABLE p21 PARTITION OF p2 FOR VALUES FROM (1000) TO (2000);
	CREATE INDEX p_upper ON p (upper(c::text));
	INSERT INTO p SELECT g, 'k' || g FROM generate_series(1, 1500) g;
	INSERT INTO p VALUES (5, 'ab'), (1005, 'ab');
	CREATE VIEW v_p1 AS SELECT * FROM p1 WHERE upper(c::text) = 'AB   ';
	CREATE VIEW v_p21 AS SELECT * FROM p21 WHERE upper(c::text) = 'AB   ';

	CREATE TABLE stored (c char(5), g varchar2(10) GENERATED ALWAYS AS (c || 'x') STORED,
		CONSTRAINT stored_check CHECK (c || '|' <> 'zz|'),
		CONSTRAINT other_check CHECK (c <> 'yy'));
	INSERT INTO stored VALUES ('ab');
	CREATE MATERIALIZED VIEW mv AS SELECT c || 'x' AS x FROM stored;
	CREATE TABLE part (c char(5)) PARTITION BY LIST ((c || 'x'));

	CREATE TABLE raws (r raw(4));
	INSERT INTO raws VALUES ('ab');
	CREATE INDEX raws_upper ON raws (upper(r));
	CREATE INDEX raws_r ON raws (r);
	CREATE TABLE raw_stored (r raw(4), v varchar2(8) GENERATED ALWAYS AS (upper(r)) STORED,
		CONSTRAINT raw_check CHECK (upper(r) <> 'FF'), CONSTRAINT raw_other CHECK (r <> 'FF'));
	CREATE MATERIALIZED VIEW raw_mv AS SELECT upper(r) AS x FROM raws;
	CREATE MATERIALIZED VIEW raw_mv2 AS SELECT r FROM raws;
	CREATE TABLE raw_part (r raw(4)) PARTITION BY LIST ((upper(r)));
});
my $raw_files = q{
	SELECT pg_relation_filenode('raws_upper'), pg_relation_filenode('raws_r')};
my @old_raw_files = split /\|/, ora_sql($raw_files);
check_index('v_upper', 't_upper', 1);

# All values have the same length now, so this index can't be rebuilt.
ora_sql(q{
	CREATE TABLE dup (c char(5));
	INSERT INTO dup VALUES ('a'), ('ab');
	CREATE UNIQUE INDEX dup_length ON dup (length(c::varchar2(10)));
});
my ($ret, $stdout, $stderr) = $node->psql(
	'postgres',
	'ALTER EXTENSION ivorysql_ora UPDATE',
	connect_to_oraport => 1);
isnt($ret, 0, 'the update fails if a unique index has duplicates');
like(
	$stderr,
	qr/could not rebuild index (public\.)?dup_length: could not create unique index.*DETAIL: .*is duplicated.*HINT: .*Drop the index, update the extension/s,
	'the message names the index');
is( ora_sql(q{SELECT extversion FROM pg_extension WHERE extname = 'ivorysql_ora'}),
	'1.1',
	'the extension is not changed');
check_index('v_upper', 't_upper', 1);

ora_sql('DROP TABLE dup');
($ret, $stdout, $stderr) = $node->psql(
	'postgres',
	'ALTER EXTENSION ivorysql_ora UPDATE',
	connect_to_oraport => 1);
is($ret, 0, 'update');
like($stderr, qr/WARNING: .*CHAR values lost their trailing blanks/,
	'warning');
like($stderr, qr/column g of table (public\.)?stored/, 'generated column');
like($stderr, qr/constraint stored_check on table (public\.)?stored/,
	'check constraint');
unlike($stderr, qr/other_check/, 'constraint without a conversion');
like($stderr, qr/materialized view (public\.)?mv/, 'materialized view');
like($stderr, qr/table (public\.)?part\b/, 'partitioned table');

# Objects with conversions between RAW and strings
like($stderr, qr/WARNING: .*convert between RAW and strings/, 'RAW warning');
like($stderr, qr/column v of table (public\.)?raw_stored/,
	'generated column with a converted RAW');
like($stderr, qr/constraint raw_check on table (public\.)?raw_stored/,
	'check constraint with a converted RAW');
like($stderr, qr/materialized view (public\.)?raw_mv\n/,
	'materialized view with a converted RAW');
like($stderr, qr/table (public\.)?raw_part\b/,
	'partitioned table with a converted RAW');
unlike($stderr, qr/raw_other|raw_mv2/, 'objects without a conversion');

# An index that contains RAW values as strings is rebuilt
my @raw_files = split /\|/, ora_sql($raw_files);
isnt($raw_files[0], $old_raw_files[0], 'index with a converted RAW is rebuilt');
is($raw_files[1], $old_raw_files[1], 'index with a RAW is not rebuilt');

check_index('v_upper', 't_upper', 0);
check_index('v_upper5', 't_upper', 1);
check_index('v_concat', 't_concat', 0);
check_index('v_concat5', 't_concat', 1);
check_index('v_varchar', 't_varchar', 1);
check_index('v_unique', 't_unique', 1);
check_index('v_partial', 't_partial', 1);
check_index('v_p1', 'p1_upper_idx', 1);
check_index('v_p21', 'p21_upper_idx', 1);

# What the hint of the warning says
ora_sql(q{
	ALTER TABLE stored ALTER COLUMN g SET EXPRESSION AS (c || 'x');
	REFRESH MATERIALIZED VIEW mv;
});
is(ora_sql('SELECT g FROM stored'),
	'ab   x', 'generated column after SET EXPRESSION');
is(ora_sql('SELECT x FROM mv'), 'ab   x', 'materialized view after REFRESH');

$node->stop;
done_testing();
