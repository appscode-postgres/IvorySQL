#!/usr/bin/perl
#----------------------------------------------------------------------
#
# Generate the tables of Oracle's languages and territories
#
# The input is ora_names.txt, which has Oracle's names, and the JSON files of
# the Unicode CLDR.  The output is src/backend/utils/adt/ora_nls_data.c.  See
# the README in this directory.
#
# Usage: generate-ora_nls_data.pl --cldr DIR --names FILE --output FILE
#
# Portions Copyright (c) 2026-2027, IvorySQL Global Development Team
#
# src/tools/ora_nls/generate-ora_nls_data.pl
#
#----------------------------------------------------------------------
use strict;
use warnings FATAL => 'all';

use Encode qw(encode);
use Getopt::Long;
use JSON::PP;

my ($cldr, $names_file, $output);
GetOptions(
	'cldr=s' => \$cldr,
	'names=s' => \$names_file,
	'output=s' => \$output) or exit 1;
die "usage: $0 --cldr DIR --names FILE --output FILE\n"
  unless defined $cldr && defined $names_file && defined $output;

my @month_keys = (1 .. 12);
my @day_keys = qw(sun mon tue wed thu fri sat);
my $problems = 0;

#
# Input
#

# Lines "a | b | c" of each [section]
sub read_names
{
	my %sections;
	my $section;
	open my $in, '<:encoding(UTF-8)', $names_file
	  or die "could not open $names_file: $!";
	while (my $line = <$in>)
	{
		chomp $line;
		next if $line =~ /^\s*(#|$)/;
		if ($line =~ /^\[(\w+)\]$/)
		{
			$section = $1;
			next;
		}
		push @{ $sections{$section} }, [ split /\s*\|\s*/, $line, -1 ];
	}
	close $in;
	return %sections;
}

my %json_cache;

sub read_json
{
	my ($file) = @_;
	return $json_cache{$file} if exists $json_cache{$file};
	local $/;
	open my $in, '<:raw', "$cldr/$file" or die "could not open $file: $!";
	$json_cache{$file} = JSON::PP->new->utf8->decode(<$in>);
	close $in;
	return $json_cache{$file};
}

sub locale_data
{
	my ($package, $locale, $file) = @_;
	return read_json("$package/main/$locale/$file.json")->{main}{$locale};
}

sub gregorian
{
	my ($locale) = @_;
	return locale_data('dates-full', $locale, 'ca-gregorian')
	  ->{dates}{calendars}{gregorian};
}

sub problem
{
	print STDERR "$0: ", encode('UTF-8', join('', @_)), "\n";
	$problems++;
}

#
# Values of a language
#

# Names don't have marks for the direction of writing, and only plain blanks
sub clean
{
	my ($str) = @_;
	$str =~ s/[\x{200e}\x{200f}\x{061c}]//g;
	$str =~ s/[\x{00a0}\x{202f}\x{2009}]/ /g;
	return $str;
}

# Abbreviations have no point at the end
sub abbreviation
{
	my ($str) = @_;
	$str = clean($str);
	$str =~ s/\.$//;
	return $str;
}

sub language_values
{
	my ($locale) = @_;
	my $g = gregorian($locale);
	my $months = $g->{months}{'stand-alone'};
	my $days = $g->{days}{'stand-alone'};
	my $ampm = $g->{dayPeriods}{format}{abbreviated};
	my @months = map { clean($months->{wide}{$_}) } @month_keys;
	# some languages have another form of the name after the day
	my @date_months =
	  map { clean($g->{months}{format}{wide}{$_}) } @month_keys;

	@date_months = () if "@date_months" eq "@months";
	return (
		months => \@months,
		date_months => \@date_months,
		short_months =>
		  [ map { abbreviation($months->{abbreviated}{$_}) } @month_keys ],
		days => [ map { clean($days->{wide}{$_}) } @day_keys ],
		short_days =>
		  [ map { abbreviation($days->{abbreviated}{$_}) } @day_keys ],
		ampm => [ map { clean($ampm->{$_}) } qw(am pm) ],
		era => [ map { clean($g->{eras}{eraAbbr}{$_}) } qw(1 0) ]);
}

#
# Values of a territory
#

# The pattern of the CLDR as one of ora_nls_write_date()
sub date_pattern
{
	my ($pattern, $lower_case) = @_;
	my %fields = (
		'y' => '%Y',
		'yy' => '%y',
		'M' => '%n',
		'MM' => '%m',
		'MMM' => '%h',
		'MMMM' => '%B',
		'LLLL' => '%B',
		'd' => '%e',
		'dd' => '%d',
		'EEEE' => '%A',
		'cccc' => '%A',
		'h' => '%l',
		'hh' => '%I',
		'K' => '%l',
		'H' => '%k',
		'HH' => '%H',
		'mm' => '%M',
		'ss' => '%S',
		'a' => '%p',
		'B' => '%p',
		'G' => '');
	my $result = '';

	$pattern = clean($pattern);
	while ($pattern =~ /\G(?:'((?:[^']|'')*)'|([A-Za-z])(\2*)|(.))/gs)
	{
		if (defined $1)
		{
			my $literal = $1 eq '' ? "'" : $1;
			$literal =~ s/''/'/g;
			$result .= $literal;
		}
		elsif (defined $2)
		{
			die "unknown field $2$3 in $pattern" unless exists $fields{"$2$3"};
			$result .= $fields{"$2$3"};
		}
		else
		{
			$result .= $4;
		}
	}
	$result =~ s/%([AB])/'%' . lc($1)/ge if $lower_case;
	$result =~ s/  +/ /g;
	$result =~ s/^ | $//g;
	return $result;
}

