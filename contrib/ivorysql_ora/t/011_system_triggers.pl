# Copyright (c) 2026-2027, IvorySQL Global Development Team

# Triggers ON SCHEMA and ON DATABASE: what needs more than one session, or the
# port of PostgreSQL

use strict;
use warnings FATAL => 'all';

use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More;

my %ora = (connect_to_oraport => 1);

my $node = PostgreSQL::Test::Cluster->new('system_triggers');
$node->init;
$node->start;

#
# Triggers for DDL fire on both ports.  The body is code of Oracle mode, whatever
# the session has set.
#
$node->safe_psql(
	'postgres', q{
	CREATE ROLE ann LOGIN;
	CREATE SCHEMA ann AUTHORIZATION ann;
	SET ROLE ann;
	SET search_path = ann;
	CREATE TABLE log (id int GENERATED ALWAYS AS IDENTITY, d date, msg varchar2(1000));
	CREATE TRIGGER logger AFTER DDL ON SCHEMA WHEN ('' IS NULL AND ora_dict_obj_name NOT LIKE 'X%')
	DECLARE
	  texts ora_name_list_t;
	  n PLS_INTEGER := ora_sql_txt(texts);
	  day date := to_date('02.03.2025', 'DD.MM.YYYY');
	  txt varchar2(1000);
	BEGIN
	  FOR i IN 1 .. n LOOP txt := txt || texts(i); END LOOP;
	  IF '' IS NOT NULL THEN RAISE EXCEPTION 'wrong mode'; END IF;
	  INSERT INTO log (d, msg) VALUES (day,
	    ora_dict_obj_type || ' ' || ora_dict_obj_name || ' ' || 7 / 2 || ' ' || txt);
	END;
/
	CREATE TABLE one (a number);
}, %ora);
$node->safe_psql(
	'postgres', q{
	SET ROLE ann;
	SET datestyle = german;
	SET search_path = ann;
	CREATE TABLE two (a int, b text DEFAULT '');
	CREATE TABLE "Three" (a int);
	CREATE TABLE "FOUR" (a int);
	CREATE TABLE xfive (a int);
	CREATE FUNCTION f() RETURNS void LANGUAGE plpgsql
	  AS $$ BEGIN CREATE TABLE again (a int); DROP TABLE again; END $$;
	SELECT f();
	SELECT f();
	DO $$ BEGIN EXECUTE 'DROP TABLE two'; END $$;
});
my $log = q{SELECT to_char(d, 'YYYY-MM-DD'), msg FROM ann.log ORDER BY id};
is($node->safe_psql('postgres', $log, %ora), q{2025-03-02|TABLE ONE 3.5 CREATE TABLE one (a number)
2025-03-02|TABLE TWO 3.5 CREATE TABLE two (a int, b text DEFAULT '')
2025-03-02|TABLE Three 3.5 CREATE TABLE "Three" (a int)
2025-03-02|TABLE four 3.5 CREATE TABLE "FOUR" (a int)
2025-03-02|FUNCTION F 3.5 CREATE FUNCTION f() RETURNS void LANGUAGE plpgsql
	  AS $$ BEGIN CREATE TABLE again (a int); DROP TABLE again; END $$
2025-03-02|TABLE AGAIN 3.5 CREATE TABLE again (a int)
2025-03-02|TABLE AGAIN 3.5 DROP TABLE again
2025-03-02|TABLE AGAIN 3.5 CREATE TABLE again (a int)
2025-03-02|TABLE AGAIN 3.5 DROP TABLE again
2025-03-02|TABLE TWO 3.5 DROP TABLE two},
	'triggers fire on both ports');

# Another session sees at once that there is a trigger, and that it is gone
my $session = $node->background_psql('postgres', on_error_stop => 0);
$session->query_safe('CREATE TEMPORARY TABLE before (a int)');
$node->safe_psql(
	'postgres', q{
	CREATE TRIGGER public.stop BEFORE CREATE ON DATABASE
	CALL raise_application_error(-20001, 'no new objects')
/
}, %ora);
my ($ret, $stdout, $stderr) =
  $node->psql('postgres', 'CREATE TEMPORARY TABLE t (a int)');
like($stderr, qr/no new objects/, 'a new session');
$session->query('CREATE TEMPORARY TABLE t (a int)');
like($session->{stderr}, qr/no new objects/, 'a session that was there before');
$session->{stderr} = '';
$node->safe_psql('postgres', 'DROP TRIGGER public.stop', %ora);
$session->query_safe('CREATE TEMPORARY TABLE t (a int)');
$session->quit;

$node->stop;
done_testing();
