# Copyright (c) 2026-2027, IvorySQL Global Development Team

use strict;
use warnings FATAL => 'all';

use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More;

my $tempdir = PostgreSQL::Test::Utils::tempdir;
my $node = PostgreSQL::Test::Cluster->new('synonym_dump');
$node->init;
$node->start;

for my $db (qw(syn_source syn_plain syn_custom))
{
	$node->safe_psql('postgres', "CREATE DATABASE $db",
		connect_to_oraport => 1);
}

# Everything here that looks up a synonym at creation comes after it in the
# dump, although the name of the schema or the object sorts before it.
$node->safe_psql(
	'syn_source', q{
	CREATE ROLE syn_user;
	CREATE SCHEMA zz;
	CREATE SCHEMA aa;
	GRANT ALL ON SCHEMA aa TO syn_user;
	CREATE TABLE zz.t (id number, name varchar2(20));
	INSERT INTO zz.t VALUES (1, 'one');
	CREATE SEQUENCE zz.sq;
	CREATE SYNONYM aa.syn_t FOR zz.t;
	CREATE SYNONYM aa.syn_chain FOR aa.syn_t;
	CREATE SYNONYM aa."Odd ""Name" FOR zz."No Such";
	CREATE SYNONYM aa.syn_sq FOR zz.sq;
	CREATE PUBLIC SYNONYM pub_t FOR zz.t;
	CREATE PUBLIC SYNONYM "Pub Odd" FOR aa."Odd ""Name";
	CREATE OR REPLACE PUBLIC SYNONYM dict FOR zz.t;
	COMMENT ON SYNONYM aa.syn_t IS 'private one';
	COMMENT ON PUBLIC SYNONYM pub_t IS 'public one';
	ALTER SYNONYM aa.syn_t OWNER TO syn_user;
	ALTER PUBLIC SYNONYM pub_t OWNER TO syn_user;
	CREATE VIEW aa.a_view AS SELECT id FROM aa.syn_t;
}, connect_to_oraport => 1);

# routines need psql's handling of the slash
my $routines = "$tempdir/routines.sql";
append_to_file(
	$routines, q{
CREATE PACKAGE aa.a_pkg IS
  r pub_t%ROWTYPE;
  FUNCTION get RETURN varchar2;
END;
/
CREATE PACKAGE BODY aa.a_pkg IS
  FUNCTION get RETURN varchar2 IS
  BEGIN
    SELECT * INTO r FROM pub_t;
    RETURN r.name;
  END;
END;
/
CREATE FUNCTION aa.a_func(p aa.syn_t.id%TYPE, q pub_t%ROWTYPE) RETURN varchar2 IS
  r aa.syn_chain%ROWTYPE;
BEGIN
  SELECT * INTO r FROM pub_t WHERE id = p;
  RETURN r.name;
END;
/
});
$node->command_ok(
	[
		'psql', '-X', '-v', 'ON_ERROR_STOP=1',
		'-p', $node->oraport, '-d', 'syn_source',
		'-f', $routines
	],
	'routines that use synonyms');

my @port = ('-p', $node->oraport);
my @restrict = ('--restrict-key' => 'synonyms');
my $plain = "$tempdir/plain.sql";
$node->command_ok(
	[ 'pg_dump', @port, @restrict, '-f', $plain, '-d', 'syn_source' ],
	'plain dump');
$node->command_ok(
	[
		'psql', '-X', '-v', 'ON_ERROR_STOP=1',
		'-p', $node->oraport, '-d', 'syn_plain',
		'-f', $plain
	],
	'plain dump restores');

my $custom = "$tempdir/custom.dump";
$node->command_ok([ 'pg_dump', @port, '-Fc', '-f', $custom, '-d', 'syn_source' ],
	'custom dump');
for my $pass (1, 2)
{
	# The second time there is something to drop
	$node->command_ok(
		[
			'pg_restore', '--exit-on-error', '--clean', '--if-exists',
			'-p', $node->oraport, '-d', 'syn_custom', $custom
		],
		"custom dump restores, pass $pass");
}

# Restoring turns off check_function_bodies, and then no dependencies of
# packages and PL/iSQL functions on tables are recorded, with or without
# synonyms.  So the next dump can have the table in another place.  Compare
# the synonyms in order, and the rest in any order.
sub synonym_lines
{
	return join("\n", grep { /SYNONYM/ } split(/\n/, shift));
}

sub sorted_lines
{
	return join("\n", sort split(/\n/, shift));
}

my $dump = slurp_file($plain);
like(
	$dump,
	qr/^CREATE SYNONYM aa\.syn_t FOR zz\.t;$/m,
	'private synonym');
like(
	$dump,
	qr/^CREATE OR REPLACE PUBLIC SYNONYM pub_t FOR zz\.t;$/m,
	'public synonym');
like(
	$dump,
	qr/^CREATE OR REPLACE PUBLIC SYNONYM "Pub Odd" FOR aa\."Odd ""Name";$/m,
	'names are quoted');
like(
	$dump,
	qr/^CREATE OR REPLACE PUBLIC SYNONYM dict FOR zz\.t;$/m,
	'synonym that replaced one of the extension');
unlike($dump, qr/SYNONYM global_name/, 'the others of the extension');
like(
	$dump,
	qr/^ALTER SYNONYM aa\.syn_t OWNER TO syn_user;$/m,
	'owner of private synonym');
like(
	$dump,
	qr/^ALTER PUBLIC SYNONYM pub_t OWNER TO syn_user;$/m,
	'owner of public synonym');

for my $db (qw(syn_plain syn_custom))
{
	my $again = "$tempdir/$db.sql";
	$node->command_ok([ 'pg_dump', @port, @restrict, '-f', $again, '-d', $db ],
		"dump of $db");
	$again = slurp_file($again);
	is(synonym_lines($again), synonym_lines($dump),
		"$db has the same synonyms");
	is(sorted_lines($again), sorted_lines($dump), "$db has the same dump");
	is( $node->safe_psql(
			$db,
			q{SELECT aa.a_pkg.get(), aa.a_func(1, NULL), name FROM dict},
			connect_to_oraport => 1),
		'one|one|one',
		"synonyms work in $db");
	is( $node->safe_psql(
			$db,
			q{SELECT string_agg(synname || ':' || obj_description(oid, 'pg_synonym')
			         || ':' || synowner::regrole, ' ' ORDER BY synname)
			  FROM pg_synonym WHERE obj_description(oid, 'pg_synonym') IS NOT NULL},
			connect_to_oraport => 1),
		'pub_t:public one:syn_user syn_t:private one:syn_user',
		"comments and owners in $db");
}

# A dump of one schema has its synonyms, but no public ones.
my $schema = "$tempdir/schema.sql";
$node->command_ok(
	[ 'pg_dump', @port, '-n', 'aa', '-f', $schema, '-d', 'syn_source' ],
	'dump of a schema');
$dump = slurp_file($schema);
like($dump, qr/^CREATE SYNONYM aa\.syn_t /m, 'synonym in schema dump');
unlike($dump, qr/PUBLIC SYNONYM/, 'no public synonym in schema dump');

$node->stop;
done_testing();
