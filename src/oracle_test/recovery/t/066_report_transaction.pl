# Copyright (c) 2027, IvorySQL Global Development Team

# ivorysql.report_transaction: the server reports whether the transaction has
# something to commit or roll back.

use strict;
use warnings FATAL => 'all';
use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More;

my $node = PostgreSQL::Test::Cluster->new('main');
$node->init(extra => [ '-m', 'oracle' ]);
$node->append_conf('postgresql.conf', 'max_prepared_transactions = 2');
$node->start;
my $connstr =
  'port=' . $node->oraport . ' host=' . $node->host . ' dbname=postgres';
$node->safe_psql(
	'postgres', q{
CREATE TABLE t (a NUMBER);
INSERT INTO t VALUES (1);
CREATE GLOBAL TEMPORARY TABLE g (a NUMBER) ON COMMIT DELETE ROWS;
CREATE SEQUENCE s;
CREATE PROCEDURE ins IS BEGIN INSERT INTO t VALUES (2); END;
/
CREATE PROCEDURE ins_commit IS BEGIN INSERT INTO t VALUES (2); COMMIT; END;
/
CREATE PROCEDURE auto IS PRAGMA AUTONOMOUS_TRANSACTION; BEGIN INSERT INTO t VALUES (3); COMMIT; END;
/
CREATE FUNCTION auto_f RETURN NUMBER IS PRAGMA AUTONOMOUS_TRANSACTION; BEGIN INSERT INTO t VALUES (3); COMMIT; RETURN 1; END;
/
}, connstr => $connstr);

# A table of another server, which is this one here
$node->safe_psql(
	'postgres', qq{
CREATE EXTENSION postgres_fdw;
CREATE SERVER loop FOREIGN DATA WRAPPER postgres_fdw
  OPTIONS (host '${\$node->host}', port '${\$node->port}', dbname 'postgres');
CREATE USER MAPPING FOR PUBLIC SERVER loop;
CREATE TABLE remote (a int);
CREATE FOREIGN TABLE remote_f (a int) SERVER loop OPTIONS (table_name 'remote');
});

# psql doesn't show the parameters that the server reports, so read the messages
my ($sock, $open, $reports);

sub receive
{
	my ($len) = @_;
	my $data = '';
	while (length($data) < $len)
	{
		sysread($sock, $data, $len - length($data), length($data))
		  or die "connection closed";
	}
	return $data;
}

sub until_ready
{
	while (1)
	{
		my ($type, $len) = unpack('aN', receive(5));
		my $body = receive($len - 4);
		if ($type eq 'S')
		{
			my ($name, $value) = split /\0/, $body;
			if ($name eq 'ivorysql.transaction_open')
			{
				$open = $value;
				$reports++;
			}
		}
		die "unexpected authentication" if $type eq 'R' && unpack('N', $body) != 0;
		return $body if $type eq 'Z';
	}
}

sub open_session
{
	my ($options) = @_;
	my $startup = pack('N', 3 << 16)
	  . join("\0", 'user', scalar(getpwuid($<)), 'database', 'postgres', @$options)
	  . "\0\0";
	($open, $reports) = ('none', 0);
	$sock = $node->raw_connect;
	syswrite($sock, pack('N', length($startup) + 4) . $startup);
	until_ready();
	query('SET ivorysql.compatible_mode = oracle');
}

sub query
{
	my ($sql) = @_;
	syswrite($sock, 'Q' . pack('N', length($sql) + 5) . $sql . "\0");
	until_ready();
}

open_session([]);
query('BEGIN');
query('INSERT INTO t VALUES (1)');
is($open, 'none', 'nothing is reported unless it is asked for');
query('ROLLBACK');

open_session([ 'ivorysql.report_transaction', 'on' ]);
is($open, 'off', 'the first value comes with the first ReadyForQuery');

