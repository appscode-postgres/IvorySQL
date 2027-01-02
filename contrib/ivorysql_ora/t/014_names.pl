# Copyright (c) 2026-2027, IvorySQL Global Development Team

# In Oracle mode, names without double quotes are the same in upper and lower
# case, also with letters outside ASCII.  Check this in databases with other
# encodings than UTF8, in the names of databases and roles that a client sends,
# and with pg_dump.

use strict;
use warnings FATAL => 'all';

use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More;

$ENV{PGCLIENTENCODING} = 'UTF8';
my $node = PostgreSQL::Test::Cluster->new('names');
$node->init(
	extra => [
		'-m', 'oracle', '-C', 'interchange', '--encoding', 'UTF8',
		'--locale', 'C'
	]);
$node->start;

sub ora_sql
{
	my ($sql, $db) = @_;
	return $node->safe_psql($db // 'postgres', $sql, connect_to_oraport => 1);
}

sub ora_error
{
	my ($sql, $db) = @_;
	my ($rc, $out, $err) =
	  $node->psql($db // 'postgres', $sql, connect_to_oraport => 1);
	return $err;
}

# For each encoding, names in two forms, and the name as it is stored.  The last
# letter of ÿ and µ is only the same as its upper case if the encoding has this.
my @names = (
	[ 'UTF8', 'ÿ_µ_ŁÓDŹ_ДОМ', 'Ÿ_Μ_łódź_дом', 'ÿ_μ_łódź_дом' ],
	[ 'LATIN1', 'GRÖßE_ÿ_µ', 'größe_ÿ_µ', 'größe_ÿ_µ' ],
	[ 'LATIN9', 'GRÖßE_ÿ_Œ', 'größe_Ÿ_œ', 'größe_ÿ_œ' ],
	[ 'LATIN2', 'ŁÓDŹ', 'łódź', 'łódź' ],
	[ 'LATIN5', 'IŞIK_İ', 'ışık_İ', 'işik_İ' ],
	[ 'WIN1251', 'ЁЛКА', 'Ёлка', 'ёлка' ],
	[ 'KOI8R', 'ЁЛКА', 'Ёлка', 'ёлка' ],
	[ 'WIN1253', 'ΟΔΌΣ', 'οδός', 'οδόσ' ],
	[ 'EUC_JP', '名前_ДОМ_ΣΑ', '名前_дом_σα', '名前_дом_σα' ],
	[ 'EUC_CN', '名字_ДОМ', '名字_дом', '名字_дом' ],
	[ 'EUC_KR', '이름_ДОМ', '이름_дом', '이름_дом' ]);

foreach my $case (@names)
{
	my ($encoding, $upper, $mixed, $stored) = @$case;
	my $db = lc $encoding;
	$node->safe_psql('postgres',
		"CREATE DATABASE $db ENCODING '$encoding' LOCALE 'C' TEMPLATE template0");
	# a part of these names has other letters than the two forms above
	ora_sql("CREATE TABLE $upper ($mixed NUMBER)", $db);
	is( ora_sql("INSERT INTO $mixed ($upper) VALUES (1) RETURNING $mixed", $db),
		'1', "$encoding: both forms");
	is( $node->safe_psql(
			$db, "SELECT relname || ' ' || attname FROM pg_attribute a JOIN pg_class c ON c.oid = attrelid WHERE relnamespace = 'public'::regnamespace AND relkind = 'r' AND attnum > 0"),
		"$stored $stored",
		"$encoding: stored name");
}

# The encoding of a database in SQL_ASCII isn't known.
$node->safe_psql('postgres',
	"CREATE DATABASE sql_ascii ENCODING 'SQL_ASCII' LOCALE 'C' TEMPLATE template0");
ora_sql('CREATE TABLE GRÖßE (a NUMBER)', 'sql_ascii');
is(ora_sql('SELECT count(*) FROM grÖße', 'sql_ascii'), '0', 'SQL_ASCII: ASCII letters');
like(ora_error('SELECT count(*) FROM größe', 'sql_ascii'),
	qr/does not exist/, 'SQL_ASCII: other letters');

# A transaction that has failed can't look for a conversion anymore.
like(ora_error("SELECT 1 / 0 FROM dual;\nROLLBACK TO Ä;\nROLLBACK;\n", 'latin9'),
	qr/division by zero/, 'scanner in a failed transaction');

# These databases can't read names of roles in UTF-8.
$node->safe_psql('postgres', "DROP DATABASE $_")
  foreach ('sql_ascii', map { lc $_->[0] } @names);

# Names of databases and roles at the login
ora_sql('CREATE ROLE Jürgen LOGIN');
ora_sql('CREATE DATABASE Übung OWNER JÜRGEN');
foreach my $names ([ 'übung', 'jürgen' ], [ 'ÜBUNG', 'JÜRGEN' ])
{
	my ($db, $user) = @$names;
	is( $node->safe_psql(
			$db, 'SELECT user = upper(user) AS u, current_database() FROM dual',
			connect_to_oraport => 1,
			extra_params => [ '--username' => $user ]),
		't|übung',
		"login as $user");
}

# The name of a role is stored in the encoding of the database where it was made,
# and the one of the login is in UTF-8.  It either finds the role or none, and never
# another one.
my $roles = q{SELECT oid::bigint FROM pg_roles WHERE rolname = };
my %role = (jurgen => $node->safe_psql('übung', "$roles 'jürgen'"));
$node->safe_psql('postgres',
	"CREATE DATABASE login_$_ ENCODING '$_' LOCALE 'C' TEMPLATE template0")
  foreach ('LATIN1', 'SQL_ASCII');
ora_sql('CREATE ROLE BJÖRN LOGIN', 'login_latin1');
$role{bjorn} = $node->safe_psql('login_latin1', "$roles 'björn'");
ora_sql('CREATE ROLE GÜNTER LOGIN', 'login_sql_ascii');
$role{old_gunter} = $node->safe_psql('login_sql_ascii', "$roles 'gÜnter'");

sub check_login
{
	my ($db, $user, $expected, $name) = @_;
	my ($rc, $out, $err) = $node->psql(
		$db, "$roles session_user",
		connect_to_oraport => 1,
		extra_params => [ '--username' => $user ]);
	$out = 'none' if $rc == 2 && $err =~ /role "[^"]*" does not exist/;
	is($out, $expected, "$db: login as $name");
}

# A name in upper and lower case is taken as it is, whatever its letters are.
ora_sql('CREATE ROLE ascii LOGIN');
$role{ascii} = $node->safe_psql('postgres', "$roles 'ascii'");
check_login('übung', $_, $role{ascii}, $_) foreach ('ascii', 'ASCII');
check_login('übung', $_, 'none', $_) foreach ('Ascii', 'Jürgen');

foreach my $db ('login_latin1', 'login_sql_ascii', 'übung')
{
	check_login($db, $_, $role{jurgen}, $_) foreach ('jürgen', 'JÜRGEN');
	check_login($db, $_, 'none', $_) foreach ('björn', 'BJÖRN', 'günter', 'GÜNTER');
	check_login($db, "bj\xF6rn", $role{bjorn}, 'björn in LATIN1');
	check_login($db, "BJ\xF6RN", $role{bjorn}, 'BJöRN in LATIN1');
	check_login($db, "BJ\xD6RN", 'none', 'BJÖRN in LATIN1');
	check_login($db, 'gÜnter', $role{old_gunter}, 'gÜnter');
}
ora_sql('CREATE ROLE GÜNTER LOGIN', 'übung');
$role{new_gunter} = $node->safe_psql('übung', "$roles 'günter'");
foreach my $db ('login_latin1', 'login_sql_ascii', 'übung')
{
	check_login($db, 'GÜNTER', $role{new_gunter}, 'GÜNTER with both roles');
	check_login($db, 'gÜnter', $role{old_gunter}, 'gÜnter with both roles');
}
is(scalar(keys %{ { reverse %role } }), 5, 'different roles');
$node->safe_psql('login_latin1', 'DROP ROLE "björn"');
$node->safe_psql('übung', 'DROP ROLE "günter", "gÜnter", ascii');
$node->safe_psql('postgres', "DROP DATABASE login_$_") foreach ('latin1', 'sql_ascii');

# The same role in all statements, in the grants and in psql's \connect
ora_sql(q{
CREATE USER Müller IDENTIFIED BY "Pass Ä";
ALTER USER MÜLLER WITH NOSUPERUSER;
GRANT JÜRGEN TO müller;
CREATE TABLE Für_Müller (a NUMBER);
GRANT SELECT ON für_müller TO MÜLLER;
}, 'übung');
is( ora_sql(
		q{SET ROLE MÜLLER;
SELECT current_user FROM dual;
SELECT count(*) FROM für_müller;
SET ROLE Jürgen;
SELECT current_user FROM dual;
RESET ROLE;
\connect ÜBUNG MÜLLER
SELECT session_user, current_database() FROM dual;
\connect "übung" "müller"
SELECT session_user, current_database() FROM dual;}, 'übung'),
	"müller\n0\njürgen\nmüller|übung\nmüller|übung",
	'SET ROLE and \connect');
is( $node->safe_psql('postgres', q{SELECT rolname FROM pg_roles WHERE rolname ~ 'rgen|ller' ORDER BY rolname}),
	"jürgen\nmüller",
	'stored names of roles');

# Names that were made before the letters outside ASCII were converted stay as
# they are, and need double quotes.
$node->safe_psql('postgres', $_)
  foreach ('CREATE ROLE "jÜrgen" LOGIN', 'CREATE DATABASE "altÄ" OWNER "jÜrgen"');
is( $node->safe_psql(
		'altÄ', 'SELECT session_user, current_database() FROM dual',
		connect_to_oraport => 1,
		extra_params => [ '--username' => 'jÜrgen' ]),
	'jÜrgen|altÄ',
	'login with old names');
is(ora_sql('SET ROLE "jÜrgen"; SELECT current_user FROM dual'),
	'jÜrgen', 'an old name in double quotes');
foreach my $port ($node->port, $node->oraport)
{
	my $dump = $node->basedir . "/dumpall_$port.sql";
	$node->command_ok(
		[ 'pg_dumpall', '--no-sync', '--port' => $port, '--file' => $dump ],
		'pg_dumpall');
	my $text = slurp_file($dump);
	like($text, qr/^CREATE ROLE "$_";$/m, "pg_dumpall: role $_")
	  foreach ('jürgen', 'jÜrgen', 'müller');
	like($text, qr/^CREATE DATABASE "$_" /m, "pg_dumpall: database $_")
	  foreach ('altÄ', 'übung');

	my $copy = PostgreSQL::Test::Cluster->new("copy_$port");
	$copy->init(
		extra => [
			'-m', 'oracle', '-C', 'interchange', '--encoding', 'UTF8',
			'--locale', 'C'
		]);
	$copy->start;
	$copy->command_checks_all(
		[
			'psql', '--no-psqlrc', '--quiet', '--file' => $dump,
			'--port' => $port == $node->port ? $copy->port : $copy->oraport,
			'postgres'
		],
		0, [qr/^/],
		[qr/^(?!.*ERROR(?!:  role "\w+" already exists))/s],
		'restore of pg_dumpall');
	is( $copy->safe_psql('postgres', $_), $node->safe_psql('postgres', $_),
		'the same names')
	  foreach (
		'SELECT rolname FROM pg_roles ORDER BY rolname',
		'SELECT datname, datdba::regrole FROM pg_database ORDER BY datname');
	$copy->stop;
}
ora_sql(q{
REVOKE ALL ON für_müller FROM müller;
DROP USER MÜLLER;
}, 'übung');

# psql and pg_dump find the names, and a dump can be restored through both ports.
ora_sql(q{
CREATE SCHEMA ÄRGER;
CREATE TABLE Ärger.GRÖßE (Länge NUMBER, "Mixed Ä" NUMBER, "ö" NUMBER, Höhe NUMBER);
INSERT INTO ärger.größe VALUES (1, 2, 3, 4);
CREATE VIEW Ärger.Übersicht AS SELECT LÄNGE + höhe AS Summe_Ä FROM ÄRGER.Größe;
CREATE FUNCTION Ärger.ZÄHLE RETURN NUMBER IS
  Ö NUMBER;
BEGIN
  SELECT länge INTO ö FROM ÄRGER.GRÖßE;
  RETURN Ö;
END;
/
}, 'übung');
my @queries = (
	'SELECT länge, "Mixed Ä", "ö", HÖHE FROM ÄRGER.größe',
	'SELECT summe_ä, ÄRGER.zähle FROM ärger.übersicht',
	q{SELECT table_name, column_name FROM all_tab_columns WHERE table_name = 'GRÖßE' ORDER BY column_id}
);
my %before = map { $_ => ora_sql($_, 'übung') } @queries;
is( $before{ $queries[2] },
	"GRÖßE|LÄNGE\nGRÖßE|Mixed Ä\nGRÖßE|ö\nGRÖßE|HÖHE",
	'names in the dictionary');
like(ora_sql('\dt ÄRGER.gr*', 'übung'), qr/^ärger\|größe\|/m, '\dt');

my %port = (pg => $node->port, ora => $node->oraport);
foreach my $dump_port ('pg', 'ora')
{
	my $dump = $node->basedir . "/dump_$dump_port.sql";
	$node->command_ok(
		[
			'pg_dump', '--no-sync',
			'--file' => $dump,
			'--port' => $port{$dump_port},
			'--schema' => 'ärger',
			'übung'
		],
		"pg_dump through the port $dump_port");
	foreach my $restore_port ('pg', 'ora')
	{
		my $db = "r_${dump_port}_$restore_port";
		$node->safe_psql('postgres', "CREATE DATABASE $db TEMPLATE template0");
		$node->command_ok(
			[
				'psql', '--no-psqlrc', '--quiet',
				'--set' => 'ON_ERROR_STOP=1',
				'--file' => $dump,
				'--port' => $port{$restore_port},
				$db
			],
			"restore of $dump_port through the port $restore_port");
		is(ora_sql($_, $db), $before{$_}, "$db: $_") foreach @queries;
	}
}
$node->command_like(
	[
		'pg_dump', '--port' => $node->oraport,
		'--schema-only', '--table' => 'ÄRGER.GRÖßE',
		'übung'
	],
	qr/CREATE TABLE/,
	'pg_dump --table through the Oracle port');

$node->stop;
done_testing();
