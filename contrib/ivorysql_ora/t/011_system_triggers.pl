# Copyright (c) 2026-2027, IvorySQL Global Development Team

# Triggers ON SCHEMA and ON DATABASE: what needs more than one session, or the
# port of PostgreSQL

use strict;
use warnings FATAL => 'all';

use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More;

my %ora = (connect_to_oraport => 1);

my $node = PostgreSQL::Test::Cluster->new('system_triggers');
$node->init(allows_streaming => 1);
$node->start;

#
# Triggers for DDL fire on both ports.  The body is code of Oracle mode, whatever
# the session has set.
#
$node->safe_psql(
	'postgres', q{
	CREATE ROLE ann LOGIN;
	CREATE SCHEMA ann AUTHORIZATION ann;
	SET ROLE ann;
	SET search_path = ann;
	CREATE TABLE log (id int GENERATED ALWAYS AS IDENTITY, d date, msg varchar2(1000));
	CREATE TRIGGER logger AFTER DDL ON SCHEMA WHEN ('' IS NULL AND ora_dict_obj_name NOT LIKE 'X%')
	DECLARE
	  texts ora_name_list_t;
	  n PLS_INTEGER := ora_sql_txt(texts);
	  day date := to_date('02.03.2025', 'DD.MM.YYYY');
	  txt varchar2(1000);
	BEGIN
	  FOR i IN 1 .. n LOOP txt := txt || texts(i); END LOOP;
	  IF '' IS NOT NULL THEN RAISE EXCEPTION 'wrong mode'; END IF;
	  INSERT INTO log (d, msg) VALUES (day,
	    ora_dict_obj_type || ' ' || ora_dict_obj_name || ' ' || 7 / 2 || ' ' || txt);
	END;
/
	CREATE TABLE one (a number);
}, %ora);
$node->safe_psql(
	'postgres', q{
	SET ROLE ann;
	SET datestyle = german;
	SET search_path = ann;
	CREATE TABLE two (a int, b text DEFAULT '');
	CREATE TABLE "Three" (a int);
	CREATE TABLE "FOUR" (a int);
	CREATE TABLE xfive (a int);
	CREATE FUNCTION f() RETURNS void LANGUAGE plpgsql
	  AS $$ BEGIN CREATE TABLE again (a int); DROP TABLE again; END $$;
	SELECT f();
	SELECT f();
	DO $$ BEGIN EXECUTE 'DROP TABLE two'; END $$;
});
my $log = q{SELECT to_char(d, 'YYYY-MM-DD'), msg FROM ann.log ORDER BY id};
is($node->safe_psql('postgres', $log, %ora), q{2025-03-02|TABLE ONE 3.5 CREATE TABLE one (a number)
2025-03-02|TABLE TWO 3.5 CREATE TABLE two (a int, b text DEFAULT '')
2025-03-02|TABLE Three 3.5 CREATE TABLE "Three" (a int)
2025-03-02|TABLE four 3.5 CREATE TABLE "FOUR" (a int)
2025-03-02|FUNCTION F 3.5 CREATE FUNCTION f() RETURNS void LANGUAGE plpgsql
	  AS $$ BEGIN CREATE TABLE again (a int); DROP TABLE again; END $$
2025-03-02|TABLE AGAIN 3.5 CREATE TABLE again (a int)
2025-03-02|TABLE AGAIN 3.5 DROP TABLE again
2025-03-02|TABLE AGAIN 3.5 CREATE TABLE again (a int)
2025-03-02|TABLE AGAIN 3.5 DROP TABLE again
2025-03-02|TABLE TWO 3.5 DROP TABLE two},
	'triggers fire on both ports');

# Another session sees at once that there is a trigger, and that it is gone
my $session = $node->background_psql('postgres', on_error_stop => 0);
$session->query_safe('CREATE TEMPORARY TABLE before (a int)');
$node->safe_psql(
	'postgres', q{
	CREATE TRIGGER public.stop BEFORE CREATE ON DATABASE
	CALL raise_application_error(-20001, 'no new objects')
/
}, %ora);
my ($ret, $stdout, $stderr) =
  $node->psql('postgres', 'CREATE TEMPORARY TABLE t (a int)');
