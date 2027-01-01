# Copyright (c) 2026-2027, IvorySQL Global Development Team

# The values of the OUT and IN OUT parameters of an anonymous block come in the
# formats that the client asks for when it binds the parameters.  This speaks
# the protocol itself, because it is also about which messages are sent: libpq
# would take a second row description as the start of another result.

use strict;
use warnings FATAL => 'all';

use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More;

# The direction of a parameter is part of its type's OID in a Parse message
use constant OUT => 0x40000000;
use constant INOUT => 0x60000000;

my $node = PostgreSQL::Test::Cluster->new('do_out');
$node->init;
$node->start;

if (!$PostgreSQL::Test::Utils::use_unix_sockets)
{
	$node->stop;
	plan skip_all => 'this needs Unix-domain sockets';
}

my $user = $node->safe_psql('postgres', 'SELECT current_user');
$node->safe_psql(
	'postgres', q{
	CREATE TYPE do_pair AS (a int, b varchar2(10));
	CREATE TYPE do_list AS TABLE OF NUMBER;
/
	CREATE TYPE do_obj AS OBJECT (a NUMBER, b VARCHAR2(10));
/
	CREATE TYPE do_objs AS TABLE OF do_obj;
/
	CREATE FUNCTION do_cursor RETURN SYS_REFCURSOR IS c SYS_REFCURSOR;
	BEGIN OPEN c FOR SELECT 1 FROM dual; RETURN c; END;
/
},
	connect_to_oraport => 1);

my %oid;
foreach my $type ('int4', 'text', 'sys.oradate', 'sys.oravarcharbyte',
	'sys.number', 'refcursor', 'do_pair', 'do_list', 'do_obj', 'do_objs', 'bytea', 'sys.clob')
{
	$oid{$type} = $node->safe_psql(
		'postgres',
		"SELECT '$type'::regtype::oid",
		connect_to_oraport => 1);
}

sub send_message
{
	my ($sock, $type, $body) = @_;
	$sock->syswrite($type . pack('N', 4 + length($body)) . $body);
}

# Read messages up to ReadyForQuery.  Returns their types, except for
# ParameterStatus and the like, and what is in those that matter here.
sub receive
{
	my ($sock) = @_;
	my %result = (flow => '', rows => [], columns => []);

	while (1)
	{
		my $header = '';
		while (length($header) < 5)
		{
			$sock->sysread($header, 5 - length($header), length($header))
			  or die "connection lost";
		}
		my ($type, $len) = unpack('a N', $header);
		my $body = '';
		while (length($body) < $len - 4)
		{
			$sock->sysread($body, $len - 4 - length($body), length($body))
			  or die "connection lost";
		}

		$result{flow} .= $type unless $type =~ /[RSKN]/;
		if ($type eq 'T')
		{
			my ($n, $rest) = unpack('n a*', $body);
			$result{columns} = [];
			for (1 .. $n)
			{
				(my ($name, undef, undef, $typeid, undef, undef, $format),
					$rest)
				  = unpack('Z* N n N n N n a*', $rest);
				push @{ $result{columns} }, "$name $typeid $format";
			}
		}
		elsif ($type eq 'D')
		{
			my ($n, $rest) = unpack('n a*', $body);
			my @row;
			for (1 .. $n)
			{
				(my $l, $rest) = unpack('N a*', $rest);
				if ($l == 0xFFFFFFFF) { push @row, undef; next; }
				push @row, substr($rest, 0, $l, '');
			}
			push @{ $result{rows} }, \@row;
		}
		elsif ($type eq 'E')
		{
			($result{error}) = $body =~ /\0M([^\0]*)/;
		}
		return \%result if $type eq 'Z';
	}
}

sub connect_port
{
	my ($port) = @_;
	require IO::Socket::UNIX;
	my $sock = IO::Socket::UNIX->new(Peer => $node->host . "/.s.PGSQL.$port")
	  or die "could not connect: $!";
	my $body = pack('N Z* Z* Z* Z* x',
		196608, 'user', $user, 'database', 'postgres');
	$sock->syswrite(pack('N', 4 + length($body)) . $body);
	receive($sock);
	return $sock;
}

