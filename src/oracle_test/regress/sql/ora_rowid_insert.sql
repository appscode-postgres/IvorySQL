--
-- All ways to store rows in tables that were created WITH ROWID
--
-- The row number is in the tuple header.  Each row must get one, and keep it
-- when the table is rewritten.
--
SET client_min_messages = warning;
\set VERBOSITY terse
CREATE SCHEMA rowid_insert;
SET search_path = rowid_insert;
-- rows without a number, or with the number of another row, are bad
CREATE FUNCTION chk(t text) RETURNS text LANGUAGE plpgsql AS $$
DECLARE
  n int;
  good int;
BEGIN
  EXECUTE 'SELECT count(*), count(DISTINCT CASE WHEN (rowid).rowno > 0 THEN (rowid).rowno END) FROM ' || t INTO n, good;
  RETURN format('%s: rows %s, different numbers %s', t, n, good);
END $$;
/

-- View
CREATE TABLE c1(a int, b int, c varchar2(20)) WITH ROWID;
CREATE VIEW v1 AS SELECT a FROM c1;
INSERT INTO v1(a) VALUES (1);
SELECT (rowid).rowno, * FROM c1;
INSERT INTO v1(a) SELECT i FROM generate_series(2,4) i;
INSERT INTO v1(a) VALUES (5) RETURNING a;
SELECT (rowid).rowno, * FROM c1;
select chk('c1');

-- All columns
CREATE VIEW v1all AS SELECT * FROM c1;
INSERT INTO v1all VALUES (6, 7, 'x');
INSERT INTO v1all VALUES (7, null, 'x'), (8, 8, null);
SELECT (rowid).rowno, * FROM c1 WHERE a >= 6;

-- View on view, check option
CREATE VIEW v2 AS SELECT a, c FROM v1all WHERE a > 0 WITH CHECK OPTION;
INSERT INTO v2 VALUES (9, 'nine');
INSERT INTO v2 VALUES (-9, 'nine');
SELECT (rowid).rowno, * FROM c1 WHERE a >= 9;

-- Rule
CREATE TABLE plain (a int, b int);
CREATE RULE r1 AS ON INSERT TO plain DO INSTEAD INSERT INTO c1(a) VALUES (new.a + 100);
CREATE TABLE plain2 (a int, b int);
CREATE RULE r1 AS ON INSERT TO plain2 DO ALSO INSERT INTO c1(a) VALUES (new.a + 200);
INSERT INTO plain VALUES (1);
INSERT INTO plain2 VALUES (1);
SELECT (rowid).rowno, * FROM c1 WHERE a >= 100;
select chk('c1');

-- Insert all
create table ia1 (a int, b int) with rowid;
create table ia2 (a int, b int);
create table ia3 (a int, b int) with rowid;
insert all into ia2 (a) values (x) into ia1 (a) values (x) into ia3 (b) values (x) select level x from dual connect by level <= 3;
select chk('ia1'), chk('ia3');

-- Instead of trigger
create view iv as select a, b from ia1;
create trigger ivt instead of insert on iv for each row begin insert into ia1 values (:new.a, :new.b); insert into ia3 (a) values (:new.a); end;
/
insert into iv values (10, 11);
select chk('ia1'), chk('ia3');

-- Partitions
create table pt (a int, b int, c varchar2(10)) partition by range (a) with rowid;
create table pt1 partition of pt for values from (0) to (10);
create table pt2 (c varchar2(10), b int, a int) with rowid;
alter table pt attach partition pt2 for values from (10) to (20);
insert into pt values (1, 1, 'x'), (11, 1, 'y');
create view ptv as select a, c from pt;
insert into ptv values (2, 'v'), (12, 'w');
update pt set a = a + 10 where a = 1;
update ptv set a = a + 10 where a = 2;
update pt set a = 3 where a = 12 and c = 'w';
select tableoid::regclass, (rowid).rowno, * from pt order by 1, 2;
merge into pt using (select 5 a) s on (pt.a = s.a) when not matched then insert values (5, 5, 'm');
merge into ptv using (select 15 a) s on (ptv.a = s.a) when not matched then insert values (15, 'm');
select chk('pt1'), chk('pt2');