like($stderr, qr/no new objects/, 'a new session');
$session->query('CREATE TEMPORARY TABLE t (a int)');
like($session->{stderr}, qr/no new objects/, 'a session that was there before');
$session->{stderr} = '';
$node->safe_psql('postgres', 'DROP TRIGGER public.stop', %ora);
$session->query_safe('CREATE TEMPORARY TABLE t (a int)');
$session->quit;

#
# Databases, tablespaces and subscriptions: an error afterwards could not undo
# everything, so there are only BEFORE triggers
#
$node->safe_psql(
	'postgres', q{
	CREATE TRIGGER public.before BEFORE DDL ON DATABASE
	BEGIN RAISE INFO 'before % % %', ora_sysevent, ora_dict_obj_type, ora_dict_obj_name; END;
/
	CREATE TRIGGER public.after AFTER DDL ON DATABASE
	CALL raise_application_error(-20001, 'after')
/
}, %ora);
my $directory = $node->basedir . '/space';
mkdir $directory or die "could not create $directory: $!";
for my $case (
	[ "CREATE TABLESPACE space LOCATION '$directory'", 'CREATE TABLESPACE SPACE' ],
	[ 'CREATE DATABASE db', 'CREATE DATABASE DB' ],
	[ 'ALTER DATABASE db SET TABLESPACE space', 'ALTER DATABASE DB' ],
	[ 'DROP DATABASE db', 'DROP DATABASE DB' ],
	[ 'DROP TABLESPACE space', 'DROP TABLESPACE SPACE' ],
	[
		q{CREATE SUBSCRIPTION sub CONNECTION 'dbname=none' PUBLICATION p WITH (connect = false)},
		'CREATE SUBSCRIPTION SUB'
	],
	[ 'ALTER SUBSCRIPTION sub SET (slot_name = NONE)', 'ALTER SUBSCRIPTION SUB' ],
	[ 'DROP SUBSCRIPTION sub', 'DROP SUBSCRIPTION SUB' ])
{
	($ret, $stdout, $stderr) = $node->psql('postgres', $case->[0]);
	is($ret, 0, "$case->[1]: no AFTER trigger");
	like($stderr, qr/INFO:  before \Q$case->[1]\E$/m,
		"$case->[1]: BEFORE trigger");
}
is( $node->safe_psql(
		'postgres',
		q{SELECT count(*) FROM pg_tablespace WHERE spcname = 'space'
		  UNION ALL SELECT count(*) FROM pg_database WHERE datname = 'db'}),
	"0\n0",
	'nothing is left in the catalogs');
is(scalar(() = glob("$directory/*")), 0, 'nor in the directory');
($ret, $stdout, $stderr) =
  $node->psql('postgres', 'ALTER DATABASE template1 CONNECTION LIMIT 7');
like($stderr, qr/ORA-20001: after/, 'AFTER trigger for other changes');
is( $node->safe_psql(
		'postgres',
		q{SELECT datconnlimit FROM pg_database WHERE datname = 'template1'}),
	'-1',
	'the error has undone the change');
$node->safe_psql('postgres',
	'DROP TRIGGER public.before; DROP TRIGGER public.after', %ora);

#
# LOGON and LOGOFF
#
$node->safe_psql(
	'postgres', q{
	CREATE ROLE boss SUPERUSER LOGIN;
	CREATE ROLE bob LOGIN;
	CREATE ROLE other LOGIN;
	CREATE SCHEMA boss AUTHORIZATION boss;
	CREATE SCHEMA bob AUTHORIZATION bob;
	CREATE TABLE boss.log (id int GENERATED ALWAYS AS IDENTITY, msg varchar2(1000));
	ALTER TABLE boss.log OWNER TO boss;
	SET ROLE boss;
	CREATE TRIGGER boss.logon AFTER LOGON ON DATABASE WHEN (ora_login_user <> 'NOBODY')
	BEGIN
	  INSERT INTO boss.log (msg) VALUES (ora_sysevent || ' ' || ora_login_user || ' ' || current_user
	    || to_char(SYSDATE, ' CC') || ora_dict_obj_name || ora_client_ip_address);
	  EXECUTE IMMEDIATE 'ALTER SESSION SET nls_date_format = ''YYYY'' CURRENT_SCHEMA = bob';
	  EXECUTE IMMEDIATE 'SET work_mem = ''111kB''';
	  EXECUTE IMMEDIATE 'SET LOCAL maintenance_work_mem = ''2222kB''';
	END;
/
	CREATE TRIGGER boss.logoff BEFORE LOGOFF ON DATABASE
	BEGIN
	  INSERT INTO boss.log (msg) VALUES (ora_sysevent || ' ' || ora_login_user || ' ' || current_user
	    || to_char(SYSDATE, ' CC'));
	END;
/
}, %ora);
my $boss = '--username=boss';
my $bob = '--username=bob';

