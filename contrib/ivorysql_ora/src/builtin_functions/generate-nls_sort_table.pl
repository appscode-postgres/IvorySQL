#!/usr/bin/perl
#
# Generate the tables of the linguistic sorts of NLS_SORT, see nls_sort.c.
#
# Usage: generate-nls_sort_table.pl nls_sort_rules.txt UnicodeData.txt
# The output is on stdout.  UnicodeData.txt is that of src/common/unicode, where
# "make update-unicode" downloads it.
#
# Copyright (c) 2026, PostgreSQL Global Development Group
#
# contrib/ivorysql_ora/src/builtin_functions/generate-nls_sort_table.pl

use strict;
use warnings FATAL => 'all';

use constant MAX_CHARS => 3;

# The accent of a letter that is the same as several others, see nls_sort.c
use constant SAME_LETTERS => 1;

my $turkish;

my ($rules_file, $unicode_file) = @ARGV;
die "usage: $0 nls_sort_rules.txt UnicodeData.txt\n" unless defined $unicode_file;

# Unicode's simple mappings
my (%decomposition, %upper, %lower);
open my $fh, '<', $unicode_file or die "$unicode_file: $!\n";
while (my $line = <$fh>)
{
	chomp $line;
	my @f = split /;/, $line, -1;
	my $code = hex $f[0];

	$decomposition{$code} = [ map { hex } split / /, $f[5] ]
	  if $f[5] ne '' && $f[5] !~ /</;
	$upper{$code} = hex $f[12] if $f[12] ne '';
	$lower{$code} = hex $f[13] if $f[13] ne '';
}
close $fh;

# The rules
my (%default, @sorts, %numbers);
my %values = (
	case => [ 'lower', 'upper' ],
	digits => [ 'first', 'last' ],
	scripts => [ 'unicode', 'own' ],
	others => [ 'last', 'mixed' ]);
