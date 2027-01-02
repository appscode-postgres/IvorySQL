# Copyright (c) 2026-2027, IvorySQL Global Development Team
#
# With ivorysql.statement_rollback, an error in a transaction block undoes only
# the statement that failed.  Check what a client is told and when, message by
# message, and what other sessions, standbys, subscribers, crash recovery and
# foreign servers see.

use strict;
use warnings FATAL => 'all';
use IO::Socket::INET;
use IO::Socket::UNIX;
use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More;

my $primary = PostgreSQL::Test::Cluster->new('primary');
$primary->init(allows_streaming => 'logical');
$primary->append_conf(
	'postgresql.conf', qq(
autovacuum = off
max_prepared_transactions = 10
deadlock_timeout = 10ms
));
$primary->start;
$primary->backup('backup');

my $standby = PostgreSQL::Test::Cluster->new('standby');
$standby->init_from_backup($primary, 'backup', has_streaming => 1);
$standby->start;

# --------
# A client that shows each message of the server
# --------

sub client
{
	my ($node, $setting, $options) = @_;
	my $sock;

	if ($PostgreSQL::Test::Utils::use_unix_sockets)
	{
		$sock = IO::Socket::UNIX->new(
			Peer => $node->host . '/.s.PGSQL.' . $node->oraport);
	}
	else
	{
		$sock = IO::Socket::INET->new(
			PeerHost => $node->host,
			PeerPort => $node->oraport);
	}
	die "could not connect: $!" unless $sock;
	$sock->autoflush(1);

	my $user = $ENV{PGUSER} // getpwuid($<);
	my $packet = pack('N', 196608)
	  . join('', map { "$_\0" } 'user', $user, 'database', 'postgres',
		defined $options ? ('options', $options) : ()) . "\0";
	print $sock pack('N', length($packet) + 4) . $packet;
	my $self = { sock => $sock };
	answer($self);
	is(query($self, "SET ivorysql.statement_rollback = $setting"), 'SET I', "set to $setting")
	  if defined $setting;
	return $self;
}

sub message
{
	my ($type, $body) = @_;
	return $type . pack('N', length($body) + 4) . $body;
}

# The messages up to ReadyForQuery.  The names of commands and SQLSTATEs are
# shown as they are, ReadyForQuery with the state only, and for the rest the type.
sub answer
{
	my ($self, $until) = @_;
	my @result;
	while (1)
	{
		my $head = receive($self, 5);
		my ($type, $len) = unpack('aN', $head);
		my $body = receive($self, $len - 4);
		if ($type eq 'C')
		{
			$body =~ s/\0//g;
			push @result, $body;
		}
		elsif ($type eq 'E')
		{
			push @result, $1 if $body =~ /\0C([^\0]*)/;
		}
		elsif ($type eq 'Z')
		{
			push @result, $body;
			last;
		}
		elsif ($type eq 'D')
		{
			my ($n, $l) = unpack('nN', $body);
			push @result, 'D:' . ($l == 0xffffffff ? '' : substr($body, 6, $l));
		}
		elsif ($type !~ /[SKRNTtAn]/)
		{
			push @result, $type;
		}
		last if defined $until && $type eq $until;
	}
	return join(' ', @result);
}

sub receive
{
	my ($self, $len) = @_;
	my $data = '';
	while (length($data) < $len)
	{
		my $n = sysread($self->{sock}, $data, $len - length($data), length($data));
		die "connection lost" unless $n;
	}
	return $data;
}

sub put
{
	my ($self, @messages) = @_;
	syswrite($self->{sock}, join('', @messages));
}

sub query
{
	my ($self, $sql) = @_;
	put($self, message('Q', "$sql\0"));
	return answer($self);
}

