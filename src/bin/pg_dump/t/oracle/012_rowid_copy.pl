# Copyright (c) 2026, IvorySQL Global Development Team

# The rows and ROWIDs of tables WITH ROWID must survive a dump and restore, in
# all formats and through both ports.

use strict;
use warnings FATAL => 'all';
use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More;

my $tempdir = PostgreSQL::Test::Utils::tempdir;
my $node = PostgreSQL::Test::Cluster->new('main');
$node->init;
$node->start;

my %port = (oracle => $node->oraport, pg => $node->port);

$node->safe_psql('postgres', 'CREATE DATABASE src');
$node->safe_psql(
	'src', q{
	CREATE TABLE opt (id number) WITH ROWID;
	ALTER TABLE opt SET (fillfactor=50, toast.autovacuum_enabled=false);
	INSERT INTO opt SELECT i FROM generate_series(1, 10) i;
	DELETE FROM opt WHERE id < 4;
	CREATE TABLE many (id int PRIMARY KEY, t varchar2(100),
		g int GENERATED ALWAYS AS (id * 2) STORED) WITH ROWID;
	INSERT INTO many (id, t) SELECT i, 'tab	and \ ' || i || chr(10) FROM generate_series(1, 3000) i;
	DELETE FROM many WHERE mod(id, 7) = 0;
	CREATE TABLE toasted (id int, t text, c clob) WITH ROWID;
	ALTER TABLE toasted ALTER t SET STORAGE EXTERNAL;
	INSERT INTO toasted SELECT i, rpad('t' || i, 9000 * i, 'x'), rpad('c' || i, 5000, 'y') FROM generate_series(1, 5) i;
	DELETE FROM toasted WHERE id = 2;
	CREATE TABLE nocol () WITH ROWID;
	INSERT INTO nocol DEFAULT VALUES;
	INSERT INTO nocol DEFAULT VALUES;
	CREATE TABLE par (a int) WITH ROWID;
	CREATE TABLE chi (b int) INHERITS (par);
	INSERT INTO par VALUES (1);
	INSERT INTO chi VALUES (2, 2), (3, 3);
	CREATE TABLE pt (a int, b varchar2(5)) PARTITION BY RANGE (a) WITH ROWID;
	CREATE TABLE pt1 PARTITION OF pt FOR VALUES FROM (0) TO (10);
	CREATE TABLE pt2 (b varchar2(5), a int) WITH ROWID WITH (autovacuum_enabled = false);
	ALTER TABLE pt ATTACH PARTITION pt2 FOR VALUES FROM (10) TO (20);
	INSERT INTO pt VALUES (1, 'x'), (2, 'x'), (11, 'x'), (12, NULL);
	DELETE FROM pt WHERE a IN (1, 11);
	CREATE UNLOGGED TABLE "Un""logged" (a int) WITH ROWID;
	INSERT INTO "Un""logged" VALUES (1), (2);
	CREATE TABLE before_rename (a int) WITH ROWID;
	INSERT INTO before_rename VALUES (1), (2);
	ALTER TABLE before_rename RENAME TO renamed;
	CREATE TABLE altered (a int);
	INSERT INTO altered VALUES (1), (2), (3);
	ALTER TABLE altered SET WITH ROWID;
	DELETE FROM altered WHERE a = 1;
	CREATE TYPE obj AS OBJECT (id int, n int);
	CREATE TABLE ot OF obj;
	INSERT INTO ot VALUES (1, 1), (2, 2), (3, 3);
	CREATE TABLE refs (id int, r REF obj) WITH ROWID;
	INSERT INTO refs VALUES (0, NULL);
	DELETE FROM refs;
	INSERT INTO refs SELECT o.id, REF(o) FROM ot o;
	DELETE FROM ot WHERE id = 1;
}, connect_to_oraport => 1);

# The data, the row numbers, and the numbers that new rows get.  The sequence
# hands out numbers in batches, so a new number is only known to be higher.
my $state = q{
	SELECT 'opt', id, (rowid).rowno FROM opt ORDER BY id;
	SELECT 'many', count(*), md5(string_agg(t || g || ' ' || (rowid).rowno, ',' ORDER BY id)) FROM many;
	SELECT 'toasted', id, (rowid).rowno, length(t), md5(t), md5(c::text) FROM toasted ORDER BY id;
	SELECT 'nocol', (rowid).rowno FROM nocol ORDER BY 2;
	SELECT 'par', tableoid::regclass, a, (rowid).rowno FROM par ORDER BY a;
	SELECT 'unlogged', a, (rowid).rowno FROM "Un""logged" ORDER BY a;
	SELECT 'renamed', a, (rowid).rowno FROM renamed ORDER BY a;
	SELECT 'altered', a, (rowid).rowno FROM altered ORDER BY a;
	SELECT 'ot', id, (rowid).rowno FROM ot ORDER BY id;
	SELECT relname, relhasrowid, reloptions FROM pg_class
	  WHERE relnamespace = 'public'::regnamespace AND relkind IN ('r', 'p') ORDER BY relname};
