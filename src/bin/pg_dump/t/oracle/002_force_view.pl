# Copyright (c) 2026, IvorySQL Global Development Team

use strict;
use warnings FATAL => 'all';

use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More;

my $node = PostgreSQL::Test::Cluster->new('force_view');
$node->init;
$node->start;
my $tempdir = PostgreSQL::Test::Utils::tempdir;

$node->safe_psql('postgres', 'CREATE DATABASE force_source');
$node->safe_psql(
	'force_source',
	q{
CREATE SCHEMA force_schema;
CREATE SCHEMA "force schema";
CREATE TABLE public.base_table(a int);
INSERT INTO public.base_table VALUES (7);
CREATE FORCE VIEW public.valid_force AS SELECT a FROM public.base_table;
CREATE VIEW public."ZZ_AFTER_FORCE" AS SELECT a FROM public.base_table;
CREATE FORCE VIEW fv_absent AS SELECT * FROM missing_table;
COMMENT ON VIEW fv_absent IS 'invalid force view';
SET search_path = force_schema;
CREATE FORCE VIEW fv_local AS SELECT a FROM missing_table;
SET search_path = public;
CREATE FORCE VIEW "force schema"."MixedView" ("Alias") AS
  SELECT 'it''s $force_view$; \ path' FROM missing_table;
SET ivorysql.identifier_case_switch = interchange;
CREATE FORCE VIEW "fv_interchange" AS SELECT * FROM missing_table;
SET ivorysql.identifier_case_switch = lowercase;
CREATE FORCE VIEW "FV_LOWER" AS SELECT * FROM missing_table;
SET ivorysql.identifier_case_switch = normal;
CREATE FORCE VIEW public.fv_cycle1 AS SELECT * FROM public.fv_cycle2;
CREATE FORCE VIEW public.fv_cycle2 AS SELECT * FROM public.fv_cycle1;
},
	connect_to_oraport => 1);

# Compare the actual catalog identity, original source, and parsing mode, not
# just whether the dump command succeeds or contains a CREATE statement.
my $catalog_query = q{
SELECT n.nspname, c.relname, f.ident_case, md5(f.source)
FROM pg_catalog.pg_force_view f
JOIN pg_catalog.pg_class c ON c.oid = f.fvoid
JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
ORDER BY n.nspname COLLATE "C", c.relname COLLATE "C";
};
my $expected_catalog = $node->safe_psql('force_source', $catalog_query);
is($node->safe_psql('force_source',
		'SELECT count(*) FROM pg_catalog.pg_force_view'),
	'7', 'source contains seven invalid FORCE VIEWs');

for my $source_port ($node->port, $node->oraport)
{
	for my $format ('plain', 'custom')
	{
		my $dump = "$tempdir/force_${source_port}_${format}";
		$node->command_ok(
			[
				'pg_dump', "--port=$source_port", '--dbname=force_source',
				"--format=$format", "--file=$dump", '--no-sync'
			],
			"$format dump of FORCE VIEWs through port $source_port");

		if ($format eq 'plain')
		{
			unlike(slurp_file($dump),
				qr/CREATE VIEW[^;]*\bAS\s+CREATE\b/s,
				'FORCE VIEW definition is not wrapped in CREATE VIEW AS');
		}

		for my $target_port ($node->port, $node->oraport)
		{
			my $dbname = "restore_${source_port}_${target_port}_${format}";
			$node->safe_psql('postgres', "CREATE DATABASE $dbname");
			my $label = "$format restore from $source_port to $target_port";

			if ($format eq 'plain')
			{
				my $mode = $target_port == $node->oraport ? 'oracle' : 'pg';
				# The script selects Oracle mode, but must leave the session in
				# the mode of its port.  Check before COMMIT, so SET LOCAL alone
				# cannot hide a leaked search_path in a single-transaction
				# restore.
				my $settings_check =
				  "SELECT 1 / ((current_setting('ivorysql.compatible_mode') = '$mode' "
				  . "AND current_setting('ivorysql.identifier_case_switch') = 'normal' "
				  . "AND COALESCE(length(current_setting('search_path')), 0) = 0)::int)";
				$node->command_ok(
					[
						'psql', '-X', "--port=$target_port", "--dbname=$dbname",
						'--set=ON_ERROR_STOP=1', '--single-transaction',
						"--file=$dump", '--command', $settings_check
					],
					$label);
			}
			else
			{
				$node->command_ok(
					[
						'pg_restore', "--port=$target_port", "--dbname=$dbname",
						'--exit-on-error', '--single-transaction', $dump
					],
					$label);
			}

			is($node->safe_psql($dbname, $catalog_query), $expected_catalog,
				"$label preserves invalid views, schemas, source, and identifier case");
			is($node->safe_psql($dbname,
					'SELECT a FROM public.valid_force'),
				'7', "$label preserves a valid FORCE VIEW and its data");
			is($node->safe_psql($dbname,
					'SELECT a FROM public."ZZ_AFTER_FORCE"'),
				'7', "$label preserves an ordinary view with a quoted name");
			is($node->safe_psql($dbname,
					q{SELECT obj_description('public.fv_absent'::regclass, 'pg_class')}),
				'invalid force view', "$label preserves view comments");

			$node->safe_psql($dbname,
				q{SET search_path = force_schema, public;
CREATE TABLE force_schema.missing_table(a int);
INSERT INTO force_schema.missing_table VALUES (42);
ALTER VIEW force_schema.fv_local COMPILE;},
				connect_to_oraport => 1);
			is($node->safe_psql($dbname,
					'SELECT a FROM force_schema.fv_local'),
				'42', "$label restores a definition that can subsequently compile");
		}
	}
}

