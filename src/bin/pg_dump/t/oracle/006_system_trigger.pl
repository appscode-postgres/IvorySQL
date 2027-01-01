# Copyright (c) 2026-2027, IvorySQL Global Development Team

# Dump and restore of triggers ON SCHEMA and ON DATABASE

use strict;
use warnings FATAL => 'all';

use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More;

my $tempdir = PostgreSQL::Test::Utils::tempdir;
my $node = PostgreSQL::Test::Cluster->new('system_trigger_dump');
$node->init;
$node->start;

my $setup = "$tempdir/setup.sql";
append_to_file(
	$setup, q{
CREATE ROLE stg_admin SUPERUSER;
CREATE ROLE stg_owner;
CREATE ROLE stg_former;
CREATE SCHEMA app AUTHORIZATION stg_owner;
CREATE SCHEMA taken AUTHORIZATION stg_former;
CREATE SCHEMA "Admin" AUTHORIZATION stg_admin;
SET ROLE stg_owner;
SET search_path = app;
CREATE TABLE log (msg text);
CREATE VIEW v AS SELECT msg FROM log;
CREATE TRIGGER "Mixed Case" AFTER CREATE OR DROP ON SCHEMA
WHEN (ora_dict_obj_name <> 'it''s')
<<main>>
DECLARE
  n varchar2(100) := ora_dict_obj_name; -- a 'quote and a ; semicolon
BEGIN
  INSERT INTO log VALUES (ora_sysevent || q'[ it's $$ \ ]' || n
/ 1);
EXCEPTION WHEN OTHERS THEN
  INSERT INTO log VALUES (ora_sysevent || ' ' || n);
END "Mixed Case";
/
CREATE TRIGGER disabled BEFORE DDL ON app.SCHEMA DISABLE
BEGIN raise_application_error(-20001, 'disabled'); END;
/
RESET ROLE;
-- The trigger of somebody who does not have the schema any more
SET ROLE stg_former;
CREATE TRIGGER taken.former BEFORE DDL ON taken.SCHEMA
BEGIN raise_application_error(-20002, 'former'); END;
/
RESET ROLE;
ALTER SCHEMA taken OWNER TO stg_admin;
SET ROLE stg_admin;
CREATE TRIGGER "Admin".everything BEFORE TRUNCATE OR GRANT OR REVOKE ON DATABASE
CALL raise_application_error(-20003, 'not allowed: ' || ora_sysevent)
/
});
$node->safe_psql('postgres', 'CREATE DATABASE stg_source');
$node->command_ok(
	[
		'psql', '-X', '-v', 'ON_ERROR_STOP=1',
		'-p', $node->oraport, '-d', 'stg_source',
		'-f', $setup
	],
	'create triggers');

# Every trigger with its function
my $catalog_query = q{
	SELECT stgname, stgnamespace::regnamespace, stgowner::regrole,
	       stgschema::regnamespace, stgevents, stgbefore,
	       pg_get_system_triggerdef(t.oid),
	       proname, prosrc, prosecdef, proowner::regrole, proacl, proconfig
	  FROM pg_system_trigger t JOIN pg_proc p ON p.oid = stgfoid
	 ORDER BY stgname COLLATE "C"};
my $expected = $node->safe_psql('stg_source', $catalog_query);
like($expected, qr/^Mixed Case\|app\|stg_owner\|app\|/m, 'triggers exist');
like($expected, qr/^former\|taken\|stg_former\|taken\|/m,
	'a trigger keeps its owner when the schema gets another one');

# It must not fire for its own schema, and for nobody in the other one
my $check = q{SET ROLE stg_owner;
	CREATE TABLE app.t1 (a int); DROP TABLE app.t1;
	SELECT * FROM app.log;
	SET ROLE stg_admin;
	CREATE TABLE taken.t2 (a int);
	DROP TABLE taken.t2;};
my $result = "CREATE T1\nDROP T1";

