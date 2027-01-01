# Copyright (c) 2026, IvorySQL Global Development Team

# Logins of users that were made with Oracle's clauses in CREATE USER and ALTER
# USER: what counts is which password the server accepts afterwards.  Also test
# that a password isn't written to the log, and that DROP USER ... CASCADE
# drops nothing if the user still has objects in another database.

use strict;
use warnings FATAL => 'all';

use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More;

if (!$use_unix_sockets)
{
	plan skip_all =>
	  "authentication tests cannot run without Unix-domain sockets";
}

my $node = PostgreSQL::Test::Cluster->new('oracle_passwords');
$node->init;
$node->append_conf('postgresql.conf', "log_statement = none\n");
$node->start;

# The administrator connects with trust, everybody else needs a password.
my $admin = $node->safe_psql('postgres', 'SELECT current_user');
$node->safe_psql('postgres', 'CREATE DATABASE other');
unlink($node->data_dir . '/pg_hba.conf');
$node->append_conf('pg_hba.conf',
	qq{local all "$admin" trust\nlocal all all scram-sha-256\n});
$node->reload;

# Run SQL on the Oracle port, as the administrator or as a user with a password.
# Returns the exit code of psql, its output and its error messages.
sub ora
{
	my ($sql, $user, $password, $dbname) = @_;
	my ($stdout, $stderr);

	local $ENV{PGPASSWORD} = $password if defined $password;
	my $ret = $node->psql(
		$dbname // 'postgres', $sql,
		stdout => \$stdout,
		stderr => \$stderr,
		connect_to_oraport => 1,
		extra_params => [ '--no-password', '--username' => $user // $admin ]);
	return ($ret, $stdout, $stderr);
}

sub admin_ok
{
	my ($sql, $name) = @_;
	my ($ret, $stdout, $stderr) = ora($sql);
	is($ret, 0, $name) or diag $stderr;
}

sub login_ok
{
	my ($user, $password, $name) = @_;
	my ($ret, $stdout, $stderr) =
	  ora('SELECT session_user', $user, $password);
	is($stdout, $user, $name) or diag $stderr;
}

sub login_fails
{
	my ($user, $password, $message, $name) = @_;
	my ($ret, $stdout, $stderr) =
	  ora('SELECT session_user', $user, $password);
	is($ret, 2, $name);
	like($stderr, $message, "$name: message");
}

my $wrong = qr/password authentication failed/;

# A password is case-sensitive, whether it is quoted or not.
admin_ok('CREATE USER regress_pw_a IDENTIFIED BY Tiger', 'create a user');
login_ok('regress_pw_a', 'Tiger', 'password as written');
login_fails('regress_pw_a', 'tiger', $wrong, 'password in lower case');
login_fails('regress_pw_a', 'TIGER', $wrong, 'password in upper case');

# Special characters, and more than the 63 characters of a name
admin_ok(q{CREATE USER regress_pw_b IDENTIFIED BY "a b'c\d$e"},
	'password with special characters');
login_ok('regress_pw_b', q{a b'c\d$e}, 'login with special characters');

my $long = 'P' x 100;
admin_ok("CREATE USER regress_pw_c IDENTIFIED BY $long", 'long password');
login_ok('regress_pw_c', $long, 'login with the long password');
login_fails('regress_pw_c', substr($long, 0, 63),
	$wrong, 'start of the long password');

# ACCOUNT LOCK keeps the password.
admin_ok('ALTER USER regress_pw_c ACCOUNT LOCK', 'lock');
login_fails('regress_pw_c', $long, qr/is not permitted to log in/,
	'locked user');
admin_ok('ALTER USER regress_pw_c ACCOUNT UNLOCK', 'unlock');
login_ok('regress_pw_c', $long, 'unlocked user');
admin_ok('ALTER USER regress_pw_c ACCOUNT LOCK IDENTIFIED BY New1',
	'lock with a new password');
login_fails('regress_pw_c', 'New1', qr/is not permitted to log in/,
	'locked user with the new password');
admin_ok('ALTER USER regress_pw_c ACCOUNT UNLOCK', 'unlock again');
login_ok('regress_pw_c', 'New1', 'new password');
login_fails('regress_pw_c', $long, $wrong, 'old password');

# REPLACE needs the old password, and a failure changes nothing.
my ($ret, $stdout, $stderr) = ora(
	'ALTER USER regress_pw_a IDENTIFIED BY Lion REPLACE Wrong',
	'regress_pw_a', 'Tiger');
isnt($ret, 0, 'REPLACE with a wrong password');
login_fails('regress_pw_a', 'Lion', $wrong, 'password after that');
login_ok('regress_pw_a', 'Tiger', 'still the old password');
($ret, $stdout, $stderr) = ora(
	'ALTER USER regress_pw_a IDENTIFIED BY Lion REPLACE Tiger',
	'regress_pw_a', 'Tiger');
is($ret, 0, 'REPLACE with the right password') or diag $stderr;
login_ok('regress_pw_a', 'Lion', 'the new password');
login_fails('regress_pw_a', 'Tiger', $wrong, 'not the old password');

# A user can't change the password of another one, even if he knows it, and
# can't unlock him.
foreach my $sql (
	'ALTER USER regress_pw_c IDENTIFIED BY Hacked',
	'ALTER USER regress_pw_c IDENTIFIED BY Hacked REPLACE New1',
	'ALTER USER regress_pw_c ACCOUNT LOCK')
{
	($ret, $stdout, $stderr) = ora($sql, 'regress_pw_a', 'Lion');
	like($stderr, qr/permission denied/, "ordinary user: $sql");
}
login_ok('regress_pw_c', 'New1', 'password of the other user is unchanged');

# The clauses belong to the Oracle port.
($ret, $stdout, $stderr) =
  $node->psql('postgres', 'CREATE USER regress_pw_d IDENTIFIED BY x');
like($stderr, qr/unrecognized role option/, 'IDENTIFIED BY on the PostgreSQL port');

# Statements that succeeded don't leave a password in the log.
my $log = slurp_file($node->logfile);
foreach my $password ($long, q{a b'c\d$e}, 'New1')
{
	my $lines = grep { /\Q$password\E/ && !/Hacked/ } split /\n/, $log;
	is($lines, 0, 'password is not in the log');
}

# A dump has the password, in a form that the server accepts.
my $dump = PostgreSQL::Test::Utils::tempdir . '/roles.sql';
$node->command_ok(
	[
		'pg_dumpall', '--roles-only',
		'--username' => $admin,
		'--port' => $node->port,
		'--file' => $dump
	],
	'pg_dumpall');
admin_ok("DROP USER $_ CASCADE", "drop $_")
  foreach ('regress_pw_a', 'regress_pw_b', 'regress_pw_c');
$node->psql('postgres', undef, extra_params => [ '--file' => $dump ]);
login_ok('regress_pw_a', 'Lion', 'login after the restore');
login_ok('regress_pw_b', q{a b'c\d$e}, 'special characters after the restore');

# DROP USER ... CASCADE only reaches the current database.  If there is
# something in another one, nothing at all is dropped.
admin_ok('CREATE USER regress_pw_e', 'create a user with a schema');
admin_ok('CREATE TABLE regress_pw_e.t AS SELECT 1 AS a FROM dual',
	'table in the schema');
($ret, $stdout, $stderr) =
  ora('CREATE SCHEMA e; ALTER SCHEMA e OWNER TO regress_pw_e;',
	undef, undef, 'other');
is($ret, 0, 'schema in the other database') or diag $stderr;
($ret, $stdout, $stderr) = ora('DROP USER regress_pw_e CASCADE');
isnt($ret, 0, 'DROP USER CASCADE with objects in another database');
like($stderr, qr/cannot be dropped because some objects depend on it/,
	'message');
($ret, $stdout, $stderr) = ora('SELECT a FROM regress_pw_e.t');
is($stdout, '1', 'the table is still there') or diag $stderr;
($ret, $stdout, $stderr) =
  ora('DROP SCHEMA e', undef, undef, 'other');
admin_ok('DROP USER regress_pw_e CASCADE', 'DROP USER CASCADE after that');
($ret, $stdout, $stderr) =
  ora(q{SELECT count(*) FROM pg_namespace WHERE nspname = 'regress_pw_e'});
is($stdout, '0', 'the schema is gone');

$node->stop;
done_testing();
