# Copyright (c) 2026-2027, IvorySQL Global Development Team

# PL/iSQL code runs in Oracle mode, whatever the mode of its caller is.  This
# matters for processes without a client: a subscriber of logical replication must
# run triggers, constraints, default values and index expressions in PL/iSQL, and
# so must autovacuum.

use strict;
use warnings FATAL => 'all';

use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More;

my @extra = (extra => [ '-m', 'oracle', '-C', 'interchange' ]);
my $publisher = PostgreSQL::Test::Cluster->new('publisher');
$publisher->init(allows_streaming => 'logical', @extra);
# Stream each change at once, for the parallel apply workers
$publisher->append_conf('postgresql.conf',
	'debug_logical_replication_streaming = immediate');
$publisher->start;
my $subscriber = PostgreSQL::Test::Cluster->new('subscriber');
$subscriber->init(@extra);
$subscriber->append_conf(
	'postgresql.conf', q{
autovacuum_naptime = 1s
ivorysql.scheduler = on
ivorysql.scheduler_databases = 'postgres'
ivorysql.scheduler_poll_interval = 1
});
$subscriber->start;

sub ora_sql
{
	my ($node, $sql) = @_;
	return $node->safe_psql('postgres', $sql, connect_to_oraport => 1);
}

$publisher->safe_psql('postgres', "SET ivorysql.compatible_mode = oracle;
CREATE TABLE emp (id number PRIMARY KEY, name varchar2(50));
INSERT INTO emp VALUES (1, 'copied')");

# Everything uses names and types that only Oracle mode knows.
my $objects = q{
CREATE FUNCTION twice(n number) RETURN number DETERMINISTIC IS
  v number;
BEGIN
  SELECT NVL(n, 0) * 2 INTO v FROM dual;
  RETURN v;
END;
/
ALTER FUNCTION twice(number) IMMUTABLE;
CREATE PACKAGE checks IS
  FUNCTION is_good(n number) RETURN boolean;
END;
/
CREATE PACKAGE BODY checks IS
  FUNCTION is_good(n number) RETURN boolean IS
  BEGIN
    RETURN DECODE(n, 13, 'N', 'Y') = 'Y';
  END;
END;
/
CREATE DOMAIN small AS number CHECK (twice(value) < 100);
CREATE TABLE emp (
  id small PRIMARY KEY CHECK (twice(id) > 0),
  name varchar2(50),
  def number DEFAULT twice(21),
  gen number GENERATED ALWAYS AS (twice(id)) STORED,
  CONSTRAINT emp_good CHECK (checks.is_good(id))
);
CREATE INDEX emp_twice ON emp (twice(id));
CREATE TABLE emp_log (line varchar2(100));
CREATE TRIGGER emp_always BEFORE INSERT ON emp FOR EACH ROW
BEGIN
  :new.name := INITCAP(:new.name) || twice(:new.id);
END;
/
ALTER TABLE emp ENABLE ALWAYS TRIGGER emp_always;
CREATE TRIGGER emp_replica AFTER INSERT ON emp FOR EACH ROW
DECLARE
  n number;
BEGIN
  SELECT COUNT(*) INTO n FROM dual;
  INSERT INTO emp_log VALUES ('replica ' || n || ' ' || :new.id);
END;
/
ALTER TABLE emp ENABLE REPLICA TRIGGER emp_replica;
CREATE FUNCTION emp_function() RETURNS trigger LANGUAGE plisql AS $$
DECLARE
  n number;
BEGIN
  SELECT NVL(MAX(twice(NEW.id)), 0) INTO n FROM dual;
  INSERT INTO emp_log VALUES ('function ' || n);
  RETURN NEW;
END;
$$;
/
CREATE TRIGGER emp_function AFTER INSERT OR UPDATE ON emp FOR EACH ROW EXECUTE FUNCTION emp_function();
ALTER TABLE emp ENABLE ALWAYS TRIGGER emp_function;
-- The mode of SQL and PL/pgSQL functions is the one of the caller, unless they
-- have their own.
CREATE FUNCTION sql_function(n number) RETURNS number LANGUAGE sql
  SET ivorysql.compatible_mode = oracle AS 'SELECT NVL(n, 0) + 1 FROM dual';
/
CREATE FUNCTION plpgsql_function(n number) RETURNS number LANGUAGE plpgsql
  SET ivorysql.compatible_mode = oracle
  AS 'DECLARE v number; BEGIN SELECT NVL(n, 0) + 1 INTO v FROM dual; RETURN v; END;';
/
ALTER TABLE emp ADD CHECK (sql_function(id) > 1), ADD CHECK (plpgsql_function(id) > 1);
};
ora_sql($subscriber, $objects);

my $rows = 'SELECT id, name, def, gen FROM emp ORDER BY id';
my $log = 'SELECT line FROM emp_log ORDER BY line COLLATE "C"';
my $connstr = $publisher->connstr . ' dbname=postgres';
$publisher->safe_psql('postgres', 'CREATE PUBLICATION pub FOR TABLE emp');

# the initial copy
$subscriber->safe_psql('postgres',
	"CREATE SUBSCRIPTION sub CONNECTION '$connstr' PUBLICATION pub WITH (streaming = off)");
$subscriber->wait_for_subscription_sync($publisher, 'sub');
is($subscriber->safe_psql('postgres', $rows), '1|Copied2|42|2', 'table synchronization');

# the apply worker
ora_sql($publisher, q{INSERT INTO emp VALUES (2, 'applied'); UPDATE emp SET id = 3 WHERE id = 1;});
$publisher->wait_for_catchup('sub');
is( $subscriber->safe_psql('postgres', $rows),
	"2|Applied4|42|4\n3|copied|42|6", 'apply worker');

# a parallel apply worker
my $offset = -s $subscriber->logfile;
$subscriber->safe_psql('postgres', 'ALTER SUBSCRIPTION sub SET (streaming = parallel)');
$subscriber->append_conf('postgresql.conf', 'log_min_messages = debug1');
$subscriber->reload;
ora_sql($publisher, q{INSERT INTO emp VALUES (4, 'parallel');});
$publisher->wait_for_catchup('sub');
is( $subscriber->safe_psql('postgres', "$rows OFFSET 2"),
	'4|Parallel8|42|8', 'parallel apply worker');
$subscriber->wait_for_log(
	qr/finished processing the STREAM COMMIT command/, $offset);

is( $subscriber->safe_psql('postgres', $log),
	"function 2\nfunction 4\nfunction 6\nfunction 8\nreplica 1 1\nreplica 1 2\nreplica 1 4",
	'triggers');

# A constraint is still checked.
$subscriber->safe_psql('postgres', 'ALTER SUBSCRIPTION sub SET (disable_on_error = true)');
$offset = -s $subscriber->logfile;
ora_sql($publisher, q{INSERT INTO emp VALUES (13, 'bad');});
$subscriber->wait_for_log(
	qr/new row for relation "emp" violates check constraint "emp_good"/, $offset);
$subscriber->poll_query_until('postgres', 'SELECT NOT subenabled FROM pg_subscription');
$subscriber->safe_psql('postgres',
	'ALTER SUBSCRIPTION sub SET (slot_name = NONE); DROP SUBSCRIPTION sub');

# A session in PostgreSQL mode, whose mode stays as it is
is( $subscriber->safe_psql(
		'postgres', q{INSERT INTO emp(id, name) VALUES (5, 'port');
SELECT name, def, gen FROM emp WHERE id = 5;
SHOW ivorysql.compatible_mode}),
	"Port10|42|10\npg", 'session of the PostgreSQL port');
my ($rc, $stdout, $stderr) = $subscriber->psql('postgres',
	q{INSERT INTO emp(id) VALUES (13);});
like($stderr, qr/violates check constraint "emp_good"/, 'constraint in this session');
is( $subscriber->safe_psql('postgres',
		q{\set ON_ERROR_STOP 0
INSERT INTO emp(id) VALUES (13);
SHOW ivorysql.compatible_mode;}),
	'pg', 'mode after an error');

# a job of DBMS_SCHEDULER
ora_sql($subscriber, q{
BEGIN
  dbms_scheduler.create_job(job_name => 'emp_job', job_type => 'PLSQL_BLOCK',
    job_action => 'BEGIN INSERT INTO emp(id, name) VALUES (twice(3), ''job''); END;',
    enabled => TRUE);
END;
});
ok( $subscriber->poll_query_until(
		'postgres',
		q{SELECT count(*) = 1 FROM emp WHERE id = 6 AND name = 'Job12' AND def = 42 AND gen = 12}),
	'job of DBMS_SCHEDULER');

# autovacuum evaluates the expressions of an index
ora_sql($subscriber, q{
CREATE TABLE vac (a number) WITH (autovacuum_analyze_threshold = 1, autovacuum_analyze_scale_factor = 0);
CREATE INDEX vac_twice ON vac (twice(a));
INSERT INTO vac SELECT level FROM dual CONNECT BY level <= 100;
});
ok( $subscriber->poll_query_until(
		'postgres', q{SELECT count(*) = 1 FROM pg_stats WHERE tablename = 'vac_twice'}),
	'autovacuum');

$subscriber->stop;
$publisher->stop;
done_testing();
