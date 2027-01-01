# Copyright (c) 2026, IvorySQL Global Development Team

# Version 1.2 of the extension replaces the dictionary views.  Update it
# through both ports, and keep what belongs to the user.

use strict;
use warnings FATAL => 'all';

use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More;

my $node = PostgreSQL::Test::Cluster->new('dictionary_upgrade');
$node->init(extra => [ '-m', 'oracle', '-C', 'interchange' ]);
$node->start;

my $definitions_query = q{
SELECT c.relname, c.reloptions, pg_get_viewdef(c.oid)
  FROM pg_class c WHERE relnamespace = 'sys'::regnamespace AND relkind = 'v'
  ORDER BY c.relname};
my $routines_query = q{
SELECT 'f', p.oid::regprocedure::text, p.prorettype::regtype::text, md5(p.prosrc), p.proconfig::text, p.proacl::text
  FROM pg_proc p WHERE pronamespace = 'sys'::regnamespace
UNION ALL
SELECT 'p', k.pkgname::text, NULL, md5(k.pkgsrc || b.bodysrc), NULL, k.pkgacl::text
  FROM pg_package k LEFT JOIN pg_package_body b ON b.pkgoid = k.oid WHERE k.pkgnamespace = 'sys'::regnamespace
ORDER BY 1, 2};
my $views_query = q{
SELECT c.relname, c.reloptions, string_agg(a.attname || ' ' || format_type(a.atttypid, a.atttypmod), ', ' ORDER BY a.attnum)
  FROM pg_class c JOIN pg_attribute a ON a.attrelid = c.oid
  WHERE c.relnamespace = 'sys'::regnamespace AND c.relkind = 'v'
  GROUP BY c.oid ORDER BY c.relname};