# Execute commands in a session without the triggers
sub admin
{
	my ($sql) = @_;
	local $ENV{PGOPTIONS} = '-c event_triggers=off';

	return $node->safe_psql('postgres', $sql, %ora);
}

# Wait for so many entries in the log, take them, and empty it
sub read_log
{
	my ($wait_for) = @_;
	local $ENV{PGOPTIONS} = '-c event_triggers=off';

	$node->poll_query_until('postgres',
		"SELECT count(*) >= $wait_for FROM boss.log")
	  or die 'timed out';
	my $result = $node->safe_psql('postgres',
		q{SELECT msg FROM boss.log ORDER BY id; DELETE FROM boss.log});
	return $result;
}
read_log(0);

my $settings = q{SELECT current_user, current_setting('search_path'),
	current_setting('nls_date_format'), current_setting('work_mem'),
	current_setting('maintenance_work_mem') <> '2222kB'};
for my $port ('PostgreSQL', 'Oracle')
{
	my %args = ($port eq 'Oracle') ? %ora : ();

	is( $node->safe_psql(
			'postgres', $settings,
			extra_params => [$bob], %args),
		'bob|bob, public|YYYY|111kB|t',
		"$port port: settings that the trigger changed stay");
	is(read_log(2), "LOGON BOB boss 21\nLOGOFF BOB boss 21",
		"$port port: both fire once");
}
is( $node->safe_psql(
		'postgres',
		q{RESET nls_date_format; SHOW nls_date_format; RESET ALL; SHOW work_mem; SHOW search_path},
		extra_params => [$bob], %ora),
	"YYYY-MM-DD\n4MB\n\"\$user\", public",
	'RESET brings back the values from before the trigger');
read_log(2);

# The triggers leave nothing open behind
sub state_of
{
	my ($where) = @_;
	local $ENV{PGOPTIONS} = '-c event_triggers=off';

	$node->poll_query_until('postgres',
		"SELECT count(*) = 1 FROM pg_stat_activity WHERE $where AND state = 'idle'")
	  or die 'timed out';
	return $node->safe_psql('postgres',
		qq{SELECT xact_start IS NULL, backend_xmin IS NULL, backend_xid IS NULL,
		  (SELECT count(*) FROM pg_locks l WHERE l.pid = a.pid)
		  FROM pg_stat_activity a WHERE $where});
}
my $idle = $node->background_psql('postgres', extra_params => [$bob]);
is(state_of(q{usename = 'bob'}), 't|t|t|0', 'no transaction after LOGON');
is(read_log(1), 'LOGON BOB boss 21', 'LOGON is committed');

# An open transaction is rolled back, also if the session has another user now
$idle->query_safe('BEGIN; SET SESSION AUTHORIZATION bob; CREATE TABLE bob.gone (a int)');
$idle->quit;
is(read_log(1), 'LOGOFF BOB boss 21', 'LOGOFF in a transaction');
is(admin(q{SELECT to_regclass('bob.gone') IS NULL}),
	't', 'the transaction was rolled back');

# A client that disappears, while the server looks for lost connections
$idle = $node->background_psql('postgres', extra_params => [$bob], on_error_stop => 0);
$idle->query_safe(q{SET client_connection_check_interval = '10ms'; SELECT pg_sleep(0.05)});
read_log(1);
$idle->{run}->kill_kill;
is(read_log(1), 'LOGOFF BOB boss 21', 'LOGOFF of a client that was killed');

# pg_terminate_backend() doesn't fire it
$idle = $node->background_psql('postgres', extra_params => [$bob], on_error_stop => 0);
my $pid = $idle->query_safe('SELECT pg_backend_pid()');
admin("SELECT pg_terminate_backend($pid, 60000)");
$idle->{run}->kill_kill;
is(read_log(1), 'LOGON BOB boss 21', 'no LOGOFF after pg_terminate_backend()');

# Only for sessions of clients
$node->safe_psql('postgres', q{SET debug_parallel_query = regress; SELECT count(*) FROM pg_class},
	extra_params => [$bob]);
