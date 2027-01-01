--
-- SQLCODE and SQLERRM in any place, and the functions of DBMS_UTILITY about errors
--
CREATE SCHEMA plisql_sqlcode;
SET search_path = plisql_sqlcode;

create table err_log(c int, m varchar2(400));
create table err_keys(a int primary key);
insert into err_keys values(1);
create procedure w(t varchar2) is
begin
  raise notice '%: % [%]', t, sqlcode, sqlerrm;
end;
/
create procedure wa is
  pragma autonomous_transaction;
  c int := sqlcode;
  m varchar2(400) := sqlerrm;
begin
  insert into err_log values(c,m);
  commit;
  w('in autonomous after commit');
end;
/
create function f return varchar2 is
begin
  return sqlcode||'/'||replace(dbms_utility.format_error_stack,chr(10),'~')||'/'||replace(dbms_utility.format_error_backtrace,chr(10),'~');
end;
/
create procedure p(t varchar2) is begin raise notice '%: %', t, f; end;
/
create procedure inner_h is
begin
  w('inner start');
  begin
    raise no_data_found;
  exception when others then
    w('inner handler');
    p('inner');
  end;
  w('inner after its handler');
  p('end');
end;
/
create procedure thrower is
begin
  insert into err_keys values(1);
end;
/
create procedure mid is
begin
  null;
  thrower;
end;
/
create package pk as procedure p1; v int := sqlcode; end;
/
create package body pk is
  procedure p1 is
  begin
    w('package');
    raise notice 'pkg init %', v;
    p('package');
  end;
end;
/
create trigger tr before insert on err_log for each row begin w('trigger'); end;
/
--
-- Outside of handlers they say that there is no error
--
begin w('outside'); raise notice '% %', sqlcode, sqlerrm; p('outside'); end;
/
--
-- Called routines see the error, also autonomous ones, and get it back after their own
--
begin
  mid;
exception when others then
  w('called'); wa; p('x'); pk.p1; inner_h; w('after inner');
  raise notice '% %', sqlcode, sqlerrm;
end;
/
select * from err_log;
--
-- After the handler
--
begin
  begin
    raise too_many_rows;
  exception when others then
    w('in');
  end;
  w('after');
  raise notice '% %', sqlcode, sqlerrm;
  p('after');
end;
/
--
-- Nested handlers
--
begin
  raise no_data_found;
exception when others then
  begin
    raise too_many_rows;
  exception when others then
    w('nested');
  end;
  w('outer again');
  raise notice '%', sqlcode;
  p('outer');
end;
/
--
-- SQL doesn't pass them on, but the error stack is there
--
declare x varchar2(400); cursor c is select f v from dual; rc sys_refcursor;
begin raise no_data_found; exception when others then
 p('called');
 insert into err_log values(7, dbms_utility.format_error_stack);
 select f into x from dual; raise notice 'select: %', x;
 open c; fetch c into x; close c; raise notice 'cursor: %', x;
 for r in (select f v from dual) loop raise notice 'loop: %',r.v; p('in loop'); end loop;
 open rc for 'select f from dual'; fetch rc into x; close rc; raise notice 'ref cursor: %', x;
 execute immediate 'begin p(''dyn block''); end;';
 execute immediate 'call p(''dyn call'')';
 execute immediate 'select f from dual' into x; raise notice 'dyn select: %', x;
 execute immediate 'begin raise too_many_rows; exception when others then p(''dyn own''); end;';
 begin select f into x from nosuch; exception when others then null; end;
 begin open rc for 'select 1/0'; fetch rc into x; exception when others then w('fetch err'); end;
 p('end');
 forall i in 1..2 insert into err_log values(i,'x');
 w('end2');
end;
/
--
-- SQLERRM with a number
--
declare
  n number := -6502;
begin
  for i in (select unnest(array[0,100,-1403,1403,-1,1,-6502,-20001,-99999,-1476,-7777]) n) loop
    raise notice '% [%]', i.n, sqlerrm(i.n);
  end loop;
raise notice '% % % %', sqlerrm(null), sqlerrm('-1403'), sqlerrm(-1403.4), sqlerrm(n); raise no_data_found; exception when others then raise notice '% | % | %', sqlerrm(sqlcode), sqlerrm(-1), sqlerrm; end;
/
--
-- They can't be used in SQL
--
declare x int; begin select sqlcode into x from dual; end;
/
declare x int; begin x := (select sqlcode from dual); end;
/
begin insert into err_log values(1, sqlerrm); end;
/
select sqlerrm(1);
--
-- Variables, arguments and columns can have these names
--
declare sqlcode int := 5; begin raise notice '%', sqlcode; end;
/
declare
  type t is table of int;
  sqlerrm t := t(4,5);
begin
  raise notice '%', sqlerrm(2);
end;
/
begin
  raise notice '% %', standard.sqlcode, standard.sqlerrm;
  raise no_data_found;
exception when others then
  raise notice '% %', standard.sqlcode, standard.sqlerrm;
end;
/
begin sqlcode := 5; end;
/
create procedure named(sqlcode int, y int) is
begin
  raise notice 'named % %', sqlcode, y;
end;
/
begin named(sqlcode => 3, y => sqlcode); named(y => sqlcode+1, sqlcode => sqlcode); end;
/
create table t2(sqlcode int); insert into t2 values(9);
declare
  x int;
begin
  if exists (select 1 from t2 where sqlcode = 9) then
    raise notice 'column';
  end if;
  x := (select max(sqlcode) from t2);
  raise notice '%', x;
end;
/
--
-- In all kinds of statements and routines
--
declare
  x int := sqlcode;
  y varchar2(100) := 'a'||sqlerrm||'b';
begin
  if sqlcode = 0 then
    raise notice 'zero %', y;
  end if;
  case sqlcode when 0 then raise notice 'case';
  else null;
  end case;
  for i in 0..sqlcode loop
    raise notice 'i %', i;
  end loop;
  execute immediate 'select :1' into x using sqlcode;
  raise notice '%', x;
  while sqlcode > 0 loop
    null;
  end loop;
  raise_application_error(-20001, 'code '||sqlcode);
end;
/
declare
  procedure nested is
  begin
    raise notice 'nested % %', sqlcode, sqlerrm;
  end;
begin
  nested;
  raise no_data_found;
exception when others then
  nested;
  raise notice '%', sqlcode;
end;
/
declare
  e exception;
  pragma exception_init(e,-20005);
begin
  raise e;
exception when others then
  p('init');
end;
/
declare e exception; begin raise e; exception when others then p('user'); end;
/
create package pkd as procedure a; procedure b; end;
/
create package body pkd is
  procedure a is
  begin
    b;
    raise no_data_found;
  exception when others then
    b;
  end;
  procedure b is
  begin
    raise notice 'b % %', sqlcode, sqlerrm;
  end;
begin
  raise notice 'init %', sqlcode;
end;
/
call pkd.a();
begin raise too_many_rows; exception when others then pkd.a; w('x'); end;
/
begin w('last'); end;
/

SET client_min_messages = warning;
DROP SCHEMA plisql_sqlcode CASCADE;
RESET client_min_messages;
RESET search_path;