# Each parallel restore worker must handle its own parser and namespace state.
my $parallel_dump = "$tempdir/force_" . $node->oraport . '_custom';
$node->safe_psql('postgres', 'CREATE DATABASE parallel_restore');
$node->command_ok(
	[
		'pg_restore', '--port=' . $node->port, '--dbname=parallel_restore',
		'--exit-on-error', '--jobs=2', $parallel_dump
	],
	'parallel restore of FORCE VIEWs');
is($node->safe_psql('parallel_restore', $catalog_query), $expected_catalog,
	'parallel restore preserves invalid FORCE VIEW definitions');
$node->command_ok(
	[
		'pg_restore', '--port=' . $node->port, '--dbname=parallel_restore',
		'--exit-on-error', '--clean', '--if-exists', $parallel_dump
	],
	'clean restore replaces existing FORCE VIEWs');
is($node->safe_psql('parallel_restore', $catalog_query), $expected_catalog,
	'clean restore preserves invalid FORCE VIEW definitions');

# A view that became invalid keeps its options, also if its definition was stored
# without them by an earlier version.
$node->safe_psql('postgres', 'CREATE DATABASE options_source');
$node->safe_psql(
	'options_source',
	q{
CREATE SCHEMA "my . AS schema";
CREATE TABLE public.opt_base(a int);
CREATE VIEW public.opt_new WITH (security_barrier, security_invoker)
  AS SELECT a FROM public.opt_base WHERE a < 5 WITH LOCAL CHECK OPTION;
CREATE VIEW "my . AS schema"."my "" view" WITH (security_invoker)
  AS SELECT a FROM public.opt_base WHERE a < 5 WITH CHECK OPTION;
CREATE VIEW public.opt_none AS SELECT a FROM public.opt_base;
CREATE VIEW public.opt_read_only AS SELECT a FROM public.opt_base WITH READ ONLY;
COMMENT ON COLUMN public.opt_none.a IS 'a column';
DROP TABLE public.opt_base;
},
	connect_to_oraport => 1);
my $options_query = q{
SELECT c.relname, c.reloptions FROM pg_catalog.pg_class c
WHERE c.relkind = 'v' AND (c.relname LIKE 'opt%' OR c.relname LIKE 'my%')
ORDER BY c.relname COLLATE "C"};
my $expected_options = $node->safe_psql('options_source', $options_query);
is($expected_options,
	qq(my " view|{security_invoker=true,check_option=cascaded}
opt_new|{security_barrier=true,security_invoker=true,check_option=local}
opt_none|
opt_read_only|{read_only=true}),
	'options of the invalid views');

for my $stored ('with', 'without')
{
	if ($stored eq 'without')
	{
		$node->safe_psql('options_source',
			q{UPDATE pg_catalog.pg_force_view
SET source = regexp_replace(source, ' WITH \([^)]*\)', '')});
		is($node->safe_psql('options_source',
				q{SELECT count(*) FROM pg_catalog.pg_force_view WHERE source LIKE '% WITH (%'}),
			'0', 'definitions have no options');
	}
	for my $source_port ($node->port, $node->oraport)
	{
		my $dump = "$tempdir/options_${stored}_$source_port";
		my $label = "definitions $stored options, port $source_port";
		$node->command_checks_all(
			[
				'pg_dump', "--port=$source_port", '--dbname=options_source',
				'--format=custom', "--file=$dump", '--no-sync'
			],
			0,
			[qr/^$/],
			[qr/columns of the invalid view "public.opt_none" are not dumped/],
			"dump of $label");
		my $dbname = "options_${stored}_$source_port";
		$node->safe_psql('postgres', "CREATE DATABASE $dbname");
		$node->command_ok(
			[
				'pg_restore', "--port=$source_port", "--dbname=$dbname",
				'--exit-on-error', $dump
			],
			"restore of $label");
		$node->safe_psql(
			$dbname, q{CREATE TABLE public.opt_base(a int);
INSERT INTO public.opt_base VALUES (1);
ALTER VIEW "my . AS schema"."my "" view" COMPILE;
ALTER VIEW public.opt_new COMPILE;
ALTER VIEW public.opt_none COMPILE;
ALTER VIEW public.opt_read_only COMPILE;},
			connect_to_oraport => 1);
		is($node->safe_psql($dbname, $options_query), $expected_options,
			"$label: options are kept");
		is($node->safe_psql($dbname,
				'SELECT count(*) FROM pg_catalog.pg_force_view'),
			'0', "$label: the views are valid");
	}
}