$node->command_ok(
	[
		'psql', '--no-psqlrc', '--command' => 'IDENTIFY_SYSTEM',
		$node->connstr('postgres') . ' replication=database'
	],
	'replication connection');
is(read_log(2), "LOGON BOB boss 21\nLOGOFF BOB boss 21",
	'not for parallel workers and WAL senders');

# A loop in LOGOFF ends with pg_terminate_backend()
admin(q{
	CREATE OR REPLACE TRIGGER boss.logoff BEFORE LOGOFF ON DATABASE WHEN (ora_login_user = 'BOB')
	BEGIN LOOP PERFORM pg_sleep(0.01); END LOOP; END;
/
});
read_log(0);
$idle = $node->background_psql('postgres', extra_params => [$bob]);
$pid = $idle->query_safe('SELECT pg_backend_pid()');
$idle->quit;
{
	local $ENV{PGOPTIONS} = '-c event_triggers=off';
	$node->poll_query_until('postgres',
		"SELECT query LIKE 'LOGOFF trigger boss.logoff%' FROM pg_stat_activity WHERE pid = $pid")
	  or die 'timed out';
	is(admin("SELECT pg_terminate_backend($pid, 60000)"),
		't',
		'pg_terminate_backend() ends a LOGOFF trigger');
}

# An error there is only logged
my $offset = -s $node->logfile;
admin(q{
	CREATE OR REPLACE TRIGGER boss.logoff BEFORE LOGOFF ON DATABASE WHEN (ora_login_user = 'BOB')
	BEGIN RAISE_APPLICATION_ERROR(-20001, 'stay here'); END;
/
});
($ret, $stdout, $stderr) =
  $node->psql('postgres', 'SELECT 1', extra_params => [$bob]);
is("$ret|$stdout|$stderr", '0|1|', 'the client does not see an error in LOGOFF');
$node->wait_for_log(
	qr/WARNING:  (?:[0-9A-Z]{5}: )?LOGOFF trigger boss.logoff failed: ORA-20001: stay here/,
	$offset);
admin('DROP TRIGGER boss.logoff');
read_log(0);

#
# Errors in LOGON
#
admin(q{
	CREATE OR REPLACE TRIGGER boss.logon AFTER LOGON ON DATABASE
	BEGIN
	  INSERT INTO boss.log (msg) VALUES ('undone');
	  EXECUTE IMMEDIATE 'ALTER SESSION SET nls_date_format = ''YYYY'' CURRENT_SCHEMA = bob';
	  EXECUTE IMMEDIATE 'SET work_mem = ''111kB''';
	  RAISE_APPLICATION_ERROR(-20002, 'nobody gets in');
	END;
/
	CREATE TRIGGER boss.next AFTER LOGON ON DATABASE
	BEGIN INSERT INTO boss.log (msg) VALUES ('next ' || ora_login_user); END;
/
	ALTER ROLE boss SET role = other;
	GRANT other TO bob;
	ALTER ROLE bob SET role = other;
});
for my $port ('PostgreSQL', 'Oracle')
{
	my %args = ($port eq 'Oracle') ? %ora : ();

	($ret, $stdout, $stderr) =
	  $node->psql('postgres', 'SELECT 1', extra_params => [$bob], %args);
	is($ret, 2, "$port port: an error in LOGON ends the session");
	like($stderr, qr/FATAL:  ORA-20002: nobody gets in/,
		"$port port: the client gets the error");
	($ret, $stdout, $stderr) =
	  $node->psql('postgres', $settings, extra_params => [$boss], %args);
	is("$ret|$stdout", '0|other|"$user", public|YYYY-MM-DD|4MB|t',
		"$port port: a superuser gets in, without the settings of the trigger");
	like(
		$stderr,
		qr/WARNING:  LOGON trigger boss.logon failed: ORA-20002: nobody gets in/,
		"$port port: he gets a warning");
}
is(read_log(2), "next BOSS\nnext BOSS",
	'after the error the next trigger fires');
{
	local $ENV{PGOPTIONS} = '-c event_triggers=off';
	($ret, $stdout, $stderr) =
	  $node->psql('postgres', 'SELECT 1', extra_params => [$boss]);
	is("$ret|$stdout|$stderr", '0|1|', 'a superuser can turn the triggers off');
	($ret, $stdout, $stderr) =
	  $node->psql('postgres', 'SELECT 1', extra_params => [$bob]);
	like($stderr, qr/permission denied to set parameter "event_triggers"/,
		'others cannot');
}
admin(q{
	ALTER ROLE boss RESET role;
	ALTER ROLE bob RESET role;
	DROP TRIGGER boss.next;
});

