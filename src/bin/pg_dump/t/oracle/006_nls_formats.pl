# Copyright (c) 2026-2027, IvorySQL Global Development Team

# Oracle datetime values must survive a dump, whatever the NLS formats of the
# databases are.

use strict;
use warnings FATAL => 'all';

use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More;

my $tempdir = PostgreSQL::Test::Utils::tempdir;
my $node = PostgreSQL::Test::Cluster->new('nls_dump');
$node->init;
$node->start;

for my $db (qw(nls_source nls_plain nls_custom nls_directory))
{
	$node->safe_psql('postgres', "CREATE DATABASE $db",
		connect_to_oraport => 1);
	# two with formats that lose something, and two with Oracle's defaults
	my $time = $db =~ /source|custom/ ? 'HH.MI.SSXFF AM' : 'HH24:MI';
	my $zone = $db =~ /source|custom/ ? ' TZR' : '';
	$node->safe_psql(
		$db, qq{
		ALTER DATABASE $db SET nls_date_format = 'DD-MON-RR';
		ALTER DATABASE $db SET nls_timestamp_format = 'DD-MON-RR $time';
		ALTER DATABASE $db SET nls_timestamp_tz_format = 'DD-MON-RR $time$zone';
	}, connect_to_oraport => 1);
}

my $values = q{
	SELECT to_char(d, 'SYYYY-MM-DD HH24:MI:SS'),
	       to_char(ts, 'SYYYY-MM-DD HH24:MI:SS.FF6'),
	       to_char(tz, 'SYYYY-MM-DD HH24:MI:SS.FF6 TZH:TZM')
	  FROM times ORDER BY id;
	SELECT tableoid::regclass, to_char(d, 'HH24:MI:SS') FROM part ORDER BY d;
};
$node->safe_psql(
	'nls_source', q{
	CREATE TABLE times (id int, d date, ts timestamp, tz timestamp with time zone);
	INSERT INTO times VALUES
	  (1, to_date('2024-02-29 23:59:58', 'YYYY-MM-DD HH24:MI:SS'),
	   to_timestamp('2024-02-29 23:59:58.123456', 'YYYY-MM-DD HH24:MI:SS.FF6'),
	   to_timestamp_tz('1924-02-29 23:59:58.5 -03:30', 'YYYY-MM-DD HH24:MI:SS.FF6 TZH:TZM')),
	  (2, to_date('-0044-03-15 12:00:01', 'SYYYY-MM-DD HH24:MI:SS'), NULL, NULL);
	CREATE TABLE part (d date) PARTITION BY RANGE (d) (
	  PARTITION am VALUES LESS THAN (to_date('2024-01-01 12:30', 'YYYY-MM-DD HH24:MI')),
	  PARTITION pm VALUES LESS THAN (to_date('2024-01-02', 'YYYY-MM-DD')));
	INSERT INTO part VALUES (to_date('2024-01-01 12:29:59', 'YYYY-MM-DD HH24:MI:SS')),
	  (to_date('2024-01-01 12:30', 'YYYY-MM-DD HH24:MI'));
}, connect_to_oraport => 1);
my $expected =
  $node->safe_psql('nls_source', $values, connect_to_oraport => 1);
like($expected, qr/-0044-03-15 12:00:01/, 'year BC in the source');
like($expected, qr/part_am\|12:29:59\npart_pm\|12:30:00/,
	'partitions in the source');

my @port = ('-p', $node->oraport);
my $plain = "$tempdir/plain.sql";
my $custom = "$tempdir/custom.dump";
my $directory = "$tempdir/directory";
$node->command_ok([ 'pg_dump', @port, '-f', $plain, '-d', 'nls_source' ],
	'plain dump');
$node->command_ok(
	[ 'pg_dump', @port, '-Fc', '-f', $custom, '-d', 'nls_source' ],
	'custom dump');
$node->command_ok(
	[ 'pg_dump', @port, '-Fd', '-j2', '-f', $directory, '-d', 'nls_source' ],
	'parallel dump');
$node->command_ok(
	[
		'psql', '-X', '-v', 'ON_ERROR_STOP=1',
		@port, '-d', 'nls_plain', '-f', $plain
	],
	'plain dump restores');
$node->command_ok(
	[
		'pg_restore', '--exit-on-error', @port, '-d', 'nls_custom', $custom
	],
	'custom dump restores');
$node->command_ok(
	[
		'pg_restore', '--exit-on-error', '-j2', @port, '-d', 'nls_directory',
		$directory
	],
	'parallel restore');
for my $db (qw(nls_plain nls_custom nls_directory))
{
	is($node->safe_psql($db, $values, connect_to_oraport => 1),
		$expected, "same values in $db");
}

# The formats must come from the archive.  One made by an older pg_dump has its
# values in the formats of the database and doesn't tell which, so pg_restore
# must not set any then.
my $archive = slurp_file($custom);
my $entry = qr/SELECT pg_catalog\.set_config\(s\.name, f\.format, false\).*?;\n/s;
is(() = $archive =~ /$entry/g, 1, 'archive has the formats once');
my ($formats) = $archive =~ /($entry)/;
(my $changed = $formats) =~ s/SYYYY/IYYYY/g;
$archive =~ s/$entry/$changed/;
my $edited = "$tempdir/edited.dump";
open my $fh, '>:raw', $edited or die "could not open $edited: $!";
print $fh $archive;
close $fh;
my ($script, $stderr) = run_command([ 'pg_restore', '-f', '-', $edited ]);
like($script, qr/IYYYY-MM-DD/, 'formats are taken from the archive');
unlike($script, qr/SYYYY-MM-DD/, 'pg_restore sets no formats of its own');

$node->stop;
done_testing();
