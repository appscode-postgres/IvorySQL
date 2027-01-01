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
CREATE PROCEDURE write_log(m varchar2) IS
BEGIN INSERT INTO app.log VALUES (m); END;
/
CREATE TABLE cmp (a int, b text) PARTITION BY RANGE (a);
CREATE TABLE cmp1 (b text, a int);
CREATE TRIGGER t3 BEFORE INSERT ON cmp FOR EACH ROW CALL write_log('t3 ' || :NEW.a || ';)')
/
CREATE TRIGGER t2 FOR INSERT OR UPDATE OF b ON cmp FOLLOWS t3 WHEN (NEW.a > 0)
COMPOUND TRIGGER -- with a comment
  cnt NUMBER := 0;
  BEFORE EACH ROW IS
  BEGIN
    cnt := cnt + 1;
    :NEW.b := 'row ' || cnt;
    write_log('t2');
  END BEFORE EACH ROW;
  AFTER STATEMENT IS
    /*
/
    */
    v NUMBER := cnt;
  BEGIN
    write_log('rows ' || v);
  END AFTER STATEMENT;
END t2;
/
CREATE TRIGGER t1 BEFORE INSERT ON cmp FOR EACH ROW FOLLOWS t2
BEGIN write_log('t1'); END;
/
CREATE TRIGGER t4 BEFORE INSERT ON cmp FOR EACH ROW PRECEDES t2, t3 DISABLE
BEGIN write_log('t4'); END;
/
ALTER TABLE cmp ATTACH PARTITION cmp1 FOR VALUES FROM (0) TO (10);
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
	       pg_get_triggerdef(t.oid), tgtype, tgfollows, tgprecedes,
	       obj_description(t.oid, 'pg_trigger'),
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
					INSERT INTO app.cmp VALUES (1, 'x'), (2, 'x');
					SELECT * FROM app.cmp ORDER BY a;
					INSERT INTO app.part VALUES (1, 'x'), (11, 'x');
					SELECT * FROM app.emp ORDER BY id;
					SELECT * FROM app.part ORDER BY a;
					SELECT * FROM app.log},
				connect_to_oraport => 1),
			"1|row 1\n2|row 2\n"
			  . "1|VIEW it's \$\$ \\ \n2| it's \$\$ \\ \n1|x\n11|partition\n1\n1\n2\n2\n"
			  . "t3 1;)\nt2\nt1\nt3 2;)\nt2\nt1\nrows 2",
			"triggers work in $db");
	}
}

# A script that pg_restore makes needs the slashes that an archive cannot have.
# That also goes for everything else that contains PL/iSQL code.
$node->safe_psql('postgres', "CREATE DATABASE $_")
  for qw(trg_code trg_script trg_tar);
my $code = "$tempdir/code.sql";
append_to_file(
	$code, q{
CREATE TABLE t (a int, b text);
CREATE PROCEDURE p(x IN OUT int) IS
BEGIN
  x := x + 1; -- a line with a slash:
/*
/
*/
END;
/
CREATE PACKAGE pkg IS FUNCTION f(x int) RETURN int; END;
/
CREATE PACKAGE BODY pkg IS FUNCTION f(x int) RETURN int IS BEGIN RETURN 10 * x; END; END;
/
CREATE TYPE obj AS OBJECT (a int, MEMBER FUNCTION f RETURN int);
/
CREATE TYPE BODY obj AS MEMBER FUNCTION f RETURN int IS BEGIN RETURN self.a; END; END;
/
CREATE TRIGGER t1 BEFORE INSERT ON t FOR EACH ROW
DECLARE
  o obj := obj(3);
BEGIN
  :NEW.a := pkg.f(:NEW.a) + o.f();
  p(:NEW.a);
END;
/
CREATE TRIGGER t2 BEFORE INSERT ON t DISABLE BEGIN RAISE EXCEPTION 'disabled'; END;
/
CREATE TABLE pt (a int, b text) PARTITION BY RANGE (a)
  (PARTITION p1 VALUES LESS THAN (10), PARTITION p2 VALUES LESS THAN (30));
CREATE TRIGGER t3 BEFORE INSERT ON pt FOR EACH ROW BEGIN :NEW.b := 'p' || :NEW.a; END;
/
ALTER TABLE pt SPLIT PARTITION p2 AT (20) INTO (PARTITION p2, PARTITION p3);
ALTER TABLE pt_p2 DISABLE TRIGGER t3;
});
$node->command_ok(
	[
		'psql', '-X', '-v', 'ON_ERROR_STOP=1',
		'-p', $node->oraport, '-d', 'trg_code',
		'-f', $code
	],
	'create code');
