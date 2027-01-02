# Copyright (c) 2026-2027, IvorySQL Global Development Team

# Upgrade a cluster of an older version in Oracle mode.  The other tests have the
# same version on both sides, and can't find what goes wrong if the catalogs
# have changed in between.
#
# This needs an installation of the old version and its source: set oldinstall
# and oldsrc to their paths.

use strict;
use warnings FATAL => 'all';

use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More;

my $mode = $ENV{PG_TEST_PG_UPGRADE_MODE} || '--copy';
my $oldinstall = $ENV{oldinstall};
my $oldsrc = $ENV{oldsrc};

plan skip_all => 'oldinstall and oldsrc are not set'
  if !defined($oldinstall) || !defined($oldsrc);

# The objects that the old version's own tests use
my $sqldir = "$oldsrc/src/bin/pg_dump/t/oracle";

my $old = PostgreSQL::Test::Cluster->new('old', install_path => $oldinstall);
$old->init(extra => [ '-m', 'oracle', '-C', 'normal' ]);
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
	my $output = "$stdout\n$stderr";

	# Names of indexes and ROWIDs contain OIDs
	$output =~ s/_\d+_rowid_idx/_N_rowid_idx/g;
	$output =~ s/\bAAA[\w+\/]{10}(?=[\w+\/]{5}\b)/ROWID-/g;
	return $output;
}

sub create_objects
{
	my ($node) = @_;
	$node->safe_psql('postgres', 'CREATE DATABASE src');
	$node->command_ok(
		[
			'psql', '-X', '-q', '-v', 'ON_ERROR_STOP=1', '--host' => $node->host,
			'--port' => $node->oraport, '--dbname' => 'src',
			'--file' => "$sqldir/objects.sql"
		],
		'create objects in the ' . $node->name . ' cluster');
}

# These are the first objects after initdb, so their OIDs are the lowest ones
# that a user's object can have.
create_objects($old);
my $relations_query = q{
SELECT c.oid, c.relname FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
  WHERE n.nspname NOT IN ('pg_catalog', 'information_schema', 'sys', 'pg_toast') ORDER BY c.oid};
my $old_relations = $old->safe_psql('src', $relations_query);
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

command_ok([ @pg_upgrade, '--check' ], '--check');
command_ok([@pg_upgrade], 'pg_upgrade');

$new->start;
is($new->safe_psql('src', $relations_query),
	$old_relations, 'OIDs and names of relations are the same');
my $contents = check_database($new);
$new->command_ok(
	[
		'pg_dumpall', '--no-sync', '--port' => $new->oraport,
		'--file' => $PostgreSQL::Test::Utils::tmp_check . '/new.sql'
	],
	'dump of the new cluster');
$new->stop;

# Versions can show something in different ways, so compare the result with the
# same objects made by the new version.
my $fresh = PostgreSQL::Test::Cluster->new('fresh');
$fresh->init;
$fresh->start;
create_objects($fresh);
is($contents, check_database($fresh),
	'the objects are as if the new version had made them');
$fresh->stop;

done_testing();
