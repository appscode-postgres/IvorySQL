# Copyright (c) 2027, IvorySQL Global Development Team
#
# The variables of a package live as long as the session, unless the package or
# something that it depends on is changed.  Check that other sessions that send
# more invalidation messages than the queue holds don't discard them, and that
# a real change is noticed even then.

use strict;
use warnings FATAL => 'all';
use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More;

my $node = PostgreSQL::Test::Cluster->new('main');
$node->init;
$node->append_conf('postgresql.conf', 'autovacuum = off');
$node->start;

# psql would send the statement at the first semicolon
sub plisql
{
	my $sql = shift;
	$sql =~ s/;(?=.)/\\;/gs;
	return "SET ivorysql.compatible_mode = oracle;\n$sql\n;\n";
}

my $spec = q{IS
  PROCEDURE setv(x int);
  FUNCTION getv RETURN int;
  FUNCTION total RETURN int;
END;};
my $body = q{IS
  v int := 0;
  x s2.t1.a%TYPE;
  c s1.nums := s1.nums();
  PROCEDURE setv(x int) IS BEGIN v := x; c.extend; c(c.count) := x; END;
  FUNCTION getv RETURN int IS BEGIN RETURN v; END;
  FUNCTION total RETURN int IS n int; BEGIN SELECT count(*) INTO n FROM syn; RETURN n + c.count; END;
  PROCEDURE unused IS x syn%ROWTYPE; BEGIN NULL; END;
END;};
(my $new_spec = $spec) =~ s/END;$/c CONSTANT int := 1;
END;/;
(my $new_body = $body) =~ s/NULL/v := 0/;

sub recreate
{
	$node->safe_psql('postgres',
		"SET client_min_messages = warning;\n"
		  . "SET ivorysql.compatible_mode = oracle;\n"
		  . "DROP SCHEMA IF EXISTS s1 CASCADE; DROP SCHEMA IF EXISTS s2 CASCADE;\n"
		  . "DROP PUBLIC SYNONYM IF EXISTS syn;\n"
		  . "CREATE SCHEMA s1; CREATE SCHEMA s2;\n"
		  . "CREATE TABLE s2.t1 (a int); CREATE TABLE s2.t2 (a int);\n"
		  . "INSERT INTO s2.t2 VALUES (1), (2);\n"
		  . "CREATE TYPE s1.nums AS TABLE OF int;\n"
		  . "CREATE PUBLIC SYNONYM syn FOR s2.t1;\n");
	$node->safe_psql('postgres', plisql("CREATE PACKAGE s1.p $spec"));
	$node->safe_psql('postgres', plisql("CREATE PACKAGE BODY s1.p $body"));
}

# More messages than MAXNUMMESSAGES in sinvaladt.c, and no table remains
$node->safe_psql(
	'postgres', q{
CREATE PROCEDURE flood() LANGUAGE plpgsql AS $$
BEGIN
	FOR i IN 1..300 LOOP
		CREATE TABLE flood (a int PRIMARY KEY, b text);
		DROP TABLE flood;
		COMMIT;
	END LOOP;
END $$;
});

# Set a variable of the package, run something in another session while this one
# is busy, and read the variable.
sub check
{
	my ($name, $flood, $change, $expected) = @_;
	my $stderr = '';

	recreate();

	my $locker = $node->background_psql('postgres');
	$locker->query_safe('SELECT pg_advisory_lock(1)');

	my $session = $node->background_psql('postgres', on_error_stop => 0);
	$session->query_safe('SET ivorysql.compatible_mode = oracle');
	$session->query_safe('CALL s1.p.setv(42)');
	is($session->query_safe('SELECT s1.p.getv() || s1.p.total()'),
		'421', "$name, flood $flood: before");

	# a session that waits for a lock doesn't read its messages
	$session->query_until(qr/waiting/,
		"\\echo waiting\nSELECT pg_advisory_lock(1);\n");
	$node->poll_query_until('postgres',
		"SELECT count(*) = 1 FROM pg_locks WHERE locktype = 'advisory' AND NOT granted");

	$node->safe_psql('postgres', $change) if $change ne '';
	$node->safe_psql('postgres', 'CALL flood()') if $flood;
	$locker->query_safe('SELECT pg_advisory_unlock(1)');
	$locker->quit;

	$session->query('SELECT 1');
	my $result = $session->query('SELECT s1.p.getv() || s1.p.total()');
	$result = $1
	  if $session->{stderr} =~ /ERROR:\s+(.*)/;
	like($result, $expected, "$name, flood $flood: after");
	$session->quit;
}

