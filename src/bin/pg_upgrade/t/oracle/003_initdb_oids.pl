# Copyright (c) 2026-2027, IvorySQL Global Development Team

# In Oracle mode, initdb makes more objects than there are OIDs below 16384.
# Check that these objects don't get the OIDs that the first objects of a user
# have, which pg_upgrade keeps.

use strict;
use warnings FATAL => 'all';

use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More;

my $mode = $ENV{PG_TEST_PG_UPGRADE_MODE} || '--copy';
my $first_extra = 2100000000;

sub next_oid
{
	my ($node) = @_;
	my ($stdout) = run_command([ 'pg_controldata', $node->data_dir ]);
	return $stdout =~ /^Latest checkpoint's NextOID: +(\d+)$/m ? $1 : undef;
}

# The smallest and largest OID of all objects that don't belong to PostgreSQL's
# own range
sub oids
{
	my ($node) = @_;
	my $catalogs = $node->safe_psql(
		'template1', q{
SELECT string_agg(format('SELECT oid FROM %s', c.oid::regclass), ' UNION ALL ')
  FROM pg_class c JOIN pg_attribute a ON a.attrelid = c.oid AND a.attname = 'oid'
  WHERE c.relkind = 'r' AND c.relnamespace = 'pg_catalog'::regnamespace});
	return $node->safe_psql('template1',
		"SELECT count(*) FILTER (WHERE oid >= 16384 AND oid < $first_extra), "
		  . "count(*) FILTER (WHERE oid >= $first_extra) > 0, "
		  . "coalesce(max(oid), 0) < 2147483648 FROM ($catalogs) o");
}

# A cluster in PostgreSQL mode needs no other OIDs.
my $pg = PostgreSQL::Test::Cluster->new('pg');
$pg->init(extra => [ '-m', 'pg' ]);
cmp_ok(next_oid($pg), '<', 16384, 'OID counter in PostgreSQL mode');

my $old = PostgreSQL::Test::Cluster->new('old');
$old->init;
is(next_oid($old), 16384, 'OID counter after initdb');

# A standalone backend goes on from there, too.
sub standalone
{
	my ($sql) = @_;
	my $stdout;
	my $result = IPC::Run::run(
		[ 'postgres', '--single', '-j', '-D', $old->data_dir, 'postgres' ],
		'<', \$sql, '>', \$stdout);
	ok($result, 'standalone backend');
	return $stdout;
}
standalone("CREATE TABLE public.standalone (id pg_catalog.int4);\n\n");
$old->start;
is(oids($old), '0|t|t', 'objects of initdb are in their own range');
is( $old->safe_psql(
		'postgres', q{SELECT min(oid) FROM pg_class WHERE relname = 'standalone'}),
	$old->safe_psql(
		'postgres',
		q{SELECT min(oid) FROM pg_class WHERE oid >= 16384 AND oid < 2100000000}),
	'the first object of a user is the one of the standalone backend');

# The OID of some types is in the data of users, so it's the same in all versions.
# If a new type appears in the second list, give it a fixed OID, too, in
# GetInitdbTypeOid().
is( $old->safe_psql(
		'template1',
		q{SELECT string_agg(oid || ' ' || typname, ', ' ORDER BY oid) FROM pg_type
		    WHERE oid BETWEEN 2100999900 AND 2100999999}),
	'2100999900 object_ref, 2100999901 _object_ref, 2100999902 xmltype, 2100999903 _xmltype, '
	  . '2100999904 ora_name_list_t, 2100999905 _ora_name_list_t, '
	  . '2100999906 odcivarchar2list, 2100999907 _odcivarchar2list, '
	  . '2100999908 odcinumberlist, 2100999909 _odcinumberlist, '
	  . '2100999910 odcidatelist, 2100999911 _odcidatelist, '
	  . '2100999912 odcirawlist, 2100999913 _odcirawlist, '
	  . '2100999914 dbmsoutput_linesarray, 2100999915 _dbmsoutput_linesarray',
	'types with fixed OIDs');
