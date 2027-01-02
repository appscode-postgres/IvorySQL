# Copyright (c) 2026-2027, IvorySQL Global Development Team

# A client gives the type of each parameter when it prepares a statement.  The
# two bits 0x20000000 and 0x40000000 of this number say if the parameter is IN,
# OUT or IN OUT.  Check that all types of sys with a fixed OID can be used there,
# in each of these modes.

use strict;
use warnings FATAL => 'all';

use IO::Socket::INET;
use IO::Socket::UNIX;
use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More;

use constant {
	MODE_NONE => 0,
	MODE_IN => 0x20000000,
	MODE_OUT => 0x40000000,
	MODE_INOUT => 0x60000000,
};

my $node = PostgreSQL::Test::Cluster->new('bind');
$node->init;
$node->start;

sub run_sql
{
	my ($sql) = @_;
	return $node->safe_psql('postgres', $sql, connect_to_oraport => 1);
}

plan skip_all => 'this test requires working raw_connect()'
  unless $node->raw_connect_works();

my $user = run_sql('SELECT rolname FROM pg_roles WHERE oid = 10');
my $sock;

sub read_bytes
{
	my ($length) = @_;
	my $data = '';
	while (length($data) < $length)
	{
		my $n = sysread($sock, $data, $length - length($data), length($data));
		die "connection lost" unless $n;
	}
	return $data;
}

# Read all messages up to ReadyForQuery.
sub read_answer
{
	my @messages;
	while (1)
	{
		my ($type, $length) = unpack('aN', read_bytes(5));
		push @messages, [ $type, read_bytes($length - 4) ];
		return @messages if $type eq 'Z';
	}
}

sub message
{
	my ($type, $data) = @_;
	return pack('aNa*', $type, length($data) + 4, $data);
}

sub connect_to_server
{
	my $path = $node->host . '/.s.PGSQL.' . $node->oraport;
	$sock =
	  $PostgreSQL::Test::Utils::use_unix_sockets
	  ? IO::Socket::UNIX->new(Type => SOCK_STREAM(), Peer => $path)
	  : IO::Socket::INET->new(
		PeerHost => $node->host,
		PeerPort => $node->oraport,
		Proto => 'tcp');
	die "could not connect: $!" unless $sock;

	my $startup = pack('N(Z*)*x',
		196608, user => $user, database => 'postgres', client_encoding => 'UTF8');
	syswrite($sock, pack('Na*', length($startup) + 4, $startup));
	read_answer();
}

# Run a statement with one parameter and return its first row or the error.
sub bind_one
{
	my ($sql, $type, $value) = @_;

	syswrite(
		$sock,
		message('P', pack('Z*Z*nN', '', $sql, 1, $type))
		  . message(
			'B',
			pack('Z*Z*nn', '', '', 0, 1)
			  . (defined $value ? pack('N/a*', $value) : pack('N', 0xFFFFFFFF))
			  . pack('n', 0))
		  . message('D', pack('aZ*', 'P', ''))
		  . message('E', pack('Z*N', '', 0))
		  . message('S', ''));
	foreach my $message (read_answer())
	{
		my ($kind, $data) = @$message;
		if ($kind eq 'D')
		{
			my ($columns, $length) = unpack('nN', $data);
			return $length == 0xFFFFFFFF ? 'NULL' : substr($data, 6, $length);
		}
		if ($kind eq 'E')
		{
			my %fields = map { substr($_, 0, 1) => substr($_, 1) }
			  grep { $_ ne '' } split(/\0/, $data);
			return join(': ', grep { defined } 'ERROR', @fields{qw(M D)});
		}
	}
	return 'nothing';
}

connect_to_server();

# the parameter of a query, and a variable of a block
my %statements = (
	object_ref => [ 'SELECT $1 IS NULL', undef, 't', 'BEGIN :1 := NULL; END;', 'NULL' ],
	xmltype => [
		'SELECT $1', '<a>b</a>',
		'<a>b</a>', q{BEGIN :1 := xmltype('<c/>'); END;},
		'<c/>'
	],
	ora_name_list_t => [
		'SELECT CARDINALITY($1)', '{A,B,C}',
		'3', q{BEGIN :1 := sys.ora_name_list_t('D', 'E'); END;},
		'{D,E}'
	]);

my $types = run_sql(
	q{SELECT string_agg(oid || ' ' || typname, ',' ORDER BY oid) FROM pg_type
	    WHERE oid BETWEEN 500999900 AND 500999999});
foreach my $name (sort keys %statements)
{
	like($types, qr/ $name(,|$)/, "$name has a fixed OID");
}

foreach my $type (split(/,/, $types))
{
	my ($oid, $name) = split(/ /, $type);

	# A type without a statement above is at least used with NULL.
	my $statement = $statements{$name}
	  // [ 'SELECT $1 IS NULL', undef, 't', 'BEGIN :1 := NULL; END;', 'NULL' ];
	my ($query, $value, $result, $block, $output) = @$statement;

	cmp_ok($oid, '<', MODE_IN, "the OID of $name doesn't have the bits of a mode");
	is(bind_one($query, $oid, $value), $result, "$name without a mode");
	is(bind_one($query, $oid | MODE_IN, $value), $result, "$name as IN");
	is(bind_one("DO \$\$$block\$\$ USING OUT", $oid | MODE_OUT, undef), $output, "$name as OUT");
	is(bind_one("DO \$\$$block\$\$ USING IN OUT", $oid | MODE_INOUT, $value), $output, "$name as IN OUT");
}

# After many objects, the type of a user can get an OID with these bits.
$node->stop;
command_ok([ 'pg_resetwal', '-o', MODE_INOUT + 100000, '-D', $node->data_dir ],
	'a high OID counter');
$node->start;
run_sql(q{CREATE TYPE mood AS ENUM ('ok', 'sad')});
my $mood = run_sql(q{SELECT 'mood'::regtype::oid});
cmp_ok($mood, '>', MODE_INOUT, 'the type of a user has a higher OID');
connect_to_server();
my $error = 'ERROR: type mood cannot be the type of a parameter: '
  . "Its OID is $mood, but only OIDs below 536870912 can be used there.";
is(bind_one('SELECT $1', $mood, 'ok'), $error, 'the type of a parameter');
is(bind_one('BEGIN :1 := :1; END;', $mood, 'ok'), $error, 'the type of a variable');
is(bind_one('SELECT $1::mood', 0, 'sad'), 'sad', 'a parameter without a type');
is(bind_one('SELECT $1::mood', 25, 'ok'), 'ok', 'a parameter with the type text');

$node->stop;
done_testing();