my $discarded = qr/existing state of packages has been discarded/;

foreach my $flood (0, 1)
{
	check('no change', $flood, '', qr/^421$/);
	check('same specification',
		$flood, plisql("CREATE OR REPLACE PACKAGE s1.p $spec"), qr/^421$/);
	check('new specification',
		$flood, plisql("CREATE OR REPLACE PACKAGE s1.p $new_spec"), $discarded);
	check('new body', $flood,
		plisql("CREATE OR REPLACE PACKAGE BODY s1.p $new_body"), $discarded);
	check('other package', $flood, plisql("CREATE PACKAGE s1.q $spec"),
		qr/^421$/);
	check('unrelated type', $flood, 'CREATE TYPE s1.other AS (a int)',
		qr/^421$/);
	check(
		'collection type',
		$flood,
		"SET ivorysql.compatible_mode = oracle;\n"
		  . 'CREATE OR REPLACE TYPE s1.nums AS VARRAY(5) OF int;',
		$discarded);
	check(
		'synonym', $flood,
		"SET ivorysql.compatible_mode = oracle;\n"
		  . 'CREATE OR REPLACE PUBLIC SYNONYM syn FOR s2.t2;',
		$discarded);
	check('table instead of the synonym',
		$flood, 'CREATE TABLE s1.syn (a int)', $discarded);
	check(
		'column type', $flood,
		"SET ivorysql.compatible_mode = oracle;\n"
		  . 'ALTER TABLE s2.t1 ALTER a TYPE text;',
		$discarded);
	check('other column', $flood, 'ALTER TABLE s2.t1 ADD b text',
		qr/^421$/);
	check('dropped package', $flood,
		"SET ivorysql.compatible_mode = oracle;\nDROP PACKAGE s1.p;",
		qr/s1\.p\.getv/);
	check('catalog rewritten', $flood,
		'VACUUM FULL pg_package; VACUUM FULL pg_package_body; VACUUM FULL pg_type; VACUUM FULL pg_synonym;',
		qr/^421$/);
}

# A package without variables has no state to be discarded
$node->safe_psql('postgres',
	plisql('CREATE PACKAGE s1.fn IS FUNCTION f RETURN int; END;'));
$node->safe_psql(
	'postgres',
	plisql(
		'CREATE FUNCTION s1.caller RETURN int IS BEGIN RETURN s1.fn.f; END;'));
foreach my $flood (0, 1)
{
	$node->safe_psql(
		'postgres',
		plisql(
			'CREATE OR REPLACE PACKAGE BODY s1.fn IS FUNCTION f RETURN int IS BEGIN RETURN 1; END; END;'
		));
	my $session = $node->background_psql('postgres');
	$session->query_safe('SET ivorysql.compatible_mode = oracle');
	$session->query_safe('PREPARE q AS SELECT s1.fn.f()');
	my $query = 'SELECT s1.fn.f(), s1.caller();';
	is($session->query_safe("$query EXECUTE q"),
		"1|1\n1", "no variables, flood $flood: before");
	$node->safe_psql(
		'postgres',
		plisql(
			'CREATE OR REPLACE PACKAGE BODY s1.fn IS FUNCTION f RETURN int IS BEGIN RETURN 2; END; END;'
		));
	$node->safe_psql('postgres', 'CALL flood()') if $flood;
	is($session->query_safe("$query EXECUTE q"),
		"2|2\n2", "no variables, flood $flood: after");
	$session->quit;
}

# Two sessions change different tables that the same package uses
recreate();
$node->safe_psql('postgres', plisql(
		'CREATE PACKAGE s1.two IS x s2.t1.a%TYPE; y s2.t2.a%TYPE; END;'));