$node->command_ok(
	[
		'pg_dump', '-p', $node->oraport, '-Fc', '-f', "$tempdir/code.dump",
		'-d', 'trg_code'
	],
	'custom dump of code');
$node->command_ok(
	[ 'pg_restore', '-f', "$tempdir/script.sql", "$tempdir/code.dump" ],
	'make a script from the custom dump');
$node->command_ok(
	[
		'psql', '-X', '-v', 'ON_ERROR_STOP=1',
		'-p', $node->oraport, '-d', 'trg_script',
		'-f', "$tempdir/script.sql"
	],
	'the script restores');
$node->command_ok(
	[
		'pg_restore', '--exit-on-error', '-p', $node->oraport,
		'-d', 'trg_tar', "$tempdir/code.dump"
	],
	'the custom dump restores');
is( $node->safe_psql(
		$_, q{INSERT INTO t VALUES (1, 'x'); SELECT * FROM t},
		connect_to_oraport => 1),
	'14|x',
	"code works in $_") for qw(trg_script trg_tar);
is( $node->safe_psql(
		$_, q{INSERT INTO pt VALUES (1, 'x'), (11, 'x'), (21, 'x');
			SELECT tableoid::regclass, * FROM pt ORDER BY a;
			SELECT tgrelid::regclass, tgenabled, count(*) FROM pg_trigger
			WHERE tgname = 't3' GROUP BY tgrelid, tgenabled ORDER BY tgrelid::regclass::text;
			ALTER TABLE pt SPLIT PARTITION p3 AT (25) INTO (PARTITION p3, PARTITION p4);
			SELECT count(*) FROM pg_trigger WHERE tgname = 't3'},
		connect_to_oraport => 1),
	"pt_p1|1|p1\npt_p2|11|x\npt_p3|21|p21\n"
	  . "pt|O|1\npt_p1|O|1\npt_p2|D|1\npt_p3|O|1\n5",
	"trigger on a partitioned table in $_") for qw(trg_script trg_tar);

# An extension can create a trigger.  The table is a member of the extension,
# and the trigger can be replaced and dropped like any other.
mkdir "$tempdir/extension";
append_to_file("$tempdir/extension/trg_ext.control",
	"default_version = '1.0'\nrelocatable = true\n");
append_to_file(
	"$tempdir/extension/trg_ext--1.0.sql", q{
CREATE TABLE ext_tab (a int);
CREATE TRIGGER ext_t BEFORE INSERT ON ext_tab FOR EACH ROW BEGIN :NEW.a := 10; END;
});
append_to_file(
	"$tempdir/extension/trg_ext--1.0--1.1.sql", q{
CREATE OR REPLACE TRIGGER ext_t BEFORE INSERT ON ext_tab FOR EACH ROW BEGIN :NEW.a := 11; END;
});
my $ext_path = $windows_os ? ($tempdir =~ s/\\\\/\\\\\\\\/gr) : $tempdir;
$node->append_conf('postgresql.conf',
	"extension_control_path = '$ext_path'");
$node->reload;
is( $node->safe_psql(
		'trg_code', q{CREATE EXTENSION trg_ext;
			INSERT INTO ext_tab VALUES (1);
			ALTER EXTENSION trg_ext UPDATE TO '1.1';
			INSERT INTO ext_tab VALUES (2);
			DROP TRIGGER ext_t;
			INSERT INTO ext_tab VALUES (3);
			SELECT * FROM ext_tab},
		connect_to_oraport => 1),
	"10\n11\n3",
	'trigger made by an extension');

$node->stop;
done_testing();
