--
-- Functions of packages with polymorphic parameters, which are compiled for the
-- types of each call, and the variables of the package
--
CREATE SCHEMA plisql_package_poly;
SET search_path = plisql_package_poly, public;

-- both in the body, variable first
create package q1 is function f(x anyelement) return anyelement; end;
/
create package body q1 is v int := 5; function g(x anyelement) return anyelement is begin v := v + 1; return x; end; function f(x anyelement) return anyelement is begin v := v + 1; return g(x); end; end;
/
select q1.f(3), q1.f('a'::varchar2), q1.f(1.5) from dual;
-- init block and another function called first
create package q2 is v int := 5; function f(x anyelement) return anyelement; function g return int; end;
/
create package body q2 is w int := 1; function g return int is begin w := w + 1; return w; end; function f(x anyelement) return anyelement is y int := 2; begin w := w + y; return x; end; begin v := 10; end;
/
select q2.g(), q2.f(3), q2.f('a'::varchar2), q2.g() from dual;
-- only in the body, called by a normal function
create package q3 is function h return varchar2; end;
/
create package body q3 is w int := 1; function f(x anyelement) return anyelement is begin w := w + 1; return x; end; function h return varchar2 is begin return f('abc'::varchar2) || f(2) || w; end; end;
/
select q3.h() from dual;
-- with default
create package q4 is v int := 5; function f(x anyelement, y int default v) return int; end;
/
create package body q4 is function f(x anyelement, y int default v) return int is begin return y; end; end;
/
select q4.f(3) from dual;
select q4.f('a'::varchar2, 7) from dual;
-- default of polymorphic
create package q5 is v int := 5; function f(y int, x anyelement default 3) return anyelement; end;
/
create package body q5 is function f(y int, x anyelement default 3) return anyelement is begin v := v + 1; return x; end; end;
/
select q5.f(3) from dual;
-- variable after the function in the spec
create package q6 is function f(x anyelement) return anyelement; v int := 5; end;
/
create package body q6 is function f(x anyelement) return anyelement is begin v := v + 1; return x; end; end;
/
select q6.f(3) from dual;
begin raise notice '%', q6.v; end;
/
-- spec changed after use
create or replace package q6 is function f(x anyelement) return anyelement; v int := 50; u int := 1; end;
/
select q6.f(3) from dual;
-- invoked from a block twice, with a cursor and a record in the package
create package q8 is cursor c is select 1 a from dual; r c%rowtype; function f(x anyelement) return anyelement; end;
/
create package body q8 is function f(x anyelement) return anyelement is begin open c; fetch c into r; close c; return x; end; end;
/
begin raise notice '% % %', q8.f(1), q8.f('b'::varchar2), q8.r.a; end;
/
-- The local variables of f are not those of the package, when that is reset.
create package q is v int := 5; function f(x anyelement) return anyelement; end;
/
create package body q is function f(x anyelement) return anyelement is a varchar2(9) := 'aa'; b varchar2(20) := 'bb'; c varchar2(9) := 'c'; d int; e int; begin v := v + 1; return x; end; end;
/
select q.f(3), q.f('a'::varchar2) from dual;
begin dbms_session.reset_package; end;
/
begin raise notice '%', q.v; end;
/
select q.f(1) from dual;
begin raise notice '%', q.v; end;
/
-- An error for one type does not matter for the others.
create type cmp as (a int, b int);
create package q10 is function f(x anyelement) return varchar2; end;
/
create package body q10 is
  function f(x anyelement) return varchar2 is y x%type; z int;
  begin select x, 8 into y, z from dual; return y || ' ' || z; end;
end;
/
select q10.f(row(1,2)::cmp) from dual;
select q10.f(3) from dual;
select q10.f(row(1,2)::cmp) from dual;
select q10.f('a'::varchar2), q10.f(4) from dual;
-- the same for a nested function
declare
  r cmp;
  function f(x anyelement) return varchar2 is y x%type; z int;
  begin select x, 8 into y, z from dual; return y || ' ' || z; end;
begin
  for i in 1 .. 2 loop
    begin raise notice '%', f(r); exception when others then raise notice '%', sqlerrm; end;
    raise notice '%', f(i);
  end loop;
end;
/

SET client_min_messages = warning;
DROP SCHEMA plisql_package_poly CASCADE;
