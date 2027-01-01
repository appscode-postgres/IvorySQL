# Copyright (c) 2026-2027, IvorySQL Global Development Team

# Routines look up names in their own schema unless they have AUTHID
# CURRENT_USER.  Which of these it is, and a SET clause, must survive a dump
# that is made and restored through either port.  A user who logs in through
# either port must not be able to put something in the place of these names.

use strict;
use warnings FATAL => 'all';

use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More;

my $tempdir = PostgreSQL::Test::Utils::tempdir;
my $node = PostgreSQL::Test::Cluster->new('definer_names');
$node->init;
$node->start;

$node->safe_psql(
	'postgres', "CREATE USER regress_owner; CREATE USER regress_joe",
	connect_to_oraport => 1);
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
-- for attack()
CREATE SCHEMA safe AUTHORIZATION regress_owner;
GRANT USAGE ON SCHEMA safe TO regress_joe;
SET SESSION AUTHORIZATION regress_owner;
CREATE TABLE safe.rates (r number);
INSERT INTO safe.rates VALUES (10);
CREATE FUNCTION safe.helper(a number) RETURN varchar2 IS
BEGIN RETURN 'helper'; END;
/
CREATE FUNCTION safe.f RETURN varchar2 IS x varchar2(20);
BEGIN
  SELECT r INTO x FROM rates;
  RETURN x || ' ' || helper(1::int) || ' ' || initcap('a'::varchar2(5)) || ' ' || current_user;
END;
/
CREATE PACKAGE safe.pk IS
  x varchar2(200) := helper(1::int) || ' ' || initcap('a'::varchar2(5)) || ' ' || current_user;
  FUNCTION f RETURN varchar2;
END;
/
CREATE PACKAGE BODY safe.pk IS
  FUNCTION f RETURN varchar2 IS BEGIN RETURN x; END;
END;
/
CREATE VIEW safe.v AS SELECT safe.f() AS x FROM dual;
CREATE TABLE safe.t (a int);
CREATE TABLE safe.log (x varchar2(200));
CREATE TRIGGER t BEFORE INSERT ON safe.t FOR EACH ROW
BEGIN
  INSERT INTO log VALUES (f());
END;
/
GRANT EXECUTE ON PACKAGE safe.pk TO regress_joe;
GRANT SELECT ON safe.v, safe.log TO regress_joe;
GRANT INSERT ON safe.t TO regress_joe;
RESET SESSION AUTHORIZATION;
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

# Log in as an ordinary user who has the same names, and better matches, in his
# own schema and as temporary objects.
sub attack
{
	my ($db, $name) = @_;

	$node->safe_psql($db, "CREATE SCHEMA joe AUTHORIZATION regress_joe",
		connect_to_oraport => 1);
	$node->safe_psql(
		$db, q{
			CREATE TABLE joe.rates AS SELECT 'EVIL' AS r;
			CREATE FUNCTION joe.helper(a int) RETURNS text
				LANGUAGE sql AS $$SELECT 'EVIL ' || current_user$$;
			CREATE FUNCTION joe.initcap(a sys.oravarcharbyte) RETURNS text
				LANGUAGE sql AS $$SELECT 'EVIL ' || current_user$$;},
		extra_params => [ '-U', 'regress_joe' ]);

	for my $oraport (0, 1)
	{
		is( $node->safe_psql(
				$db,
				q{
			CREATE TEMP TABLE rates AS SELECT 'EVIL' AS r;
			CREATE TEMP TABLE log (x text);
			SET ivorysql.compatible_mode = oracle;
			SET search_path = pg_temp, joe, pg_catalog, sys;
			SELECT helper(1::int), initcap('a'::varchar2(5)) FROM dual;
			SELECT safe.f() FROM dual;
			SELECT safe.pk.f() FROM dual;
			SELECT x FROM safe.v;
			INSERT INTO safe.t VALUES (1);
			SELECT DISTINCT x FROM safe.log;
			SELECT count(*) FROM log;},
				extra_params => [ '-U', 'regress_joe' ],
				connect_to_oraport => $oraport),
			"EVIL regress_joe|EVIL regress_joe\n"
			  . "10 helper A regress_owner\n"
			  . "helper A regress_owner\n"
			  . "10 helper A regress_owner\n"
			  . "10 helper A regress_owner\n" . "0",
			"$name: attack through the "
			  . ($oraport ? "Oracle" : "PostgreSQL")
			  . " port");
	}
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
		attack("dn_$name", $name);
	}
}

$node->stop;
done_testing();
