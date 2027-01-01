# Copyright (c) 2026-2027, IvorySQL Global Development Team

# The file ora_nls.conf, which changes what NLS_LANGUAGE and NLS_TERRITORY stand
# for

use strict;
use warnings FATAL => 'all';

use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More;

my %ora = (connect_to_oraport => 1);

my $node = PostgreSQL::Test::Cluster->new('nls_file');
$node->init;
my $file = $node->data_dir . '/ora_nls.conf';
ok(-f $file, 'initdb makes the file');
my $sample = slurp_file($file);

# The postmaster can still be reading the file after the former reload, so it must
# never see a part of the new one.
sub write_file
{
	my ($content) = @_;
	open my $fh, '>:raw', "$file.new" or die "could not write $file.new: $!";
	print $fh $content;
	close $fh;
	rename("$file.new", $file) or die "could not rename $file.new: $!";
}

# Reload, and wait until the postmaster has read the file.  It writes the first
# message before it does that, but handles the second signal afterwards.  There
# must be no error if none is expected.
sub reload
{
	my ($name, $message) = @_;
	my $start = -s $node->logfile;
	$node->reload;
	$node->wait_for_log(qr/received SIGHUP, reloading configuration files/, $start);
	if (defined $message)
	{
		$node->wait_for_log($message, $start);
		ok(1, $name);
	}
	else
	{
		my $offset = -s $node->logfile;
		$node->reload;
		$node->wait_for_log(qr/received SIGHUP, reloading configuration files/, $offset);
		unlike(slurp_file($node->logfile, $start), qr/error in file/, $name);
	}
}

sub oracle_session
{
	my $psql = $node->background_psql('postgres', on_error_stop => 0);
	$psql->query_safe('SET ivorysql.compatible_mode = oracle');
	return $psql;
}

my $date = q{to_date('2026-03-01 13:05', 'YYYY-MM-DD HH24:MI')};
my $query = qq{
	ALTER SESSION SET NLS_LANGUAGE = ENGLISH NLS_TERRITORY = JAPAN;
	SELECT to_char($date) || '|' || to_char($date, 'D|DS|fmDay|Month|PM') || '|' || to_char(1234.5, 'FM9G999D0') FROM dual;};

#
# The examples in the file are right, and change nothing as long as they are
# comments.
#
$node->start;
my $default = $node->safe_psql('postgres', $query, %ora);
is($default, '26-03-01|1|2026/3/1|Sunday|March|PM|1,234.5', 'values of the server');

(my $examples = $sample) =~ s/^# ((?:ELVISH|MIDDLE EARTH) \|)/$1/mg;
isnt($examples, $sample, 'there are examples');
write_file($examples);

my $session = oracle_session();
$session->query_safe('ALTER SESSION SET NLS_LANGUAGE = ENGLISH NLS_TERRITORY = JAPAN');
$session->query_safe("PREPARE p AS SELECT to_char($date, 'D fmDay')");
is($session->query_safe('EXECUTE p'), '1 Sunday', 'session before the change');

reload('the examples are valid');
is( $node->safe_psql(
		'postgres', qq{
	ALTER SESSION SET NLS_LANGUAGE = ELVISH NLS_TERRITORY = 'Middle Earth';
	SELECT to_char($date) || '|' || to_char($date, 'D|DL|dy|pm') || '|' || to_char(1234.5, 'FM9G999D0') FROM dual;
	SELECT to_char(to_date('ema 03.03.2026 07 dusk', 'DY DD.MM.YYYY HH AM'), 'HH24') FROM dual;},
		%ora),
	"2026/01/03|5|Sunday, the 1. of March 2026|eli|dusk|1 234;5\n19",
	'a new language and territory');
is($node->safe_psql('postgres', $query, %ora), $default, 'the others are the same');
is( $node->safe_psql(
		'postgres', q{
	SELECT string_agg(field || '=' || value, ' ' ORDER BY field COLLATE "C") FROM nls_locale_data
	  WHERE name = 'ELVISH' AND field IN ('AMPM', 'ABBREVIATION', 'DEFAULT_TERRITORY') AND source = 'LOCAL FILE';
	SELECT count(*) FROM v$nls_valid_values WHERE value IN ('ELVISH', 'MIDDLE EARTH');},
		%ora),
	"ABBREVIATION=elv AMPM=dawn, dusk DEFAULT_TERRITORY=AMERICA\n2",
	'the views show them');

