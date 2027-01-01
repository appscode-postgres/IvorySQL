# Copyright (c) 2026-2027, IvorySQL Global Development Team

# In Oracle mode, FLOAT, REAL, DOUBLE PRECISION, NUMERIC and DECIMAL are kinds of
# NUMBER.  Tables, views and functions must keep their types, whichever port is
# used to dump and to restore them, and in pg_upgrade.

use strict;
use warnings FATAL => 'all';

use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More;

my $node = PostgreSQL::Test::Cluster->new('float');
$node->init(extra => [ '-m', 'oracle', '-C', 'interchange' ]);
$node->start;

sub ora_sql
{
	my ($sql, $db, $server) = @_;
	return ($server // $node)
	  ->safe_psql($db // 'postgres', $sql, connect_to_oraport => 1);
}

# The same statement through both ports.  CAST and the names of types mean
# something else in each of them.
my $objects = q{
	CREATE TABLE %1$s_t (a double precision, b real, c numeric, d decimal(5, 1),
		e float(10), f float8, g float4, h double precision[], i numeric(4, 2)[]);
	INSERT INTO %1$s_t VALUES (1.0 / 3, 1.0 / 3, 1.5, 1.25, 123456.789, 0.1, 0.1,
		'{0.1}', '{1.255}');
	CREATE VIEW %1$s_v AS SELECT a, CAST(a AS real) AS b, CAST(b AS numeric(5, 2)) AS c,
		CAST(c AS float(4)) AS d, a::double precision AS e, double precision '1.5' AS f,
		CAST(a AS decimal) AS g, numeric '2.5' AS h FROM %1$s_t;
	CREATE INDEX %1$s_i ON %1$s_t ((CAST(a AS float(7))), (CAST(f AS double precision)));
	ALTER TABLE %1$s_t ADD CHECK (CAST(c AS numeric(3)) < 10);
	CREATE DOMAIN %1$s_d AS double precision CHECK (VALUE < CAST(10 AS real));
	CREATE FUNCTION %1$s_f (x double precision, y numeric DEFAULT CAST(1.5 AS numeric)) RETURNS real
		LANGUAGE sql AS 'SELECT CAST(x + CAST(y AS double precision) AS real)';
};
$objects .= "/\n";
ora_sql(sprintf($objects, 'ora'));
$objects =~ s{/\n$}{};
$node->safe_psql('postgres', sprintf($objects, 'pg'));
# a PL/iSQL function and a package keep the text of their types
ora_sql(q{
CREATE FUNCTION ora_p (x NUMERIC) RETURN VARCHAR2 IS
  a DOUBLE PRECISION := 1/3;
  b NUMERIC := 1.5;
  c FLOAT(4) := x;
BEGIN
  RETURN a || ' ' || b || ' ' || c;
END;
/
CREATE PACKAGE ora_pkg IS
  a CONSTANT NUMERIC := 1.5;
  TYPE list IS TABLE OF FLOAT(4) INDEX BY BINARY_INTEGER;
  FUNCTION f (x DOUBLE PRECISION) RETURN REAL;
END;
/
CREATE PACKAGE BODY ora_pkg IS
  FUNCTION f (x DOUBLE PRECISION) RETURN REAL IS
    l list;
  BEGIN
    l(1) := x;
    RETURN l(1) + a;
  END;
END;
/
});

my @queries = (
	(map { "SELECT * FROM ${_}_t" } ('ora', 'pg')),
	(map { "SELECT * FROM ${_}_v" } ('ora', 'pg')),
	q{SELECT c.relname, a.attname, format_type(a.atttypid, a.atttypmod)
	    FROM pg_attribute a JOIN pg_class c ON c.oid = a.attrelid
	   WHERE c.relname ~ '^(ora|pg)_[tvi]$' AND a.attnum > 0 ORDER BY c.relname, a.attnum},
	q{SELECT c.relname, pg_get_viewdef(c.oid) FROM pg_class c WHERE c.relname ~ '^(ora|pg)_v$' ORDER BY c.relname},
	q{SELECT c.relname, pg_get_indexdef(c.oid) FROM pg_class c WHERE c.relname ~ '^(ora|pg)_i$' ORDER BY c.relname},
	q{SELECT conname, pg_get_constraintdef(oid) FROM pg_constraint WHERE contype = 'c' AND conname ~ '^(ora|pg)_[td]_' ORDER BY conname},
	q{SELECT typname, format_type(typbasetype, typtypmod) FROM pg_type WHERE typname ~ '^(ora|pg)_d$' ORDER BY typname},
	q{SELECT proname, pg_get_function_arguments(oid), pg_get_function_result(oid) FROM pg_proc WHERE proname ~ '^(ora|pg)_[fp]$' ORDER BY proname},
	'SELECT ora_f(0.1), pg_f(0.1), ora_p(123), ora_pkg.f(1.25) FROM dual',
	q{SELECT table_name, column_name, data_type, data_precision, data_scale FROM user_tab_columns WHERE table_name IN ('ORA_T', 'PG_T') ORDER BY table_name, column_id}
);
my %before = map { $_ => ora_sql($_) } @queries;

is( $before{ $queries[0] },
	'0.33333333333333333333333333333333333333|0.3333333333333333333|2|1.3|123500|0.1|0.1|{0.1}|{1.26}',
	'table of the Oracle port');
is( $before{ $queries[1] },
	'0.3333333333333333|0.33333334|1.5|1.3|123456.79|0.1|0.1|{0.1}|{1.26}',
	'table of the PostgreSQL port');
like(
	$before{ $queries[4] },
	qr/ora_t\|a\|number\(126,-127\)\nora_t\|b\|number\(63,-127\)\nora_t\|c\|number\(38,0\)\nora_t\|d\|number\(5,1\)\nora_t\|e\|number\(10,-127\)\nora_t\|f\|pg_catalog.float8\nora_t\|g\|pg_catalog.float4\nora_t\|h\|number\(126,-127\)\[\]\nora_t\|i\|number\(4,2\)\[\]/,
	'types of the Oracle port');
like(
	$before{ $queries[4] },
	qr/pg_t\|a\|pg_catalog.float8\npg_t\|b\|pg_catalog.float4\npg_t\|c\|pg_catalog.numeric\npg_t\|d\|pg_catalog.numeric\(5,1\)\npg_t\|e\|pg_catalog.float4/,
	'types of the PostgreSQL port');

my %port = (pg => $node->port, ora => $node->oraport);
foreach my $dump_port ('pg', 'ora')
{
	my $dump = $node->basedir . "/dump_$dump_port.sql";
	$node->command_ok(
		[
			'pg_dump', '--no-sync',
			'--file' => $dump,
			'--port' => $port{$dump_port},
			'postgres'
		],
		"pg_dump through the port $dump_port");

	foreach my $restore_port ('pg', 'ora')
	{
		my $db = "r_${dump_port}_$restore_port";
		$node->safe_psql('postgres', "CREATE DATABASE $db");
		$node->command_ok(
			[
				'psql', '--no-psqlrc', '--quiet',
				'--set' => 'ON_ERROR_STOP=1',
				'--file' => $dump,
				'--port' => $port{$restore_port},
				$db
			],
			"restore of $dump_port through the port $restore_port");
		is(ora_sql($_, $db), $before{$_}, "$db: $_") foreach @queries;
	}
}
$node->stop;

# pg_upgrade
my $new = PostgreSQL::Test::Cluster->new('float_new');
$new->init(extra => [ '-m', 'oracle', '-C', 'interchange' ]);
my $bindir = $new->config_data('--bindir');
chdir ${PostgreSQL::Test::Utils::tmp_check};
command_ok(
	[
		'pg_upgrade', '--no-sync',
		'--old-datadir' => $node->data_dir,
		'--new-datadir' => $new->data_dir,
		'--old-bindir' => $bindir,
		'--new-bindir' => $bindir,
		'--socketdir' => $new->host,
		'--old-port' => $node->port,
		'--new-port' => $new->port
	],
	'pg_upgrade');
$new->start;
is(ora_sql($_, 'postgres', $new), $before{$_}, "pg_upgrade: $_")
  foreach @queries;
$new->stop;

done_testing();