foreach my $port ('Oracle', 'PostgreSQL')
{
	my $db = lc($port) . '_port';
	my %ora = (connect_to_oraport => 1);
	my @update = ($db, 'ALTER EXTENSION ivorysql_ora UPDATE',
		$port eq 'Oracle' ? %ora : ());

	$node->safe_psql('postgres', "CREATE DATABASE $db");
	$node->safe_psql(
		$db, q{
		DROP EXTENSION ivorysql_ora CASCADE;
		CREATE EXTENSION ivorysql_ora VERSION '1.1';
		CREATE TABLE emp (id number PRIMARY KEY, name varchar2(10) DEFAULT 'x');
		CREATE SEQUENCE s1;
		CREATE PUBLIC SYNONYM dict FOR public.emp;
		CREATE VIEW mine AS SELECT sequence_name FROM sys.all_sequences;
	}, %ora);

	# Before the update only those to whom it was granted can use DBMS_SESSION.
	$node->safe_psql($db, 'CREATE ROLE lob_user; CREATE ROLE session_user1', %ora)
	  if $port eq 'Oracle';
	$node->safe_psql($db,
		'GRANT EXECUTE ON PACKAGE sys.dbms_session TO session_user1', %ora);

	# A view of the user that depends on an old one is not dropped.  It is
	# compiled again when it is used.
	my ($ret, $stdout, $stderr) = $node->psql(@update);
	is($ret, 0, "$port port: update with a dependent view")
	  or diag $stderr;
	is( $node->safe_psql(
			$db, q{SELECT * FROM mine WHERE sequence_name = 'S1'}, %ora),
		'S1',
		"$port port: the view works after the update");
	is( $node->safe_psql(
			$db,
			q{SELECT status FROM user_objects WHERE object_name = 'MINE'},
			%ora),
		'VALID',
		"$port port: status of the view");

	is( $node->safe_psql(
			$db,
			q{SELECT table_name, column_name, data_default FROM user_tab_columns WHERE table_name = 'EMP' ORDER BY column_id},
			%ora),
		"EMP|ID|\nEMP|NAME|'x'",
		"$port port: USER_TAB_COLUMNS");
	is( $node->safe_psql(
			$db,
			q{SELECT sequence_name, last_number FROM user_sequences}, %ora),
		'S1|1',
		"$port port: USER_SEQUENCES");
	is($node->safe_psql($db, 'SELECT count(*) FROM dict', %ora),
		0, "$port port: public synonym of the user");
	is( $node->safe_psql(
			$db,
			q{SELECT count(*) FROM dictionary WHERE table_name = 'USER_TABLES'},
			%ora),
		1,
		"$port port: DICTIONARY");
	is( $node->safe_psql(
			$db,
			q{SELECT thread#, status FROM v$instance}, %ora),
		'1|OPEN',
		"$port port: column names");

	is( $node->safe_psql($db, $views_query),
		$node->safe_psql('postgres', $views_query),
		"$port port: the views are those of a new database");
	is( $node->safe_psql($db, $definitions_query),
		$node->safe_psql('postgres', $definitions_query),
		"$port port: definitions of the views");

	# DBMS_LOB is new, and every user may use it, unless this was revoked.
	is( $node->safe_psql(
			$db,
			q{SET ROLE lob_user; SELECT DBMS_LOB.SUBSTR('abc', 1, 2) FROM dual},
			%ora),
		'b',
		"$port port: DBMS_LOB");
	$node->safe_psql($db,
		'REVOKE EXECUTE ON PACKAGE sys.dbms_lob FROM PUBLIC', %ora);

	# The same for DBMS_ASSERT
	my $assert = q{SET ROLE lob_user; SELECT SYS.DBMS_ASSERT.NOOP('a') FROM dual};
	is($node->safe_psql($db, $assert, %ora), 'a', "$port port: DBMS_ASSERT");
	$node->safe_psql($db,
		'REVOKE EXECUTE ON PACKAGE sys.dbms_assert FROM PUBLIC', %ora);

	# These packages are older, and the update lets every user use them.
	my $output =
	  q{CALL DBMS_OUTPUT.ENABLE(); SELECT UTL_MATCH.EDIT_DISTANCE('a', 'b') FROM dual};
	$node->safe_psql($db, "SET ROLE lob_user; $output", %ora);
	$node->safe_psql($db,
		'REVOKE EXECUTE ON PACKAGE sys.dbms_output, sys.utl_match FROM PUBLIC',
		%ora);

	# Methods of XMLTYPE
	is( $node->safe_psql(
			$db,
			q{SELECT XMLELEMENT("a", XMLTYPE('<b>1</b>')).extract('/a/b').getStringVal() FROM dual},
			%ora),
		'<b>1</b>',
		"$port port: methods of XMLTYPE");

	# The same for DBMS_SESSION and DBMS_APPLICATION_INFO
	my $set_info =
	  q{CALL DBMS_SESSION.SET_IDENTIFIER('me'); CALL DBMS_APPLICATION_INFO.SET_ACTION('a')};
	$node->safe_psql($db, "SET ROLE lob_user; $set_info", %ora);
	$node->safe_psql($db,
		'REVOKE EXECUTE ON PACKAGE sys.dbms_session, sys.dbms_application_info FROM PUBLIC',
		%ora);
	# A new database has a public synonym of this name from the extension.
	$node->safe_psql($db, 'DROP PUBLIC SYNONYM dict', %ora);
	my $dump = $node->basedir . "/$db.dump";
	$node->command_ok(
		[
			'pg_dump', '--format=custom', '--file' => $dump,
			'--port' => ($port eq 'Oracle' ? $node->oraport : $node->port), $db
		],
		"$port port: dump");
	$node->safe_psql('postgres', "CREATE DATABASE ${db}_copy");
	$node->command_ok(
		[
			'pg_restore', '--exit-on-error',
			'--port' => ($port eq 'Oracle' ? $node->oraport : $node->port),
			'--dbname' => "${db}_copy", $dump
		],
		"$port port: restore");
	($ret, $stdout, $stderr) = $node->psql(
		"${db}_copy",
		q{SET ROLE lob_user; SELECT DBMS_LOB.SUBSTR('abc', 1, 2) FROM dual},
		%ora);
	isnt($ret, 0, "$port port: REVOKE survives dump and restore");
	like($stderr, qr/permission denied for package/,
		"$port port: the user has no right to the restored package");
	($ret, $stdout, $stderr) = $node->psql("${db}_copy", $assert, %ora);
	like($stderr, qr/permission denied for package/,
		"$port port: the same for DBMS_ASSERT");
	foreach my $call (split(/; /, "$set_info; $output"))
	{
		($ret, $stdout, $stderr) =
		  $node->psql("${db}_copy", "SET ROLE lob_user; $call", %ora);
		like($stderr, qr/permission denied for package/,
			"$port port: no right to $call after the restore");
	}
	($ret, $stdout, $stderr) = $node->psql("${db}_copy",
		q{SET ROLE session_user1; CALL DBMS_SESSION.SET_IDENTIFIER('me')}, %ora);
	is($ret, 0, "$port port: an older GRANT survives update, dump and restore")
	  or diag $stderr;

	# The extension owns everything that it made.
	$node->safe_psql(
		$db, q{DROP TABLE emp; DROP SEQUENCE s1;
		DROP VIEW IF EXISTS mine; DROP EXTENSION ivorysql_ora CASCADE;}, %ora);
	is( $node->safe_psql(
			$db,
			q{SELECT (SELECT count(*) FROM pg_synonym) + (SELECT count(*) FROM pg_class
				WHERE relnamespace = 'sys'::regnamespace AND relkind = 'v')}),
		0,
		"$port port: nothing is left after DROP EXTENSION");
}

# The scripts make the same objects with all settings of the session.
foreach my $case ('normal', 'interchange', 'lowercase')
{
	foreach my $port ('Oracle', 'PostgreSQL')
	{
		my $db = lc("${case}_$port");
		my %ora = ($port eq 'Oracle') ? (connect_to_oraport => 1) : ();

		$node->safe_psql('postgres', "CREATE DATABASE $db");
		$node->safe_psql(
			$db, qq{
			DROP EXTENSION ivorysql_ora CASCADE;
			SET ivorysql.identifier_case_switch = $case;
			SET ivorysql.enable_emptystring_to_NULL = off;
			SET nls_length_semantics = char;
			SET search_path = pg_catalog;
			CREATE EXTENSION ivorysql_ora;
			SELECT 1/(current_setting('ivorysql.identifier_case_switch') = '$case')::int;
		}, %ora);
		is( $node->safe_psql($db, $definitions_query),
			$node->safe_psql('postgres', $definitions_query),
			"CREATE EXTENSION, $port port, $case: definitions of the views");
		is( $node->safe_psql($db, $routines_query),
			$node->safe_psql('postgres', $routines_query),
			"CREATE EXTENSION, $port port, $case: functions and packages");
	}
}

$node->stop;
done_testing();
