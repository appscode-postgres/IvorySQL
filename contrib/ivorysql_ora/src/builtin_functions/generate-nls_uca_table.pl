#!/usr/bin/perl
#
# Generate the tables of the multilingual sorts of NLS_SORT, see nls_uca.c.
#
# Usage: generate-nls_uca_table.pl nls_uca_rules.txt allkeys.txt UnicodeData.txt
# The output is on stdout.  allkeys.txt is
# https://www.unicode.org/Public/UCA/12.1.0/allkeys.txt, and UnicodeData.txt is
# that of src/common/unicode, where "make update-unicode" downloads it.
#
# Copyright (c) 2026, PostgreSQL Global Development Group
#
# contrib/ivorysql_ora/src/builtin_functions/generate-nls_uca_table.pl

use strict;
use warnings FATAL => 'all';

use constant MAX_CHARS => 3;

# Between the smallest secondary weight and the next one, for "accent"
use constant OWN_ACCENTS => 3;

my ($rules_file, $keys_file, $unicode_file) = @ARGV;
die "usage: $0 nls_uca_rules.txt allkeys.txt UnicodeData.txt\n"
  unless defined $unicode_file;

# Unicode's mappings
my (%decomposition, %upper);
open my $fh, '<', $unicode_file or die "$unicode_file: $!\n";
while (my $line = <$fh>)
{
	my @f = split /;/, $line, -1;
	my $code = hex $f[0];

	$decomposition{$code} = [ map { hex } split / /, $f[5] ]
	  if $f[5] ne '' && $f[5] !~ /</;
	$upper{$code} = hex $f[12] if $f[12] ne '';
}
close $fh;

sub decompose
{
	return map { $decomposition{$_} ? decompose(@{ $decomposition{$_} }) : $_ } @_;
}

# The collation elements: [variable, primary, secondary, tertiary]
my (%elements, %secondary, %primaries);
open $fh, '<', $keys_file or die "$keys_file: $!\n";
while (my $line = <$fh>)
{
	next unless $line =~ /^([0-9A-F ]+?)\s*;\s*((?:\[.*?\])+)/;
	my ($chars, $list) = ($1, $2);
	my @list;

	while ($list =~ /\[([.*])([0-9A-F]+)\.([0-9A-F]+)\.([0-9A-F]+)\]/g)
	{
		push @list, [ $1 eq '*' ? 1 : 0, hex $2, hex $3, hex $4 ];
		$secondary{ hex $3 } = 0;
		$primaries{ hex $2 } = 1;
	}
	$elements{ join ' ', map { hex } split / /, $chars } = \@list;
}
close $fh;

# Number the secondary weights, so that they fit into a byte
my $number = 0;
foreach my $weight (sort { $a <=> $b } keys %secondary)
{
	$secondary{$weight} = $number++;
	$number += OWN_ACCENTS if $weight == 0x20;
}
die "too many secondary weights\n" if $number > 255;
my $max_elements = 2;
foreach my $list (values %elements)
{
	$_->[2] = $secondary{ $_->[2] } foreach @$list;
	$max_elements = @$list if @$list > $max_elements;
}

# The rules
my @sorts;
open $fh, '<:encoding(UTF-8)', $rules_file or die "$rules_file: $!\n";
while (my $line = <$fh>)
{
	$line =~ s/^#.*//;
	$line =~ s/\s+$//;
	next if $line eq '';

	my ($word, @args) = split / +/, $line;
	if ($word eq 'sort')
	{
		push @sorts, { number => shift @args, names => [@args], rules => [] };
	}
	elsif ($word =~ /^(punctuation|accents|case|ideographs|kana)$/)
	{
		$sorts[-1]{$word} = $args[0];
	}
	elsif ($word =~ /^(after|before|accent|like)$/)
	{
		push @{ $sorts[-1]{rules} }, [ $word, @args ];
	}
	else
	{
		die "line $.: unknown rule \"$word\"\n";
	}
}
close $fh;