# The definitions have no options here, but the views do.
$node->safe_psql('options_source', 'CREATE TABLE public.opt_base(a int)');
$node->safe_psql(
	'options_source', q{ALTER VIEW "my . AS schema"."my "" view" COMPILE;
ALTER VIEW public.opt_new COMPILE;
ALTER VIEW public.opt_none COMPILE;
ALTER VIEW public.opt_read_only COMPILE;},
	connect_to_oraport => 1);
is($node->safe_psql('options_source', $options_query),
	$expected_options, 'compiling keeps the options of the view');

# A view that got another name or schema while it was invalid is dumped with it
$node->safe_psql('postgres', 'CREATE DATABASE renamed_source');
$node->safe_psql(
	'renamed_source',
	q{
CREATE SCHEMA first;
CREATE SCHEMA second;
CREATE TABLE first.base(a int, b int);
CREATE VIEW first.v1 AS SELECT * FROM first.base;
CREATE VIEW first.v2 AS SELECT b FROM first.v1;
CREATE FORCE VIEW first.own /* mine */ ("B") WITH (security_invoker) AS SELECT b FROM first.base2;
SET ivorysql.identifier_case_switch = interchange;
CREATE FORCE VIEW "FIRST"."other" AS SELECT b FROM first.base2;
SET ivorysql.identifier_case_switch = normal;
ALTER TABLE first.base ALTER COLUMN b TYPE varchar2(10);
ALTER VIEW first.v1 RENAME TO "New ""v1";
ALTER VIEW first.v2 SET SCHEMA second;
ALTER VIEW first.own RENAME TO "Own";
ALTER VIEW first."Own" SET SCHEMA second;
ALTER VIEW first."OTHER" RENAME TO other2;
ALTER SCHEMA second RENAME TO "Third";
},
	connect_to_oraport => 1);
my $names_query = q{
SELECT n.nspname, c.relname, f.ident_case FROM pg_catalog.pg_force_view f
JOIN pg_catalog.pg_class c ON c.oid = f.fvoid
JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
ORDER BY n.nspname COLLATE "C", c.relname COLLATE "C"};
my $expected_names = qq(Third|Own|n
Third|v2|u
first|New "v1|u
first|other2|i);
is($node->safe_psql('renamed_source', $names_query),
	$expected_names, 'names of the invalid views');
for my $source_port ($node->port, $node->oraport)
{
	my $dump = "$tempdir/renamed_$source_port";
	my $dbname = "renamed_$source_port";
	$node->command_ok(
		[
			'pg_dump', "--port=$source_port", '--dbname=renamed_source',
			'--format=custom', "--file=$dump", '--no-sync'
		],
		"dump of renamed views, port $source_port");
	$node->safe_psql('postgres', "CREATE DATABASE $dbname");
	$node->command_ok(
		[
			'pg_restore', "--port=$source_port", "--dbname=$dbname",
			'--exit-on-error', $dump
		],
		"restore of renamed views, port $source_port");
	is($node->safe_psql($dbname, $names_query),
		$expected_names, "names after restore, port $source_port");
	$node->safe_psql(
		$dbname, q{CREATE TABLE first.base2(b int);
ALTER VIEW "Third"."Own" COMPILE;
ALTER VIEW first.other2 COMPILE;},
		connect_to_oraport => 1);
	is($node->safe_psql($dbname, $names_query),
		qq(Third|v2|u\nfirst|New "v1|u),
		"compiled under the new names, port $source_port");
}

# Through the PostgreSQL port, an invalid view is a clean error.  The type of a
# column that a view uses can't be changed there.
my ($ret, $stdout, $stderr) =
  $node->psql('renamed_source', 'SELECT * FROM first."New ""v1"');
is($ret, 3, 'an invalid view on the PostgreSQL port');
like($stderr, qr/view "New "v1" is invalid/, 'the error says so');
is($node->safe_psql('renamed_source',
		q{SELECT * FROM first."New ""v1"}, connect_to_oraport => 1),
	'', 'the Oracle port compiles it');
($ret, $stdout, $stderr) = $node->psql('renamed_source',
	'ALTER TABLE first.base ALTER COLUMN b TYPE text');
like($stderr, qr/cannot alter type of a column used by a view or rule/,
	'the type of a used column on the PostgreSQL port');

$node->stop;
done_testing();
