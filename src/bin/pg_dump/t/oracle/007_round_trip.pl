# Copyright (c) 2026, IvorySQL Global Development Team

# Dump and restore a database with all kinds of Oracle-mode objects, through
# the PostgreSQL and the Oracle port, and repeat it with the restored database.

use strict;
use warnings FATAL => 'all';

use File::Basename;
use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More;

my $sqldir = dirname(__FILE__);
my $tempdir = PostgreSQL::Test::Utils::tempdir;

my $node = PostgreSQL::Test::Cluster->new('round_trip');
# linguistic sorts need an encoding
$node->init(extra => [ '--encoding' => 'UTF8', '--locale' => 'C' ]);
$node->start;
my %port = (pg => $node->port, oracle => $node->oraport);

my @pg_dump = ('pg_dump', '--no-sync');

# Keep \restrict from making each script different.
my @pg_dump_plain = (@pg_dump, '--restrict-key=test');

# Show the contents of a database, without its name.
sub check_database
{
	my ($dbname) = @_;
	my ($stdout, $stderr);
	IPC::Run::run(
		[
			'psql', '-X', '-a', '--port' => $port{oracle},
			'--dbname' => $dbname, '--file' => "$sqldir/objects_check.sql"
		],
		'>' => \$stdout,
		'2>' => \$stderr)
	  or die "psql failed: $stderr";
	return "$stdout\n$stderr";
}

$node->safe_psql('postgres', 'CREATE DATABASE src');
$node->command_ok(
	[
		'psql', '-X', '-q', '-v', 'ON_ERROR_STOP=1',
		'--port' => $port{oracle}, '--dbname' => 'src',
		'--file' => "$sqldir/objects.sql"
	],
	'create objects');

for my $from (sort keys %port)
{
	for my $format ('plain', 'custom', 'inserts')
	{
		my @command =
			$format eq 'custom' ? (@pg_dump, '--format=custom')
		  : $format eq 'inserts' ? (@pg_dump_plain, '--inserts')
		  : @pg_dump_plain;

		$node->command_ok(
			[
				@command,
				'--port' => $port{$from},
				'--file' => "$tempdir/$from.$format", 'src'
			],
			"$format dump through the $from port");
	}
}
is( slurp_file("$tempdir/pg.plain"),
	slurp_file("$tempdir/oracle.plain"),
	'the dump does not depend on the port');

# RAW values don't depend on bytea_output in the source database.
$node->safe_psql('postgres',
	"ALTER DATABASE src SET bytea_output = 'escape'");
$node->command_ok(
	[
		@pg_dump_plain, '--inserts', '--port' => $port{oracle},
		'--file' => "$tempdir/escape.inserts", 'src'
	],
	'dump with bytea_output = escape');
$node->safe_psql('postgres', 'ALTER DATABASE src RESET bytea_output');
is( slurp_file("$tempdir/escape.inserts"),
	slurp_file("$tempdir/oracle.inserts"),
	'the dump does not depend on bytea_output');

# The check changes the database, so it must come after the dumps.
my $expected = check_database('src');
like($expected, qr/ann lee/, 'check works');

for my $from (sort keys %port)
{
	for my $to (sort keys %port)
	{
		for my $format ('plain', 'custom', 'inserts')
		{
			my $dump = "$tempdir/$from.$format";
			my $dbname = "${from}_${to}_$format";
			my @restore =
			  $format eq 'custom'
			  ? ('pg_restore', '--exit-on-error')
			  : ('psql', '-X', '-q', '-v', 'ON_ERROR_STOP=1');

			$node->safe_psql('postgres', "CREATE DATABASE $dbname");
			$node->command_ok(
				[
					@restore,
					'--port' => $port{$to},
					'--dbname' => $dbname,
					$format eq 'custom' ? $dump : ('--file' => $dump)
				],
				"$format restore from the $from to the $to port");
			is(check_database($dbname), $expected,
				"$format restore from the $from to the $to port: contents");
		}
	}
}

# Second and third generation.  The first one can differ from these in the
# length of a VARCHAR2 cast and in the name of the sequence of a renamed table.
my $dump = "$tempdir/oracle.custom";
my @generation;
for my $n (2 .. 3)
{
	$node->safe_psql('postgres', "CREATE DATABASE gen$n");
	$node->command_ok(
		[
			'pg_restore', '--exit-on-error',
			'--port' => $port{pg},
			'--dbname' => "gen$n", $dump
		],
		"restore generation $n");
	$dump = "$tempdir/gen$n.custom";
	$node->command_ok(
		[
			@pg_dump, '--format=custom', '--port' => $port{pg},
			'--file' => $dump, "gen$n"
		],
		"dump generation $n");
	$node->command_ok(
		[
			@pg_dump_plain, '--port' => $port{pg},
			'--file' => "$tempdir/gen$n.sql", "gen$n"
		],
		"plain dump of generation $n");
	push @generation, slurp_file("$tempdir/gen$n.sql");
}
is($generation[1], $generation[0], 'dumps of generations 2 and 3 are identical');
is(check_database('gen3'), $expected, 'contents of generation 3');

