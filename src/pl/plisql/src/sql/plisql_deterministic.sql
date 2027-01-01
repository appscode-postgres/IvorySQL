--
-- DETERMINISTIC functions: what they do isn't restricted, except in SQL
--
CREATE SCHEMA plisql_deterministic;
SET search_path = plisql_deterministic;

create table t(a int, m varchar2(4000));
insert into t select i, 'm'||i from generate_series(1,5) i;
create table dlog(x varchar2(100));
create procedure logit(x varchar2) is begin insert into dlog values(x); end;
/
create function d_sel(n int) return varchar2 deterministic is
  v varchar2(4000);
begin
  select m into v from t where a = n;
  return v;
end;
/
create function d_cur(n int) return int deterministic is
  cursor c is select a from t where a <= n;
  x int;
  s int := 0;
begin
  open c;
  loop
    fetch c into x;
    exit when c%notfound;
    s := s + x;
  end loop;
  close c;
  return s;
end;
/
create function d_dyn(n int) return int deterministic is
  x int;
begin
  execute immediate 'select count(*) from t where a <= :1' into x using n;
  return x;
end;
/
create function d_out(n varchar2) return varchar2 deterministic is
begin
  dbms_output.put_line('o'||n);
  raise notice 'run %', substr(n,1,5);
  return upper(n);
end;
/
create function d_ins(n int) return int deterministic is
begin
  insert into dlog values('i'||n);
  if n = 3 then
    raise_application_error(-20001,'three');
  end if;
  return n;
end;
/
create function d_log(n int) return int deterministic is
begin
  logit('p'||n);
  return n;
end;
/
create function d_lob(n int) return int deterministic is
  c clob;
begin
  dbms_lob.createtemporary(c, true);
  dbms_lob.writeappend(c, 3, 'abc');
  return dbms_lob.getlength(c)+n;
end;
/
create function d_null(n int) return int deterministic is
begin
  raise notice 'null run %', n;
  return null;
end;
/
create function d_com(n int) return int deterministic is
  pragma autonomous_transaction;
begin
  insert into dlog values('com'||n);
  commit;
  return n;
end;
/
create package pk is
  v int := 0;
  procedure bump;
  function f(n int) return int deterministic;
end;
/
create package body pk is
 procedure bump is begin v := v + 1; end;
 function f(n int) return int deterministic is begin bump; return v; end;
end;
/
--
-- All kinds of statements
--
select d_sel(1), d_cur(3), d_dyn(4), d_lob(1);
begin raise notice '% % % %', d_sel(2), d_cur(4), d_dyn(5), d_lob(2); end;
/
begin
  for i in 1..2 loop
    raise notice 'package %', pk.f(1);
    raise notice '%', d_out('same');
  end loop;
end;
/
select d_com(8);
begin
  raise notice '%', d_ins(3);
exception when others then
  raise notice '%', sqlerrm;
end;
/
select d_ins(3);
--
-- The result is not kept in plans
--
declare
  v varchar2(100);
begin
  for i in 1..8 loop
    update t set m = 'v'||i where a = 1;
    select d_sel(1) into v from dual;
    if v <> 'v'||i then
      raise notice 'STALE % %', i, v;
    end if;
    if d_sel(1) <> 'v'||i then
      raise notice 'STALE2 % %', i, v;
    end if;
  end loop;
  raise notice 'end %', v;
end;
/
prepare q as select d_sel(1); execute q;
update t set m = 'new' where a = 1; execute q;
deallocate q;
--
-- Within an SQL statement, a call with the same arguments isn't repeated
--
select d_out('abc') from t;
select d_out(m) from (select 'x' m from t where a < 3 union all select 'y' from t where a < 3) s;
select d_out(rpad('z',9000,'z')) is not null from generate_series(1,2);
select d_null(1), d_null(null) from generate_series(1,3);
select count(*) from t where m = d_out('a') or m = d_out('b');
explain (costs off) select * from t where m = d_out('abc');
--
-- Changes are allowed if PL/iSQL calls the function, but not in SQL
--
declare
  x int;
begin
  x := d_ins(1);
  begin
    x := d_ins(3);
  exception when others then
    raise notice '%', sqlerrm;
  end;
  x := d_ins(4) + d_log(5);
end;
/
select * from dlog;
select d_ins(8);
select d_log(9);
insert into t select d_ins(8), 'x';
--
-- Indexes, constraints and partitions; PL/pgSQL can call it, too
--
create table big as select i a, 'k'||i m from generate_series(1,20000) i;
create function d_f(n int) return int deterministic is begin return n*2; end;
/
create function d_const return int deterministic is
begin
  raise notice 'const';
  return 500;
end;
/
create index bigf on big(d_f(a));
create index biga on big(a);
analyze big;
explain (costs off) select * from big where d_f(a) = 10;
select * from big where d_f(a) = 10;
explain (costs off) select * from big where a = d_const;
select * from big where a = d_const;
select count(*) from big where a > d_const;
create table part(a int) partition by range(a);
create table part1 partition of part for values from (d_f(1)) to (d_f(10));
create table gen(a int, b int generated always as (d_f(a)) stored, check (d_f(a) < 100));
insert into gen values(4);
insert into gen values(60);
select * from gen;
create function plv(n int) returns int language plpgsql as 'declare s int := 0; begin for i in 1..3 loop s := s + d_const(); end loop; return s; end';
/
select plv(1);

SET client_min_messages = warning;
DROP SCHEMA plisql_deterministic CASCADE;
RESET client_min_messages;
RESET search_path;