is( $old->safe_psql(
		'template1',
		q{SELECT string_agg(t.typname, ', ' ORDER BY t.oid)
		    FROM pg_type t LEFT JOIN pg_type e ON e.typarray = t.oid
		    WHERE t.typnamespace = 'sys'::regnamespace AND t.oid >= 12000
		      AND t.oid NOT BETWEEN 2100999900 AND 2100999999
		      AND t.typtype <> 'c' AND coalesce(e.typtype, '-') <> 'c'}),
	'',
	'no other types that users can store');
is( $old->safe_psql(
		'template1',
		q{SELECT count(*) FROM (SELECT oid FROM pg_class UNION ALL SELECT oid FROM pg_proc
		    UNION ALL SELECT oid FROM pg_constraint UNION ALL SELECT oid FROM pg_operator
		    UNION ALL SELECT oid FROM pg_rewrite UNION ALL SELECT oid FROM pg_cast) o
		    WHERE oid BETWEEN 2100999900 AND 2100999999}),
	'0',
	'no other objects have these OIDs');

# The function is only for initdb.
my ($ret, $stdout, $stderr) = $old->psql('postgres',
	'SELECT pg_stop_making_initdb_objects()');
like($stderr, qr/cannot set OID counter back anymore/,
	'the counter stays in normal operation');

# The objects of initdb work in databases of both templates.
foreach my $template ('template0', 'template1')
{
	$old->safe_psql('postgres', "CREATE DATABASE from_$template TEMPLATE $template");
	is( $old->safe_psql(
			"from_$template",
			q{SELECT TO_CHAR(DATE '2027-01-02', 'YYYY/MM/DD') || ' ' || NVL(NULL, 'x') FROM dual},
			connect_to_oraport => 1),
		'2027/01/02 x',
		"database from $template");
}

# After two billion OIDs, a user's objects can be where initdb of a later version
# puts its own ones.  Such a version is imitated here with one more object.
$old->stop;
command_ok(
	[ 'pg_resetwal', '-o', $first_extra + 500000, '-D', $old->data_dir ],
	'move the OID counter');
$old->start;
$old->safe_psql('from_template1',
	q{CREATE TYPE colour AS ENUM ('red', 'green');
	  CREATE TABLE t (c colour, n pg_catalog.numeric, s text);
	  INSERT INTO t VALUES ('red', 0.5, 'x')});
my $table = $old->safe_psql('from_template1', q{SELECT 't'::regclass::oid});
cmp_ok($table, '>', $first_extra, 'the table has an OID of that range');
$old->stop;

my $later = PostgreSQL::Test::Cluster->new('later');
$later->init;
command_ok(
	[ 'pg_resetwal', '-o', $first_extra + 500000, '-D', $later->data_dir ],
	'the same for a new cluster');
$later->start;
$later->safe_psql('template1', 'CREATE DOMAIN sys.of_later_version AS pg_catalog.int4');
$later->stop;

my $new = PostgreSQL::Test::Cluster->new('new');
$new->init;

sub pg_upgrade
{
	my ($node) = @_;
	return (
		'pg_upgrade', '--no-sync',
		'--old-datadir' => $old->data_dir,
		'--new-datadir' => $node->data_dir,
		'--old-bindir' => $old->config_data('--bindir'),
		'--new-bindir' => $node->config_data('--bindir'),
		'--socketdir' => $node->host,
		'--old-port' => $old->port,
		'--new-port' => $node->port,
		$mode);
}

# pg_upgrade writes its scripts to the current directory.
chdir $PostgreSQL::Test::Utils::tmp_check;

command_checks_all(
	[ pg_upgrade($later), '--check' ],
	1,
	[qr/objects with OIDs that the new cluster uses/],
	[qr/^$/],
	'--check reports objects with the same OIDs');
my ($list) = glob($later->data_dir
	  . '/pg_upgrade_output.d/*/objects_with_initdb_oids.txt');
like(
	defined $list ? slurp_file($list) : '',
	qr/^In database from_template1: type public\.\S+ \(OID \d+\)$/m,
	'list of the objects');

# The same OIDs are no problem if the new cluster doesn't use them.
command_ok([ pg_upgrade($new) ], 'upgrade with other OIDs of that range');
$new->start;
is( $new->safe_psql('from_template1',
		q{SELECT 't'::regclass::oid, c, n, s FROM t}),
	"$table|red|0.5|x",
	'the table has its OID and its row');
$new->stop;

done_testing();