# After each of these in a transaction block
my @cases = (
	[ 'on', 'INSERT INTO t VALUES (1)' ],
	[ 'on', 'UPDATE t SET a = 1 WHERE a = 1' ],
	[ 'on', 'UPDATE t SET a = 1 WHERE a = 99' ],
	[ 'on', 'DELETE FROM t WHERE a = 99' ],
	[ 'on', 'MERGE INTO t USING dual ON (t.a = 99) WHEN MATCHED THEN UPDATE SET a = 1' ],
	[ 'on', 'SELECT * FROM t FOR UPDATE' ],
	[ 'on', 'SELECT * FROM t WHERE a = 99 FOR UPDATE' ],
	[ 'on', 'INSERT INTO g VALUES (1)' ],
	[ 'on', 'SAVEPOINT a' ],
	[ 'on', 'SAVEPOINT a', 'ROLLBACK TO a' ],
	[ 'on', 'INSERT INTO t VALUES (1)', 'SAVEPOINT a', 'ROLLBACK TO a' ],
	[ 'on', 'LOCK TABLE t IN ROW SHARE MODE' ],
	[ 'on', 'SET TRANSACTION READ ONLY' ],
	[ 'on', 'SET TRANSACTION READ WRITE' ],
	[ 'on', 'SET TRANSACTION ISOLATION LEVEL READ COMMITTED' ],
	[ 'on', 'SET CONSTRAINTS ALL DEFERRED' ],
	[ 'on', 'CREATE TABLE new (a NUMBER)' ],
	[ 'on', 'CALL ins()' ],
	[ 'on', 'BEGIN SAVEPOINT b; END;' ],
	[ 'on', 'BEGIN UPDATE t SET a = 1 WHERE a = 99; END;' ],
	[ 'on', "BEGIN EXECUTE IMMEDIATE 'DELETE FROM t WHERE a = 99'; END;" ],
	[ 'on', 'CALL ins_commit()', 'CALL ins()' ],
	[ 'on', 'INSERT INTO t VALUES (1)', 'CALL auto()' ],
	[ 'on', 'nonsense' ],
	[ 'on', 'INSERT INTO t VALUES (1)', 'SELECT 1/0 FROM dual' ],
	[ 'on', 'SELECT * FROM remote_f' ],
	[ 'off', 'SELECT * FROM t' ],
	[ 'off', 'DECLARE c CURSOR FOR SELECT * FROM t', 'FETCH c' ],
	[ 'off', 'DECLARE n NUMBER; BEGIN SELECT MAX(a) INTO n FROM t; END;' ],
	[ 'off', 'CALL ins_commit()' ],
	[ 'off', 'INSERT INTO t VALUES (1)', 'CALL ins_commit()' ],
	[ 'off', 'INSERT INTO t VALUES (1)', 'BEGIN ROLLBACK; END;' ],
	[ 'off', 'CALL auto()' ],
	[ 'off', 'SELECT auto_f() FROM dual' ],
	[ 'off', "SELECT set_config('work_mem', '1MB', false) FROM dual" ],
	[ 'off', 'SET ivorysql.ddl_commit = on', 'INSERT INTO t VALUES (1)',
		'CREATE TABLE new2 (a NUMBER)' ]);
foreach my $case (@cases)
{
	my ($expected, @statements) = @$case;
	query('BEGIN');
	is($open, 'off', 'BEGIN alone') if $case == $cases[0];
	query($_) foreach @statements;
	is($open, $expected, join('; ', @statements));
	query('ROLLBACK');
	diag("still open after: @statements") if $open ne 'off';
	query('RESET ivorysql.ddl_commit');
}
is($open, 'off', 'off after ROLLBACK');

# Outside of a block
query('INSERT INTO t VALUES (1)');
is($open, 'off', 'a statement that commits itself');
query('BEGIN');
query('INSERT INTO t VALUES (1)');
is($open, 'on', 'open');
query('COMMIT');
is($open, 'off', 'off after COMMIT');
query('BEGIN');
query('INSERT INTO t VALUES (1)');
query("PREPARE TRANSACTION 'x'");
is($open, 'off', 'off after PREPARE TRANSACTION');
query("ROLLBACK PREPARED 'x'");

# A query has a snapshot for the rest of the transaction
query('BEGIN ISOLATION LEVEL REPEATABLE READ');
is($open, 'off', 'isolation level, no query yet');
query('SELECT * FROM t');
is($open, 'on', 'a query with a snapshot for the transaction');
query('ROLLBACK');

# It is only reported when it changes
my $before = $reports;
query('SELECT * FROM t') foreach (1 .. 3);
is($reports, $before, 'no report without a change');

$before = $reports;
query('SET ivorysql.report_transaction = off');
query('BEGIN');
query('INSERT INTO t VALUES (1)');
is($open, 'off', 'switched off');
query('ROLLBACK');
query('SET ivorysql.report_transaction = on');
is($reports, $before + 1, 'the first value again');
query('BEGIN');
query('INSERT INTO t VALUES (1)');
is($open, 'on', 'switched on again');
query('ROLLBACK');
is($open, 'off', 'off after ROLLBACK');
close($sock);

done_testing();
