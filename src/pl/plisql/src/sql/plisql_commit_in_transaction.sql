--
-- COMMIT and ROLLBACK in a routine that the client calls in a transaction block
--
CREATE SCHEMA ct;
SET search_path = ct;
create table t (a int);
create table u (a int primary key deferrable initially deferred);
create function rows return varchar2 is r varchar2(500); begin select string_agg(a::text, ',' order by a) into r from t; return nvl(r, '-'); end;
/
create procedure ins(n int) is begin insert into t values (n); end;
/
create procedure c(n int) is begin insert into t values (n); commit; insert into t values (n + 1); end;
/
create procedure r(n int) is begin insert into t values (n); rollback; insert into t values (n + 1); end;
/
create procedure only_c is begin commit; end;
/
create procedure fail(n int) is begin insert into t values (n); commit; insert into t values (n + 1); raise_application_error(-20001, 'x'); end;
/
create procedure sp(n int) is begin commit; savepoint mine; insert into t values (n); end;
/
create procedure nested(n int) is begin insert into t values (n); begin c(n + 1); savepoint q; ins(n + 3); rollback to q; execute immediate 'begin insert into t values (' || (n + 4) || '); end;'; raise no_data_found; exception when others then ins(n + 5); end; end;
/
-- 1 basics
begin; insert into t values (1); call c(10); rollback; select rows() from dual;
begin; insert into t values (2); call r(20); commit; select rows() from dual;
begin; insert into t values (3); call only_c(); insert into t values (4); rollback; select rows() from dual; truncate t;
-- 2 savepoints of the client
begin; savepoint a; insert into t values (1); savepoint b; insert into t values (2); call c(10); rollback to b; rollback; select rows() from dual; truncate t;
begin; savepoint a; insert into t values (1); savepoint b; insert into t values (2); call r(10); insert into t values (5); commit; select rows() from dual; truncate t;
begin; savepoint a; insert into t values (1); savepoint b; call nested(10); savepoint b; insert into t values (6); rollback to b; commit; select rows() from dual; truncate t;
begin; savepoint a; call sp(1); call ins(2); rollback to mine; call ins(3); commit; select rows() from dual; truncate t;
begin; savepoint a; savepoint b; call nested(10); call nested(20); call nested(30); rollback; select rows() from dual; truncate t;
-- 3 errors
begin; insert into t values (1); call fail(10); select 1; rollback; select rows() from dual; truncate t;
begin; savepoint a; insert into t values (1); savepoint b; call fail(10); rollback to b; commit; select rows() from dual; truncate t;
-- 4 characteristics
begin isolation level serializable read only; call only_c(); show transaction_isolation; show transaction_read_only; call ins(1); commit; select rows() from dual; truncate t;
begin isolation level repeatable read; call only_c(); show transaction_isolation; rollback;
-- 5 cursors of the client
insert into t select generate_series(1, 5);
begin; declare k cursor for select a from t order by a; declare l cursor for select a from t order by a for update; declare m scroll cursor for select a from t order by a; declare h cursor with hold for select a from t order by a;
fetch 2 k; fetch 2 l; fetch 2 m; fetch 2 h; call c(10); fetch 2 k; fetch backward 1 m; fetch 2 h; fetch l; rollback;
fetch 2 h; close h;
begin; declare k cursor for select a from t order by a; fetch 2 k; call r(20); fetch 2 k; commit; fetch k; select rows() from dual; truncate t;
-- 6 deferred constraint
begin; insert into u values (1); insert into u values (1); call c(1); select 1; rollback; select rows() from dual; truncate t;
-- 7 several statements in one query
insert into t values (1)\; call c(10)\; insert into t values (2)\; select 1/0;
select rows() from dual; truncate t;
insert into t values (1)\; call r(10)\; insert into t values (2);
select rows() from dual; truncate t;
begin\; insert into t values (1)\; call c(10)\; insert into t values (2)\; rollback;
select rows() from dual; truncate t;
-- 8 setting
set ivorysql.commit_in_transaction = off; begin; call c(1); rollback; insert into t values (1)\; call c(2); reset ivorysql.commit_in_transaction; select rows() from dual;
-- 9 statement_rollback
set ivorysql.statement_rollback = on;
begin; insert into t values (1); call c(10); insert into t values ('x'); insert into t values (2); commit; select rows() from dual; truncate t;
begin; savepoint a; insert into t values (1); savepoint b; insert into t values (0); call fail(10); rollback to b; insert into t values (2); commit; select rows() from dual; truncate t;
begin; savepoint a; insert into t values (1); savepoint b; call nested(10); call nested(20); insert into t values (2); call fail(30); rollback to b; insert into t values (3); savepoint z; insert into t values (4); rollback to z; commit; select rows() from dual; truncate t;
begin; savepoint a; call sp(1); call ins(2); rollback to mine; call ins(3); commit; select rows() from dual; truncate t;
begin; insert into u values (1); insert into u values (1); call c(1); insert into t values (9); commit; select rows() from dual; truncate t;
begin; insert into t values (1); begin insert into t values (2); commit; insert into t values (3); savepoint x; insert into t values (4); raise no_data_found; end;
/
rollback to x; insert into t values (5); commit; select rows() from dual; truncate t;
insert into t values (1)\; call c(10)\; insert into t values (2)\; select 1/0;
select rows() from dual; truncate t;
reset ivorysql.statement_rollback;
-- 10 not allowed
create function f return int is begin commit; return 1; end;
/
create function pg_temp.pgf() returns int language plpgsql as $$ begin commit; return 1; end $$;
/
create trigger tt before insert on u for each row begin commit; end;
/
begin; insert into t values (1); select f() from dual; rollback;
begin; insert into u values (1); rollback;
do language plpgsql $$ begin commit; end $$;
/
begin; do language plpgsql $$ begin commit; end $$;
/
rollback;
begin; do language plpgsql $$ begin call only_c(); end $$;
/
rollback;
-- 11 autonomous, set clause
create procedure au is pragma autonomous_transaction; begin insert into t values (100); commit; end;
/
create procedure sc is begin commit; end;
/
alter procedure sc set work_mem = '1MB';
begin; insert into t values (1); call au(); rollback; select rows() from dual;
begin; savepoint a; call sc(); rollback;
create table t2 as select g a from generate_series(1, 5) g;
begin; insert into t values (1); declare k cursor for select a from t2 order by a; declare l cursor for select a from t2 order by a for update; fetch 2 k; fetch 2 l;
call au(); select name, is_holdable from pg_cursors where name in ('k', 'l') order by name; fetch 2 k; fetch 1 l; rollback; select rows() from dual;
-- 12 on commit, set local, temp
create temp table tt1 (a int) on commit delete rows;
begin; set local work_mem = '2MB'; insert into tt1 values (1); call only_c(); show work_mem; select count(*) from tt1; commit;
-- 13 and chain
begin isolation level serializable; begin commit and chain; end;
/
show transaction_isolation; commit;
begin isolation level serializable; begin rollback and chain; end;
/
show transaction_isolation; commit;
-- 14 cursors that a procedure returns
create procedure rc(c out sys_refcursor) is begin c := 'res'; open c for select g from generate_series(1, 3) g; commit; end;
/
begin; call rc(null); fetch 1 res; commit; fetch 1 res; close res;
-- 15 many transactions don't need more and more memory
create function used return int is r int; begin select sum(total_bytes) / 1024 into r from pg_backend_memory_contexts; return r; end;
/
begin;
declare n int; begin
  savepoint s; for i in 1 .. 100 loop insert into t values (i); commit; savepoint s; begin insert into t values (i); rollback; exception when others then null; end; end loop;
  n := used(); for i in 1 .. 3000 loop insert into t values (i); commit; savepoint s; begin insert into t values (i); rollback; exception when others then null; end; end loop;
  if used() - n > 200 then raise notice '% kB more', used() - n; end if;
