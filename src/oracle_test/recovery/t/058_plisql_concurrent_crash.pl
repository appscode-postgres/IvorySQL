# Copyright (c) 2026, IvorySQL Global Development Team
#
# Concurrent sessions call a procedure that commits, rolls back and handles
# errors, while the server is stopped hard.  Nothing may be lost, and nothing
# may be done by half: the accounts must match the log of the transfers.

use strict;
use warnings FATAL => 'all';
use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More;
use Time::HiRes qw(usleep);

my $node = PostgreSQL::Test::Cluster->new('main');
$node->init;
$node->append_conf('postgresql.conf', 'max_connections = 30');
$node->start;

# The transfer adds first, so that a part of it must be undone if the source has
# not enough money (the check constraint fails).  Some calls also have an error
# that the procedure handles and goes on.
$node->safe_psql(
	'postgres', q{
SET ivorysql.compatible_mode = oracle;
CREATE TABLE account (id int PRIMARY KEY, amount int NOT NULL CHECK (amount >= 0));
INSERT INTO account SELECT i, 100 FROM generate_series(1, 20) i;
CREATE TABLE done (source int, target int, amount int);
CREATE TABLE refused (code text);
CREATE PROCEDURE transfer(s int, t int, k int) LANGUAGE plisql AS $$
BEGIN
	UPDATE account SET amount = amount + k WHERE id = t;
	INSERT INTO done VALUES (s, t, k);
	BEGIN
		UPDATE account SET amount = amount - k WHERE id = s;
	EXCEPTION WHEN OTHERS THEN
		ROLLBACK;
		INSERT INTO refused VALUES (SQLSTATE);
		COMMIT;
		RETURN;
	END;
	IF mod(k, 7) = 0 THEN
		BEGIN
			INSERT INTO account VALUES (1, 0);
		EXCEPTION WHEN dup_val_on_index THEN
			INSERT INTO refused VALUES ('handled');
		END;
	END IF;
	COMMIT;
EXCEPTION WHEN OTHERS THEN	-- a deadlock
	ROLLBACK;
	INSERT INTO refused VALUES (SQLSTATE);
	COMMIT;
END $$;
});

my $script = $node->basedir . '/transfer.sql';
append_to_file(
	$script, q{SET ivorysql.compatible_mode = oracle;
\set s random(1, 20)
\set t random(1, 20)
\set k random(1, 60)
CALL transfer(:s, :t, :k);
});

sub check_accounts
{
	my ($when) = @_;

	is($node->safe_psql('postgres', 'SELECT sum(amount), min(amount) >= 0 FROM account'),
		'2000|t', "$when: the sum is the same");
	is( $node->safe_psql(
			'postgres', q{
SELECT count(*) FROM account a WHERE amount <> 100
	+ coalesce((SELECT sum(amount) FROM done WHERE target = a.id), 0)
	- coalesce((SELECT sum(amount) FROM done WHERE source = a.id), 0)}),
		'0', "$when: accounts match the log");
	is( $node->safe_psql(
			'postgres',
			q{SELECT count(*) FROM refused WHERE code NOT IN ('handled', '23514', '40P01')}
		),
		'0',
		"$when: only the expected errors");
}

# A fixed number of transfers, without a crash
$node->command_ok(
	[ 'pgbench', '-n', '-c', '8', '-j', '2', '-t', '100', '-f', $script, 'postgres' ],
	'concurrent transfers');
check_accounts('without a crash');
is( $node->safe_psql(
		'postgres',
		q{SELECT (SELECT count(*) FROM done) + (SELECT count(*) FROM refused WHERE code <> 'handled')}
	),
	'800',
	'each call is done or refused');
cmp_ok(
	$node->safe_psql('postgres', q{SELECT count(*) FROM refused WHERE code = '23514'}),
	'>', 0, 'some transfers were refused');
cmp_ok(
	$node->safe_psql('postgres', q{SELECT count(*) FROM refused WHERE code = 'handled'}),
	'>', 0, 'some errors were handled');

# Stop the server hard while transfers are in progress
foreach my $round (1 .. 3)
{
	my $before = $node->safe_psql('postgres', 'SELECT count(*) FROM done');
	my ($out, $err) = ('', '');
	my $pgbench = IPC::Run::start(
		[
			$node->installed_command('pgbench'), '-n', '-c', '8', '-j', '2',
			'-t', '1000000', '-f', $script, '-h', $node->host, '-p', $node->port,
			'postgres'
		],
		'>', \$out, '2>', \$err);

	$node->poll_query_until('postgres',
		"SELECT count(*) >= $before + 200 FROM done")
	  or die 'timed out while waiting for transfers';
	$node->stop('immediate');
	$pgbench->finish;
	$node->start;
	check_accounts("crash $round");
}

$node->stop;
done_testing();
