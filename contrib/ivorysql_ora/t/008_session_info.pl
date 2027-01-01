# Copyright (c) 2026-2027, IvorySQL Global Development Team

# V$SESSION and V$SESSION_LONGOPS show what a program tells with
# DBMS_APPLICATION_INFO in other sessions, but only to those who may see it.

use strict;
use warnings FATAL => 'all';

use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More;

my %ora = (connect_to_oraport => 1);

my $node = PostgreSQL::Test::Cluster->new('session_info');
$node->init(extra => [
		'-m', 'oracle', '-C', 'interchange', '--encoding', 'UTF8',
		'--locale', 'C' ]);
$node->start;
$node->safe_psql(
	'postgres', q{
	CREATE USER ann;
	CREATE USER bob;
	CREATE USER monitor;
	GRANT pg_read_all_stats TO monitor;
	CREATE DATABASE other ENCODING 'LATIN1' LOCALE 'C' TEMPLATE template0;
});

my $ann = $node->background_psql(
	'postgres',
	connstr => $node->connstr('postgres', 1),
	extra_params => [ '--username' => 'ann' ]);
$ann->query_safe(q{
	CALL DBMS_APPLICATION_INFO.SET_MODULE('payroll', 'June');
	CALL DBMS_APPLICATION_INFO.SET_CLIENT_INFO(UNISTR('caf\00e9'));
	CALL DBMS_SESSION.SET_IDENTIFIER('secret');
	DECLARE
		rindex BINARY_INTEGER := DBMS_APPLICATION_INFO.SET_SESSION_LONGOPS_NOHINT;
		slno BINARY_INTEGER;
	BEGIN
		DBMS_APPLICATION_INFO.SET_SESSION_LONGOPS(rindex, slno, 'Salaries', sofar => 1, totalwork => 2);
	END;
/
});
my $pid = $ann->query_safe('SELECT pg_backend_pid()');

my $query = qq{
	SELECT module, action, client_identifier FROM v\$session WHERE sid = $pid;
	SELECT opname, sofar FROM v\$session_longops WHERE sid = $pid;
};
my $all = "payroll|June|secret\nSalaries|1";
is($node->safe_psql('postgres', $query, %ora), $all, 'administrator');
is($node->safe_psql('postgres', "SET ROLE monitor; $query", %ora),
	$all, 'member of pg_read_all_stats');
is($node->safe_psql('postgres', "SET ROLE ann; $query", %ora),
	$all, 'another session of the same user');
is($node->safe_psql('postgres', "SET ROLE bob; $query", %ora),
	'||', 'another user');
is( $node->safe_psql(
		'postgres',
		qq{SET ROLE bob; SELECT count(*) FROM sys._ora_session_info_list(); SELECT count(*) FROM sys._ora_session_longops_list()},
		%ora),
	"0\n0",
	'another user, with the functions behind the views');

# Another database can have another encoding
is( $node->safe_psql('other',
		"SELECT client_info FROM v\$session WHERE sid = $pid", %ora),
	'caf??',
	'characters from a database with another encoding');

# The row is gone with the session, also if another one gets its slot
$ann->quit;
$node->poll_query_until('postgres',
	"SELECT count(*) = 0 FROM pg_stat_activity WHERE pid = $pid");
is( $node->safe_psql(
		'postgres', q{
	SELECT count(*) FROM sys._ora_session_info_list();
	SELECT count(*) FROM v$session WHERE client_identifier IS NOT NULL;
}, %ora),
	"0\n0",
	'after the end of the session');

$node->stop;
done_testing();