# Messages of the extended protocol
sub parse { return message('P', ($_[1] // '') . "\0$_[0]\0" . pack('n', 0)); }
sub bind_portal
{
	my ($portal, $statement) = @_;
	return message('B', "$portal\0$statement\0" . pack('nnn', 0, 0, 0));
}
sub describe_portal { return message('D', "P$_[0]\0"); }
sub execute { return message('E', "$_[0]\0" . pack('N', $_[1] // 0)); }
sub pbe { return parse($_[0]) . bind_portal('', '') . execute(''); }
sub sync { return message('S', ''); }

sub function_call
{
	my ($fn, @args) = @_;
	return message('F',
		pack('Nnnn', $fn, 1, 1, scalar @args)
		  . join('', map { pack('N', length($_)) . $_ } @args)
		  . pack('n', 0));
}

my $c = client($primary, 'on');
my $other = client($primary);

query($c, "CREATE TABLE t (a int PRIMARY KEY, b int)");

# The rows, as the first session or another one sees them
sub rows
{
	my ($client) = @_;
	my $result = query($client,
		"SELECT coalesce(string_agg(a::text, ',' ORDER BY a), '-') FROM t");
	return $1 if $result =~ /^D:(\S*) SELECT 1/;
	return $result;
}

# --------
# Simple protocol
# --------

is(query($c, 'BEGIN'), 'BEGIN T', 'BEGIN');
is(query($c, 'INSERT INTO t VALUES (1)'), 'INSERT 0 1 T', 'a statement');
is(query($c, 'INSERT INTO t VALUES (1)'), '23505 T', 'an error leaves the transaction open');
is(query($c, 'nonsense'), '42601 T', 'so does a syntax error');
is(query($c, "SELECT '\xff'"), '22021 T', 'and one before the statement begins');
is(query($c, 'INSERT INTO t VALUES (2); INSERT INTO t VALUES (2); INSERT INTO t VALUES (3)'),
	'INSERT 0 1 23505 T', 'several statements');
is(rows($c), '1,2', 'what the session sees');
is(rows($other), '-', 'nobody else sees it before COMMIT');
is(query($c, 'COMMIT'), 'COMMIT I', 'COMMIT does commit');
is(rows($other), '1,2', 'now others see it');

is(query($other, 'BEGIN; SELECT 1/0'), 'BEGIN 22012 E', 'not without the setting');
query($other, 'ROLLBACK');

is(query($c, 'BEGIN; DELETE FROM t; SELECT 1/0'), 'BEGIN DELETE 2 22012 T', 'BEGIN in a list');
is(query($c, 'ROLLBACK'), 'ROLLBACK I', 'ROLLBACK');
is(rows($c), '1,2', 'all undone');

# COPY
query($c, 'BEGIN');
put($c, message('Q', "COPY t FROM STDIN\0"));
is(answer($c, 'G'), 'G', 'COPY begins');
put($c, message('d', "3\t3\n"), message('d', "4\t4\n"), message('f', "enough\0"));
is(answer($c), '57014 T', 'COPY that the client ends');
put($c, message('Q', "COPY t FROM STDIN\0"));
answer($c, 'G');
put($c, message('d', "3\t3\n"), message('d', "x\t4\n"), message('c', ''));
is(answer($c), '22P02 T', 'COPY with a wrong row');
put($c, message('Q', "COPY t FROM STDIN\0"));
answer($c, 'G');
put($c, message('d', "3\t3\n"), message('c', ''));
is(answer($c), 'COPY 1 T', 'COPY');
put($c, parse('COPY t FROM STDIN'), bind_portal('', ''), execute(''));
is(answer($c, 'G'), '1 2 G', 'COPY in the extended protocol');
put($c, message('d', "4\t3\n"), message('d', "x\t4\n"), message('c', ''), sync());
is(answer($c), '22P02 T', 'with a wrong row');
is(query($c, 'COMMIT'), 'COMMIT I', 'COMMIT');
is(rows($other), '1,2,3', 'the good one is there');
query($c, 'DELETE FROM t WHERE a > 2');

# --------
# Extended protocol
# --------

put($c, pbe('BEGIN'), pbe('INSERT INTO t VALUES (3)'), pbe('INSERT INTO t VALUES (3)'),
	pbe('INSERT INTO t VALUES (4)'), sync());
is(answer($c), '1 2 BEGIN 1 2 INSERT 0 1 1 2 23505 T',
	'in a pipeline, messages are skipped until Sync, and what was done stays');
put($c, pbe('INSERT INTO t VALUES (5)'), parse('SELECT nothing'), pbe('SELECT 1'), sync());
is(answer($c), '1 2 INSERT 0 1 42602 T', 'error in Parse');
put($c, pbe('INSERT INTO t VALUES (6)'), bind_portal('p', 'unknown'), sync());
is(answer($c), '1 2 INSERT 0 1 26000 T', 'error in Bind');
put($c, pbe('INSERT INTO t VALUES (7)'), describe_portal('p'), sync());
is(answer($c), '1 2 INSERT 0 1 34000 T', 'error in Describe');
put($c, sync());
is(answer($c), 'T', 'Sync alone');
put($c, pbe('COMMIT'), pbe('INSERT INTO t VALUES (8)'), pbe('SELECT 1/0'), sync());
is(answer($c), '1 2 COMMIT 1 2 INSERT 0 1 1 2 22012 I',
	'after COMMIT, the rest is a transaction that is undone');
is(rows($other), '1,2,3,5,6,7', 'the rows');

# Portals
query($c, 'BEGIN');
put($c, parse('SELECT a FROM t ORDER BY a', 's1'), bind_portal('before', 's1'),
	execute('before', 1),
	parse('SELECT 6 / (a - 2) FROM t ORDER BY a', 's2'), bind_portal('bad', 's2'),
	execute('bad', 1), sync());
is(answer($c), '1 2 D:1 s 1 2 D:-6 s T', 'portals that are not complete');
put($c, execute('bad', 1), sync());
is(answer($c), '22012 T', 'an error in the second Execute');
put($c, execute('bad', 1), sync());
is(answer($c), '55000 T', 'this portal is of no more use');
put($c, execute('before', 1), sync());
is(answer($c), 'D:2 s T', 'the other one goes on');
put($c, execute('before', 0), sync());
is(answer($c), 'D:3 D:5 D:6 D:7 SELECT 4 T', 'to the end');
# The INSERT runs completely in the first Execute
put($c, parse('INSERT INTO t VALUES (8), (9) RETURNING a', 's3'),
	bind_portal('ins', 's3'), execute('ins', 1), sync());
is(answer($c), '1 2 D:8 s T', 'INSERT with RETURNING');
is(query($c, 'SELECT 1/0'), '22012 T', 'an error');
put($c, execute('ins', 0), sync());
is(answer($c), 'D:9 INSERT 0 1 T', 'the rest of the rows');
is(query($c, 'COMMIT'), 'COMMIT I', 'COMMIT');
is(rows($other), '1,2,3,5,6,7,8,9', 'the rows are there');
query($c, 'DELETE FROM t WHERE a > 2');

# Function calls: int4div
my $div = 154;
query($c, 'BEGIN');
put($c, function_call($div, pack('N', 6), pack('N', 2)));
is(answer($c), 'V T', 'function call');
put($c, function_call($div, pack('N', 6), pack('N', 0)));
is(answer($c), '22012 T', 'function call that fails');
query($c, 'COMMIT');

# --------
# Errors that come from outside
# --------

query($c, 'BEGIN');
query($c, 'INSERT INTO t VALUES (3)');
my $pid = query($c, 'SELECT pg_backend_pid()');
($pid) = $pid =~ /D:(\d+)/;
put($c, message('Q', "SELECT pg_sleep(600)\0"));
$primary->poll_query_until('postgres',
	"SELECT wait_event = 'PgSleep' FROM pg_stat_activity WHERE pid = $pid")
  or die 'no sleep';
query($other, "SELECT pg_cancel_backend($pid)");
is(answer($c), '57014 T', 'cancel');

# A deadlock
query($other, 'SET ivorysql.statement_rollback = on');
query($other, 'BEGIN');
query($other, 'UPDATE t SET b = 2 WHERE a = 2');
query($c, 'UPDATE t SET b = 1 WHERE a = 1');
put($other, message('Q', "UPDATE t SET b = 2 WHERE a = 1\0"));
$primary->poll_query_until('postgres',
	"SELECT count(*) = 1 FROM pg_locks WHERE NOT granted")
  or die 'no lock';
query($c, "SET deadlock_timeout = '1ms'");
put($c, message('Q', "UPDATE t SET b = 1 WHERE a = 2\0"));
# One of them gets the error; its transaction keeps the lock that it had
my $ready = '';
vec($ready, fileno($c->{sock}), 1) = 1;
vec($ready, fileno($other->{sock}), 1) = 1;
select($ready, undef, undef, $PostgreSQL::Test::Utils::timeout_default);
my ($loser, $winner) =
  vec($ready, fileno($c->{sock}), 1) ? ($c, $other) : ($other, $c);
is(answer($loser), '40P01 T', 'deadlock');
is(query($loser, 'COMMIT'), 'COMMIT I', 'the one with the error commits');
is(answer($winner), 'UPDATE 1 T', 'then the other one goes on');
is(query($winner, 'COMMIT'), 'COMMIT I', 'and commits');
query($c, 'DELETE FROM t WHERE a > 2');
query($c, 'UPDATE t SET b = NULL');

# A serialization failure undoes the statement.  The snapshot stays, so trying
# again is an error again, and never a wrong result.
query($c, 'BEGIN ISOLATION LEVEL REPEATABLE READ');
is(rows($c), '1,2', 'the snapshot');
query($c, 'INSERT INTO t VALUES (10)');
query($other, 'UPDATE t SET b = 20 WHERE a = 2');
for my $i (1 .. 2)
{
	is(query($c, 'UPDATE t SET b = b + 1 WHERE a = 2'), '40001 T',
		"serialization failure $i");
}
is(query($c, 'SELECT b FROM t WHERE a = 2'), 'D: SELECT 1 T', 'the snapshot is the same');
is(query($c, 'UPDATE t SET b = 1 WHERE a = 1'), 'UPDATE 1 T', 'another row');
is(query($c, 'COMMIT'), 'COMMIT I', 'COMMIT');
is(query($other, "SELECT string_agg(a || ':' || b, ' ' ORDER BY a) FROM t WHERE a < 10"),
	'D:1:1 2:20 SELECT 1 I', 'nothing is lost');

# With SERIALIZABLE of PostgreSQL, the failure can be found in any statement.
# The transaction can't commit then.
query($_, 'SET ivorysql.compatible_mode = pg') foreach ($c, $other);
query($_, 'BEGIN ISOLATION LEVEL SERIALIZABLE') foreach ($c, $other);
query($_, 'SELECT sum(b) FROM t') foreach ($c, $other);
query($c, 'INSERT INTO t VALUES (11, 1)');
query($other, 'INSERT INTO t VALUES (12, 1)');
is(query($c, 'COMMIT'), 'COMMIT I', 'the first one commits');
like(query($other, 'SELECT count(*) FROM t'), qr/^(40001|D:\d+ SELECT 1) T$/,
	'the second one is doomed');
is(query($other, 'COMMIT'), '40001 I', 'and its COMMIT fails');
is(rows($c), '1,2,10,11', 'only one of them has committed');
query($_, 'SET ivorysql.compatible_mode = oracle') foreach ($c, $other);
query($c, 'DELETE FROM t WHERE a > 2');

# --------
# The end of transactions
# --------

query($c, 'BEGIN');
query($c, 'INSERT INTO t VALUES (3)');
is(query($c, 'SELECT 1/0'), '22012 T', 'an error');
is(query($c, 'COMMIT AND CHAIN'), 'COMMIT T', 'COMMIT AND CHAIN directly after it');
is(query($c, 'SELECT 1/0'), '22012 T', 'the setting holds in the next transaction');
query($c, 'INSERT INTO t VALUES (4)');
is(query($c, 'SELECT 1/0'), '22012 T', 'an error');
is(query($c, "PREPARE TRANSACTION 'x'"), 'PREPARE TRANSACTION I',
	'PREPARE TRANSACTION directly after it');
is(rows($c), '1,2,3', 'not committed yet');
is(query($c, "COMMIT PREPARED 'x'"), 'COMMIT PREPARED I', 'COMMIT PREPARED');
is(rows($c), '1,2,3,4', 'committed');

# An error at COMMIT ends the transaction, and nothing stays
query($c, 'CREATE TABLE def (a int UNIQUE DEFERRABLE INITIALLY DEFERRED)');
query($c, 'BEGIN');
query($c, 'INSERT INTO t VALUES (5)');
query($c, 'INSERT INTO def VALUES (1), (1)');
is(query($c, 'SELECT 1/0'), '22012 T', 'an error');
is(query($c, 'COMMIT'), '23505 I', 'COMMIT that fails');
is(rows($c), '1,2,3,4', 'nothing of it stays');
query($c, 'BEGIN');
query($c, 'INSERT INTO def VALUES (1), (1)');
is(query($c, "PREPARE TRANSACTION 'x'"), '23505 I', 'PREPARE TRANSACTION that fails');

# NOTIFY: only what was not undone
query($other, 'LISTEN chan');
query($c, 'BEGIN');
query($c, "NOTIFY chan, 'first'");
query($c, q{DO $$ BEGIN PERFORM pg_notify('chan', 'undone'); RAISE no_data_found; END $$});
query($c, "NOTIFY chan, 'second'");
query($c, 'COMMIT');
# all notifications come before this answer
put($other, message('Q', "SELECT 1\0"));
my $notes = '';
while (1)
{
	my ($type, $len) = unpack('aN', receive($other, 5));
	my $body = receive($other, $len - 4);
	$notes .= " $2" if $type eq 'A' && substr($body, 4) =~ /^([^\0]*)\0([^\0]*)/;
	last if $type eq 'Z';
}
is($notes, ' first second', 'notifications');
query($other, 'UNLISTEN *');

# --------
# A client is not told that a statement is done if the hand-over fails
# --------

SKIP:
{
	skip 'Injection points not supported by this build', 15
	  if ($ENV{enable_injection_points} // '') ne 'yes'
	  || !$primary->check_extension('injection_points');

	$primary->safe_psql('postgres', 'CREATE EXTENSION injection_points');
	my $attach = "SELECT public.injection_points_attach('%s', 'error')";
	my $detach = "SELECT public.injection_points_detach('%s')";
	my $point = 'statement-hand-over';

	query($c, 'BEGIN');
	query($c, 'INSERT INTO t VALUES (5)');
	$primary->safe_psql('postgres', sprintf($attach, $point));
	is(query($c, 'INSERT INTO t VALUES (6)'), 'XX000 T', 'the error instead of the success');
	put($c, pbe('INSERT INTO t VALUES (6)'), sync());
	is(answer($c), 'XX000 T', 'Parse');
	is(query($c, 'INSERT INTO t VALUES (6); INSERT INTO t VALUES (7)'), 'XX000 T',
		'a list');
	put($c, function_call($div, pack('N', 6), pack('N', 2)));
	is(answer($c), 'XX000 T', 'function call');
	is(query($c, 'SAVEPOINT s'), 'XX000 T', 'SAVEPOINT');
	$primary->safe_psql('postgres', sprintf($detach, $point));
	is(query($c, 'ROLLBACK TO s'), '3B001 T', 'there is no such savepoint');
	put($c, parse('INSERT INTO t VALUES (6)'), bind_portal('', ''), sync());
	is(answer($c), '1 2 T', 'Parse and Bind');
	$primary->safe_psql('postgres', sprintf($attach, $point));
	put($c, parse('INSERT INTO t VALUES (6)', 'later'), sync());
	is(answer($c), 'XX000 T', 'Parse fails');
	$primary->safe_psql('postgres', sprintf($detach, $point));
	put($c, parse('INSERT INTO t VALUES (6)', 'later'), bind_portal('later', 'later'), sync());
	is(answer($c), '1 2 T', 'Parse and Bind of a statement with a name');
	$primary->safe_psql('postgres', sprintf($attach, $point));
	put($c, execute('later'), sync());
	is(answer($c), 'XX000 T', 'Execute');
	$primary->safe_psql('postgres', sprintf($detach, $point));
	is(rows($c), '1,2,3,4,5', 'nothing of them stays');
	is(query($c, 'COMMIT'), 'COMMIT I', 'COMMIT');

	# If it's too late to undo only the statement, the transaction is lost
	$point = 'statement-handed-over';
	query($c, 'BEGIN');
	query($c, 'INSERT INTO t VALUES (6)');
	$primary->safe_psql('postgres', sprintf($attach, $point));
	is(query($c, 'INSERT INTO t VALUES (7)'), 'XX000 E', 'the transaction is lost');
	$primary->safe_psql('postgres', sprintf($detach, $point));
	is(query($c, 'SELECT 1'), '25P02 E', 'nothing else is accepted');
	is(query($c, 'COMMIT'), 'ROLLBACK I', 'COMMIT rolls back');
	is(rows($c), '1,2,3,4,5', 'and nothing of it stays');
}
query($c, 'DELETE FROM t WHERE a > 2');

# --------
# Only on the port for Oracle
# --------

my ($ret, $stdout, $stderr) =
  $primary->psql('postgres', 'SET ivorysql.statement_rollback = on');
like($stderr, qr/can only be used on the port for Oracle/, 'not on the other port');

# --------
# Triggers for LOGON and LOGOFF, and for DDL
# --------

query($c, 'CREATE TABLE session_log (id int GENERATED ALWAYS AS IDENTITY, msg varchar2(100))');
query($c, q{CREATE TRIGGER logon AFTER LOGON ON DATABASE
BEGIN
  INSERT INTO session_log (msg) VALUES ('logon ' || current_setting('ivorysql.statement_rollback'));
  EXECUTE IMMEDIATE 'SET ivorysql.statement_rollback = on';
END;});
query($c, q{CREATE TRIGGER logon_error AFTER LOGON ON DATABASE
BEGIN
  INSERT INTO session_log (msg) VALUES ('undone');
  raise_application_error(-20001, 'no logon');
END;});
query($c, q{CREATE TRIGGER logoff BEFORE LOGOFF ON DATABASE
BEGIN
  INSERT INTO session_log (msg) VALUES ('logoff ' || current_setting('ivorysql.statement_rollback'));
END;});
query($c, q{CREATE TRIGGER logoff_error BEFORE LOGOFF ON DATABASE
BEGIN
  INSERT INTO session_log (msg) VALUES ('undone');
  raise_application_error(-20001, 'no logoff');
END;});
query($c, q{CREATE TRIGGER no_bad_names BEFORE DDL ON DATABASE WHEN (ora_dict_obj_name LIKE 'BAD%')
BEGIN
  INSERT INTO session_log (msg) VALUES ('undone');
  raise_application_error(-20001, 'bad name');
END;});

# The first transaction of the client already follows what the trigger has set
foreach my $options (undef, '-c ivorysql.statement_rollback=on')
{
	my $l = client($primary, undef, $options);
	is(query($l, 'BEGIN'), 'BEGIN T', 'BEGIN after LOGON triggers');
	is(query($l, 'INSERT INTO t VALUES (3)'), 'INSERT 0 1 T', 'a statement');
	like(query($l, 'CREATE TABLE bad (a int)'), qr/^\S{5} T$/, 'a trigger for DDL raises an error');
	is(query($l, 'CREATE TABLE good (a int)'), 'CREATE TABLE T', 'the next statement');
	put($l, parse('CREATE TABLE bad2 (a int)'), bind_portal('', ''), execute(''),
		pbe('INSERT INTO t VALUES (4)'), sync());
	like(answer($l), qr/^1 2 \S{5} T$/, 'the same in the extended protocol');
	is(query($l, 'INSERT INTO t VALUES (5)'), 'INSERT 0 1 T', 'and one more');

	# The client goes without COMMIT.  The connection is closed after the
	# triggers are done.
	put($l, message('X', ''));
	is(sysread($l->{sock}, my $rest, 1), 0, 'the session ends');
}
is(rows($c), '1,2', 'nothing stays of these transactions');
# without new connections, which would fire the triggers as well
is(query($other, "SELECT string_agg(msg, ',' ORDER BY id) FROM session_log"),
	'D:logon off,logoff on,logon on,logoff on SELECT 1 I',
	'each trigger has a transaction of its own');
query($c, "DROP TRIGGER $_") foreach qw(logon logon_error logoff logoff_error no_bad_names);
query($c, 'DROP TABLE session_log');

# --------
# Other servers
# --------

$primary->safe_psql('postgres',
	"SELECT pg_create_logical_replication_slot('slot', 'test_decoding')");
$primary->safe_psql(
	'postgres', q{
CREATE EXTENSION postgres_fdw;
CREATE TABLE remote (a int PRIMARY KEY);
DO $$ BEGIN
EXECUTE format('CREATE SERVER loopback FOREIGN DATA WRAPPER postgres_fdw OPTIONS (host %L, port %L, dbname %L)',
	split_part(current_setting('unix_socket_directories'), ',', 1), current_setting('port'), current_database());
END $$;
CREATE USER MAPPING FOR CURRENT_USER SERVER loopback;
CREATE FOREIGN TABLE ft (a int) SERVER loopback OPTIONS (table_name 'remote');
});
query($c, 'BEGIN');
is(query($c, 'INSERT INTO ft VALUES (1)'), 'INSERT 0 1 T', 'foreign table');
is(query($c, 'INSERT INTO ft VALUES (1)'), '23505 T', 'error of the other server');
is(query($c, 'INSERT INTO ft VALUES (2)'), 'INSERT 0 1 T', 'it goes on');
is(query($c, 'SAVEPOINT s'), 'SAVEPOINT T', 'a savepoint');
is(query($c, 'INSERT INTO ft VALUES (3)'), 'INSERT 0 1 T', 'after that');
is(query($c, 'SELECT 1/0'), '22012 T', 'error');
is(query($c, 'SAVEPOINT s'), 'SAVEPOINT T', 'the savepoint moves');
is(query($c, 'INSERT INTO ft VALUES (4)'), 'INSERT 0 1 T', 'after that');
is(query($c, 'ROLLBACK TO s'), 'ROLLBACK T', 'back to it');
is(query($c, 'COMMIT'), 'COMMIT I', 'COMMIT');
is($primary->safe_psql('postgres', 'SELECT string_agg(a::text, $$,$$ ORDER BY a) FROM remote'),
	'1,2,3', 'the other server has the same rows');

# 200 statements, every third one fails; more subtransactions than the 64 that
# others see without looking into pg_subtrans
query($c, 'BEGIN');
for my $i (1 .. 200)
{
	my $key = 1000 + ($i % 3 == 0 ? 1 : $i);
	query($c, "INSERT INTO t VALUES ($key)");
}
is(query($other, 'SELECT count(*) FROM t WHERE a > 1000'), 'D:0 SELECT 1 I',
	'another session while it runs');
is($primary->safe_psql('postgres',
		"SELECT subxact_overflowed FROM pg_stat_get_backend_idset() id, pg_stat_get_backend_subxact(id) WHERE pg_stat_get_backend_pid(id) = $pid"),
	't', 'there are many subtransactions');
query($c, 'COMMIT');
is(query($other, 'SELECT count(*) FROM t WHERE a > 1000'), 'D:134 SELECT 1 I',
	'after COMMIT');

# A block returns a cursor in its OUT parameter.  It outlives the transaction only
# if the block has ended one itself.
sub cursor_block
{
	my ($block) = @_;
	return message('P',
		"\0do \$\$ $block \$\$ using :1 inout\0" . pack('nN', 1, 1790 | 0x60000000))
	  . message('B', "\0\0" . pack('nnNn', 0, 1, 0xffffffff, 0))
	  . execute('') . sync();
}
put($c, cursor_block('BEGIN OPEN :1 FOR SELECT a FROM t WHERE a < 3 ORDER BY a; COMMIT; END;'));
like(answer($c), qr/^1 2 D:<unnamed portal (\d+)> DO I$/, 'a block returns a cursor and commits');
my ($name) = query($c, 'SELECT name FROM pg_cursors WHERE is_holdable') =~ /^D:(.*) SELECT 1 I$/;
is(query($c, qq(FETCH 1 FROM "$name")), 'D:1 FETCH 1 I', 'FETCH in the next transaction');
is(query($c, qq(FETCH 1 FROM "$name")), 'D:2 FETCH 1 I', 'and in another one');
is(query($c, qq(CLOSE "$name")), 'CLOSE CURSOR I', 'CLOSE');
put($c, cursor_block('BEGIN OPEN :1 FOR SELECT a FROM t WHERE a < 3 ORDER BY a; END;'));
like(answer($c), qr/^1 2 D:<unnamed portal (\d+)> DO I$/, 'a block returns a cursor');
is(query($c, 'SELECT count(*) FROM pg_cursors WHERE is_holdable'), 'D:0 SELECT 1 I', 'it ends with the transaction');

# The same if the client has begun a transaction block
query($c, 'BEGIN');
put($c, cursor_block('BEGIN COMMIT; OPEN :1 FOR SELECT a FROM t WHERE a < 3 ORDER BY a; END;'));
like(answer($c), qr/^1 2 D:<unnamed portal (\d+)> DO T$/, 'a block commits and returns a cursor');
($name) = query($c, 'SELECT name FROM pg_cursors WHERE is_holdable') =~ /^D:(.*) SELECT 1 T$/;
is(query($c, qq(FETCH 1 FROM "$name")), 'D:1 FETCH 1 T', 'FETCH');
is(query($c, 'COMMIT'), 'COMMIT I', 'COMMIT');
is(query($c, qq(FETCH 1 FROM "$name")), 'D:2 FETCH 1 I', 'FETCH after COMMIT');
is(query($c, qq(CLOSE "$name")), 'CLOSE CURSOR I', 'CLOSE after COMMIT');

# --------
# A routine ends the transaction block of the client
# --------

query($other, 'CREATE PROCEDURE ends(n int) AS BEGIN INSERT INTO t VALUES (n); COMMIT; INSERT INTO t VALUES (n + 1); END;');
query($other, 'CREATE PROCEDURE undoes(n int) AS BEGIN INSERT INTO t VALUES (n); ROLLBACK; INSERT INTO t VALUES (n + 1); END;');

for my $setting ('on', 'off')
{
	$c = client($primary, $setting);
	query($other, 'TRUNCATE t');

	# as drivers do it with autocommit off
	put($c, parse('BEGIN', 'b'), bind_portal('', 'b'), execute(''),
		parse('CALL ends(1)', 'c1'), bind_portal('', 'c1'), describe_portal(''), execute(''), sync());
	is(answer($c), '1 2 BEGIN 1 2 CALL T', "CALL after BEGIN, $setting");
	is(rows($other), '1', 'the first row is committed');
	put($c, parse('CALL ends(3)'), bind_portal('', ''), describe_portal(''), execute(''), sync());
	is(answer($c), '1 2 CALL T', 'another CALL');
	is(rows($other), '1,2,3', 'it has committed the row before it');
	put($c, bind_portal('', 'c1'), execute(''), sync());
	is(answer($c), $setting eq 'on' ? '2 23505 T' : '2 23505 E', 'an error before COMMIT');
	is(query($c, 'COMMIT'), $setting eq 'on' ? 'COMMIT I' : 'ROLLBACK I', 'COMMIT');
	is(rows($other), $setting eq 'on' ? '1,2,3,4' : '1,2,3', 'what is left');

	# queries that are not read completely
	query($other, 'TRUNCATE t; INSERT INTO t SELECT generate_series(1, 5)');
	query($c, 'BEGIN');
	put($c, parse('SELECT a FROM t ORDER BY a', 'q'), bind_portal('p1', 'q'), execute('p1', 2),
		parse('SELECT a FROM t ORDER BY a FOR UPDATE', 'l'), bind_portal('p2', 'l'), execute('p2', 2), sync());
	is(answer($c), '1 2 D:1 D:2 s 1 2 D:1 D:2 s T', 'two portals');
	put($c, parse('CALL ends(11)'), bind_portal('', ''), execute(''), execute('p1', 1), sync());
	is(answer($c), '1 2 CALL D:3 s T', 'FETCH goes on after COMMIT');
	put($c, parse('CALL undoes(21)'), bind_portal('', ''), execute(''), execute('p1', 0), sync());
	is(answer($c), '1 2 CALL D:4 D:5 SELECT 2 T', 'and after ROLLBACK');
	put($c, execute('p2', 1), sync());
	like(answer($c), qr/^O01TN [TE]$/, 'but not if it locks rows');
	query($c, 'ROLLBACK');
	put($c, execute('p1', 1), sync());
	is(answer($c), '34000 I', 'the portals end with the transaction');

	# an implicit transaction block
	query($other, 'TRUNCATE t');
	is(query($c, 'INSERT INTO t VALUES (1); CALL ends(11); INSERT INTO t VALUES (2); SELECT 1/0'),
		'INSERT 0 1 CALL INSERT 0 1 22012 I', 'several statements in a query');
	is(rows($other), '1,11', 'those before COMMIT stay');
	put($c, pbe('INSERT INTO t VALUES (3)'), pbe('CALL undoes(21)'), pbe('INSERT INTO t VALUES (4)'), sync());
	is(answer($c), '1 2 INSERT 0 1 1 2 CALL 1 2 INSERT 0 1 I', 'a pipeline');
	is(rows($other), '1,4,11,22', 'the one before ROLLBACK is gone');
	put($c, pbe('CALL ends(31)'), pbe('INSERT INTO t VALUES (5)'), pbe('CALL ends(41)'), pbe('SELECT 1/0'), pbe('SELECT 1'), sync());
	like(answer($c), qr/22012 I$/, 'a pipeline with an error');
	is(rows($other), '1,4,5,11,22,31,32,41', 'what was committed before stays');

	# PL/pgSQL is as in PostgreSQL
	query($c, 'BEGIN');
	is(query($c, "DO LANGUAGE plpgsql 'BEGIN COMMIT; END'"), $setting eq 'on' ? '2D000 T' : '2D000 E', 'PL/pgSQL');
	query($c, 'ROLLBACK');
}
query($other, 'TRUNCATE t; INSERT INTO t VALUES (1), (2)');
query($other, "SELECT count(*) FROM pg_logical_slot_get_changes('slot', NULL, NULL)");
query($other, 'INSERT INTO t SELECT 1000 + generate_series(1, 134)');
$c = client($primary, 'on');

# In recovery the setting has no effect
$primary->wait_for_replay_catchup($standby);
my $s = client($standby, 'on');
is(query($s, 'SELECT count(*) FROM t WHERE a > 1000'), 'D:134 SELECT 1 I', 'standby');
is(query($s, 'BEGIN'), 'BEGIN T', 'BEGIN on a standby');
is(query($s, 'SELECT 1/0'), '22012 E', 'an error ends the transaction there');
query($s, 'ROLLBACK');
is(query($s, 'SHOW in_hot_standby'), 'D:on SHOW I', 'a client can find out');

is( $primary->safe_psql(
		'postgres', q{
SELECT count(*) FROM pg_logical_slot_get_changes('slot', NULL, NULL, 'include-xids', '0')
WHERE data ~ 'table public.t: INSERT'}),
	'134', 'logical decoding');

# Crash while the transaction is open
query($c, 'BEGIN');
query($c, 'INSERT INTO t VALUES (3)');
is(query($c, 'SELECT 1/0'), '22012 T', 'an error');
query($other, 'CREATE TABLE flush AS SELECT 1 a');
$primary->stop('immediate');
$primary->start;
$c = client($primary, 'on');
is(rows($c) =~ /^1,2,1001,/ ? 'ok' : 'not ok', 'ok', 'after a crash');
$primary->wait_for_replay_catchup($standby);

# A transaction that has begun in recovery goes on as it has begun
is(query($s, 'BEGIN'), 'BEGIN T', 'BEGIN on the standby');
is(query($s, 'SELECT 1'), 'D:1 SELECT 1 T', 'a query');
$standby->promote;
is(query($s, 'SHOW in_hot_standby'), 'D:off SHOW T', 'it was promoted');
is(query($s, 'SELECT 1/0'), '22012 E', 'an error still ends this transaction');
is(query($s, 'COMMIT'), 'ROLLBACK I', 'and it is rolled back');
query($s, 'BEGIN');
query($s, 'INSERT INTO t VALUES (3)');
is(query($s, 'SELECT 1/0'), '22012 T', 'the next one is different');
is(query($s, 'COMMIT'), 'COMMIT I', 'COMMIT');
like(rows($s), qr/^1,2,3,1001,/, 'the row is there');

$standby->stop;
$primary->stop;

done_testing();
