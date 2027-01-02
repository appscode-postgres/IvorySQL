# Copyright (c) 2026-2027, IvorySQL Global Development Team

# In Oracle mode, virtual generated columns and row filters of publications can't
# call package functions.  Older versions accepted them, so pg_upgrade looks for
# them first and lists them.

use strict;
use warnings FATAL => 'all';

use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More;

my $mode = $ENV{PG_TEST_PG_UPGRADE_MODE} || '--copy';

my $old = PostgreSQL::Test::Cluster->new('old');
$old->init;
$old->start;
my $new = PostgreSQL::Test::Cluster->new('new');
$new->init;

sub run_sql
{
	my ($node, $sql) = @_;
	return $node->safe_psql('postgres', $sql, connect_to_oraport => 1);
}

run_sql($old, q{CREATE PACKAGE pk IS
  FUNCTION f(n number) RETURN number DETERMINISTIC;
  FUNCTION g(n number) RETURN number;
END;
/
CREATE PACKAGE BODY pk IS
  FUNCTION f(n number) RETURN number DETERMINISTIC IS BEGIN RETURN n + 1; END;
  FUNCTION g(n number) RETURN number IS BEGIN RETURN n + 2; END;
END;
/
});
run_sql($old, 'CREATE TABLE stored (a number, b number GENERATED ALWAYS AS (pk.f(a)) STORED)');
run_sql($old, 'CREATE INDEX stored_b ON stored (pk.f(a))');
run_sql($old, 'INSERT INTO stored (a) VALUES (1)');
run_sql($old, 'CREATE TABLE virt (a number, "B c" number GENERATED ALWAYS AS (a + 1) VIRTUAL)');
run_sql($old, 'CREATE PUBLICATION filtered FOR TABLE stored WHERE (a > 1)');

# This version doesn't make such objects, so only add what the catalog of an
# older one says about them.
my $depend = q{SET allow_system_table_mods = on;
  INSERT INTO pg_depend
  SELECT %s, o.oid, 0, 'pg_package'::regclass, p.oid, 0, 'n' FROM pg_package p, %s;};
$old->safe_psql('postgres',
	sprintf($depend, "'pg_attrdef'::regclass",
		"pg_attrdef o WHERE o.adrelid = 'virt'::regclass AND p.pkgname = 'pk'"));
$old->safe_psql('postgres',
	sprintf($depend, "'pg_publication_rel'::regclass", "pg_publication_rel o WHERE p.pkgname = 'pk'"));

# Nor does it make an index with a function that isn't DETERMINISTIC.  Here the
# declaration changes later.
run_sql($old, q{CREATE OR REPLACE PACKAGE pk IS
  FUNCTION f(n number) RETURN number;
  FUNCTION g(n number) RETURN number;
END;
/
CREATE OR REPLACE PACKAGE BODY pk IS
  FUNCTION f(n number) RETURN number IS BEGIN RETURN n + 1; END;
  FUNCTION g(n number) RETURN number IS BEGIN RETURN n + 2; END;
END;
/
});
$old->stop;

sub pg_upgrade
{
	return (
		'pg_upgrade', '--no-sync',
		'--old-datadir' => $old->data_dir,
		'--new-datadir' => $new->data_dir,
		'--old-bindir' => $old->config_data('--bindir'),
		'--new-bindir' => $new->config_data('--bindir'),
		'--socketdir' => $new->host,
		'--old-port' => $old->port,
		'--new-port' => $new->port,
		$mode, @_);
}

# pg_upgrade writes its scripts to the current directory.
chdir $PostgreSQL::Test::Utils::tmp_check;

command_checks_all(
	[ pg_upgrade('--check') ],
	1,
	[qr/virtual generated columns or row filters/],
	[qr/^$/],
	'--check finds the expressions');
my ($list) = glob($new->data_dir
	  . '/pg_upgrade_output.d/*/functions_in_expressions.txt');
is( defined $list ? slurp_file($list) : '',
	qq{In database: postgres
  column "B c" of table public.virt uses package public.pk
  row filter of publication filtered for table public.stored uses package public.pk
},
	'list of the expressions');

# Without these objects, the upgrade works and keeps the others.
$old->start;
run_sql($old, 'DROP PUBLICATION filtered');
run_sql($old, 'DROP TABLE virt');
$old->stop;
command_ok([ pg_upgrade() ], 'upgrade');
$new->start;
run_sql($new, 'INSERT INTO stored (a) VALUES (2)');
is(run_sql($new, 'SELECT a, b FROM stored ORDER BY a'), "1|2\n2|3", 'the stored column');
like(
	run_sql($new, q{SELECT pg_get_indexdef('stored_b'::regclass)}),
	qr/pk\.f\(a\)/,
	'the index');
$new->stop;

done_testing();