# The time that the trigger may take
admin(q{
	CREATE OR REPLACE TRIGGER boss.logon AFTER LOGON ON DATABASE
	BEGIN
	  PERFORM pg_sleep(1000);
	EXCEPTION WHEN OTHERS THEN
	  NULL;
	END;
/
});
{
	local $ENV{PGOPTIONS} = '-c statement_timeout=100ms';
	($ret, $stdout, $stderr) =
	  $node->psql('postgres', 'SELECT 1', extra_params => [$bob]);
	like($stderr, qr/FATAL:  canceling statement due to statement timeout/,
		'a timeout keeps the user out');
	($ret, $stdout, $stderr) =
	  $node->psql('postgres', 'SELECT 1', extra_params => [$boss]);
	is("$ret|$stdout", '0|1', 'but not a superuser');
	like(
		$stderr,
		qr/WARNING:  LOGON trigger boss.logon failed: canceling statement due to statement timeout/,
		'he gets a warning');
}

# The same for a cancel
{
	my ($out, $err) = ('', '');
	my $client = IPC::Run::start(
		[
			'psql', '--no-psqlrc', '--no-align', '--tuples-only', $boss,
			'--dbname' => $node->connstr('postgres'),
			'--command' => 'SELECT 1'
		],
		'>' => \$out,
		'2>' => \$err);
	local $ENV{PGOPTIONS} = '-c event_triggers=off';
	$node->poll_query_until('postgres',
		q{SELECT count(*) = 1 FROM pg_stat_activity
		  WHERE query LIKE 'LOGON trigger boss.logon%' AND wait_event = 'PgSleep'})
	  or die 'timed out';
	admin(q{SELECT pg_cancel_backend(pid) FROM pg_stat_activity WHERE query LIKE 'LOGON trigger%'});
	$client->finish;
	is($out, "1\n", 'a superuser gets in after a cancel');
	like(
		$err,
		qr/WARNING:  LOGON trigger boss.logon failed: canceling statement due to user request/,
		'he gets a warning');
}

