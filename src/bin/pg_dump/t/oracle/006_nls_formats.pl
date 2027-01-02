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
	# German settings in two of them
	$node->safe_psql(
		$db, qq{
		ALTER DATABASE $db SET nls_numeric_characters = ',.';
		ALTER DATABASE $db SET nls_language = 'GERMAN';
		ALTER DATABASE $db SET nls_date_language = 'GERMAN';
		ALTER DATABASE $db SET nls_territory = 'GERMANY';
		ALTER DATABASE $db SET nls_sort = 'BINARY_CI';
		ALTER DATABASE $db SET nls_comp = 'LINGUISTIC';
	}, connect_to_oraport => 1)
	  if $db =~ /source|plain/;
}

my $values = q{
	SELECT id, n, g, v FROM numbers ORDER BY id;
	SELECT pg_get_viewdef('numbers_view'::regclass);
	SELECT indexdef FROM pg_indexes WHERE indexname = 'numbers_i';
	SELECT to_char(d, 'SYYYY-MM-DD HH24:MI:SS'),
	       to_char(ts, 'SYYYY-MM-DD HH24:MI:SS.FF6'),
	       to_char(tz, 'SYYYY-MM-DD HH24:MI:SS.FF6 TZH:TZM TZR')
	  FROM times ORDER BY id;
	SELECT to_char(z, 'YYYY-MM-DD HH24:MI TZH:TZM TZR'), to_char(o, 'YYYY-MM-DD HH24:MI TZR')
	  FROM zones;
	SELECT id, tableoid::regclass FROM zone_part ORDER BY id;
	SELECT tableoid::regclass, to_char(d, 'HH24:MI:SS') FROM part ORDER BY d;
};
$node->safe_psql(
	'nls_source', q{
	CREATE TABLE times (id int, d date, ts timestamp, tz timestamp with time zone);
	INSERT INTO times VALUES
	  (1, to_date('2024-02-29 23:59:58', 'YYYY-MM-DD HH24:MI:SS'),
	   to_timestamp('2024-02-29 23:59:58.123456', 'YYYY-MM-DD HH24:MI:SS.FF6'),
	   to_timestamp_tz('1924-02-29 23:59:58.5 -03:30', 'YYYY-MM-DD HH24:MI:SS.FF6 TZH:TZM')),
	  (2, to_date('-0044-03-15 12:00:01', 'SYYYY-MM-DD HH24:MI:SS'), NULL, NULL),
	  (3, NULL, NULL, TIMESTAMP '2026-10-25 02:30:00 Europe/Berlin CEST'),
	  (4, NULL, NULL, TIMESTAMP '2026-10-25 02:30:00 Europe/Berlin CET'),
	  (5, NULL, NULL, TIMESTAMP '-0044-03-15 12:00:00 America/New_York'),
	  (6, NULL, NULL, TIMESTAMP '2026-10-25 02:30:00 +05:45');
	CREATE TABLE zones (id int,
	  z timestamp with time zone DEFAULT TIMESTAMP '2026-10-25 02:30:00 Europe/Berlin CEST',
	  o timestamp with time zone DEFAULT TIMESTAMP '2026-10-25 02:30:00 -03:30',
	  CHECK (z < TIMESTAMP '2026-10-25 02:30:00 Europe/Berlin CET'));
	INSERT INTO zones (id) VALUES (1);
	CREATE TABLE zone_part (id int, z timestamp with time zone) PARTITION BY RANGE (z) (
	  PARTITION summer VALUES LESS THAN (TIMESTAMP '2026-10-25 02:30:00 Europe/Berlin CET'),
	  PARTITION winter VALUES LESS THAN (TIMESTAMP '2027-10-25 00:00:00 UTC'));
	INSERT INTO zone_part VALUES (1, TIMESTAMP '2026-10-25 02:30:00 Europe/Berlin CEST'),
	  (2, TIMESTAMP '2026-10-25 02:30:00 Europe/Berlin CET');
	CREATE TABLE part (d date) PARTITION BY RANGE (d) (
	  PARTITION am VALUES LESS THAN (to_date('2024-01-01 12:30', 'YYYY-MM-DD HH24:MI')),
	  PARTITION pm VALUES LESS THAN (to_date('2024-01-02', 'YYYY-MM-DD')));
	CREATE TABLE numbers (id int, n number DEFAULT '2,5', v varchar2(20) DEFAULT 1.5,
	  g varchar2(20) GENERATED ALWAYS AS (to_char(n) || v) STORED,
	  CHECK (n > '0,5' AND n || '' <> '7.5'));
	CREATE INDEX numbers_i ON numbers (to_char(n), (n || v));
	INSERT INTO numbers VALUES (2, '1,5', 3.5);
	INSERT INTO numbers (id) VALUES (11);
	CREATE VIEW numbers_view AS SELECT to_char(n) AS c FROM numbers WHERE n < '9,5' AND v = '1,5';
	INSERT INTO part VALUES (to_date('2024-01-01 12:29:59', 'YYYY-MM-DD HH24:MI:SS')),
	  (to_date('2024-01-01 12:30', 'YYYY-MM-DD HH24:MI'));
}, connect_to_oraport => 1);
my $expected =
  $node->safe_psql('nls_source', $values, connect_to_oraport => 1);
like($expected, qr/^2\|1\.5\|1\.53,5\|3,5\n11\|2\.5\|2\.51,5\|1,5$/m,
	'numbers in the source');
like($expected, qr/-0044-03-15 12:00:01/, 'year BC in the source');
like($expected, qr/02:30:00.000000 \+02:00 EUROPE\/BERLIN\n.*02:30:00.000000 \+01:00 EUROPE\/BERLIN/,
	'summer and winter in the source');
like($expected, qr/^2026-10-25 02:30 \+02:00 EUROPE\/BERLIN\|2026-10-25 02:30 -03:30$/m,
	'defaults with a time zone in the source');
like($expected, qr/part_am\|12:29:59\npart_pm\|12:30:00/,
	'partitions in the source');

# Another calendar in two of them, only while they are dumped and restored, as
# the strings above are not in it
$node->safe_psql(
	$_,
	"ALTER DATABASE $_ SET nls_calendar = 'English Hijrah'",
	connect_to_oraport => 1)
  foreach qw(nls_source nls_plain);
is( $node->safe_psql(
		'nls_source',
		"SELECT to_char(d, 'YYYY') FROM times WHERE id = 1",
		connect_to_oraport => 1),
	'1445',
	'calendar of the source');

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
$node->safe_psql(
	'nls_plain',
	'ALTER DATABASE nls_plain RESET nls_calendar',
	connect_to_oraport => 1);
for my $db (qw(nls_plain nls_custom nls_directory))
{
	is($node->safe_psql($db, $values, connect_to_oraport => 1),
		$expected, "same values in $db");
	is( $node->safe_psql(
			$db,
			"SELECT c FROM numbers_view",
			connect_to_oraport => 1),
		$db =~ /plain/ ? '2,5' : '2.5',
		"settings of the session in $db");
	$node->psql(
		$db, "INSERT INTO numbers (id, n) VALUES (1, 7.5)",
		on_error_stop => 0,
		stderr => \my $err,
		connect_to_oraport => 1);
	like($err, qr/violates check constraint/, "constraint in $db");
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