#
# Other values for existing ones.  Plans in running sessions change, too.
#
write_file(
	"[formats]\r\nJAPAN | first_day | 6\r\nJapan | date_format | RRRR.MM.DD\r\n"
	  . "JAPAN | numeric_characters | \", \"\n[names]\nENGLISH | days | Sol,Luna,Mars,Mercury,Jove,Venus,Saturn\n");
reload('reload with changed values');
is($session->query_safe('EXECUTE p'), '2 Sol', 'a prepared statement of a running session');
is($node->safe_psql('postgres', $query, %ora),
	'2026.03.01|2|2026/3/1|Sol|March|PM|1 234,5', 'a new session');
is( $node->safe_psql(
		'postgres',
		q{SELECT string_agg(name || ' ' || field || ' ' || value, '; ' ORDER BY field COLLATE "C") FROM nls_locale_data WHERE source = 'LOCAL FILE'},
		%ora),
	'JAPAN DATE_FORMAT RRRR.MM.DD; ENGLISH DAYS Sol, Luna, Mars, Mercury, Jove, Venus, Saturn; JAPAN FIRST_DAY 6; JAPAN NUMERIC_CHARACTERS , ',
	'the view shows what is changed');

# The same in a parallel query
is( $node->safe_psql(
		'postgres', qq{
	CREATE TABLE days AS SELECT to_date('2026-03-01', 'YYYY-MM-DD') + level AS d FROM dual CONNECT BY level <= 1000;
	ALTER SESSION SET NLS_LANGUAGE = ENGLISH;
	SET debug_parallel_query = on;
	SELECT count(*) FROM days WHERE to_char(d, 'fmDAY') = 'JOVE';},
		%ora),
	143, 'a parallel worker');

#
# The order of the lines doesn't matter
#
my $names = 'A1,A2,A3,A4,A5,A6,A7,A8,A9,A10,A11,A12';
(my $date_names = $names) =~ s/A/Of A/g;
my @lines = (
	"[names]\nRUSSIAN | months | $names\n",
	"[names]\nRUSSIAN | date_months | $date_names\n",
	"[formats]\nRUSSIA | date_format | YYYY\n",
	"[formats]\nNEW RUSSIA | first_day | 3\n",
	"[territories]\nNEW RUSSIA | RUSSIA\n",
	"[languages]\nNEW RUSSIAN | nr | BINARY | NEW RUSSIA | RUSSIAN\n");
my $values = q{
	SELECT string_agg(name || ' ' || field || ' ' || substr(value, 1, 20) || ' ' || source, '; '
	    ORDER BY name COLLATE "C", field COLLATE "C") FROM nls_locale_data
	  WHERE name LIKE '%RUSSIA%' AND field IN ('MONTHS', 'DATE_MONTHS', 'DATE_FORMAT', 'FIRST_DAY')};
write_file(join('', @lines));
reload('lines in one order');
my $result = $node->safe_psql('postgres', $values, %ora);
like($result, qr/RUSSIAN DATE_MONTHS Of A1, .* LOCAL FILE; RUSSIAN MONTHS A1, .* LOCAL FILE/,
	'both forms of the months');
like($result, qr/RUSSIA DATE_FORMAT YYYY LOCAL FILE/, 'changed format');
unlike($result, qr/NEW RUSSIA DATE_FORMAT YYYY |NEW RUSSIAN DATE_MONTHS Of/, 'new ones have the built-in values');
write_file(join('', reverse @lines));
reload('lines in the reverse order');
is($node->safe_psql('postgres', $values, %ora), $result, 'the result is the same');

write_file("[names]\nRUSSIAN | months | $names\n");
reload('only months');
is( $node->safe_psql(
		'postgres', qq{
	ALTER SESSION SET NLS_LANGUAGE = RUSSIAN NLS_TERRITORY = RUSSIA;
	SELECT to_char($date, 'DL') FROM dual;},
		%ora),
	"\x{d0}\x{b2}\x{d0}\x{be}\x{d1}\x{81}\x{d0}\x{ba}\x{d1}\x{80}\x{d0}\x{b5}\x{d1}\x{81}\x{d0}\x{b5}\x{d0}\x{bd}\x{d1}\x{8c}\x{d0}\x{b5}, 1 a3 2026 \x{d0}\x{b3}.",
	'the long date has them, too');