end;
/
savepoint z; call c(1); savepoint z; call sp(1); call r(1); commit;
select count(*) from t; select count(*) from pg_cursors;
-- 16 errors in calls with the extended protocol, before a commit in the same transaction
create procedure bad(n int) is begin insert into t values (100); if n > 0 then bad(n - 1); else raise zero_divide; end if; end;
/
create function fbad return int is begin raise zero_divide; return 1; end;
/
truncate t;
set ivorysql.statement_rollback = on;
begin; insert into t values (1);
do $$ begin raise no_data_found; end; $$ \bind \g
do $$ begin commit; end; $$ \bind \g
call bad(0) \bind \g
call bad(2) \bind \g
call bad(2) \bind \g
call c(10) \bind \g
select fbad() from dual \bind \g
declare k cursor for select 1 / (2 - g) from generate_series(1, 3) g \bind \g
fetch 1 k \bind \g
fetch 1 k \bind \g
call c(20);
call bad(0) \bind \g
call r(30) \bind \g
commit;
select rows() from dual; truncate t;
\startpipeline
begin \bind \sendpipeline
insert into t values (1) \bind \sendpipeline
call bad(1) \bind \sendpipeline
insert into t values (2) \bind \sendpipeline
\syncpipeline
call c(10) \bind \sendpipeline
commit \bind \sendpipeline
\endpipeline
select rows() from dual; truncate t;
reset ivorysql.statement_rollback;
-- the same with a savepoint of the client
begin; savepoint a; call bad(1) \bind \g
rollback to a; call c(10) \bind \g
commit;
select rows() from dual; truncate t;
set client_min_messages = warning;
drop schema ct cascade;
reset client_min_messages; reset search_path;