-- Copy
\copy pt from stdin
6	6	c
16	6	d
\.
\copy ia1 from stdin
60	6
61	\N
\.
create trigger cpt before insert on ia1 for each row begin :new.b := 99; end;
/
\copy ia1 from stdin
62	6
63	\N
\.
insert into ia1 values (64, null);
select chk('pt1'), chk('pt2'), chk('ia1');

-- Copy to a view with a trigger
\copy iv from stdin
70	6
\.

-- On conflict
create table oc (a int primary key, b int) with rowid;
create view ocv as select a, b from oc;
insert into oc values (1, 1) on conflict (a) do update set b = 2;
insert into oc values (1, 1) on conflict (a) do update set b = excluded.b + 2;
insert into ocv values (1, 1), (2, 2) on conflict (a) do update set b = excluded.b + 3;
insert into ocv values (3, 1) on conflict (a) do nothing;
select (rowid).rowno, * from oc order by a;

-- Ctas, matview, select into
create table ct with rowid as select * from oc;
select chk('ct');
create table ct2 as select * from oc;
create materialized view mv as select * from oc;
refresh materialized view mv;
select count(*) from ct2; select count(*) from mv;

-- Plans from before ALTER TABLE ... SET WITH ROWID
set plan_cache_mode = force_generic_plan;
create table pl (a int, b int); create view plv as select a from pl;
create table src (a int, b int); insert into src values (1,1),(2,null);
insert into pl values ($1) \parse p1
insert into plv values ($1) returning a \parse p2
insert into pl select * from src \parse p3
update pl set b = 5 \parse p4
\bind_named p1 1 \g
\bind_named p2 2 \g
\bind_named p3 \g
\bind_named p4 \g
alter table pl set with rowid;
\bind_named p1 3 \g
\bind_named p2 4 \g
\bind_named p3 \g
\bind_named p4 \g
select (rowid).rowno, * from pl order by 1;
alter table pl set without rowid;
\bind_named p1 5 \g
\bind_named p2 6 \g
\bind_named p3 \g
\bind_named p4 \g
select count(*), count(a), count(b) from pl;
alter table pl set with rowid;
\bind_named p2 7 \g
select (rowid).rowno, * from pl order by 1;
-- COPY FREEZE
create table co (a int, b int) with rowid; insert into co values (1, 1);
begin; truncate co;
\copy co from stdin with (freeze)
5	5
6	\N
\.
commit;
select (rowid).rowno, * from co order by 1;
reset plan_cache_mode;

-- SPI in triggers, plisql, plpgsql
create table aud (t varchar2(10), a int, b int) with rowid;
create view audv as select a, t from aud;
create trigger tr1 after insert or update or delete on pl for each row begin insert into audv values (:new.a, 'v'); insert into aud values ('t', :new.a, null); end;
/
insert into pl values (9); update pl set b = 5; delete from pl;
select chk('aud');
create function tf() returns trigger language plpgsql as $$ begin new.b := 7; insert into audv(a) values (new.a); return new; end $$;
/
create trigger tr2 before insert or update on aud for each row when (new.a = 77 and new.b = 1) execute function tf();
insert into aud values ('x', 77, 1); insert into audv values (77);
update audv set t = 'y' where a = 77;
select chk('aud');
declare r pl%rowtype; begin r.a := 5; insert into pl values r; insert into plv(a) values (r.a); end;
/
select chk('pl');

-- Writable CTE, several targets
with x as (insert into plv select 20 returning a) insert into audv select a from x;
with x as (insert into src values (30, 30) returning a) insert into pl select a from x;
with x as (insert into pl values (31, 30) returning a) insert into src select a from x;
with x as (delete from pl returning *) insert into pl select * from x;
select chk('pl'), chk('aud');

-- Inheritance
create table par (a int) with rowid; create table chi (b int) inherits (par);
insert into chi values (1,2); insert into par values (1);
create view chiv as select a from chi; insert into chiv values (4);
update par set a = a + 1;
select chk('only par'), chk('chi');

-- Wide
create table w (a int, t text) with rowid; create view wv as select t from w;
insert into wv select string_agg(md5(i::text || j::text), '') from generate_series(1, 200) i, generate_series(1,3) j group by j;
insert into wv values (null);
update wv set t = t || 'x';
select chk('w'), sum(length(t)) from w;
vacuum full w;
select chk('w'), sum(length(t)) from w;