# WHEN finds names as the body does, and the settings of a function there don't
# stay
admin(q{
	CREATE TABLE boss.place AS SELECT 'trigger' AS name;
	CREATE TABLE bob.place AS SELECT 'session' AS name;
	GRANT SELECT ON bob.place TO PUBLIC;
	CREATE FUNCTION boss.place() RETURN varchar2 AUTHID CURRENT_USER IS
	  n varchar2(100);
	BEGIN
	  EXECUTE IMMEDIATE 'SELECT name FROM place' INTO n;
	  PERFORM set_config('work_mem', '222kB', false);
	  RETURN n || current_setting('ivorysql.compatible_mode');
	END;
/
	CREATE OR REPLACE TRIGGER boss.logon AFTER LOGON ON DATABASE WHEN (boss.place() = 'triggeroracle')
	BEGIN EXECUTE IMMEDIATE 'SET nls_date_format = ''' || place() || ''''; END;
/
	CREATE OR REPLACE TRIGGER boss.logoff BEFORE LOGOFF ON DATABASE WHEN (boss.place() = 'triggeroracle')
	BEGIN INSERT INTO log (msg) VALUES (place()); END;
/
});
read_log(0);
for my $port ('PostgreSQL', 'Oracle')
{
	my %args = ($port eq 'Oracle') ? %ora : ();
	local $ENV{PGOPTIONS} = '-c search_path=bob';

	is( $node->safe_psql(
			'postgres',
			q{SELECT current_setting('nls_date_format'), current_setting('search_path')},
			extra_params => [$bob], %args),
		'triggeroracle|bob',
		"$port port: names in WHEN and in the body of LOGON");
}
is(read_log(2), "triggeroracle\ntriggeroracle", 'the same for LOGOFF');
admin(q{
	CREATE OR REPLACE TRIGGER boss.logon AFTER LOGON ON DATABASE WHEN (boss.place() = 'triggeroracle')
	BEGIN NULL; END;
/
	DROP TRIGGER boss.logoff;
});
is( $node->safe_psql(
		'postgres', 'SHOW work_mem', extra_params => [$bob]),
	'4MB',
	'settings of a function in WHEN do not stay');

# It can't change who the user is
for my $command ('SET ROLE other', 'SET SESSION AUTHORIZATION bob', 'RESET ROLE')
{
	admin(qq{
	CREATE OR REPLACE TRIGGER boss.logon AFTER LOGON ON DATABASE
	BEGIN EXECUTE IMMEDIATE '$command'; END;
/
});
	($ret, $stdout, $stderr) = $node->psql(
		'postgres',
		'SELECT session_user, current_user',
		extra_params => [$boss]);
	is($stdout, 'boss|boss', "$command in LOGON");
	like($stderr, qr/cannot set parameter/, "$command is an error");
}

# A transaction of its own can write even if the login fails
admin(q{
	CREATE OR REPLACE TRIGGER boss.logon AFTER LOGON ON DATABASE
	DECLARE
	  PRAGMA AUTONOMOUS_TRANSACTION;
	BEGIN
	  INSERT INTO boss.log (msg) VALUES ('rejected ' || ora_login_user);
	  COMMIT;
	  RAISE_APPLICATION_ERROR(-20003, 'rejected');
	END;
/
});
read_log(0);
($ret, $stdout, $stderr) =
  $node->psql('postgres', 'SELECT 1', extra_params => [$bob]);
is($ret, 2, 'login is rejected');
is(read_log(1), 'rejected BOB', 'the autonomous transaction stays');

#
# ON SCHEMA: only for the owner of the schema, and not for one who takes it over
#
admin(q{
	DROP TRIGGER boss.logon;
	GRANT INSERT ON boss.log TO bob;
	GRANT USAGE ON SCHEMA boss TO bob;
	REVOKE other FROM bob;
	GRANT bob TO other;
	ALTER ROLE other SET role = bob;
	SET ROLE bob;
	CREATE TRIGGER bob.mine AFTER LOGON ON bob.SCHEMA
	BEGIN INSERT INTO boss.log (msg) VALUES (ora_login_user || ' ' || current_user); END;
/
});
$node->safe_psql('postgres', 'SELECT 1', extra_params => ["--username=$_"])
  for qw(bob other boss);
is(read_log(1), 'BOB bob', 'the user who has logged in counts');
admin(q{
	ALTER SCHEMA bob OWNER TO boss;
	GRANT USAGE ON SCHEMA bob TO bob;
});
$node->safe_psql('postgres', 'SELECT 1', extra_params => ["--username=$_"])
  for qw(bob boss);
is(read_log(0), '', 'a trigger of the former owner does not fire');
admin('ALTER SCHEMA bob OWNER TO bob');

#
# A standby fires the same triggers, but they can't write
#
admin(q{
	DROP TRIGGER bob.mine;
	SET ROLE boss;
	CREATE TRIGGER boss.logon AFTER LOGON ON DATABASE
	BEGIN INSERT INTO boss.log (msg) VALUES ('wrote'); END;
/
});
$node->backup('backup');
my $standby = PostgreSQL::Test::Cluster->new('standby');
$standby->init_from_backup($node, 'backup', has_streaming => 1);
$standby->start;
($ret, $stdout, $stderr) =
  $standby->psql('postgres', 'SELECT 1', extra_params => [$bob]);
like(
	$stderr,
	qr/FATAL:  cannot execute INSERT in a read-only transaction/,
	'a trigger that writes keeps users out of a standby');
($ret, $stdout, $stderr) =
  $standby->psql('postgres', 'SELECT 1', extra_params => [$boss]);
is($stdout, '1', 'but not superusers');
admin(q{
	SET ROLE boss;
	CREATE OR REPLACE TRIGGER boss.logon AFTER LOGON ON DATABASE WHEN (NOT pg_is_in_recovery())
	BEGIN INSERT INTO boss.log (msg) VALUES ('wrote'); END;
/
});
$node->wait_for_replay_catchup($standby);
($ret, $stdout, $stderr) =
  $standby->psql('postgres', 'SELECT 1', extra_params => [$bob]);
is("$ret|$stdout|$stderr", '0|1|', 'with a condition they can log in');
$standby->stop;

$node->stop;
done_testing();
