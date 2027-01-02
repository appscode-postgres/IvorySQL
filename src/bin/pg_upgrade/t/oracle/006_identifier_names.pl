# Copyright (c) 2026-2027, IvorySQL Global Development Team

# In Oracle mode, names without double quotes used to keep the case of letters
# outside ASCII.  Check that pg_upgrade lists those that now need double quotes.
#
# To test this with an old installation, set oldinstall to its path.  Without it,
# the programs that read the control file are made to show an old version.

use strict;
use warnings FATAL => 'all';

use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More;

plan skip_all => 'needs symbolic links' if $windows_os;

my $mode = $ENV{PG_TEST_PG_UPGRADE_MODE} || '--copy';
my $oldinstall = $ENV{oldinstall};
my @extra =
  (extra => [ '-m', 'oracle', '-C', 'interchange', '--encoding', 'UTF8', '--locale', 'C' ]);

$ENV{PGCLIENTENCODING} = 'UTF8';
my $old =
  PostgreSQL::Test::Cluster->new('old', install_path => $oldinstall);
$old->init(@extra);
$old->start;
my $new = PostgreSQL::Test::Cluster->new('new');
$new->init(@extra);

my $bindir = $old->config_data('--bindir');
if (!defined($oldinstall))
{
	my $real = $bindir;
	$bindir = $old->basedir . '/bin';
	mkdir $bindir or die "could not create $bindir: $!";
	foreach my $program (glob("$real/*"))
	{
		my $name = $program =~ s{.*/}{}r;
		if ($name eq 'pg_controldata' || $name eq 'pg_resetwal')
		{
			append_to_file("$bindir/$name",
				"#!/bin/sh\n'$program' \"\$\@\" | sed 's/^\\(Catalog version number: *\\).*/\\1202701086/'\n"
			);
			chmod 0755, "$bindir/$name";
		}
		else
		{
			symlink($program, "$bindir/$name")
			  or die "could not link $name: $!";
		}
	}
}

# The names as an old server stored them, through the PostgreSQL port, where
# nothing has changed.
$old->safe_psql('postgres', $_)
  foreach ('CREATE ROLE jÜrgen LOGIN', 'CREATE DATABASE "grÖßen" OWNER jÜrgen', 'CREATE DATABASE größen',
	q{CREATE DATABASE latin1 ENCODING 'LATIN1' LOCALE 'C' TEMPLATE template0});
$old->safe_psql(
	'postgres', q{
CREATE SCHEMA "Ünused";
CREATE TABLE grÖße (a int, lÄnge int, "länge" int, "LÄnge" int, breite int, hÖhe int);
CREATE TABLE "größe" (a int, "länge" int, "Ähnlich" int);
CREATE FUNCTION zÄhle(int) RETURNS int LANGUAGE sql AS 'SELECT 1';
CREATE FUNCTION zÄhle(text) RETURNS int LANGUAGE sql AS 'SELECT 1';
CREATE TYPE "xı" AS ENUM ('a');
});
$old->safe_psql('latin1', 'CREATE TABLE grÖße ("länge" int)');
$old->stop;

my @pg_upgrade = (
	'pg_upgrade', '--no-sync',
	'--old-datadir' => $old->data_dir,
	'--new-datadir' => $new->data_dir,
	'--old-bindir' => $bindir,
	'--new-bindir' => $new->config_data('--bindir'),
	'--socketdir' => $new->host,
	'--old-port' => $old->port,
	'--new-port' => $new->port,
	$mode);

# pg_upgrade writes its scripts to the current directory.
chdir $PostgreSQL::Test::Utils::tmp_check;

command_checks_all(
	[ @pg_upgrade, '--check' ],
	0,
	[qr/names with letters outside ASCII +warning.*finds such a name only in double quotes.*Clusters are compatible/s],
	[qr/^$/],
	'--check warns');
my $list = slurp_file('identifier_names.txt');
like($list, qr/^In database: postgres
  column public\.grÖße\.hÖhe
  column public\.grÖße\.lÄnge \(now the same name as länge\)
  column public\.größe\.Ähnlich
  function public\.zÄhle
  relation public\.grÖße \(now the same name as größe\)
  schema Ünused
  type public\.xı
(?=In|\z)/m, 'names in a database');
like($list, qr/^In database: template1\n  database grÖßen \(now the same name as größen\)\n  role jÜrgen\n(?=In|\z)/m,
	'names of databases and roles');
like($list, qr/^In database: latin1
  column public\.gr\xC3?\x96\xC3?\xDF?\x9F?e\.l.*nge
  relation public\.gr.*e
(?=In|\z)/m, 'another encoding');
is(scalar(() = $list =~ /^In database/mg), 3, 'other databases are not listed');

# A current cluster has no such names.
my @current = @pg_upgrade;
$current[7] = $new->config_data('--bindir');
SKIP:
{
	skip 'the old installation is another one', 1 if defined($oldinstall);
	command_checks_all(
		[ @current, '--check' ],
		0,
		[qr/^(?!.*outside ASCII)/s],
		[qr/^$/],
		'no warning for a current cluster');
}

# Nothing is renamed.
command_ok([@pg_upgrade], 'pg_upgrade');
$new->start;
is( $new->safe_psql('grÖßen', 'SELECT session_user, current_database() FROM dual',
		connect_to_oraport => 1, extra_params => [ '--username' => 'jÜrgen' ]),
	'jÜrgen|grÖßen', 'login with the old names');
is($new->safe_psql('postgres', 'SELECT "lÄnge", länge FROM "grÖße"', connect_to_oraport => 1),
	'', 'the old names of a table');
$new->stop;

done_testing();