-- Wide and long rows, unlogged and temporary tables
-- large rows, with and without nulls, through a view into a second target
create table big1 (a int, t text, n int) with rowid; create view big1v as select * from big1;
insert into big1v select i, (select string_agg(md5((i*j)::text), '') from generate_series(1, 300) j), nullif(i, 2) from generate_series(1, 3) i;
select (rowid).rowno, a, length(t), n from big1 order by a;
create table many (id int) with rowid;
declare s varchar2(4000); begin for i in 1..300 loop execute immediate 'alter table many add column c' || i || ' int'; end loop; end;
/
create view manyv as select * from many;
insert into manyv (id, c300) values (1, 300); insert into manyv (id, c8) values (2, 8);
select (rowid).rowno, id, c8, c300 from many order by 1;
create unlogged table ul (a int) with rowid; create view ulv as select * from ul; insert into ulv values (3); select (rowid).rowno, a from ul;
create temp table tt (a int) with rowid; create temp view ttv as select * from tt; insert into ttv values (3); select (rowid).rowno, a from tt;
create table f (a int, b int, c int) with rowid;
insert into f select i, i, i from generate_series(1, 4) i;
delete from f where a = 2;
select (rowid).rowno, a from f order by a;

-- Vacuum full
vacuum full f;
select (rowid).rowno, a from f order by a;

-- Vacuum full after drop column
alter table f drop column b;
vacuum full f;
select (rowid).rowno, a from f order by a;
update f set c = 7;
insert into f values (5, 5);
select (rowid).rowno, a from f order by a;

-- Add a column with a short tuple, then cluster
create table g (a int primary key) with rowid;
insert into g values (1), (2), (3);
delete from g where a = 1;
alter table g add column d int default 4;
cluster g using g_pkey;
select (rowid).rowno, * from g order by a;

-- Alter type rewrite
create table h (a int primary key, b int) with rowid;
insert into h values (1, 1), (2, 2), (3, 3);
delete from h where a = 1;
select (rowid).rowno, a from h order by a;
alter table h alter column b type varchar2(20);
select (rowid).rowno, * from h order by a;

-- Repack
create table k (a int primary key, b int) with rowid;
insert into k values (1, 1), (2, 2), (3, 3);
delete from k where a = 1;
repack k;
select (rowid).rowno, * from k order by a;
alter table k drop column b;
repack k;
select (rowid).rowno, * from k order by a;

-- Ref
create type ty as object (id int, n int);
/
create table ot of ty;
insert into ot values (1, 1), (2, 2), (3, 3);
delete from ot where id = 1;
create table rr (r ref ty);
insert into rr select ref(o) from ot o where id = 2;
select deref(r) from rr;
vacuum full ot;
alter table ot add primary key (id);
-- the index has the OID of the table

select deref(r) from rr;

-- Partitions that were created as tables
-- the partitioned table, a partition with an index on ROWID, and one without
create table pa (a int, b int) partition by range (a) with rowid;
create table pa1 (a int, b int) with rowid;
insert into pa1 values (1, 1);
alter table pa attach partition pa1 for values from (0) to (10);
create table pa2 partition of pa for values from (10) to (20);
insert into pa values (2, 2);
insert into pa values (12, 2);
insert into pa values (13, 2) returning a, (rowid).rowno;
insert into pa values (3, 2) returning a, (rowid).rowno;
merge into pa using (select 5 a from dual) s on (pa.a = s.a) when not matched then insert values (s.a, 5) returning pa.a, (pa.rowid).rowno;
update pa set a = a + 10 where a = 1 returning a, (rowid).rowno;
\copy pa from stdin
7	7
17	7
\.
create trigger tr before insert on pa1 for each row begin :new.b := 99; end;
/
create function f() returns int language plpgsql volatile as 'begin return 42; end';
/
alter table pa1 alter b set default f();
\copy pa (a) from stdin
8
18
\.
insert into pa values (9, 9) returning a, b, (rowid).rowno;
set enable_seqscan = off;
select x.a, x.b, (select y.a from pa1 y where y.rowid = x.rowid) from pa1 x order by 1;
reset enable_seqscan;
select a, b, (rowid).rowno from pa order by 1;

DROP SCHEMA rowid_insert CASCADE;
