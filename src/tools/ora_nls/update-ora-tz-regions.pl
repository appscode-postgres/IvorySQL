#!/usr/bin/perl
#
# Add the time zones of src/timezone/data/tzdata.zi that
# src/include/utils/ora_tz_regions.h doesn't have yet.
#
# The place of a name in the list is its number in the values of TIMESTAMP WITH
# TIME ZONE on disk.  So names are only added at the end, and none is removed or
# moved, also if the time zone data don't have it anymore.
#
# Copyright (c) 2026-2027, IvorySQL Global Development Team

use strict;
use warnings FATAL => 'all';

use File::Basename;

my $top = dirname(__FILE__) . '/../../..';
my $data = "$top/src/timezone/data/tzdata.zi";
my $header = "$top/src/include/utils/ora_tz_regions.h";
my $check = @ARGV && $ARGV[0] eq '--check';

my (%known, %names);
open(my $in, '<', $header) or die "could not open $header: $!";
my @lines = <$in>;
close($in);
foreach (@lines)
{
	next if !/^\t"(.*)",$/;
	die "$header has $1 twice\n" if $known{$1}++;
}

open($in, '<', $data) or die "could not open $data: $!";
while (<$in>)
{
	$names{$1} = 1 if /^Z (\S+) /;
	$names{$1} = 1 if /^L \S+ (\S+)$/;
}
close($in);

# the placeholder for systems without a time zone
delete $names{'Factory'};

my @new = grep { !$known{$_} } sort keys %names;
if ($check)
{
	die "run $0, as the list doesn't have: @new\n" if @new;
	exit 0;
}
print "adding: @new\n" if @new;
open(my $out, '>', $header) or die "could not open $header: $!";
print $out @lines, map { "\t\"$_\",\n" } @new;
close($out) or die "could not write $header: $!";
