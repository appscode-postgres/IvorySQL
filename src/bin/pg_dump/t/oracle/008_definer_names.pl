# Copyright (c) 2026-2027, IvorySQL Global Development Team

# Routines look up names in their own schema unless they have AUTHID
# CURRENT_USER.  Which of these it is, and a SET clause, must survive a dump
# that is made and restored through either port.

use strict;
use warnings FATAL => 'all';

use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More;

my $tempdir = PostgreSQL::Test::Utils::tempdir;
my $node = PostgreSQL::Test::Cluster->new('definer_names');
$node->init;
$node->start;

$node->safe_psql('postgres', "CREATE DATABASE dn_source",
	connect_to_oraport => 1);

# routines need psql's handling of the slash
my $routines = "$tempdir/routines.sql";
append_to_file(
	$routines, q{
CREATE SCHEMA app;
CREATE SCHEMA other;
CREATE TABLE app.rates (r number);
INSERT INTO app.rates VALUES (10);
CREATE TABLE other.rates (r number);
INSERT INTO other.rates VALUES (99);
SET search_path = other;
CREATE FUNCTION app.f_default(p rates.r%TYPE DEFAULT 1) RETURN number IS x rates.r%TYPE;
BEGIN SELECT r INTO x FROM rates; RETURN x; END;
/
CREATE FUNCTION app.f_definer RETURN number AUTHID DEFINER IS x number;
BEGIN SELECT r INTO x FROM rates; RETURN x; END;
/
CREATE FUNCTION app.f_invoker RETURN number AUTHID CURRENT_USER IS x number;
BEGIN SELECT r INTO x FROM rates; RETURN x; END;
/
CREATE FUNCTION app.f_set RETURN number SET search_path = other IS x number;
BEGIN SELECT r INTO x FROM rates; RETURN x; END;
/
CREATE PACKAGE app.pk_default IS FUNCTION f RETURN number; END;
/
CREATE PACKAGE BODY app.pk_default IS
  FUNCTION f RETURN number IS x rates.r%TYPE;
  BEGIN SELECT r INTO x FROM rates; RETURN x; END;
END;
/
CREATE PACKAGE app.pk_invoker AUTHID CURRENT_USER IS FUNCTION f RETURN number; END;
/
CREATE PACKAGE BODY app.pk_invoker IS
  FUNCTION f RETURN number IS x number;
  BEGIN SELECT r INTO x FROM rates; RETURN x; END;
END;
/
-- through the definition that the server shows
DO $$
DECLARE
  def text;
BEGIN
  FOR def IN SELECT pg_get_functiondef(oid) FROM pg_proc
    WHERE pronamespace = 'app'::regnamespace ORDER BY proname
  LOOP
    EXECUTE def;
  END LOOP;
END $$ LANGUAGE plpgsql;
/
});
$node->command_ok(
	[
		'psql', '-X', '-v', 'ON_ERROR_STOP=1',
		'-p', $node->oraport, '-d', 'dn_source',
		'-f', $routines
	],
	'create routines');

my $query = q{SELECT app.f_default(), app.f_definer(), app.f_invoker(),
	app.f_set(), app.pk_default.f(), app.pk_invoker.f() FROM dual};

sub check_routines
{
	my ($db, $name) = @_;

	is( $node->safe_psql(
			$db, "SET search_path = other; $query",
			connect_to_oraport => 1),
		'10|10|99|99|10|99',
		"$name: path with the table of another schema");
	is( $node->safe_psql(
			$db, "SET search_path = app; $query",
			connect_to_oraport => 1),
		'10|10|10|99|10|10',
		"$name: path with the table of the routines");
}

check_routines('dn_source', 'original');

my %port = (oracle => $node->oraport, pg => $node->port);
my $first;
for my $dump_port (sort keys %port)
{
	for my $restore_port (sort keys %port)
	{
		my $name = "${dump_port}_${restore_port}";
		my $file = "$tempdir/$name.sql";
		my $again = "$tempdir/$name.again.sql";

		$node->safe_psql('postgres', "CREATE DATABASE dn_$name",
			connect_to_oraport => 1);
		$node->command_ok(
			[
				'pg_dump', '--restrict-key' => 'names',
				'-p', $port{$dump_port},
				'-f', $file, '-d', 'dn_source'
			],
			"$name: dump");
		$node->command_ok(
			[
				'psql', '-X', '-v', 'ON_ERROR_STOP=1',
				'-p', $port{$restore_port}, '-d', "dn_$name",
				'-f', $file
			],
			"$name: restore");
		check_routines("dn_$name", $name);

		$node->command_ok(
			[
				'pg_dump', '--restrict-key' => 'names',
				'-p', $port{$dump_port},
				'-f', $again, '-d', "dn_$name"
			],
			"$name: dump again");
		is(slurp_file($again), slurp_file($file), "$name: same dump");
	}
}

$node->stop;
done_testing();