write_file(
	"[formats]\r\nJAPAN | first_day | 6\r\nJapan | date_format | RRRR.MM.DD\r\n"
	  . "JAPAN | numeric_characters | \", \"\n[names]\nENGLISH | days | Sol,Luna,Mars,Mercury,Jove,Venus,Saturn\n");
reload('the former values again');

#
# A file with an error is ignored as a whole
#
my @errors = (
	[ "[formats]\nJAPAN | first_day | 7", 2, 'invalid value "7" of first_day' ],
	[ "[formats]\n\nJAPAN | date_format | DD.KK", 3, '.*' ],
	[ "[formats]\nJAPAN | long_date | %A %z", 2, 'invalid field "%z"' ],
	[ "[formats]\nJAPAN | long_date | 100%", 2, 'invalid field "%"' ],
	[ "[formats]\nJAPAN | numeric_characters | ..", 2, 'invalid value "\.\." of numeric_characters' ],
	[ "[formats]\nJAPAN | iso_currency | yen", 2, 'invalid value "yen" of iso_currency' ],
	[ "[formats]\nJAPAN | currency | 1", 2, 'invalid value "1" of currency' ],
	[ "[formats]\nJAPAN | colour | red", 2, 'unknown field "colour"' ],
	[ "[formats]\nJAPAN | currency |", 2, 'a value is empty or too long' ],
	[ "[formats]\nJAPAN | currency", 2, 'a line of the section \[formats\] has 3 columns, and not 2' ],
	[ "[formats]\nATLANTIS | currency | A", 2, 'unknown territory "ATLANTIS"' ],
	[ "[formats]\nJAPAN | first_day | 1\n[names]\nENGLISH | ampm | a", 4, 'field "ampm" needs 2 names, and not 1' ],
	[ "[names]\nENGLISH | ampm | a, a", 2, 'the name "a" is there twice' ],
	[ "[names]\nENGLISH | ampm | a, b\nENGLISH | ampm | c, d", 3, 'field "ampm" of "ENGLISH" is there twice' ],
	[ "[formats]\nJAPAN | first_day | 1\n\nJapan | first_day | 1", 4, 'field "first_day" of "JAPAN" is there twice' ],
	[ "[names]\nENGLISH | ampm | a,", 2, 'a name is empty or too long' ],
	[ "[names]\nENGLISH | hours | a", 2, 'unknown field "hours"' ],
	[ "[names]\nKLINGON | ampm | a, b", 2, 'unknown language "KLINGON"' ],
	[ "[names]\nENGLISH | ampm | \xe4, b", 2, 'this is not text in UTF-8' ],
	[ "[languages]\nFRENCH | f | BINARY | FRANCE | FRENCH", 2, 'language "FRENCH" exists already' ],
	[ "[languages]\nA'B | f | BINARY | FRANCE | FRENCH", 2, 'invalid name "A\'B"' ],
	[ "[territories]\nATLANTIS | MU", 2, 'unknown territory "MU"' ],
	[ "[colours]", 1, 'unknown section "\[colours\]"' ],
	[ "JAPAN | first_day | 1", 1, 'there is no section' ]);
foreach my $error (@errors)
{
	my ($content, $line, $message) = @$error;
	write_file("$content\n");
	reload("error: $message", qr/error in file "ora_nls.conf" line $line: $message/);
}
is($session->query_safe('EXECUTE p'), '2 Sol', 'a running session has the old values');
is($node->safe_psql('postgres', $query, %ora),
	'2026.03.01|2|2026/3/1|Sol|March|PM|1 234,5', 'and a new one, too');

#
# It doesn't keep the server from starting.  Then the values are those of the
# server.
#
$session->quit;
$node->restart;
is($node->safe_psql('postgres', $query, %ora), $default, 'start with an error in the file');
like(slurp_file($node->logfile), qr/file "ora_nls.conf" is ignored because of the error/, 'this is in the log');
unlink $file;
$node->restart;
is($node->safe_psql('postgres', $query, %ora), $default, 'start without the file');

#
# A territory that is no longer in the file
#
write_file("[territories]\nMIDDLE EARTH | JAPAN\n");
reload('reload with a new territory');
$node->safe_psql('postgres', q{ALTER DATABASE postgres SET nls_territory = 'MIDDLE EARTH'}, %ora);
$session = oracle_session();
is($session->query_safe("SELECT to_char($date, 'DS')"), '2026/3/1', 'set for a database');
write_file('');
reload('reload without it');
my $ret = $node->psql('postgres', "SELECT to_char($date, 'DS') FROM dual",
	stdout => \my $stdout, stderr => \my $stderr, %ora);