# Parse, Describe (statement), Bind, Describe (portal), Execute, Sync
sub run
{
	my ($sock, $query, $types, $values, $formats) = @_;

	send_message($sock, 'P',
		pack('x Z* n N*', $query, scalar(@$types), @$types));
	send_message($sock, 'D', "S\0");
	send_message(
		$sock, 'B',
		pack('x x n n', 0, scalar(@$values))
		  . join('',
			map { defined($_) ? pack('N/a*', $_) : pack('N', 0xFFFFFFFF) }
			  @$values)
		  . pack('n n*', scalar(@$formats), @$formats));
	send_message($sock, 'D', "P\0");
	send_message($sock, 'E', pack('x N', 0));
	send_message($sock, 'S', '');
	return receive($sock);
}

my $ora = connect_port($node->oraport);
my ($query, @types, $r);

send_message($ora, 'Q', "SET nls_date_format = 'YYYY-MM-DD'\0");
receive($ora);

#
# Text, binary and mixed formats, with parameters of each direction
#
$query = q{DO $$ BEGIN
  :a := :b + 1;
  :c := to_date('2026-03-04 05:06:07', 'YYYY-MM-DD HH24:MI:SS');
  :d := :d || 'x';
  :e := :b + 0.5;
END; $$ USING OUT, IN, OUT, IN OUT, OUT};
@types = (
	$oid{int4} | OUT,
	$oid{int4},
	$oid{'sys.oradate'} | OUT,
	$oid{text} | INOUT,
	$oid{'sys.number'} | OUT);
my @values = (undef, 41, undef, 'in', undef);
my @names = (
	"\$1 $oid{int4}",
	"\$3 $oid{'sys.oradate'}",
	"\$4 $oid{text}",
	"\$5 $oid{'sys.number'}");
my @text = (42, '2026-03-04', 'inx', '41.5');

foreach my $formats ([], [0], [ 0, 0, 0, 0 ])
{
	my $name = 'text formats (' . join(',', @$formats) . ')';
	$r = run($ora, $query, \@types, \@values, $formats);
	# the row description comes when the block is executed, and only then
	is($r->{flow}, '1tn2nTDCZ', "messages with $name");
	is_deeply($r->{rows}, [ \@text ], "values with $name");
	is_deeply(
		$r->{columns},
		[ map { "$_ 0" } @names ],
		"row description with $name");
}

foreach my $formats ([1], [ 1, 1, 1, 1 ], [ 0, 1, 0, 1 ], [ 1, 0, 1, 0 ])
{
	my $name = 'formats (' . join(',', @$formats) . ')';
	my @want = @$formats == 1 ? (1) x 4 : @$formats;

	$r = run($ora, $query, \@types, \@values, $formats);
	is($r->{flow}, '1tn2nTDCZ', "messages with $name");
	is(join(',', map { (split / /)[2] } @{ $r->{columns} }),
		join(',', @want), "row description with $name");
	my $row = $r->{rows}[0];
	is($want[0] ? unpack('N', $row->[0]) : $row->[0], 42, "integer, $name");
	# microseconds since 2000, so the time of day is there
	is($want[1] ? unpack('q>', $row->[1]) : $row->[1],
		$want[1] ? 825915967000000 : '2026-03-04', "date, $name");
	is($row->[2], 'inx', "text, $name");
	is($want[3] ? unpack('n', $row->[3]) : $row->[3],
		$want[3] ? 2 : '41.5', "number, $name");
}

# the number of formats must match that of the values that are returned
$r = run($ora, $query, \@types, \@values, [ 1, 1 ]);
like(
	$r->{error},
	qr/bind message has 2 result formats but query has 4 columns/,
	'wrong number of formats');
$r = run($ora, $query, \@types, \@values, [2]);
like($r->{error}, qr/unsupported format code: 2/, 'unknown format');

#
# Nulls and other types
#
$query = q{DO $$ BEGIN :a := NULL; :b := NULL; END; $$ USING OUT, OUT};
@types = ($oid{int4} | OUT, $oid{'sys.oradate'} | OUT);
foreach my $formats ([0], [1], [ 1, 0 ])
{
	$r = run($ora, $query, \@types, [ undef, undef ], $formats);
	is_deeply($r->{rows}, [ [ undef, undef ] ],
		'nulls with formats (' . join(',', @$formats) . ')');
}

$query = q{DO $$ BEGIN
  :a := 'abc'; :b := 'lob'; :c := do_cursor(); :d := '\x0102'::bytea;
END; $$ USING OUT, OUT, OUT, OUT};
@types = map { $oid{$_} | OUT }
  ('sys.oravarcharbyte', 'sys.clob', 'refcursor', 'bytea');
