# Copyright (c) 2026, IvorySQL Global Development Team

# Upgrade an Oracle-mode cluster that has all kinds of Oracle-mode objects.

use strict;
use warnings FATAL => 'all';

use File::Basename;
use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More;

my $sqldir = dirname(__FILE__) . '/../../../pg_dump/t/oracle';
my $tempdir = PostgreSQL::Test::Utils::tempdir;
my $mode = $ENV{PG_TEST_PG_UPGRADE_MODE} || '--copy';

my $old = PostgreSQL::Test::Cluster->new('old');
$old->init;
$old->start;
my $new = PostgreSQL::Test::Cluster->new('new');
$new->init;

sub check_database
{
	my ($node) = @_;
	my ($stdout, $stderr) = run_command(
		[
			'psql', '-X', '-a', '--host' => $node->host,
			'--port' => $node->oraport, '--dbname' => 'src',
			'--file' => "$sqldir/objects_check.sql"
		]);
	return "$stdout\n$stderr";
}

sub dump_cluster
{
	my ($node) = @_;
	my $file = "$tempdir/" . $node->name . '.sql';

	$node->command_ok(
		[
			'pg_dumpall', '--restrict-key=test', '--no-sync',
			'--port' => $node->oraport, '--file' => $file
		],
		'dump of the ' . $node->name . ' cluster');
	my $dump = slurp_file($file);

	# A VARCHAR2 cast without a length is read back with the maximum length.
	$dump =~ s/varchar2\(4000\)/varchar2/g;
	return $dump;
}

$old->safe_psql('postgres', 'CREATE DATABASE src');
$old->command_ok(
	[
		'psql', '-X', '-q', '-v', 'ON_ERROR_STOP=1',
		'--port' => $old->oraport, '--dbname' => 'src',
		'--file' => "$sqldir/objects.sql"
	],
	'create objects');

# The OID of the type behind REF is not fixed, so --check has to find those.
$old->safe_psql('postgres', 'CREATE DATABASE refs');
$old->safe_psql(
	'refs', q{
CREATE TYPE ref_person AS OBJECT (id int);
CREATE TABLE has_ref (r REF ref_person);
}, connect_to_oraport => 1);

# An extension that was created again can't be restored with pg_restore.
$old->safe_psql('postgres', 'CREATE DATABASE new_extension');
$old->safe_psql(
	'new_extension', q{
DROP EXTENSION ivorysql_ora CASCADE;
CREATE EXTENSION ivorysql_ora;
}, connect_to_oraport => 1);

my $old_dump = dump_cluster($old);
my $expected_relations_query = q{
SELECT oid, relname, relkind, relhasrowid, relpersistence
  FROM pg_class WHERE oid >= 16384 ORDER BY oid};
my $old_relations = $old->safe_psql('src', $expected_relations_query);
$old->stop;

my @pg_upgrade = (
	'pg_upgrade', '--no-sync',
	'--old-datadir' => $old->data_dir,
	'--new-datadir' => $new->data_dir,
	'--old-bindir' => $old->config_data('--bindir'),
	'--new-bindir' => $new->config_data('--bindir'),
	'--socketdir' => $new->host,
	'--old-port' => $old->port,
	'--new-port' => $new->port,
	$mode);

# pg_upgrade writes its scripts to the current directory.
chdir $PostgreSQL::Test::Utils::tmp_check;

command_checks_all(
	[ @pg_upgrade, '--check' ],
	1,
	[qr/databases where the extension "ivorysql_ora" was\s+dropped and created again/],
	[qr/^$/],
	'--check reports an extension that was created again');

$old->start;
$old->safe_psql('postgres', 'DROP DATABASE new_extension');
$old->stop;

command_checks_all(
	[ @pg_upgrade, '--check' ],
	1,
	[qr/Your installation contains system-defined composite types in user tables/],
	[qr/^$/],
	'--check reports REF columns');

$old->start;
$old->safe_psql('postgres', 'DROP DATABASE refs');
$old_dump = dump_cluster($old);

# A trigger for LOGON, whose code must not run during the upgrade.
$old->safe_psql('postgres', 'CREATE DATABASE logon');
$old->safe_psql(
	'logon', q{
CREATE TABLE logons (who varchar2(64));
CREATE TRIGGER note_logon AFTER LOGON ON DATABASE
BEGIN INSERT INTO public.logons VALUES (ora_login_user); END;
/
}, connect_to_oraport => 1);
$old->stop;

command_ok([ @pg_upgrade, '--check' ], '--check');
command_ok([@pg_upgrade], 'pg_upgrade');

$new->start;
is($new->safe_psql('logon', 'SELECT count(*) FROM logons'),
	'1', 'a trigger for LOGON only fires after the upgrade');
$new->safe_psql('postgres', 'DROP DATABASE logon');
is(dump_cluster($new), $old_dump, 'definitions and data are the same');
is($new->safe_psql('src', $expected_relations_query),
	$old_relations, 'OIDs and names of relations are the same');
is( $new->safe_psql(
		'src',
		'SELECT id, v FROM app.rid_join ORDER BY id',
		connect_to_oraport => 1),
	"1|a\n2|new\n3|c",
	'ROWIDs from the old cluster find the rows, also an updated one');
is( $new->safe_psql(
		'src',
		'SELECT count(*) FROM app.rd_def d JOIN app.rd_saved s ON d.rowid = s.r AND d.id = s.id',
		connect_to_oraport => 1),
	'5',
	'ROWIDs of numbered rows from the old cluster');
my $contents = check_database($new);
$new->stop;

SKIP:
{
	skip 'the old cluster is gone', 1 if $mode ne '--copy';

	$old->start;
	is($contents, check_database($old), 'contents are the same');
	$old->stop;
}

done_testing();