is("$ret|$stdout", '0|3/1/2026', 'a new session has the default');
like($stderr, qr/WARNING/, 'with a warning');
my ($output, $failed) = $session->query("SELECT to_char($date, 'DS')");
like($session->{stderr}, qr/value "MIDDLE EARTH" of NLS_TERRITORY is not supported/,
	'an old one has an error');
$session->{stderr} = '';
$session->quit;

#
# Databases with other encodings: what the encoding can't represent is an error,
# and the names of the other languages are written and read there.
#
unlink $file;
$node->restart;

my $round_trip = q{
	SET client_min_messages = error;	-- SQL_ASCII has no NLS_SORT
	DECLARE
	  d date;
	  s varchar2(300);
	BEGIN
	  FOR l IN (SELECT value FROM v$nls_valid_values WHERE parameter = 'LANGUAGE') LOOP
	    EXECUTE IMMEDIATE 'ALTER SESSION SET NLS_LANGUAGE = ''' || l.value || '''';
	    FOR i IN 0 .. 11 LOOP
	      d := add_months(to_date('2026-01-01', 'YYYY-MM-DD'), i) + mod(i, 7) + mod(i, 2) / 2;
	      FOR f IN (SELECT 'DAY DD Month YYYY HH am' AS fmt FROM dual
	          UNION ALL SELECT 'DY DD MON YYYY HH24 ad' FROM dual
	          UNION ALL SELECT 'DD mon YYYY HH24 BC' FROM dual) LOOP
	        s := to_char(d, f.fmt);
	        IF to_date(s, f.fmt) <> d THEN
	          RAISE INFO 'wrong: % %', l.value, s;
	        END IF;
	      END LOOP;
	      IF next_day(d, to_char(d, 'fmDay')) <> d + 7 OR next_day(d, to_char(d, 'DY')) <> d + 7 THEN
	        RAISE INFO 'wrong day: % %', l.value, to_char(d, 'DAY DY');
	      END IF;
	    END LOOP;
	  END LOOP;
	  RAISE INFO 'done';
	END;
	/
};
# Lists the calendars that can be set, too
my $calendars = q{
	SET client_min_messages = error;
	DECLARE
	  TYPE names IS TABLE OF varchar2(30);
	  TYPE formats IS TABLE OF varchar2(50);
	  c names := names('Japanese Imperial', 'ROC Official', 'Thai Buddha', 'Persian',
	                   'Arabic Hijrah', 'English Hijrah', 'Ethiopian');
	  f formats := formats('EE YY-MM-DD', 'E YYY-MM-DD', 'DD MONTH EE YYYY', 'DD Month YYYY',
	                       'DD MON YYYY', 'DD mon YYYY', 'Month DD YYYY');
	  d date;
	  s varchar2(300);
	  result varchar2(300);
	BEGIN
	  FOR i IN 1 .. c.count LOOP
	    BEGIN
	      EXECUTE IMMEDIATE 'ALTER SESSION SET NLS_CALENDAR = ''' || c(i) || '''';
	    EXCEPTION WHEN others THEN
	      CONTINUE;
	    END;
	    result := result || c(i) || ',';
	    FOR j IN 0 .. 30 LOOP
	      d := to_date('2461043', 'J') + 13 * j;
	      s := to_char(d, f(i));
	      IF to_date(s, f(i)) <> d THEN
	        RAISE INFO 'wrong: % %', c(i), s;
	      END IF;
	    END LOOP;
	  END LOOP;
	  RAISE INFO '%', result;
	END;
	/
};
my %languages = (
	LATIN1 => [ 'GERMAN PORTUGUESE CATALAN', 'POLISH RUSSIAN JAPANESE' ],
	LATIN2 => [ 'GERMAN POLISH CZECH ROMANIAN', 'FRENCH RUSSIAN TURKISH' ],
	WIN1251 => [ 'RUSSIAN UKRAINIAN BULGARIAN', 'GERMAN GREEK' ],
	WIN1254 => [ 'TURKISH GERMAN', 'RUSSIAN' ],
	WIN1256 => [ 'ARABIC', 'RUSSIAN' ],
	EUC_JP => [ 'JAPANESE RUSSIAN', 'THAI ARABIC' ],
	EUC_KR => [ 'KOREAN', 'THAI' ],
	WIN874 => [ 'THAI', 'JAPANESE' ],
	EUC_TW => [ 'ENGLISH', 'THAI GREEK' ],
	SQL_ASCII => [ 'GERMAN RUSSIAN JAPANESE ARABIC THAI', '' ]);
# All have those with names in English
my %calendars = (
	WIN1256 => 'Arabic Hijrah,English Hijrah,',
	EUC_JP => 'Japanese Imperial,ROC Official,English Hijrah,',
	EUC_KR => 'Japanese Imperial,ROC Official,English Hijrah,',
	EUC_TW => 'Japanese Imperial,ROC Official,English Hijrah,',
	WIN874 => 'Thai Buddha,English Hijrah,',
	SQL_ASCII => 'Japanese Imperial,ROC Official,Thai Buddha,Persian,Arabic Hijrah,English Hijrah,Ethiopian,');
foreach my $encoding (sort keys %languages)
{
	my ($good, $bad) = map { [ split ' ', $_ ] } @{ $languages{$encoding} };
	my $db = lc $encoding;
	$node->safe_psql('postgres',
		"CREATE DATABASE $db ENCODING '$encoding' LOCALE 'C' TEMPLATE template0");

	my $list = $node->safe_psql(
		$db, q{SELECT ',' || string_agg(value, ',' ORDER BY value) || ','
		  FROM v$nls_valid_values WHERE parameter = 'LANGUAGE'}, %ora);
	like($list, qr/,$_,/, "$encoding has $_") foreach @$good;
	foreach my $language (@$bad)
	{
		unlike($list, qr/,$language,/, "$encoding doesn't have $language");
		$node->psql($db, "ALTER SESSION SET NLS_LANGUAGE = $language",
			stderr => \$stderr, %ora);
		like($stderr, qr/ERROR: .*"$language"\n.*The encoding "$encoding" of the database/i,
			'it is an error');
	}
	$node->psql($db, $round_trip, stderr => \$stderr, %ora);
	$stderr =~ s/^.*INFO:  //mg;
	is($stderr, 'done', "all names in $encoding");
	$node->psql($db, $calendars, stderr => \$stderr, %ora);
	$stderr =~ s/^.*INFO:  //mg;
	is($stderr, $calendars{$encoding} // 'English Hijrah,', "calendars in $encoding");
}
is( $node->safe_psql(
		'latin1', q{
	ALTER SESSION SET NLS_TERRITORY = GERMANY;
	SELECT to_char(1, 'FML9') FROM dual;
	ALTER SESSION SET NLS_TERRITORY = 'UNITED KINGDOM';
	SELECT to_char(1, 'FML9') = chr(163) || '1' FROM dual;},
		%ora),
	"EUR1\nt",
	'the sign of a currency, or its code');

# The long date has more than names
is( $node->safe_psql(
		'latin1', q{
	ALTER SESSION SET NLS_TERRITORY = ALGERIA;
	SELECT to_char(to_date('2026-03-01', 'YYYY-MM-DD'), 'DL') FROM dual;},
		%ora),
	'sunday, 1 march 2026',
	'an Arabic comma is replaced');
$node->psql(
	'latin1', q{
	ALTER SESSION SET NLS_TERRITORY = JAPAN;
	SELECT to_char(to_date('2026-03-01', 'YYYY-MM-DD'), 'DL') FROM dual;},
	stderr => \$stderr, %ora);
like($stderr, qr/ERROR: .*encoding "LATIN1" .* territory "JAPAN"/, 'an error for other characters');

$node->psql(
	'latin1', q{
	ALTER SESSION SET NLS_CALENDAR = 'Thai Buddha';
	SELECT to_char(to_date('2026-03-01', 'YYYY-MM-DD'), 'EE', 'NLS_CALENDAR = Persian') FROM dual;},
	stderr => \$stderr, on_error_stop => 0, %ora);
like($stderr, qr/ERROR: .*"nls_calendar".*\n.*The encoding "LATIN1" of the database/, 'a calendar that the encoding has no characters for');

# Input that isn't valid doesn't match a name
$node->psql(
	'sql_ascii', q{
	ALTER SESSION SET NLS_LANGUAGE = GERMAN;
	SELECT to_date('05 M' || chr(228) || 'rz 2026', 'DD MONTH YYYY') FROM dual;},
	stderr => \$stderr, %ora);
like($stderr, qr/ERROR: +ORA-018/, 'SQL_ASCII with a string in LATIN1');

$node->stop;
done_testing();
