# Copyright (c) 2026-2027, IvorySQL Global Development Team

# The routines of packages and object types run with the rights of their
# owner, unless they have AUTHID CURRENT_USER.  Check that with a user who logs
# in through either port, before and after a dump and restore.  Only those who
# have got a grant may use them, and a dump must not change who that is.

use strict;
use warnings FATAL => 'all';

use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More;

my $tempdir = PostgreSQL::Test::Utils::tempdir;
my $node = PostgreSQL::Test::Cluster->new('package_rights');
$node->init;
$node->start;

$node->safe_psql(
	'postgres', q{
	CREATE USER regress_owner;
	CREATE USER regress_joe;
	CREATE USER regress_eve;},
	connect_to_oraport => 1);
$node->safe_psql('postgres', "CREATE DATABASE pr_source",
	connect_to_oraport => 1);

my $objects = "$tempdir/objects.sql";
append_to_file(
	$objects, q{
CREATE SCHEMA app AUTHORIZATION regress_owner;
GRANT USAGE ON SCHEMA app TO PUBLIC;
SET SESSION AUTHORIZATION regress_owner;
SET search_path = app;
CREATE TABLE rates (r number);
INSERT INTO rates VALUES (10);
CREATE TABLE log (t varchar2(60));
CREATE PACKAGE pk IS
  FUNCTION f RETURN number;
  FUNCTION who RETURN varchar2;
  PROCEDURE p;
END;
/
CREATE PACKAGE BODY pk IS
  FUNCTION f RETURN number IS n number; BEGIN SELECT r INTO n FROM rates; RETURN n; END;
  FUNCTION who RETURN varchar2 IS BEGIN RETURN user || ' ' || current_user; END;
  PROCEDURE p IS
  BEGIN
    INSERT INTO log VALUES ('one ' || who);
    COMMIT;
    INSERT INTO log VALUES ('no');
    ROLLBACK;
    INSERT INTO log VALUES ('two ' || who);
  END;
END;
/
CREATE PACKAGE inv AUTHID CURRENT_USER IS FUNCTION f RETURN number; END;
/
CREATE PACKAGE BODY inv IS
  FUNCTION f RETURN number IS n number; BEGIN SELECT r INTO n FROM app.rates; RETURN n; END;
END;
/
CREATE TYPE obj AS OBJECT (v number, MEMBER FUNCTION f RETURN number);
/
CREATE TYPE BODY obj IS
  MEMBER FUNCTION f RETURN number IS n number; BEGIN SELECT r + v INTO n FROM rates; RETURN n; END;
END;
/
CREATE TYPE obj_inv AUTHID CURRENT_USER AS OBJECT (v number, MEMBER FUNCTION f RETURN number);
/
CREATE TYPE BODY obj_inv IS
  MEMBER FUNCTION f RETURN number IS n number; BEGIN SELECT r INTO n FROM app.rates; RETURN n; END;
END;
/
CREATE TYPE obj_public AS OBJECT (v number);
/
CREATE TYPE obj_private AS OBJECT (v number);
/
GRANT EXECUTE ON PACKAGE pk TO regress_joe;
GRANT EXECUTE ON PACKAGE inv TO regress_joe;
GRANT USAGE ON TYPE obj TO regress_joe;
GRANT USAGE ON TYPE obj_inv TO regress_joe;
GRANT USAGE ON TYPE obj_public TO PUBLIC;
});
$node->command_ok(
	[
		'psql', '-X', '-v', 'ON_ERROR_STOP=1',
		'-p', $node->oraport, '-d', 'pr_source',
		'-f', $objects
	],
	'create objects');

# Run a statement as a user who logs in, and return the output and the error.
sub run_as
{
	my ($user, $db, $oraport, $sql) = @_;
	my ($stdout, $stderr);

	# The PostgreSQL port needs the Oracle grammar for these calls.  It is not
	# put before the statement, which must not be in a transaction block.
	local $ENV{PGOPTIONS} = '-c ivorysql.compatible_mode=oracle'
	  unless $oraport;
	my $ret = $node->psql(
		$db, $sql,
		stdout => \$stdout,
		stderr => \$stderr,
		extra_params => [ '-U', $user ],
		connect_to_oraport => $oraport);
	return $stdout . $1 if $stderr =~ /ERROR:\s+(.*)/;
	return $ret == 0 ? $stdout : "psql failed: $stderr";
}

sub check_rights
{
	my ($db, $dbname) = @_;

	for my $oraport (0, 1)
	{
		my $name = "$dbname, " . ($oraport ? 'Oracle' : 'PostgreSQL') . ' port';
		my $denied = 'permission denied for';

		my @tests = (
			[ 'SELECT r FROM app.rates', "$denied table rates" ],
			[ 'SELECT app.pk.f() FROM dual', '10' ],
			[ 'SELECT app.pk.who() FROM dual', 'REGRESS_JOE regress_owner' ],
			[ 'SELECT app.inv.f() FROM dual', "$denied table rates" ],
			[ 'SELECT t.o.f() FROM (SELECT app.obj(1) o FROM dual) t', '11' ],
			[
				'SELECT t.o.f() FROM (SELECT app.obj_inv(1) o FROM dual) t',
				"$denied table rates"
			],
			[ 'CALL app.pk.p()', '' ]);
		is(run_as('regress_joe', $db, $oraport, $_->[0]),
			$_->[1], "$name: $_->[0]")
		  foreach @tests;

		@tests = (
			[ 'SELECT app.pk.f() FROM dual', "$denied package pk" ],
			[ 'CALL app.pk.p()', "$denied package pk" ],
			[ 'SELECT app.obj(1) FROM dual', "$denied type app.obj" ],
			[ 'SELECT app.obj_private(1) FROM dual', "$denied type app.obj_private" ],
			[ 'SELECT app.obj_public(1) FROM dual', '(1)' ]);
		is(run_as('regress_eve', $db, $oraport, $_->[0]),
			$_->[1], "$name, no grant: $_->[0]")
		  foreach @tests;
	}
	is( $node->safe_psql(
			$db, 'SELECT t, count(*) FROM app.log GROUP BY t ORDER BY t',
			connect_to_oraport => 1),
		"one REGRESS_JOE regress_owner|2\ntwo REGRESS_JOE regress_owner|2",
		"$dbname: COMMIT and ROLLBACK");
	$node->safe_psql($db, 'DELETE FROM app.log', connect_to_oraport => 1);
}

check_rights('pr_source', 'original');

my %port = (oracle => $node->oraport, pg => $node->port);
for my $port (sort keys %port)
{
	my $file = "$tempdir/$port.sql";
	my $again = "$tempdir/$port.again.sql";

	$node->safe_psql('postgres', "CREATE DATABASE pr_$port",
		connect_to_oraport => 1);
	$node->command_ok(
		[
			'pg_dump', '--restrict-key' => 'rights',
			'-p', $port{$port},
			'-f', $file, '-d', 'pr_source'
		],
		"$port: dump");
	$node->command_ok(
		[
			'psql', '-X', '-v', 'ON_ERROR_STOP=1',
			'-p', $port{$port}, '-d', "pr_$port",
			'-f', $file
		],
		"$port: restore");
	$node->command_ok(
		[
			'pg_dump', '--restrict-key' => 'rights',
			'-p', $port{$port},
			'-f', $again, '-d', "pr_$port"
		],
		"$port: dump again");
	is(slurp_file($again), slurp_file($file), "$port: same dump");
	check_rights("pr_$port", "$port restored");
}

$node->stop;
done_testing();