my $part_state = q{SELECT tableoid::regclass, a, b, (rowid).rowno FROM pt ORDER BY a};
my $part_rows = q{SELECT tableoid::regclass, a, b FROM pt ORDER BY a};
my $refs = q{SELECT (rowid).rowno, id, (DEREF(r)).n FROM refs ORDER BY id};

my %want = map { $_ => $node->safe_psql('src', $_) } ($state, $part_state, $part_rows);
$want{$refs} = $node->safe_psql('src', $refs, connect_to_oraport => 1);
is($want{$refs}, "2|1|\n3|2|2\n4|3|3", 'test data has a dangling REF');

sub check_restored
{
	my ($db, $label, %opt) = @_;

	is($node->safe_psql($db, $state), $want{$state}, "$label: rows and ROWIDs");
	my $q = $opt{via_root} ? $part_rows : $part_state;
	is($node->safe_psql($db, $q), $want{$q}, "$label: partitions");
	is($node->safe_psql($db, $refs, connect_to_oraport => 1),
		$want{$refs}, "$label: REFs");

	# New rows must not get a number that is in use
	$node->safe_psql(
		$db, q{
		INSERT INTO many (id, t) SELECT -i, 'new' FROM generate_series(1, 50) i;
		INSERT INTO pt SELECT mod(i, 20), 'new' FROM generate_series(1, 50) i;
		INSERT INTO ot SELECT i, i FROM generate_series(100, 150) i;
	});
	is($node->safe_psql($db, q{
		SELECT count(*) - count(DISTINCT (rowid).rowno) FROM many
		UNION ALL SELECT count(*) - count(DISTINCT (rowid).rowno) FROM pt1
		UNION ALL SELECT count(*) - count(DISTINCT (rowid).rowno) FROM pt2
		UNION ALL SELECT count(*) - count(DISTINCT (rowid).rowno) FROM ot
	}), "0\n0\n0\n0", "$label: new rows have new ROWIDs");
}

my $n = 0;

# Plain dumps: both ports for the dump and the restore
foreach my $from (sort keys %port)
{
	foreach my $to (sort keys %port)
	{
		foreach my $options ([], ['--inserts'], ['--load-via-partition-root'])
		{
			my $db = 'plain' . ++$n;
			my $label = "from $from to $to port @$options";

			$node->safe_psql('postgres', "CREATE DATABASE $db");
			$node->command_ok(
				[ 'pg_dump', '-p', $port{$from}, @$options, '-f', "$tempdir/$db.sql", 'src' ],
				"$label: dump");
			$node->command_ok(
				[ 'psql', '-X', '-q', '-v', 'ON_ERROR_STOP=1', '-p', $port{$to},
				  '-f', "$tempdir/$db.sql", $db ],
				"$label: restore");
			check_restored($db, $label,
				via_root => scalar(grep { /root/ } @$options));
		}
	}
}

my $sql = slurp_file("$tempdir/plain1.sql");
like($sql, qr/^COPY public\.many \(id, t\) FROM stdin WITH \(row_numbers\);$/m,
	'rows are dumped with COPY');
unlike($sql, qr/^INSERT/m, 'and not with INSERT');
like($sql, qr/rowid='true', fillfactor='50', toast\.autovacuum_enabled='false'/,
	'ROWID and storage parameters are in one list');

# Archives, in parallel and by section
foreach my $format (['-Fc'], [ '-Fd', '-j3' ])
{
	my $db = 'archive' . ++$n;
	my $file = "$tempdir/$db.archive";

	$node->safe_psql('postgres', "CREATE DATABASE $db");
	$node->command_ok([ 'pg_dump', @$format, '-f', $file, 'src' ], "@$format: dump");
	foreach my $section ('pre-data', 'data', 'post-data')
	{
		$node->command_ok(
			[ 'pg_restore', '--exit-on-error', '-j3', "--section=$section", '-d', $db, $file ],
			"@$format: restore $section");
	}
	check_restored($db, "@$format");
}

