# Copyright (c) 2026-2027, IvorySQL Global Development Team

# The file ora_nls.conf of the data directory can define languages and
# territories.  Databases and roles can have settings with their names, which the
# new cluster only accepts with the file.

use strict;
use warnings FATAL => 'all';

use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More;

my $mode = $ENV{PG_TEST_PG_UPGRADE_MODE} || '--copy';

my $definitions = "[languages]\nELVISH | elv | BINARY | AMERICA | ENGLISH\n"
  . "[territories]\nATLANTIS | GERMANY\n"
  . "[names]\nELVISH | short_days | Eli, Eth, Ema, Ead, Eve, Ela, Eor\n";

my $old = PostgreSQL::Test::Cluster->new('old');
$old->init;
my $new = PostgreSQL::Test::Cluster->new('new');
$new->init;
my $sample = slurp_file($new->data_dir . '/ora_nls.conf');

sub write_file
{
	my ($node, $content) = @_;
	my $path = $node->data_dir . '/ora_nls.conf';
	unlink $path;
	append_to_file($path, $content);
}

my $settings_query = q{
SELECT coalesce(datname, '-') || ' ' || coalesce(rolname, '-') || ' ' || array_to_string(setconfig, ',')
  FROM pg_db_role_setting s LEFT JOIN pg_database d ON d.oid = s.setdatabase
  LEFT JOIN pg_roles r ON r.oid = s.setrole ORDER BY 1};
my $day_query = q{SELECT to_char(DATE '2024-03-20', 'DY') || to_char(1234.5, '9G999D9') FROM dual};

sub pg_dumpall
{
	my ($node, @options) = @_;
	my $file = $PostgreSQL::Test::Utils::tmp_check . '/all.sql';
	my ($stdout, $stderr) = run_command(
		[
			'pg_dumpall', '--no-sync', @options,
			'--host' => $node->host, '--port' => $node->port,
			'--file' => $file
		]);
	return $stderr;
}

# Without definitions in the file, there is no warning.
$old->start;
is(pg_dumpall($old, '--globals-only'), '', 'pg_dumpall without definitions');
$old->stop;

write_file($old, $definitions);
$old->start;
$old->safe_psql(
	'postgres', q{
CREATE DATABASE nls;
CREATE ROLE regress_elf;
ALTER DATABASE nls SET nls_territory = 'ATLANTIS';
ALTER DATABASE nls SET nls_date_language = 'ELVISH';
ALTER DATABASE nls SET nls_calendar = 'Persian';
ALTER ROLE regress_elf SET nls_language = 'ELVISH';
ALTER ROLE regress_elf IN DATABASE nls SET nls_sort = 'GERMAN_CI';
});
# NLS_NUMERIC_CHARACTERS comes from the territory only in ALTER SESSION
my $alter = "ALTER SESSION SET NLS_TERRITORY = 'ATLANTIS';\n";
my $settings = $old->safe_psql('postgres', $settings_query);
my $day = $old->safe_psql('nls', $alter . $day_query, connect_to_oraport => 1);
is($day, 'EAD 1.234,5', 'values of the file');
like(
	pg_dumpall($old),
	qr/languages or territories from the file "ora_nls.conf", which is not in the dump/,
	'pg_dumpall warns about the file');
is(pg_dumpall($old, '--data-only'), '', 'no warning if the settings are not in the dump');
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

# Both clusters have definitions, and they aren't the same.
write_file($new, "[territories]\nLEMURIA | GERMANY\n");
command_checks_all(
	[ @pg_upgrade, '--check' ],
	1,
	[qr/different definitions in the file\s+"ora_nls.conf"/],
	[qr/^$/],
	'--check reports different definitions');
is( slurp_file($new->data_dir . '/ora_nls.conf'),
	"[territories]\nLEMURIA | GERMANY\n",
	'and leaves the file as it is');

# The same definitions, but other comments and blanks
my $same = "# mine\n\n$definitions";
$same =~ s/ATLANTIS/  ATLANTIS/;
write_file($new, $same);
command_ok([ @pg_upgrade, '--check' ], '--check with the same definitions');

# --check changes nothing, and pg_upgrade itself copies the file.
write_file($new, $sample);
command_ok([ @pg_upgrade, '--check' ], '--check with the file of initdb');
is(slurp_file($new->data_dir . '/ora_nls.conf'),
	$sample, '--check does not copy the file');
command_ok([@pg_upgrade], 'pg_upgrade');
is(slurp_file($new->data_dir . '/ora_nls.conf'),
	$definitions, 'pg_upgrade copies the file');

$new->start;
is($new->safe_psql('postgres', $settings_query),
	$settings, 'settings of databases and roles');
is($new->safe_psql('nls', $alter . $day_query, connect_to_oraport => 1),
	$day, 'values of the file in the new cluster');
$new->stop;

done_testing();