# Privileges on packages
my $acl_query = q{
SET ROLE ora_reader;
SELECT pkgname, has_package_privilege(oid, 'EXECUTE')
  FROM pg_package WHERE pkgname IN ('aa_types', 'colls', 'pkg') ORDER BY 1};
is($node->safe_psql('oracle_oracle_custom', $acl_query),
	"aa_types|f\ncolls|t\npkg|t", 'privileges on packages are restored');

# The whole cluster
$node->command_ok(
	[
		'pg_dumpall', '--restrict-key=test', '--no-sync',
		'--port' => $port{pg},
		'--file' => "$tempdir/all.pg"
	],
	'pg_dumpall through the pg port');
$node->command_ok(
	[
		'pg_dumpall', '--restrict-key=test', '--no-sync',
		'--port' => $port{oracle},
		'--file' => "$tempdir/all.oracle"
	],
	'pg_dumpall through the oracle port');
is( slurp_file("$tempdir/all.pg"),
	slurp_file("$tempdir/all.oracle"),
	'pg_dumpall does not depend on the port');

# Restore the roles and the schemas that CREATE USER has made in a new cluster.
my $new_node = PostgreSQL::Test::Cluster->new('new_cluster');
$new_node->init;
$new_node->start;
for my $port ($new_node->oraport, $new_node->port)
{
	my ($stdout, $stderr) = run_command(
		[
			'psql', '-X', '-q', '--host' => $new_node->host,
			'--port' => $port, '--dbname' => 'postgres',
			'--file' => "$tempdir/all.oracle"
		]);
	my @errors = grep { /ERROR/ && !/role ".*" already exists/ } split /\n/, $stderr;
	is(join("\n", @errors), '', 'pg_dumpall output can be restored');
	is( $new_node->safe_psql(
			'src',
			"SELECT nspname, nspowner::regrole FROM pg_namespace WHERE nspname ILIKE 'ora_user' ORDER BY 1"
		),
		qq{Ora User|"Ora User"\nora_user|ora_user},
		'schemas of users are restored');
	$new_node->safe_psql('postgres',
		join('', map { "DROP DATABASE $_;\n" }
			  split(/\n/, $new_node->safe_psql('postgres',
				"SELECT quote_ident(datname) FROM pg_database WHERE datname NOT IN ('postgres', 'ivorysql') AND NOT datistemplate")))
	) if $port eq $new_node->oraport;
}
$new_node->stop;

# A cluster in PostgreSQL mode can't take such a dump, and must say so at once.
my $pg_node = PostgreSQL::Test::Cluster->new('pg_mode');
$pg_node->init(extra => [ '-m', 'pg' ]);
$pg_node->start;
$pg_node->command_fails_like(
	[ 'pg_restore', '--dbname' => 'postgres', "$tempdir/oracle.custom" ],
	qr/cannot restore a dump of an Oracle-mode cluster to a cluster in PostgreSQL mode/,
	'pg_restore refuses a cluster in PostgreSQL mode');
$pg_node->command_fails_like(
	[
		'psql', '-X', '-v', 'ON_ERROR_STOP=1',
		'--dbname' => 'postgres',
		'--file' => "$tempdir/oracle.plain"
	],
	qr/ivorysql\.compatible_mode cannot be changed in native PG mode/,
	'the script stops at its first command in PostgreSQL mode');
is( $pg_node->safe_psql(
		'postgres',
		"SELECT count(*) FROM pg_namespace WHERE nspname = 'app'"),
	'0',
	'nothing was restored');

# And its own dumps have nothing of Oracle mode.
$pg_node->command_ok(
	[ @pg_dump, '--file' => "$tempdir/pg_mode.sql", 'postgres' ],
	'dump of a cluster in PostgreSQL mode');
unlike(
	slurp_file("$tempdir/pg_mode.sql"),
	qr/compatible_mode|nls_length_semantics|\\parser/,
	'no Oracle settings in a dump of a cluster in PostgreSQL mode');

$pg_node->stop;
$node->stop;
done_testing();
