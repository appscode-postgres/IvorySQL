# Copyright (c) 2026, IvorySQL Global Development Team

# Dump, restore and extension scripts must give objects the same owner whatever
# ivorysql.schema_object_owner is.

use strict;
use warnings FATAL => 'all';

use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More;

my $tempdir = PostgreSQL::Test::Utils::tempdir;

my $node = PostgreSQL::Test::Cluster->new('schema_owner');
$node->init;

# An extension that creates objects in the schema of a user
mkdir "$tempdir/extension";
append_to_file(
	"$tempdir/extension/owner_test.control",
	"default_version = '1.0'\nrelocatable = false\nschema = 'scott'\n");
append_to_file("$tempdir/extension/owner_test--1.0.sql",
	"CREATE TABLE ext_table (a int);\n"
	  . "CREATE FUNCTION ext_function() RETURNS int LANGUAGE sql AS 'SELECT 1';\n");
append_to_file("$tempdir/extension/owner_test--1.0--1.1.sql",
	"CREATE TABLE ext_table2 (a int);\n");
my $sep = $windows_os ? ';' : ':';
my $dir = $windows_os ? ($tempdir =~ s/\\/\\\\/gr) : $tempdir;
$node->append_conf('postgresql.conf',
	"extension_control_path = '\$system$sep$dir'\n");
$node->start;

sub ora
{
	my ($dbname, $sql) = @_;
	my ($stdout, $stderr) = run_command(
		[
			'psql', '-X', '-A', '-t', '-q', '-v', 'ON_ERROR_STOP=1',
			'--port' => $node->oraport, '--dbname' => $dbname, '--command' => $sql
		]);
	is($stderr, '', "no error: $sql");
	return $stdout;
}

my $owners = q{
SELECT relname, relowner = (SELECT oid FROM pg_roles WHERE rolname = 'scott')
  FROM pg_class WHERE relnamespace = 'scott'::regnamespace AND relkind IN ('r', 'v')
UNION ALL
SELECT proname, proowner = (SELECT oid FROM pg_roles WHERE rolname = 'scott')
  FROM pg_proc WHERE pronamespace = 'scott'::regnamespace
ORDER BY 1};

$node->safe_psql('postgres', 'CREATE DATABASE src');
ora('src', 'CREATE USER scott');
ora('src', 'CREATE USER helper');
ora('src', 'GRANT scott TO helper');
ora('src', 'CREATE TABLE scott.by_user (a int)');
ora('src', 'CREATE FUNCTION scott.f_user RETURN int IS BEGIN RETURN 1; END;');
ora('src',
	'ALTER DATABASE src SET ivorysql.schema_object_owner = creator');
ora('src', 'CREATE TABLE scott.by_admin (a int)');
ora('src', 'CREATE VIEW scott.v_admin AS SELECT a FROM scott.by_admin');
my $expected = "by_admin|f\nby_user|t\nf_user|t\nv_admin|f";
is(ora('src', $owners), $expected, 'owners in the source database');

$node->command_ok(
	[
		'pg_dump', '--no-sync', '--format=custom',
		'--file' => "$tempdir/src.dump", 'src'
	],
	'dump');

for my $value ('schema_user', 'creator')
{
	for my $port ('pg', 'oracle')
	{
		my $dbname = "${value}_$port";
		my $portnum = $port eq 'pg' ? $node->port : $node->oraport;

		# The role and the database want something else than the archive.
		$node->safe_psql('postgres', "CREATE DATABASE $dbname");
		$node->safe_psql('postgres',
			"ALTER DATABASE $dbname SET ivorysql.schema_object_owner = $value");
		$node->command_ok(
			[
				'pg_restore', '--exit-on-error',
				'--port' => $portnum,
				'--dbname' => $dbname,
				"$tempdir/src.dump"
			],
			"restore, $value, $port port");
		is(ora($dbname, $owners), $expected,
			"owners after restore, $value, $port port");

		# Without owners, everything belongs to the one who restores it, also
		# in a schema that is there already.
		for my $role ('', 'helper')
		{
			$node->safe_psql($dbname,
				'DROP TABLE scott.by_user, scott.by_admin CASCADE; '
				  . 'DROP FUNCTION scott.f_user();'
				  . 'GRANT ALL ON SCHEMA scott TO helper;');
			$node->command_ok(
				[
					'pg_restore', '--exit-on-error', '--no-owner',
					$role ne '' ? ('--role' => $role) : (),
					'--schema' => 'scott',
					'--port' => $portnum,
					'--dbname' => $dbname,
					"$tempdir/src.dump"
				],
				"restore --no-owner, $value, $port port, role '$role'");
			is( ora($dbname, $owners),
				"by_admin|f\nby_user|f\nf_user|f\nv_admin|f",
				"owners after restore --no-owner, $value, $port port, role '$role'"
			);
		}

		# The same for extensions
		$node->command_ok(
			[
				'psql', '-X', '-q', '-v', 'ON_ERROR_STOP=1',
				'--port' => $portnum,
				'--dbname' => $dbname,
				'--command' => 'CREATE EXTENSION owner_test',
				'--command' => "ALTER EXTENSION owner_test UPDATE TO '1.1'"
			],
			"extension, $value, $port port");
		like(
			ora($dbname, $owners),
			qr/ext_function\|f\next_table\|f\next_table2\|f/,
			"owners of the objects of an extension, $value, $port port");
	}
}

$node->stop;
done_testing();