@values = (undef) x 4;
$r = run($ora, $query, \@types, \@values, [0]);
is($r->{error}, undef, 'no error with text format');
is_deeply([ @{ $r->{rows}[0] || [] }[ 0, 1, 3 ] ],
	[ 'abc', 'lob', '\x0102' ], 'text format of other types');
my $r2 = run($ora, $query, \@types, \@values, [1]);
is($r2->{error}, undef, 'no error with binary format');
my $row = $r2->{rows}[0] || [];
is_deeply([ @$row[ 0, 1, 3 ] ], [ 'abc', 'lob', "\x01\x02" ],
	'binary format of other types');
like($row->[2] || '', qr/^<unnamed portal/, 'binary format of a cursor');

# composite types and collection types made by CREATE TYPE; the elements that
# were deleted are left out
$query = q{DO $$ DECLARE x do_list := do_list(1, 2, 3); BEGIN
  :a := ROW(1, 'x')::do_pair; :b := do_obj(2, 'y'); x.DELETE(2); :c := x;
  :d := do_objs(do_obj(3, 'z')); x := :e; x.EXTEND; x(x.LAST) := 7; :e := x;
END; $$ USING OUT, OUT, OUT, OUT, IN OUT};
@types = (
	$oid{do_pair} | OUT,
	$oid{do_obj} | OUT,
	$oid{do_list} | OUT,
	$oid{do_objs} | OUT,
	$oid{do_list} | INOUT);
@values = (undef, undef, undef, undef, '{5,6}');
$r = run($ora, $query, \@types, \@values, [0]);
is($r->{error}, undef, 'no error with composite types and collections');
is_deeply(
	$r->{rows},
	[ [ '(1,x)', '(2,y)', '{1,3}', '{"(3,z)"}', '{5,6,7}' ] ],
	'text format of composite types and collections');
$r = run($ora, $query, \@types, \@values, [1]);
$row = $r->{rows}[0] || [];
# the number of fields
is_deeply(
	[ map { unpack('N', $_) } @$row[ 0, 1 ] ],
	[ 2, 2 ],
	'binary format of composite types');
# dimensions, flags, element type and number of elements of an array
is_deeply(
	[ map { [ (unpack('N4', $_))[ 0, 2, 3 ] ] } @$row[ 2, 3, 4 ] ],
	[
		[ 1, $oid{'sys.number'}, 2 ],
		[ 1, $oid{do_obj}, 1 ],
		[ 1, $oid{'sys.number'}, 3 ]
	],
	'binary format of collections');

# a length for the parameter
$r = run(
	$ora,
	q{DO $$ BEGIN :a := 'abc'; END; $$ USING OUT PARAMSLENGTH 5},
	[ $oid{'sys.oravarcharbyte'} | OUT ],
	[undef], [1]);
is_deeply($r->{rows}, [ ['abc'] ], 'parameter with a length');

#
# What does not return values must not change
#
foreach my $formats ([], [1], [ 1, 1 ])
{
	my $name = 'formats (' . join(',', @$formats) . ')';
	$r = run($ora, 'DO $$ BEGIN NULL; END; $$', [], [], $formats);
	is($r->{flow}, '1tn2nCZ', "block without parameters, $name");
	$r = run($ora, 'DO $$ DECLARE x int; BEGIN x := :a; END; $$ USING IN',
		[ $oid{int4} ], [1], $formats);
	is($r->{flow}, '1tn2nCZ', "block with an IN parameter, $name");
}
$r = run($ora, 'SELECT 1 a, :b b FROM dual', [ $oid{int4} ], [2], [ 1, 0 ]);
is($r->{flow}, '1tT2TDCZ', 'query');
is_deeply($r->{rows}, [ [ pack('N', 1), 2 ] ], 'mixed formats of a query');

my $pg = connect_port($node->port);
foreach my $formats ([], [1])
{
	$r = run($pg, 'DO $$ BEGIN NULL; END; $$', [], [], $formats);
	is($r->{flow}, '1tn2nCZ', 'block in PostgreSQL mode');
}
$r = run($pg, 'SELECT 1 a, $1 b', [ $oid{int4} ], [2], [ 1, 0 ]);
is($r->{flow}, '1tT2TDCZ', 'query in PostgreSQL mode');
is_deeply($r->{rows}, [ [ pack('N', 1), 2 ] ],
	'mixed formats in PostgreSQL mode');

$ora->close;
$pg->close;
$node->stop;
done_testing();