# NLS_DATE_FORMAT from the short date of the CLDR
sub date_format
{
	my ($pattern) = @_;
	my ($first) = $pattern =~ /([dMy])/;
	my ($separator) = $pattern =~ m{([-./])};

	$separator = '/' unless defined $separator;
	return join($separator,
		  $first eq 'y' ? ('RR', 'MM', 'DD')
		: $first eq 'M' ? ('MM', 'DD', 'RR')
		: ('DD', 'MM', 'RR'));
}

# The code of the currency that is legal tender now
sub iso_currency
{
	my ($country) = @_;
	my $list = read_json('core/supplemental/currencyData.json')
	  ->{supplemental}{currencyData}{region}{$country};
	my ($code, $from);

	foreach my $entry (@$list)
	{
		my ($name) = keys %$entry;
		my $data = $entry->{$name};

		next if exists $data->{_to} || ($data->{_tender} // '') eq 'false';
		# the first one of two is the more usual one
		next if defined $from && $data->{_from} le $from;
		($code, $from) = ($name, $data->{_from});
	}
	die "no currency for $country" unless defined $code;
	return $code;
}

# A character of one byte for the decimal character or group separator
sub number_character
{
	my ($char) = @_;
	$char = clean($char);
	$char =~ s/\x{2019}/'/;
	die "unexpected character in numbers: $char" if $char !~ /^[\x20-\x7e]$/;
	return $char;
}

sub territory_values
{
	my ($country, $locale, $iso) = @_;
	my $g = gregorian($locale);
	my $numbers = locale_data('numbers-full', $locale, 'numbers')->{numbers};
	my $symbols = $numbers->{'symbols-numberSystem-latn'};
	my $currencies =
	  locale_data('numbers-full', $locale, 'currencies')->{numbers}{currencies};
	my $week =
	  read_json('core/supplemental/weekData.json')->{supplemental}{weekData};
	my $skeletons = $g->{dateTimeFormats}{availableFormats};
	my $first = $week->{firstDay}{$country} // $week->{firstDay}{'001'};
	my $first_month = $g->{months}{format}{wide}{1};
	my %result;

	$result{date_format} = date_format($g->{dateFormats}{short});
	$result{time_format} = 'HH24:MI:SSXFF';
	$result{numeric_characters} = number_character($symbols->{decimal})
	  . number_character($symbols->{group});
	$iso = iso_currency($country) unless defined $iso;
	$result{iso_currency} = $iso;
	$result{currency} = clean($currencies->{$iso}{symbol} // $iso);
	$result{dual_currency} = $result{currency};
	($result{first_day}) = grep { $day_keys[$_] eq $first } (0 .. 6);
	$result{short_date} = date_pattern($skeletons->{yMd}, 0);
	$result{long_date} = date_pattern($g->{dateFormats}{full},
		lcfirst($first_month) eq $first_month);
	$result{short_time} = date_pattern($g->{timeFormats}{medium}, 0);
	return %result;
}

#
# Values of a calendar
#

sub calendar_values
{
	my ($name, $source, $locale, $own_months) = @_;
	my ($package, $calendar) = split / /, $source;
	my $data = locale_data($package, $locale, "ca-$calendar")
	  ->{dates}{calendars}{$calendar};
	my %result;

	if ($own_months)
	{
		my $months = $data->{months}{'stand-alone'};
		my @keys = sort { $a <=> $b }
		  grep { /^\d+$/ } keys %{ $months->{wide} };
		$result{months} = [ map { clean($months->{wide}{$_}) } @keys ];
		$result{short_months} =
		  [ map { abbreviation($months->{abbreviated}{$_}) } @keys ];
	}
	else
	{
		my $starts = read_json('core/supplemental/calendarData.json')
		  ->{supplemental}{calendarData}{$calendar}{eras};
		# Japan had another calendar before the era Meiji
		my ($first) =
		  grep { ($starts->{$_}{_code} // '') =~ /^(meiji|roc|be)$/ } keys %$starts;
		my @keys = sort { $a <=> $b } grep { $_ >= $first } keys %$starts;
		my $short = $calendar eq 'japanese' ? 'eraNarrow' : 'eraAbbr';

		$result{eras} = [ map { clean($data->{eras}{eraNames}{$_}) } @keys ];
		$result{short_eras} = [ map { clean($data->{eras}{$short}{$_}) } @keys ];
		$result{era_starts} = [
			map {
				my $start = $starts->{$_}{_start};
				# the others begin with the first year
				$calendar eq 'japanese' ? $start =~ s/-//gr : 0;
			} @keys ];
	}
	# English names without letters that only some encodings have
	if ($locale eq 'en')
	{
		foreach my $list (values %result)
		{
			s/\x{02bb}//g foreach @$list;
		}
	}
	return %result;
}

#
# Output
#

# A string constant in ASCII
sub c_string
{
	my ($str) = @_;
	my $result = '';
	my $after_hex = 0;

	foreach my $byte (split //, encode('UTF-8', $str))
	{
		if (ord($byte) < 0x20 || ord($byte) > 0x7e)
		{
			$result .= sprintf '\\x%02x', ord($byte);
			$after_hex = 1;
			next;
		}
		$result .= '" "' if $after_hex && $byte =~ /[0-9A-Fa-f]/;
		$result .= '\\' if $byte =~ /["\\]/;
		$result .= $byte;
		$after_hex = 0;
	}
	return "\"$result\"";
}

sub c_list
{
	return '{' . join(', ', map { c_string($_) } @_) . '}';
}

my (%language_names, %territory_formats, %sources);
my (@languages, @territories);

# Where a value is from: "doc: ..." for Oracle's documentation, "own: ..." for
# others, which say why.  The rest is from the CLDR.
sub add_source
{
	my ($name, $field, $source) = @_;
	if (($source // '') !~ /^(doc|own): ./)
	{
		problem("$name | $field has no source");
		return;
	}
	push @{ $sources{$name}{$1} }, $field;
}

# The bits for the fields of a language or territory
sub c_sources
{
	my ($kind, $name) = @_;
	my %members = (doc => 'documented', own => 'chosen');
	my $result = '';
	foreach my $source (qw(doc own))
	{
		my @fields = @{ $sources{$name}{$source} // [] };
		next if !@fields;
		$result .= "\t\t.$members{$source} = "
		  . join(' | ', map { "1 << ORA_\U${kind}_$_\E" } @fields) . ",\n";
	}
	return $result;
}

my %input = read_names();

foreach my $line (@{ $input{names} })
{
	my ($language, $field, $list, $source) = @$line;
	$language_names{$language}{$field} = [ split /\s*,\s*/, $list ];
	add_source($language, $field, $source);
}
foreach my $line (@{ $input{formats} })
{
	my ($territory, $field, $value, $source) = @$line;
	$value =~ s/^"(.*)"$/$1/;
	$territory_formats{$territory}{$field} = $value;
	add_source($territory, $field, $source);
}

foreach my $line (@{ $input{languages} })
{
	my ($name, $abbreviation, $sort, $territory, $locale) = @$line;
	my %count = (
		months => 12,
		short_months => 12,
		days => 7,
		short_days => 7,
		ampm => 2,
		era => 2);
	my %values;

	push @{ $sources{$name}{doc} }, qw(abbreviation default_sort);
	push @{ $sources{$name}{own} }, 'default_territory';
	%values = language_values($locale) if $locale ne '-';
	%values = (%values, %{ $language_names{$name} })
	  if exists $language_names{$name};
	foreach my $field (sort keys %count)
	{
		my @list = @{ $values{$field} // [] };
		my %seen;

		problem("$name has ", scalar(@list), " $field")
		  if @list != $count{$field} || grep { $_ eq '' } @list;
		foreach my $value (@list)
		{
			problem("$name has \"$value\" twice in $field")
			  if $seen{ uc $value }++;
		}
	}
	push @languages,
	  {
		name => $name,
		abbreviation => $abbreviation,
		sort => $sort,
		territory => $territory,
		english => $locale =~ /^en\b/ ? 1 : 0,
		dotless_i => $locale =~ /^(tr|az)\b/ ? 1 : 0,
		%values
	  };
}

foreach my $line (@{ $input{territories} })
{
	my ($name, $country, $locale) = @$line;
	my %formats = %{ $territory_formats{$name} // {} };
	my %values =
	  (territory_values($country, $locale, $formats{iso_currency}), %formats);

	$values{dual_currency} = $values{currency}
	  unless exists $formats{dual_currency};
	$values{timestamp_format} = "$values{date_format} $values{time_format}"
	  unless exists $formats{timestamp_format};
	problem("$name has the same decimal and group character")
	  if substr($values{numeric_characters}, 0, 1) eq
	  substr($values{numeric_characters}, 1, 1);
	push @territories, { name => $name, %values };
}
my %known = map { $_->{name} => 1 } @territories;
foreach my $language (@languages)
{
	problem("unknown territory $language->{territory}")
	  unless $known{ $language->{territory} };
}
my @calendars;
foreach my $line (@{ $input{calendars} })
{
	my ($name, $format, $source, $locale, $months) = @$line;
	my %values =
	  $source ? calendar_values($name, $source, $locale, $months eq 'own') : ();

	foreach my $field (qw(months short_months eras short_eras))
	{
		my %seen;
		foreach my $value (@{ $values{$field} // [] })
		{
			problem("$name has \"$value\" twice in $field")
			  if $value eq '' || $seen{ uc $value }++;
		}
	}
	push @calendars,
	  { name => $name, format => $format, own => $months eq 'own', %values };
}
exit 1 if $problems;

my $version = read_json('core/package.json')->{version};
my $text = <<"EOT";
/*-------------------------------------------------------------------------
 *
 * ora_nls_data.c
 *	  Names and formats of Oracle's languages and territories
 *
 * Generated by src/tools/ora_nls/generate-ora_nls_data.pl, please don't edit.
 * The values are from the Unicode CLDR $version, except those that
 * src/tools/ora_nls/ora_names.txt has.  See the README there for the licence
 * of the CLDR.  Strings are in UTF-8.
 *
 * Portions Copyright (c) 2026-2027, IvorySQL Global Development Team
 *
 * IDENTIFICATION
 *	  src/backend/utils/adt/ora_nls_data.c
 *
 *-------------------------------------------------------------------------
 */
#include "postgres.h"

#include "utils/ora_nls.h"

/* The first one is the default */
const OraLanguage ora_base_languages[] = {
EOT

foreach my $l (@languages)
{
	$text .= "\t{\n";
	$text .= "\t\t.name = " . c_string($l->{name}) . ",\n";
	$text .= "\t\t.abbreviation = " . c_string($l->{abbreviation}) . ",\n";
	$text .= "\t\t.default_sort = " . c_string($l->{sort}) . ",\n";
	$text .= "\t\t.default_territory = " . c_string($l->{territory}) . ",\n";
	foreach my $field (qw(english dotless_i))
	{
		$text .= "\t\t.$field = true,\n" if $l->{$field};
	}
	foreach my $field (
		qw(months date_months short_months days short_days ampm era))
	{
		next if !@{ $l->{$field} // [] };
		$text .= "\t\t.$field = " . c_list(@{ $l->{$field} }) . ",\n";
	}
	$text .= c_sources('language', $l->{name});
	$text .= "\t},\n";
}
$text .= <<"EOT";
};
const int	ora_base_language_count = lengthof(ora_base_languages);

/* The first one is the default */
const OraTerritory ora_base_territories[] = {
EOT
foreach my $t (@territories)
{
	$text .= "\t{\n";
	foreach my $field (
		qw(name date_format timestamp_format time_format numeric_characters
		currency dual_currency iso_currency short_date long_date short_time))
	{
		$text .= "\t\t.$field = " . c_string($t->{$field}) . ",\n";
	}
	$text .= "\t\t.first_day = $t->{first_day},\n";
	$text .= c_sources('territory', $t->{name});
	$text .= "\t},\n";
}
$text .= <<"EOT";
};
const int	ora_base_territory_count = lengthof(ora_base_territories);

/* Names that Oracle has replaced */
const OraNlsAlias ora_language_aliases[] = {
EOT
foreach my $kind (qw(language territory))
{
	$text .= <<"EOT" if $kind eq 'territory';
};
const int	ora_language_alias_count = lengthof(ora_language_aliases);

const OraNlsAlias ora_territory_aliases[] = {
EOT
	foreach my $line (@{ $input{"replaced_$kind"} })
	{
		$text .= "\t{" . c_string($line->[0]) . ", " . c_string($line->[1]) . "},\n";
	}
}
$text .= <<"EOT";
};
const int	ora_territory_alias_count = lengthof(ora_territory_aliases);

/* In the order of OraCalendar */
const OraCalendarInfo ora_calendars[] = {
EOT
foreach my $c (@calendars)
{
	$text .= "\t{\n";
	$text .= "\t\t.name = " . c_string($c->{name}) . ",\n";
	$text .= "\t\t.date_format = " . c_string($c->{format}) . ",\n"
	  if $c->{format} ne '';
	$text .= "\t\t.own_months = true,\n" if $c->{own};
	foreach my $field (qw(months short_months eras short_eras))
	{
		my $list = $c->{$field} or next;
		$text .= "\t\t.$field = " . c_list(@$list) . ",\n";
	}
	$text .=
		"\t\t.era_starts = {"
	  . join(', ', @{ $c->{era_starts} })
	  . "},\n\t\t.neras = "
	  . scalar(@{ $c->{eras} }) . ",\n"
	  if $c->{eras};
	$text .= "\t},\n";
}
$text .= <<"EOT";
};
EOT

open my $out, '>:raw', $output or die "could not open $output: $!";
print $out $text;
close $out or die "could not write $output: $!";