for my $port ($node->oraport, $node->port)
{
	my $mode = $port == $node->oraport ? 'oracle' : 'pg';
	my @restrict = ('--restrict-key' => 'triggers');
	my $plain = "$tempdir/$mode.sql";
	$node->command_ok(
		[ 'pg_dump', '-p', $port, @restrict, '-f', $plain, '-d', 'stg_source' ],
		"$mode: plain dump");
	my $custom = "$tempdir/$mode.dump";
	$node->command_ok(
		[ 'pg_dump', '-p', $port, '-Fc', '-f', $custom, '-d', 'stg_source' ],
		"$mode: custom dump");
	my $contents = slurp_file($plain);
	unlike($contents, qr/^CREATE (OR REPLACE )?FUNCTION/m,
		"$mode: the functions of the triggers are not dumped");
	unlike(
		$contents, qr/; Type: SYSTEM TRIGGER;.*; Type: (?!SYSTEM TRIGGER)/s,
		"$mode: the triggers come after the other objects");

	$node->safe_psql('postgres', "CREATE DATABASE stg_${mode}_$_")
	  for qw(plain custom noowner session);
	$node->command_ok(
		[
			'psql', '-X', '-v', 'ON_ERROR_STOP=1', '--single-transaction',
			'-p', $port, '-d', "stg_${mode}_plain",
			'-f', $plain
		],
		"$mode: plain dump restores");
	for my $pass (1, 2)
	{
		# The second time there is something to drop
		$node->command_ok(
			[
				'pg_restore', '--exit-on-error', '--clean', '--if-exists',
				'-p', $port, '-d', "stg_${mode}_custom", $custom
			],
			"$mode: custom dump restores, pass $pass");
	}

	$node->safe_psql('postgres',
		"GRANT CREATE ON DATABASE stg_${mode}_session TO PUBLIC");
	$node->command_ok(
		[
			'pg_restore', '--exit-on-error', '--use-set-session-authorization',
			'-p', $port, '-d', "stg_${mode}_session", $custom
		],
		"$mode: custom dump restores with SET SESSION AUTHORIZATION");

	for my $db (map { "stg_${mode}_$_" } qw(plain custom session))
	{
		is($node->safe_psql($db, $catalog_query),
			$expected, "$db has the same triggers");
		my $again = "$tempdir/$db.sql";
		$node->command_ok(
			[ 'pg_dump', '-p', $port, @restrict, '-f', $again, '-d', $db ],
			"dump of $db");
		is(slurp_file($again), $contents, "$db has the same dump");
		is($node->safe_psql($db, $check, connect_to_oraport => 1),
			$result, "triggers work in $db");
		my ($ret, $stdout, $stderr) =
		  $node->psql($db, 'TRUNCATE app.log', connect_to_oraport => 1);
		like(
			$stderr,
			qr/not allowed: TRUNCATE/,
			"the trigger on the database works in $db");
	}

	# Without the owners, all belongs to the user who restores it
	$node->command_ok(
		[
			'pg_restore', '--exit-on-error', '--no-owner',
			'-p', $port, '-d', "stg_${mode}_noowner", $custom
		],
		"$mode: restore without owners");
	is( $node->safe_psql(
			"stg_${mode}_noowner",
			q{SELECT count(*) FROM pg_system_trigger
			  WHERE stgowner <> current_user::regrole}),
		'0',
		"$mode: owners are not restored");
}

# Parts of a dump
my $list = $tempdir . '/only.sql';
$node->command_ok(
	[
		'pg_restore', '--trigger', 'disabled', '-f', $list,
		"$tempdir/oracle.dump"
	],
	'restore one trigger');
my $only = slurp_file($list);
like($only, qr/^CREATE TRIGGER app\.disabled /m, 'the chosen trigger');
unlike($only, qr/Mixed Case/, 'no other trigger');
$node->command_ok(
	[
		'pg_dump', '-p', $node->oraport, '-n', 'app', '-f', $list,
		'-d', 'stg_source'
	],
	'dump one schema');
$only = slurp_file($list);
like($only, qr/^CREATE TRIGGER app\."Mixed Case" /m, 'triggers of the schema');
unlike($only, qr/everything|former/, 'no trigger of another schema');

# The owner of a schema can restore it
$node->safe_psql(
	'postgres', q{ALTER ROLE stg_owner LOGIN;
	CREATE DATABASE stg_user;
	GRANT CREATE ON DATABASE stg_user TO stg_owner});
$node->command_ok(
	[
		'psql', '-X', '-v', 'ON_ERROR_STOP=1',
		'-p', $node->oraport, '-U', 'stg_owner', '-d', 'stg_user',
		'-f', $list
	],
	'an ordinary user restores his schema');
is( $node->safe_psql(
		'stg_user',
		q{SELECT stgname, stgowner::regrole FROM pg_system_trigger
		  ORDER BY stgname COLLATE "C"}),
	"Mixed Case|stg_owner\ndisabled|stg_owner",
	'the triggers belong to him');

$node->stop;
done_testing();