# Data only, into tables that had rows before.  Their sequences are further
# than the ones in the dump.
$node->safe_psql('postgres', 'CREATE DATABASE data_only');
$node->command_ok([ 'pg_dump', '--schema-only', '-f', "$tempdir/schema.sql", 'src' ], 'dump schema');
$node->command_ok([ 'pg_dump', '--data-only', '-f', "$tempdir/data.sql", 'src' ], 'dump data');
$node->command_ok([ 'psql', '-X', '-q', '-v', 'ON_ERROR_STOP=1', '-f', "$tempdir/schema.sql", 'data_only' ],
	'restore schema');
$node->safe_psql('data_only', q{
	INSERT INTO many (id, t) SELECT i, 'old' FROM generate_series(1, 20000) i;
	TRUNCATE many});
$node->command_ok([ 'psql', '-X', '-q', '-v', 'ON_ERROR_STOP=1', '-f', "$tempdir/data.sql", 'data_only' ],
	'restore data');
is($node->safe_psql('data_only', q{INSERT INTO many (id, t) VALUES (-1000, 'new') RETURNING (rowid).rowno > 20000}),
	't', 'the sequence of row numbers is not set back');
$node->safe_psql('data_only', 'DELETE FROM many WHERE id < 0');
check_restored('data_only', 'data only');

# Older versions could store rows without a number.  They must be restorable.
# A number can only get lost by a bug, so make one with a tampered dump.
$sql = slurp_file("$tempdir/plain1.sql");
$sql =~ s/^(COPY public\.altered [^\n]*\n)2\t2\n/${1}0\t2\n/m
  or die 'did not find the row';
append_to_file("$tempdir/lost.sql", $sql);
$node->safe_psql('postgres', 'CREATE DATABASE lost');
$node->command_ok([ 'psql', '-X', '-q', '-v', 'ON_ERROR_STOP=1', '-f', "$tempdir/lost.sql", 'lost' ],
	'restore a row that had lost its number');
is($node->safe_psql('lost', 'SELECT a, (rowid).rowno > 3 FROM altered ORDER BY a'),
	"2|t\n3|f", 'it gets a number that no other row has');

# What an older pg_dump wrote
$node->safe_psql('postgres', 'CREATE DATABASE old_dump');
append_to_file("$tempdir/old.sql", q{
CREATE TABLE public.old (
    id sys.number
) WITH ROWID
WITH (fillfactor='50');
INSERT INTO public.old (id) SELECT 4 FROM sys.ora_set_next_rowid('public.old'::regclass, 4) WHERE true;
INSERT INTO public.old (id) SELECT 5 FROM sys.ora_set_next_rowid('public.old'::regclass, 5) WHERE true;
});
$node->command_ok(
	[ 'psql', '-X', '-q', '-v', 'ON_ERROR_STOP=1', '-p', $port{oracle}, '-f', "$tempdir/old.sql", 'old_dump' ],
	'restore the form of an older version');
is($node->safe_psql('old_dump', 'SELECT id, (rowid).rowno FROM old ORDER BY id'),
	"4|4\n5|5", 'rows and ROWIDs of the older version');

# CREATE TABLE AS didn't make the sequence of the row numbers in older versions
$node->safe_psql('postgres', 'CREATE DATABASE no_sequence');
$node->safe_psql(
	'no_sequence', q{
	CREATE TABLE ctas WITH ROWID AS SELECT 1 AS a FROM dual;
	DELETE FROM pg_depend WHERE refobjid = 'ctas'::regclass AND objid = 'ctas_rowid_seq'::regclass;
	DROP SEQUENCE ctas_rowid_seq;
}, connect_to_oraport => 1);
$node->command_fails_like(
	[ 'pg_dump', '--binary-upgrade', '--schema-only', '-f', "$tempdir/upgrade.sql", 'no_sequence' ],
	qr/table "public.ctas" has no sequence for the row numbers of its ROWIDs.*SET WITHOUT ROWID/,
	'pg_upgrade refuses a table that has no sequence');
$node->command_ok([ 'pg_dump', '-f', "$tempdir/no_sequence.sql", 'no_sequence' ],
	'but it can be dumped');
$node->safe_psql('postgres', 'CREATE DATABASE with_sequence');
$node->command_ok(
	[ 'psql', '-X', '-q', '-v', 'ON_ERROR_STOP=1', '-f', "$tempdir/no_sequence.sql", 'with_sequence' ],
	'and restored');
is($node->safe_psql('with_sequence',
		'INSERT INTO ctas VALUES (2); SELECT count(DISTINCT rowid) FROM ctas'),
	'2', 'and then it has a sequence');

$node->stop('fast');
done_testing();
