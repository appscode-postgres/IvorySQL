# Copyright (c) 2026-2027, IvorySQL Global Development Team

# Dump and restore of Oracle-style triggers, whose body is part of the trigger

use strict;
use warnings FATAL => 'all';

use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More;

my $tempdir = PostgreSQL::Test::Utils::tempdir;
my $node = PostgreSQL::Test::Cluster->new('trigger_dump');
$node->init;
$node->start;

# The columns only have types that both ports can restore.
my $setup = "$tempdir/setup.sql";
append_to_file(
	$setup, q{
CREATE ROLE trg_owner;
CREATE SCHEMA app AUTHORIZATION trg_owner;
SET ROLE trg_owner;
SET search_path = app;
CREATE TABLE emp (id int PRIMARY KEY, name text);
CREATE TABLE log (msg text);
CREATE TRIGGER "Mixed Case" BEFORE INSERT OR UPDATE OF name ON emp
REFERENCING NEW AS "N" OLD AS o FOR EACH ROW WHEN ("N".id > 0 OR o.id IS NULL)
<<main>>
DECLARE
  v emp.name%TYPE := :N.name; -- a 'quote and a ; semicolon
BEGIN
  :N.name := upper(v) || q'[ it's $$ \ ]'
    ;
  FOR i IN 1 .. 2 LOOP
    INSERT INTO log VALUES (:N.id
/ 1);
  END LOOP;
END "Mixed Case";
/
CREATE TRIGGER disabled AFTER INSERT ON emp DISABLE
BEGIN INSERT INTO log VALUES ('disabled'); END;
/
COMMENT ON TRIGGER disabled ON emp IS 'a comment';
CREATE VIEW emp_v AS SELECT id FROM emp;
CREATE TRIGGER view_t INSTEAD OF INSERT ON emp_v
BEGIN INSERT INTO emp VALUES (:NEW.id, 'view'); END;
/
CREATE VIEW emp_v2 AS SELECT id FROM emp;
CREATE TRIGGER view_t2 INSTEAD OF INSERT ON emp_v2 DISABLE BEGIN NULL; END;
/
CREATE TABLE part (a int, b text) PARTITION BY RANGE (a);
CREATE TABLE part1 PARTITION OF part FOR VALUES FROM (0) TO (10);
CREATE TABLE part2 (b text, a int);
CREATE TRIGGER part_t BEFORE INSERT ON part FOR EACH ROW
BEGIN :NEW.b := 'partition'; END;
/
ALTER TABLE part ATTACH PARTITION part2 FOR VALUES FROM (10) TO (20);
ALTER TABLE part1 DISABLE TRIGGER part_t;
});
$node->safe_psql('postgres', 'CREATE DATABASE trg_source');
$node->command_ok(
	[
		'psql', '-X', '-v', 'ON_ERROR_STOP=1',
		'-p', $node->oraport, '-d', 'trg_source',
		'-f', $setup
	],
	'create triggers');

# Every trigger with its state, comment, and function
my $catalog_query = q{
	SELECT c.relname, tgname, tgenabled, tgparentid <> 0,
	       pg_get_triggerdef(t.oid), obj_description(t.oid, 'pg_trigger'),
	       proname, prosrc, prosecdef, proowner::regrole, proacl, proconfig
	  FROM pg_trigger t JOIN pg_class c ON c.oid = tgrelid
	       JOIN pg_proc p ON p.oid = tgfoid
	 WHERE relnamespace = 'app'::regnamespace ORDER BY 1, 2};
my $expected = $node->safe_psql('trg_source', $catalog_query);
like($expected, qr/^emp\|Mixed Case\|O\|f\|CREATE TRIGGER "Mixed Case" /m,
	'triggers exist');

for my $port ($node->oraport, $node->port)
{
	my $mode = $port == $node->oraport ? 'oracle' : 'pg';
	my @restrict = ('--restrict-key' => 'triggers');
	my $plain = "$tempdir/$mode.sql";
	$node->command_ok(
		[ 'pg_dump', '-p', $port, @restrict, '-f', $plain, '-d', 'trg_source' ],
		"$mode: plain dump");
	my $custom = "$tempdir/$mode.dump";
	$node->command_ok(
		[ 'pg_dump', '-p', $port, '-Fc', '-f', $custom, '-d', 'trg_source' ],
		"$mode: custom dump");
	unlike(slurp_file($plain), qr/^CREATE (OR REPLACE )?FUNCTION/m,
		"$mode: the functions of the triggers are not dumped");

	$node->safe_psql('postgres', "CREATE DATABASE trg_${mode}_$_")
	  for qw(plain custom);
	$node->command_ok(
		[
			'psql', '-X', '-v', 'ON_ERROR_STOP=1', '--single-transaction',
			'-p', $port, '-d', "trg_${mode}_plain",
			'-f', $plain
		],
		"$mode: plain dump restores");
	for my $pass (1, 2)
	{
		# The second time there is something to drop
		$node->command_ok(
			[
				'pg_restore', '--exit-on-error', '--clean', '--if-exists',
				'-p', $port, '-d', "trg_${mode}_custom", $custom
			],
			"$mode: custom dump restores, pass $pass");
	}

	for my $db ("trg_${mode}_plain", "trg_${mode}_custom")
	{
		is($node->safe_psql($db, $catalog_query),
			$expected, "$db has the same triggers");
		my $again = "$tempdir/$db.sql";
		$node->command_ok(
			[ 'pg_dump', '-p', $port, @restrict, '-f', $again, '-d', $db ],
			"dump of $db");
		is(slurp_file($again), slurp_file($plain), "$db has the same dump");
		is( $node->safe_psql(
				$db, q{INSERT INTO app.emp_v VALUES (1);
					INSERT INTO app.emp_v2 VALUES (2);
					INSERT INTO app.part VALUES (1, 'x'), (11, 'x');
					SELECT * FROM app.emp ORDER BY id;
					SELECT * FROM app.part ORDER BY a;
					SELECT * FROM app.log},
				connect_to_oraport => 1),
			"1|VIEW it's \$\$ \\ \n2| it's \$\$ \\ \n1|x\n11|partition\n1\n1\n2\n2",
			"triggers work in $db");
	}
}

$node->stop;
done_testing();