my $first = $node->background_psql('postgres');
my $second = $node->background_psql('postgres');
$_->query_safe('SET ivorysql.compatible_mode = oracle') for ($first, $second);
$first->query_safe('BEGIN');
$first->query_safe('ALTER TABLE s2.t1 ALTER a TYPE text');
$second->query_until(qr/waiting/,
	"\\echo waiting\nALTER TABLE s2.t2 ALTER a TYPE text;\n");
$node->poll_query_until('postgres',
	"SELECT count(*) = 1 FROM pg_locks WHERE locktype = 'object' AND NOT granted");
$first->query_safe('COMMIT');
$second->query_safe('SELECT 1');
is( $node->safe_psql(
		'postgres',
		"SELECT string_agg(atttypid::regtype::text, ' ') FROM pg_attribute WHERE attrelid IN ('s2.t1'::regclass, 's2.t2'::regclass) AND attname = 'a'"
	),
	'text text',
	'concurrent changes of two tables');
$first->quit;
$second->quit;

# The extreme case: a reset whenever messages are read.  Only builds with
# assertions have it.
SKIP:
{
	skip 'needs a build with assertions', 1
	  if $node->safe_psql('postgres', 'SHOW debug_assertions') ne 'on';
	recreate();
	is( $node->safe_psql(
			'postgres', q{
SET ivorysql.compatible_mode = oracle;
CALL s1.p.setv(42);
SET debug_discard_caches = 1;
SELECT s1.p.getv() || s1.p.total();
CALL s1.p.setv(43);
SELECT s1.p.getv() || s1.p.total();
}),
		"421\n432",
		'debug_discard_caches');
}

# A package is replaced while a block that uses it is compiled.  The block must
# not mix types of both versions.
SKIP:
{
	skip 'Injection points not supported by this build', 1
	  if ($ENV{enable_injection_points} // '') ne 'yes'
	  || !$node->check_extension('injection_points');

	$node->safe_psql('postgres',
		'CREATE EXTENSION injection_points; CREATE TABLE race (a text);');
	$node->safe_psql(
		'postgres',
		plisql(
			"CREATE PACKAGE race_p IS TYPE r IS RECORD (a int);"
			  . " TYPE t IS TABLE OF r; PROCEDURE p(x t); END;"));
	$node->safe_psql(
		'postgres',
		plisql(
			"CREATE PACKAGE BODY race_p IS PROCEDURE p(x t) IS BEGIN"
			  . " INSERT INTO race VALUES ('old ' || x(1).a); END; END;"));

	my $session = $node->background_psql('postgres');
	$session->query_safe(
		"SELECT injection_points_set_local();"
		  . " SELECT injection_points_attach('plisql-compile-uses-package', 'wait');"
	);
	$session->query_until(
		qr/started/,
		"\\echo started\n"
		  . "SET ivorysql.compatible_mode = oracle;\n"
		  . "DO LANGUAGE plisql \$\$ DECLARE v race_p.r; w race_p.t;"
		  . " BEGIN v.a := 1; w := race_p.t(v); race_p.p(w); END; \$\$;\n");
	$node->wait_for_event('client backend', 'plisql-compile-uses-package');

	$node->safe_psql(
		'postgres',
		plisql(
			"CREATE OR REPLACE PACKAGE race_p IS TYPE r IS RECORD (b int, a int);"
			  . " TYPE t IS TABLE OF r; PROCEDURE p(x t); END;"));
	$node->safe_psql(
		'postgres',
		plisql(
			"CREATE OR REPLACE PACKAGE BODY race_p IS PROCEDURE p(x t) IS BEGIN"
			  . " INSERT INTO race VALUES ('new ' || x(1).a); END; END;"));
	$node->safe_psql('postgres',
		"SELECT injection_points_detach('plisql-compile-uses-package');"
		  . " SELECT injection_points_wakeup('plisql-compile-uses-package');");
	$session->quit;
	is($node->safe_psql('postgres', 'SELECT a FROM race'),
		'new 1', 'a block is compiled again if its package is replaced');
}

$node->stop;
done_testing();