# All ways to write a letter in small and capital letters, in their order.  The
# first element is true if it starts with a capital one.
sub spellings
{
	my @result = ([0]);

	foreach my $code (map { ord } split //, $_[0])
	{
		my @next;

		foreach my $spelling (@result)
		{
			my ($is_upper, @chars) = @$spelling;

			push @next, [ $is_upper, @chars, $code ];
			push @next, [ $is_upper || !@chars, @chars, $upper{$code} ]
			  if defined $upper{$code};
		}
		@result = @next;
	}
	return @result;
}

# The letters that a sort has in another place, as rows like those of %elements
sub make_changes
{
	my ($sort) = @_;
	my (%rows, %own, %accents, %variants);

	# Elements of a letter, which can be one of this sort
	my $find = sub {
		my ($letter) = @_;
		my $chars = join ' ', decompose(map { ord } split //, $letter);

		return @{ $rows{$chars} // $elements{$chars}
			  // die "$sort->{names}[0]: no letter $letter\n" };
	};

	foreach my $rule (@{ $sort->{rules} })
	{
		my ($word, $place, @letters) = @$rule;
		my @base = $find->($place);

		if ($word eq 'before')
		{
			my ($last) = sort { $b <=> $a } grep { $_ < $base[0][1] } keys %primaries;

			@base = ([ 0, $last, $secondary{0x20}, 2 ]);
		}
		foreach my $letter (@letters)
		{
			my @list = map { [@$_] } @base;
			my $variant = 0;

			if ($word eq 'after' || $word eq 'before')
			{
				# Greater than the base letter with anything after it
				@list = (
					$base[0],
					[ 0, 0xFFFF, 0, 0 ],
					[ 0, ++$own{ $base[0][1] }, 0, 0 ]);
			}
			elsif ($word eq 'accent')
			{
				my $accent = ++$accents{$place};

				die "$sort->{names}[0]: too many accents\n" if $accent > OWN_ACCENTS;
				push @list, [ 0, 0, $secondary{0x20} + $accent, 2 ];
			}
			else
			{
				$variant = 1;
			}

			my ($lower, $upper) = (2 + $variant, 8 + $variant);
			foreach my $spelling (spellings($letter))
			{
				my ($is_upper, @chars) = @$spelling;
				my @first = @{ $list[0] };

				@chars = decompose(@chars);
				die "$sort->{names}[0]: letter of more than " . MAX_CHARS
				  . " characters\n" if @chars > MAX_CHARS;
				$first[3] = $is_upper ? $upper++ : $lower++;
				$rows{ join ' ', @chars } = [ \@first, @list[ 1 .. $#list ] ];
			}
		}
	}
	return \%rows;
}

# Lists of elements, where equal ones are only once in the output
my (@pool, %offsets);

sub pack_element
{
	my ($variable, $primary, $secondary, $tertiary) = @{ $_[0] };

	return sprintf '0x%08X',
	  $primary << 16 | $secondary << 8 | $variable << 7 | $tertiary;
}

sub offset
{
	my @list = map { pack_element($_) } @_;
	my $key = join ' ', @list;

	if (!defined $offsets{$key})
	{
		$offsets{$key} = @pool;
		push @pool, @list;
	}
	return $offsets{$key};
}

sub contraction_rows
{
	my ($rows) = @_;
	my $text = '';

	foreach my $key (
		sort {
			my @a = split / /, $a;
			my @b = split / /, $b;
			$a[0] <=> $b[0] || ($a[1] // 0) <=> ($b[1] // 0)
			  || ($a[2] // 0) <=> ($b[2] // 0)
		} keys %$rows)
	{
		my @chars = split / /, $key;

		push @chars, 0 while @chars < MAX_CHARS;
		$text .= sprintf "\t{{%s}, %d, %d},\n",
		  join(', ', map { sprintf '0x%04X', $_ } @chars),
		  offset(@{ $rows->{$key} }), scalar @{ $rows->{$key} };
	}
	return $text;
}

# Ranges of characters that have one element each, where the primary weight is
# the same or increases by one, and other characters
my @ranges;
foreach my $code (sort { $a <=> $b } grep { !/ / } keys %elements)
{
	my $list = $elements{$code};
	my $last = $ranges[-1];

	if (@$list != 1)
	{
		push @ranges, { first => $code, last => $code, count => scalar @$list,
			value => offset(@$list) };
		next;
	}
	if ($last && $last->{last} == $code - 1 && $last->{count} == 1
		&& join(' ', @{ $last->{list} }[ 0, 2, 3 ]) eq join(' ', @{ $list->[0] }[ 0, 2, 3 ]))
	{
		my $step = $list->[0][1] - $last->{primary};

		if (($step == 0 || $step == 1) && $step == ($last->{step} // $step))
		{
			$last->{step} = $step;
			$last->{last} = $code;
			$last->{primary} += $step;
			next;
		}
	}
	push @ranges, { first => $code, last => $code, count => 1,
		list => $list->[0], primary => $list->[0][1],
		value => pack_element($list->[0]) };
}

my $contractions = contraction_rows(
	{ map { $_ => $elements{$_} } grep { / / } keys %elements });

# Sorts with the same letters share a table
my (%changes, $changes_text);
foreach my $sort (@sorts)
{
	my $text = contraction_rows(make_changes($sort));

	if ($text eq '')
	{
		$sort->{changes} = 'NULL, 0';
		next;
	}
	if (!defined $changes{$text})
	{
		$changes{$text} = "changes_$sort->{number}";
		$changes_text .= sprintf "\n/* %s */\nstatic const UcaContraction %s[] = {\n%s};\n",
		  $sort->{names}[0], $changes{$text}, $text;
	}
	$sort->{changes} = "$changes{$text}, lengthof($changes{$text})";
}

print <<'EOF';
/*-------------------------------------------------------------------------
 *
 * nls_uca_table.h
 *	  The multilingual sorts of NLS_SORT
 *
 * Generated by generate-nls_uca_table.pl from nls_uca_rules.txt and Unicode's
 * allkeys.txt and UnicodeData.txt, do not edit.
 *
 * The weights are from the Default Unicode Collation Element Table of Unicode
 * 12.1.  Copyright (c) Unicode, Inc., used under the Unicode License, see
 * src/tools/ora_nls/LICENSE.cldr.
 *
 * Copyright (c) 2026, PostgreSQL Global Development Group
 *
 *-------------------------------------------------------------------------
 */

/* Lists of collation elements */
EOF
printf "#define MAX_CHAR_ELEMENTS %d\n\n", $max_elements;
print "static const uint32 uca_elements[] = {\n";
while (my @line = splice @pool, 0, 6)
{
	print "\t", join(', ', @line), ",\n";
}
print "};\n\n/* Characters, in their order */\nstatic const UcaRange uca_ranges[] = {\n";
printf "\t{0x%04X, %d, %d, %d, %s},\n", $_->{first}, $_->{last} - $_->{first} + 1,
  $_->{count}, $_->{step} // 0, $_->{value}
  foreach @ranges;
print "};\n\n/* Several characters that count as one */\n";
print "static const UcaContraction uca_contractions[] = {\n$contractions};\n";
print $changes_text;
print "\n/* By their numbers */\nstatic const UcaTable uca_tables[] = {\n";
foreach my $sort (@sorts)
{
	printf "\t[%d - FIRST_UCA_SORT] = {true, %s, %s, %s, %s, %s, %s},\n", $sort->{number}, $sort->{changes},
	  (map { $_ ? 'true' : 'false' } $sort->{punctuation} eq 'trimmed',
	  defined $sort->{accents}, defined $sort->{case}, defined $sort->{kana}),
	  'HAN_' . uc($sort->{ideographs} // 'unicode');
}
print "};\n";
