# Copyright (c) 2026, IvorySQL Global Development Team

# GRANT CREATE SESSION is a privilege on the database.  It must be in the output
# of pg_dumpall and pg_dump --create, through both ports.

use strict;
use warnings FATAL => 'all';

use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More;

my $tempdir = PostgreSQL::Test::Utils::tempdir;

my $node = PostgreSQL::Test::Cluster->new('system_privileges');
$node->init;
$node->start;

my %ora = (connect_to_oraport => 1);
my $acl = q{SELECT r.rolname, a.privilege_type, a.is_grantable
  FROM pg_database d, aclexplode(d.datacl) a JOIN pg_roles r ON r.oid = a.grantee
  WHERE d.datname = 'src' AND r.rolname LIKE 'scott%' ORDER BY 1, 2};
my $expected = "scott|CONNECT|f\nscott2|CONNECT|t";

$node->safe_psql('postgres', 'CREATE DATABASE src');
$node->safe_psql(
	'src', q{
	CREATE USER scott;
	CREATE USER scott2;
	REVOKE CONNECT ON DATABASE src FROM PUBLIC;
	GRANT CREATE SESSION, CREATE TABLE TO scott;
	GRANT CONNECT TO scott2 WITH ADMIN OPTION;
	GRANT CREATE PUBLIC SYNONYM TO scott;
}, %ora);
is($node->safe_psql('postgres', $acl), $expected, 'privileges of the source');

for my $port ('pg', 'oracle')
{
	my $portnum = $port eq 'pg' ? $node->port : $node->oraport;

	$node->command_ok(
		[
			'pg_dump', '--no-sync', '--create', '--format=custom',
			'--port' => $portnum,
			'--file' => "$tempdir/$port.dump", 'src'
		],
		"pg_dump --create, $port port");
	$node->command_ok(
		[
			'pg_dumpall', '--no-sync',
			'--port' => $portnum,
			'--file' => "$tempdir/$port.sql"
		],
		"pg_dumpall, $port port");

	$node->safe_psql('postgres', 'DROP DATABASE src');
	$node->command_ok(
		[
			'pg_restore', '--create', '--exit-on-error',
			'--port' => $portnum,
			'--dbname' => 'postgres', "$tempdir/$port.dump"
		],
		"pg_restore --create, $port port");
	is($node->safe_psql('postgres', $acl),
		$expected, "privileges after pg_restore --create, $port port");

	my $copy = PostgreSQL::Test::Cluster->new("copy_$port");
	$copy->init;
	$copy->start;
	$copy->run_log(
		[
			'psql', '--no-psqlrc', '--quiet',
			'--port' => $port eq 'pg' ? $copy->port : $copy->oraport,
			'--dbname' => 'postgres',
			'--file' => "$tempdir/$port.sql"
		]);
	is($copy->safe_psql('postgres', $acl),
		$expected, "privileges after pg_dumpall, $port port");
	is( $copy->safe_psql(
			'postgres',
			q{SELECT pg_has_role('scott', 'pg_create_public_synonym', 'MEMBER'), has_database_privilege('public', 'src', 'CONNECT')}
		),
		't|f',
		"role and PUBLIC after pg_dumpall, $port port");
	$copy->stop;
}

$node->stop;
done_testing();
