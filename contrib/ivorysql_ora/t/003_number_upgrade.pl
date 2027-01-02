# Copyright (c) 2026, IvorySQL Global Development Team

# Views and indexes that use functions of NUMBER must survive the upgrade to
# version 1.2, which has new functions for the same calls.

use strict;
use warnings FATAL => 'all';

use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More;

my $node = PostgreSQL::Test::Cluster->new('number_upgrade');
$node->init(extra => [ '-m', 'oracle', '-C', 'interchange' ]);
$node->start;

sub ora_sql
{
	my ($sql) = @_;
	return $node->safe_psql('postgres', $sql, connect_to_oraport => 1);
}

# Rebuild the extension in this disposable cluster at the old version.
ora_sql(q{
	DROP EXTENSION ivorysql_ora CASCADE;
	CREATE EXTENSION ivorysql_ora VERSION '1.1';
	CREATE TABLE t (id int, a number);
	INSERT INTO t SELECT g, g / 10.0 FROM generate_series(1, 1000) g;
	CREATE INDEX t_round ON t (round(a));
	CREATE INDEX t_round_1 ON t (round(a, 1));
	CREATE INDEX t_abs ON t (abs(a));
	CREATE TABLE m (a date, b date, CHECK (months_between(a, b) > 0));
	INSERT INTO m VALUES (DATE '2026-03-15', DATE '2026-01-14');
	CREATE INDEX m_months ON m (months_between(a, b));
	CREATE VIEW v AS SELECT id, round(a) AS r, round(a, 1) AS r1, power(a, 2) AS p FROM t;
});

# POWER has a numeric result there.  Version 1.1 stored the quotients with zeros at
# the end, which a dump doesn't write, so don't compare the zeros of the result.
my $view = q{SELECT id, r, r1, p::number FROM v WHERE id IN (25, 33) ORDER BY id};
my $before = ora_sql($view);

ora_sql('ALTER EXTENSION ivorysql_ora UPDATE');
is( ora_sql(q{SELECT extversion FROM pg_extension WHERE extname = 'ivorysql_ora'}),
	'1.2',
	'upgrade to the default version');
is(ora_sql($view), $before, 'a view keeps its functions');
my $viewdef = q{SELECT pg_get_viewdef('public.v'::regclass)};
my $definition = ora_sql($viewdef);

# The old indexes still work for the functions they were made with.
ora_sql(q{INSERT INTO t VALUES (2000, 2.5)});
is( ora_sql(
		q{SET enable_seqscan = off;
		  SELECT count(*) FROM t WHERE pg_catalog.round(a::float8) = 2::float8}),
	'12',
	'an old index finds old and new rows');
is(ora_sql(q{SELECT count(*) FROM t WHERE round(a) = 3}),
	'11', 'a new query rounds a half away from zero');
is( ora_sql(
		q{SELECT count(*) FROM pg_index WHERE indrelid = 't'::regclass AND indisvalid AND indkey::text <> '-7'}),
	'3',
	'old indexes are valid');
ora_sql('REINDEX TABLE t');

ora_sql('CREATE INDEX t_round_new ON t (round(a)); ANALYZE t');
like(
	ora_sql(
		q{SET enable_seqscan = off;
		  EXPLAIN (COSTS OFF) SELECT * FROM t WHERE round(a) = 3}),
	qr/t_round_new/,
	'a new query uses a new index');

# MONTHS_BETWEEN returns a NUMBER now.  An index and a constraint keep the former
# function, also in a dump.
my $months = q{SELECT pg_typeof(months_between(a, b)), (SELECT count(*) FROM pg_index WHERE indexrelid = 'm_months'::regclass AND indisvalid) FROM m};
is(ora_sql($months), 'number|1', 'MONTHS_BETWEEN returns a NUMBER');

# Everything can be dumped and restored.
$node->safe_psql('postgres', 'CREATE DATABASE restored');
my $dump = $node->basedir . '/dump.sql';
$node->command_ok(
	[
		'pg_dump', '--no-sync', '--file' => $dump,
		'--port' => $node->port, 'postgres'
	],
	'pg_dump');
$node->safe_psql('restored', "\\i $dump", connect_to_oraport => 1);
is($node->safe_psql('restored', $view, connect_to_oraport => 1),
	$before, 'the restored view has the same rows');
is($node->safe_psql('restored', $viewdef, connect_to_oraport => 1),
	$definition, 'the restored view has the same functions');
is($node->safe_psql('restored', $months, connect_to_oraport => 1),
	'number|1', 'the restored index on MONTHS_BETWEEN');
my ($ret, $stdout, $stderr) = $node->psql('restored',
	q{INSERT INTO m VALUES (DATE '2026-01-01', DATE '2026-03-01')},
	connect_to_oraport => 1);
like($stderr, qr/violates check constraint/, 'the restored constraint');

$node->stop;
done_testing();