my $current = \%default;
open $fh, '<:encoding(UTF-8)', $rules_file or die "$rules_file: $!\n";
while (my $line = <$fh>)
{
	$line =~ s/^#.*//;
	$line =~ s/\s+$//;
	next if $line eq '';

	my ($word, @args) = split / +/, $line;
	if ($word eq 'sort')
	{
		die "line $.: a sort has a number and a name\n"
		  unless @args == 2 && $args[0] =~ /^[1-9]\d*$/;
		die "line $.: number $args[0] is used twice\n" if $numbers{ $args[0] }++;
		$current =
		  { %default, number => $args[0], name => $args[1], place => [], };
		push @sorts, $current;
	}
	elsif ($word eq 'like')
	{
		my ($other) = grep { $_->{name} eq $args[0] } @sorts;

		die "line $.: unknown sort $args[0]\n" unless defined $other;
		%$current = (
			%$other,
			number => $current->{number},
			name => $current->{name},
			place => [ @{ $other->{place} } ]);
	}
	elsif ($word eq 'place')
	{
		push @{ $current->{place} }, [@args];
	}
	elsif ($word eq 'alike')
	{
		my @alike = @{ $current->{alike} // [] };

		foreach my $item (@args)
		{
			my $letter = $item =~ s/=.*//sr;
			@alike = grep { !/^\Q$letter\E=/ } @alike;
			push @alike, $item;
		}
		$current->{alike} = \@alike;
	}
	elsif ($word =~ /^(case|characters|digits|scripts|blanks|order|alphabet|accents|others|turkish|swap)$/)
	{
		my $values = $values{$word};

		die "line $.: \"$word\" is @$values[0] or @$values[1]\n"
		  if $values && !(@args == 1 && grep { $_ eq $args[0] } @$values);
		$current->{$word} = [@args];
	}
	else
	{
		die "line $.: unknown rule \"$word\"\n";
	}
}
close $fh;

sub codes
{
	my ($str) = @_;

	$str =~ s/\\t/\t/g;
	$str =~ s/\\s/ /g;
	return map { ord } split //, $str;
}

# The characters that a character is composed of, or only itself
sub decompose
{
	my ($code) = @_;
	my $parts = $decomposition{$code} or return ($code);

	return map { decompose($_) } @$parts;
}

# All ways to write a letter in small and capital letters.  The first element of
# each says which characters are capital ones, with the first one as the highest
# bit, so that it is ch, cH, Ch, CH.
sub spellings
{
	my @codes = @_;
	local $upper{ ord 'i' } = 0x130 if $turkish;
	my @result = ([ 0 ]);

	foreach my $code (@codes)
	{
		my @next;

		foreach my $spelling (@result)
		{
			my ($case, @chars) = @$spelling;

			push @next, [ $case * 2, @chars, $code ];
			push @next, [ $case * 2 + 1, @chars, $upper{$code} ]
			  if defined $upper{$code};
		}
		@result = @next;
	}
	return @result;
}

sub make_table
{
	my ($sort) = @_;
	$turkish = defined $sort->{turkish};
	my $upper_first = $sort->{case}[0] eq 'upper';
	my $weight = 2;
	my (%rows, %major, %accent, %allowed, %alike);

	foreach my $range (@{ $sort->{characters} })
	{
		my ($first, $last) = map { hex } split /-/, $range;
		$allowed{$_} = 1 foreach $first .. ($last // $first);
	}
	$accent{ $sort->{accents}[$_] } = $_ + 1
	  foreach 0 .. $#{ $sort->{accents} };
	my $own_accent = @{ $sort->{accents} } + 1;
	die "$sort->{name}: too many accents\n" if $own_accent > 27;

	my $add = sub {
		my ($codes, $majors, $accent, $case) = @_;
		my $key = join ' ', map { sprintf '%06X', $_ } @$codes;

		return if grep { !$allowed{$_} } @$codes;
		die "$sort->{name}: letter of more than " . MAX_CHARS . " characters\n"
		  if @$codes > MAX_CHARS || @$majors > MAX_CHARS;
		return if exists $rows{$key};
		$case = 2**@$codes - 1 - $case if $upper_first;
		$rows{$key} = [ $codes, $majors, $accent, $case ];
	};

	# the letters themselves
	my @order;
	my @letters = map { $sort->{$_} } qw(order alphabet);
	@letters = reverse @letters if $sort->{scripts}[0] eq 'own';
	if ($sort->{digits}[0] eq 'first')
	{
		unshift @letters, ['0-9'];
	}
	else
	{
		push @letters, ['0-9'];
	}
	foreach my $item (map { @$_ } $sort->{blanks}, @letters)
	{
		push @order,
		  $item =~ /^(.)-(.)$/ ? map { chr } ord($1) .. ord($2) : ($item);
	}
	foreach my $place (@{ $sort->{place} })
	{
		my ($after, @letters) = @$place;

		@order = grep { my $x = $_; !grep { $_ eq $x } @letters } @order;
		my ($pos) = grep { $order[$_] eq $after } 0 .. $#order;
		die "$sort->{name}: no letter $after\n" unless defined $pos;
		splice @order, $pos + 1, 0, @letters;
	}
	foreach my $letter (@order)
	{
		foreach my $spelling (spellings(codes($letter)))
		{
			my ($case, @chars) = @$spelling;
			$add->(\@chars, [$weight], 0, $case);
			# The capital letter of both i and ı is that of the first one
			$major{ $chars[0] } //= [ $weight, $case ] if @chars == 1;
		}
		$weight++;
	}
	die "$sort->{name}: too many letters\n" if $weight > 256;

	# vowels that are written before their consonant, but sorted after it
	if (my $swap = $sort->{swap})
	{
		my ($vowels, $consonants) = @$swap;
		my ($from, $to) = map { ord } split /-/, $consonants;

		foreach my $vowel (codes($vowels))
		{
			$add->([ $vowel, $_ ], [ $major{$_}[0], $major{$vowel}[0] ], 0, 0)
			  foreach grep { $major{$_} } $from .. $to;
		}
	}

	# letters at the place of others
	foreach my $item (@{ $sort->{alike} })
	{
		my $same = $item =~ /==/;
		my ($letter, $base, $mark) = split m{=+|/}, $item;

		next if grep { $_ eq $letter } @order;
		next if grep { !$allowed{$_} } codes($letter);
		my @majors = map { $major{$_}[0] // die "$sort->{name}: $item\n" } codes($base);

		foreach my $spelling (spellings(codes($letter)))
		{
			my ($case, @chars) = @$spelling;
			my $accent = $accent{$letter} // $own_accent + ($alike{$base} // 0);

			if ($same)
			{
				$case = 2**@chars - 1 if lc $base ne $base;
				$add->(\@chars, \@majors, SAME_LETTERS, $case);
				next;
			}

			if (defined $mark)
			{
				$accent = $accent{$mark} // $own_accent - 1;
			}
			die "$sort->{name}: too many letters like $base\n" if $accent > 30;
			$add->(\@chars, \@majors, $accent * 2, $case);
		}
		$alike{$base} += 2**(length($letter) - 1)
		  unless defined $mark || $accent{$letter} || $same;
	}

	# And composed ones, which can have two accents.  If a letter with one of them
	# is a letter of its own, only the other one is an accent.
	my %composed;
	$composed{ join ' ', decompose($_) } = $_ foreach sort { $a <=> $b } keys %major;
	foreach my $code (sort { $a <=> $b } keys %allowed)
	{
		my ($base, @marks) = decompose($code);

		next if !@marks || @marks > 2;
		foreach my $split ([ [0], [1] ], [ [1], [0] ], [ [], [ 0 .. $#marks ] ])
		{
			my ($in_letter, $accents) = @$split;

			next if @marks == 1 && @$in_letter;
			my $letter = $composed{ join ' ', $base, @marks[@$in_letter] };
			my $accent = $accent{ chr($lower{$code} // $code) }
			  // $accent{ join '+', map { sprintf '%04X', $marks[$_] } @$accents };

			next unless defined $letter && defined $accent;
			my ($weight, $case) = @{ $major{$letter} };
			$add->([$code], [$weight], $accent * 2, $case);
			last;
		}
	}

	# By the first character, and long letters before their beginnings
	return map { $rows{$_} } sort {
		my ($x, $y) = ($rows{$a}[0], $rows{$b}[0]);
		$x->[0] <=> $y->[0] || @$y <=> @$x || $a cmp $b
	} keys %rows;
}

print <<'EOF';
/*-------------------------------------------------------------------------
 *
 * nls_sort_table.h
 *	  The linguistic sorts of NLS_SORT
 *
 * Generated by generate-nls_sort_table.pl from nls_sort_rules.txt and Unicode's
 * UnicodeData.txt, do not edit.
 *
 * Copyright (c) 2026, PostgreSQL Global Development Group
 *
 *-------------------------------------------------------------------------
 */
EOF
# Sorts with the same letters share a table
my (%names, %first);
foreach my $sort (@sorts)
{
	my $text = '';

	foreach my $row (make_table($sort))
	{
		my ($codes, $majors, $accent, $case) = @$row;

		$text .= sprintf "\t{{%s}, {%s}, %d, %d},\n",
		  join(', ', map { sprintf '0x%04X', $_ } @$codes),
		  join(', ', @$majors), $accent, $case;
	}
	$first{$text} //= $sort->{number};
	$sort->{letters} = "letters_$first{$text}";
	push @{ $names{$text} }, $sort->{name};
	$sort->{text} = $text;
}
foreach my $sort (@sorts)
{
	next if $sort->{letters} ne "letters_$sort->{number}";
	printf "\n/* %s */\nstatic const SortLetter %s[] = {\n%s};\n",
	  join(', ', @{ $names{ $sort->{text} } }), $sort->{letters}, $sort->{text};
}
print "\n/* By their numbers */\nstatic const SortTable sort_tables[] = {\n";
printf "\t[%d] = {%s, lengthof(%s), %s},\n", $_->{number},
  ($_->{letters}) x 2, $_->{others}[0] eq 'mixed' ? 'true' : 'false'
  foreach sort { $a->{number} <=> $b->{number} } @sorts;
print "};\n";
