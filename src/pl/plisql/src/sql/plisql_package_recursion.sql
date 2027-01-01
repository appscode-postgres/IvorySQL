--
-- Recursive routines: each activation has its own parameters and variables,
-- and shares those of the package and of the enclosing routines
--
\set VERBOSITY terse
set client_min_messages = notice;

create table rec_tab(id int, name varchar2(20));
insert into rec_tab select i, 'name' || i from generate_series(1, 5) i;

--
-- direct recursion, several calls in one query, default parameters
--
create or replace package rec_pkg is
  calls int := 0;
  function fact(n int) return int;
  function fib(n int) return int;
  function build(n int, sep varchar2 default '-', pre varchar2 default 'p') return varchar2;
  function locals(n int) return varchar2;
  procedure outp(n int, a in out int, b out varchar2);
  procedure nocopy_p(n int, a in out nocopy varchar2);
end;
/
create or replace package body rec_pkg is
  function fact(n int) return int is
  begin
    calls := calls + 1;
    if n <= 1 then return 1; end if;
    return fact(n - 1) * n;
  end;
  function fib(n int) return int is
    a int;
    b int;
  begin
    if n < 2 then return n; end if;
    a := fib(n - 1);
    b := fib(n - 2);
    return a + b;
  end;
  function build(n int, sep varchar2 default '-', pre varchar2 default 'p') return varchar2 is
    s varchar2(200) := pre || n;
  begin
    if n > 1 then s := build(n - 1, sep) || sep || s; end if;
    return s || '(' || pre || ')';
  end;
  -- a variable without initializer is NULL in each activation
  function locals(n int) return varchar2 is
    v int;
    w varchar2(20) := 'w' || n;
    r varchar2(200);
  begin
    r := n || ':' || coalesce(v::text, 'null');
    v := n * 10;
    if n > 0 then r := r || ' ' || locals(n - 1); end if;
    return r || ' ' || v || w;
  end;
  procedure outp(n int, a in out int, b out varchar2) is
    x int := n;
    y varchar2(100);
  begin
    if b is not null then raise notice 'OUT parameter is not null on entry'; end if;
    a := a + n;
    if n > 0 then outp(n - 1, x, y); end if;
    b := n || '[' || a || ',' || x || ',' || coalesce(y, 'null') || ']';
  end;
  procedure nocopy_p(n int, a in out nocopy varchar2) is
    l varchar2(20) := 'l' || n;
  begin
    a := a || n;
    if n > 0 then nocopy_p(n - 1, a); end if;
    a := a || l;
  end;
end;
/
select rec_pkg.fact(5), rec_pkg.fact(3), rec_pkg.fact(1) from dual;
select id, rec_pkg.fact(id), rec_pkg.fib(id * 2) from rec_tab where rec_pkg.fact(id) < 100 order by rec_pkg.fact(id) desc;
select rec_pkg.build(3), rec_pkg.build(2, '+'), rec_pkg.build(2, pre => 'q') from dual;
select rec_pkg.locals(3) from dual;
declare
  a int := 100;
  b varchar2(200) := 'x';
  c varchar2(200) := '>';
begin
  rec_pkg.outp(3, a, b);
  raise notice '% %', a, b;
  rec_pkg.nocopy_p(3, c);
  raise notice '%', c;
  -- the state of the package is shared
  raise notice 'calls %', rec_pkg.calls;
end;
/

--
-- mutual recursion: two packages, a standalone function in between
--
create or replace package rec_a is
  trail varchar2(200) := 'a';
  function is_even(n int) return varchar2;
  function via_sa(n int) return int;
end;
/
create or replace package rec_b is
  trail varchar2(200) := 'b';
  function is_odd(n int) return varchar2;
end;
/
create or replace function rec_sa(n int) return int is
  l int := n * 100;
  r int;
begin
  r := rec_a.via_sa(n - 1);
  return l + r;
end;
/
create or replace package body rec_a is
  function is_even(n int) return varchar2 is
    l varchar2(20) := 'e' || n;
    r varchar2(200);
  begin
    trail := trail || n;
    if n = 0 then return 'true'; end if;
    r := rec_b.is_odd(n - 1);
    return r || ' ' || l || n;
  end;
  function via_sa(n int) return int is
    l int := n;
    r int;
  begin
    if n <= 0 then return 0; end if;
    r := rec_sa(n);
    return r + l;
  end;
end;
/
create or replace package body rec_b is
  function is_odd(n int) return varchar2 is
    l varchar2(20) := 'o' || n;
    r varchar2(200);
  begin
    trail := trail || n;
    if n = 0 then return 'false'; end if;
    r := rec_a.is_even(n - 1);
    return r || ' ' || l || n;
  end;
end;
/
select rec_a.is_even(5) from dual;
select rec_a.is_even(2) from dual;
select rec_a.via_sa(4) from dual;
begin
  raise notice '% %', rec_a.trail, rec_b.trail;
end;
/

--
-- subprograms nested in a routine
--
create or replace package rec_nest is
  total int := 0;
  procedure outer_p(n int, tag varchar2);
end;
/
create or replace package body rec_nest is
  procedure outer_p(n int, tag varchar2) is
    v int := n * 10;
    c constant int := 7;
    procedure inner_p(m int) is
      l int := m;
      procedure innermost(k int) is
      begin
        v := v + 1;
        l := l + 100;
        total := total + 1;
        if k > 0 then innermost(k - 1); end if;
      end;
    begin
      innermost(m);
      if m > 0 then inner_p(m - 1); end if;
      raise notice '%', rpad('  ', 4 - m) || 'outer ' || n || tag || c || ' inner ' || m || ' l=' || l || ' v=' || v;
      -- a new activation of the outer routine from inside
      if n > 0 and m = 0 then outer_p(n - 1, tag || 'x'); end if;
      raise notice '%', rpad('  ', 4 - m) || 'after ' || n || tag || c || ' inner ' || m || ' l=' || l || ' v=' || v;
    end;
  begin
    inner_p(1);
    raise notice 'end % v=%', n, v;
  end;
end;
/
call rec_nest.outer_p(1, 't');
begin raise notice 'total %', rec_nest.total; end;
/
-- the same without a package
declare
  o int := 5;
  s varchar2(100) := 's';
  c constant varchar2(10) := 'const';
  r rec_tab%rowtype;
  procedure p(n int) is
    l int := o;
  begin
    o := o + 1;
    s := s || n;
    r.id := n;
    r.name := r.name || n;
    if n > 0 then p(n - 1); end if;
    raise notice 'n=% l=% o=% s=% r=% %', n, l, o, s, r, c;
  end;
begin
  p(3);
  raise notice 'o=% s=% r=%', o, s, r;
end;
/
-- siblings that call each other, declared before and after variables
declare
  a varchar2(100) := 'a';
  procedure q(n int);
  procedure p(n int) is
    l varchar2(10) := 'p' || n;
  begin
    a := a || l;
    if n > 0 then q(n - 1); end if;
    a := a || '.' || l;
  end;
  b varchar2(100) := 'b';
  procedure q(n int) is
    l varchar2(10) := 'q' || n;
  begin
    b := b || l;
    if n > 0 then p(n - 1); end if;
    b := b || '.' || l;
  end;
begin
  p(4);
  raise notice '% %', a, b;
end;
/
-- parameters of the enclosing routine, in a function called in a loop
create or replace function rec_tree(depth int, label varchar2) return varchar2 is
  res varchar2(500);
  function node(d int) return varchar2 is
    mine varchar2(500) := label || d;
  begin
    if d < depth then
      for i in 1 .. 2 loop
        mine := mine || '(' || node(d + 1) || i || ')';
      end loop;
    end if;
    return mine;
  end;
begin
  res := node(1);
  return res;
end;
/
select rec_tree(3, 'n'), rec_tree(2, 'm') from dual;
-- values passed to a subprogram that changes their source
declare
  v varchar2(50) := 'orig';
  arr int[] := array[1, 2, 3];
  i name := 'orig';
  r rec_tab%rowtype;
  procedure p(n int, a varchar2, b int[], c name, d rec_tab%rowtype) is
  begin
    v := 'changed' || n;
    arr := array[n, n];
    i := 'changed' || n;
    r.name := 'changed' || n;
    if n > 0 then p(n - 1, v, arr, i, r); end if;
    raise notice '% % % % %', n, a, b, c, d;
  end;
  function f return varchar2 is
  begin
    v := v || '!';
    arr := array_append(arr, 7);
    r.name := r.name || '!';
    return 'f';
  end;
begin
  r.name := 'orig';
  arr := array_append(arr, 4);
  p(2, v, arr, i, r);
  raise notice '%', v || f() || v || f() || v;
  raise notice '%', r.name || f() || r.name;
  arr := array_append(arr, length(f()));
  raise notice '%', arr;
end;
/
-- a subprogram returns a variable of its parent
declare
  arr int[] := array[1];
  r rec_tab%rowtype;
  x int[];
  y rec_tab%rowtype;
  function fa(n int) return int[] is
  begin
    arr := array_append(arr, n);
    if n > 0 then x := fa(n - 1); end if;
    return arr;
  end;
  function fr(n int) return rec_tab%rowtype is
  begin
    r.id := n;
    if n > 0 then y := fr(n - 1); end if;
    return r;
  end;
begin
  x := fa(2);
  x := array_append(x, 99);
  y := fr(2);
  y.id := 55;
  raise notice '% % % %', arr, x, r, y;
end;
/

--
-- SQL statements and triggers in the routine
--
create table rec_log(n int, v varchar2(100));
create or replace package rec_sql is
  function f(n int) return int;
  procedure ins(p_n int, p_v varchar2);
  procedure walk(p_id int, lvl int);
end;
/
create table rec_emp(id int, mgr int, name varchar2(20));
insert into rec_emp values (1, null, 'king');
insert into rec_emp values (2, 1, 'blake');
insert into rec_emp values (3, 1, 'clark');
insert into rec_emp values (4, 2, 'allen');
insert into rec_emp values (5, 2, 'ward');
insert into rec_emp values (6, 3, 'miller');
create or replace package body rec_sql is
  function f(n int) return int is
    l int := n;
    r int;
  begin
    if n = 0 then return 0; end if;
    select rec_sql.f(n - 1) + count(*) into r from rec_tab where id <= n;
    return r * 10 + l;
  end;
  -- the trigger of rec_log calls this again
  procedure ins(p_n int, p_v varchar2) is
    l varchar2(20) := p_v || p_n;
    cnt int;
  begin
    insert into rec_log values (p_n, l);
    cnt := sql%rowcount;
    raise notice 'inserted % % % rows %', p_n, p_v, l, cnt;
    update rec_log set v = v || '+' || l where n >= p_n;
    raise notice 'updated % % % rows %', p_n, p_v, l, sql%rowcount;
  end;
  procedure walk(p_id int, lvl int) is
    nm varchar2(20);
    cnt int := 0;
  begin
    select name into nm from rec_emp where id = p_id;
    raise notice '%', rpad(' ', lvl * 2) || nm;
    for r in (select id from rec_emp where mgr = p_id order by id) loop
      cnt := cnt + 1;
      walk(r.id, lvl + 1);
      raise notice '%', rpad(' ', lvl * 2) || nm || ' did ' || r.id;
    end loop;
    if cnt > 0 then raise notice '%', rpad(' ', lvl * 2) || nm || ' has ' || cnt; end if;
  end;
end;
/
create or replace trigger rec_log_trg after insert on rec_log for each row
begin
  if :new.n > 0 then
    rec_sql.ins(:new.n - 1, 't');
  end if;
end;
/
select rec_sql.f(3) from dual;
call rec_sql.ins(2, 'v');
select * from rec_log order by n;
call rec_sql.walk(1, 0);

--
-- records, collections, cursors
--
create or replace package rec_types is
  type num_list is table of int;
  type rec_t is record (id int, name varchar2(50));
  type assoc_t is table of varchar2(50) index by varchar2(10);
  shared num_list := num_list();
  cursor pc(lo int) is select id, name from rec_tab where id >= lo order by id;
  procedure recs(n int);
  function qsort(l num_list) return num_list;
  procedure colls(n int);
  procedure curs(n int);
  procedure curparam(lo int);
end;
/
create or replace package body rec_types is
  procedure recs(n int) is
    r rec_t;
    t rec_tab%rowtype;
    u rec_tab.name%type := 'u' || n;
  begin
    if r.id is not null or t.id is not null then raise notice 'record is not null on entry'; end if;
    r.id := n;
    r.name := 'r' || n;
    select * into t from rec_tab where id = n;
    if n > 1 then recs(n - 1); end if;
    raise notice '% % % % %', n, r.id, r.name, t, u;
  end;
  function qsort(l num_list) return num_list is
    lo num_list := num_list();
    hi num_list := num_list();
    res num_list;
    p int;
  begin
    if l.count <= 1 then return l; end if;
    p := l(1);
    for i in 2 .. l.count loop
      if l(i) < p then lo.extend; lo(lo.count) := l(i);
      else hi.extend; hi(hi.count) := l(i); end if;
    end loop;
    res := qsort(lo);
    res.extend;
    res(res.count) := p;
    hi := qsort(hi);
    for i in 1 .. hi.count loop
      res.extend;
      res(res.count) := hi(i);
    end loop;
    return res;
  end;
  procedure colls(n int) is
    a assoc_t;
    l num_list;
  begin
    if a.count > 0 or l is not null then raise notice 'collection is not empty on entry'; end if;
    a('k' || n) := 'v' || n;
    a('all') := n;
    select id bulk collect into l from rec_tab where id <= n order by id;
    shared.extend;
    shared(shared.count) := n;
    if n > 1 then colls(n - 1); end if;
    raise notice '% count % % % list % last %', n, a.count, a('k' || n), a('all'), l.count, l(l.count);
  end;
  -- a cursor of each level is open while the next level runs
  procedure curs(n int) is
    cursor c is select id, name from rec_tab where id >= n order by id;
    r rec_tab%rowtype;
  begin
    if c%isopen then raise notice 'cursor is open on entry'; end if;
    open c;
    fetch c into r;
    if n < 3 then curs(n + 1); end if;
    raise notice '% % %', n, r, c%rowcount;
    fetch c into r;
    raise notice '% % % %', n, r, c%rowcount, c%found;
    close c;
  end;
  procedure curparam(lo int) is
    cursor c(a int, b int) is select id from rec_tab where id between a and b order by id;
  begin
    for r in c(lo, 4) loop
      if lo < 4 then curparam(lo + 2); end if;
      raise notice 'lo % id %', lo, r.id;
    end loop;
    for r in pc(lo + 3) loop
      raise notice 'lo % package cursor %', lo, r.id;
    end loop;
  end;
end;
/
call rec_types.recs(3);
declare
  l rec_types.num_list := rec_types.num_list(5, 3, 9, 1, 7, 3, 8, 2);
begin
  l := rec_types.qsort(l);
  raise notice '%', l;
  rec_types.colls(3);
  raise notice 'shared %', rec_types.shared;
end;
/
call rec_types.curs(1);
call rec_types.curparam(1);
-- a cursor of the enclosing routine, opened by the subprogram
create or replace procedure rec_outer_cur(p_max int) is
  l rec_types.num_list := rec_types.num_list(4, 5);
  cursor c(a int) is select id from rec_tab where id between a and p_max or id = l(2) order by id;
  procedure p(n int) is
    x int;
    y int := 0;
  begin
    open c(n);
    fetch c into x;
    close c;
    if n < 3 then p(n + 1); end if;
    for r in c(n) loop y := y + r.id; end loop;
    raise notice 'n % first % sum %', n, x, y;
  end;
begin
  p(1);
  for r in c(p_max) loop raise notice 'outer %', r.id; end loop;
end;
/
call rec_outer_cur(3);

--
-- exceptions: handlers at several levels, errors that unwind several levels
--
create or replace package rec_exc is
  depth int := 0;
  my_exc exception;
  function f(n int) return varchar2;
  function handler(n int) return varchar2;
  procedure unwind(n int, stop int);
end;
/
create or replace package body rec_exc is
  function f(n int) return varchar2 is
    s varchar2(100) := 's' || n;
    arr int[] := array[n];
  begin
    begin
      arr := array_append(arr, n);
      if n = 0 then raise my_exc; end if;
      s := s || f(n - 1);
      arr := array_append(arr, 1 / (n - 2));
      raise no_data_found;
    exception
      when no_data_found then s := s || ' ndf' || n;
      when zero_divide then s := s || ' zero' || n;
    end;
    return s || arr::text;
  exception when my_exc then
    return s || ' my' || n;
  end;
  -- recursion inside of a handler
  function handler(n int) return varchar2 is
    s varchar2(400) := 'h' || n;
  begin
    raise exception 'error %', n;
  exception when others then
    if n > 0 then s := s || '<' || handler(n - 1) || '>'; end if;
    return s || ' ' || sqlerrm;
  end;
  procedure unwind(n int, stop int) is
    l int := n;
    cursor c is select id from rec_tab order by id;
    x int;
  begin
    depth := depth + 1;
    open c;
    fetch c into x;
    if n = 0 then raise exception 'bottom'; end if;
    unwind(n - 1, stop);
    raise notice 'not reached';
  exception when raise_exception then
    if n = stop then raise notice 'caught at % %', n, l; else raise; end if;
  end;
end;
/
select rec_exc.f(4) from dual;
select rec_exc.handler(3) from dual;
call rec_exc.unwind(4, 3);
call rec_exc.unwind(4, 99);
call rec_exc.unwind(2, 1);
select rec_exc.f(2) from dual;
begin raise notice 'depth %', rec_exc.depth; end;
/
-- what a subprogram did to a variable of its parent stays after an error
declare
  o int := 0;
  arr int[] := array[0];
  procedure p(n int) is
  begin
    o := o + 1;
    arr := array_append(arr, n);
    if n = 0 then raise no_data_found; end if;
    p(n - 1);
  end;
begin
  begin
    p(3);
  exception when no_data_found then
    raise notice 'o=% arr=%', o, arr;
  end;
  p(1);
exception when no_data_found then
  raise notice 'o=% arr=%', o, arr;
end;
/

--
-- FOUND belongs to the activation
--
create or replace package rec_found is
  procedure p(n int);
end;
/
create or replace package body rec_found is
  procedure p(n int) is
  begin
    raise notice 'entry % %', n, found;
    update rec_tab set name = name where id between n and 6;
    if n < 7 then p(n + 2); end if;
    raise notice 'exit % % %', n, found, sql%rowcount;
  end;
end;
/
call rec_found.p(3);

--
-- initialization of a package
--
create or replace package rec_init is
  v int := 1;
  w varchar2(100);
  function f(n int) return int;
end;
/
create or replace function rec_init_sa(n int) return int is
begin
  return rec_init.f(n) + rec_init.v;
end;
/
create or replace package body rec_init is
  function f(n int) return int is
    l int := n;
  begin
    if n <= 1 then return 1; end if;
    return f(n - 1) * l;
  end;
begin
  v := f(4);
  -- refers to the package while it is being initialized
  w := 'init ' || rec_init_sa(3) || ' ' || v;
end;
/
begin raise notice '% %', rec_init.w, rec_init.v; end;
/

--
-- the package or a used table changes while its routines are active
--
create table rec_alt(a int);
insert into rec_alt values (1);
create or replace package rec_ddl is
  procedure p(n int);
  procedure q(n int);
end;
/
create or replace package body rec_ddl is
  procedure p(n int) is
    r rec_alt%rowtype;
    l int := n;
  begin
    select * into r from rec_alt;
    if n = 2 then execute immediate 'alter table rec_alt add b int default 5'; end if;
    if n > 1 then p(n - 1); end if;
    raise notice '% % %', n, l, r;
  end;
  procedure q(n int) is
    l int := n;
  begin
    if n = 1 then
      execute immediate 'create or replace package body rec_ddl is
        procedure p(n int) is begin raise notice ''new p''; end;
        procedure q(n int) is begin raise notice ''new q''; end; end;';
    else
      q(n - 1);
    end if;
    raise notice 'old q % %', n, l;
  end;
end;
/
call rec_ddl.p(3);
call rec_ddl.p(1);
call rec_ddl.q(3);
call rec_ddl.q(3);
call rec_ddl.q(3);

-- a routine drops its package
create or replace package rec_drop is
  procedure p(n int);
end;
/
create or replace package body rec_drop is
  procedure p(n int) is
    l int := n;
  begin
    if n = 0 then
      execute immediate 'drop package rec_drop';
    else
      p(n - 1);
    end if;
    raise notice '% %', n, l;
  end;
end;
/
call rec_drop.p(2);

--
-- COMMIT and ROLLBACK at each level
--
create table rec_com(a int, b varchar2(20));
create or replace package rec_tx is
  g varchar2(100) := 'g';
  procedure p(n int);
end;
/
create or replace package body rec_tx is
  procedure p(n int) is
    l varchar2(4000) := rpad('l', 3000, n);
    r rec_com%rowtype;
  begin
    insert into rec_com values (n, 'first');
    commit;
    select * into r from rec_com where a = n;
    if n > 0 then p(n - 1); end if;
    insert into rec_com values (n + 10, 'second');
    if n = 1 then rollback; else commit; end if;
    raise notice '% % % %', n, length(l), substr(l, 3000), r;
    g := g || n;
  end;
end;
/
call rec_tx.p(3);
select * from rec_com order by a;
begin raise notice '%', rec_tx.g; end;
/

--
-- polymorphic routines
--
create or replace package rec_poly is
  function f(a anyelement, n int) return varchar2;
end;
/
create or replace package body rec_poly is
  function f(a anyelement, n int) return varchar2 is
    l varchar2(100) := a::text || n;
    q varchar2(100);
    function g(k int) return varchar2 is
    begin
      l := l || '/' || k;
      if k > 0 then return g(k - 1); end if;
      return l;
    end;
  begin
    if n > 0 then
      q := f(a, n - 1);
      q := q || f(n + 0.5, 0);
    end if;
    q := q || g(1);
    return '<' || l || q || '>';
  end;
end;
/
select rec_poly.f('a'::text, 1), rec_poly.f(7, 1) from dual;
declare
  tot varchar2(200) := '';
  function f(a anyelement, n int) return varchar2;
  function h(a anyelement, n int) return varchar2 is
    l varchar2(50) := 'h' || a::text || n;
  begin
    tot := tot || 'h';
    if n > 0 then return f(a, n - 1) || l; end if;
    return l;
  end;
  function f(a anyelement, n int) return varchar2 is
    l varchar2(50) := 'f' || a::text || n;
  begin
    tot := tot || 'f';
    if n > 0 then return h(a, n - 1) || l; end if;
    return l;
  end;
begin
  raise notice '%', f('x'::text, 3);
  raise notice '%', f(1, 2);
  raise notice '%', tot;
end;
/

--
-- methods of an object type, subprograms of a trigger
--
create type rec_obj as object (
  v int,
  member function fact(n int) return int,
  member function down(n int) return int
);
/
create type body rec_obj as
  member function fact(n int) return int is
    l int := n;
  begin
    if n <= 1 then return self.v; end if;
    return self.fact(n - 1) * l;
  end;
  member function down(n int) return int is
    l int := n;
    o rec_obj := rec_obj(v + 1);
  begin
    if n = 0 then return v; end if;
    return o.down(n - 1) + l;
  end;
end;
/
declare
  o rec_obj := rec_obj(2);
begin
  raise notice '% %', o.fact(5), o.down(3);
end;
/
create or replace trigger rec_com_trg before insert on rec_com for each row
declare
  v varchar2(50) := 'v';
  procedure p(n int) is
  begin
    :new.b := :new.b || n;
    v := v || n;
    if n > 0 then p(n - 1); end if;
    if inserting then v := v || 'I'; end if;
  end;
begin
  p(2);
  raise notice '% %', :new.b, v;
end;
/
insert into rec_com values (20, 'x');
select * from rec_com where a = 20;

--
-- too deep recursion is an error, and the package can be used after that
--
create or replace package rec_deep is
  n_calls int := 0;
  function f(n int, big varchar2) return int;
end;
/
create or replace package body rec_deep is
  function f(n int, big varchar2) return int is
    l varchar2(32000) := big || n;
  begin
    n_calls := n_calls + 1;
    if n = 0 then return length(l); end if;
    return f(n - 1, big);
  end;
end;
/
select rec_deep.f(1000000, 'x') from dual;
declare
  r int;
begin
  r := rec_deep.f(1000000, 'x');
exception when statement_too_complex then
  raise notice 'caught, went deep: %', rec_deep.n_calls > 100;
end;
/
select rec_deep.f(50, 'x') from dual;

drop package rec_deep;
drop table rec_com;
drop type rec_obj;
drop package rec_poly;
drop package rec_tx;
drop package rec_ddl;
drop table rec_alt;
drop package rec_init;
drop function rec_init_sa;
drop package rec_found;
drop package rec_exc;
drop procedure rec_outer_cur;
drop package rec_types;
drop table rec_log;
drop package rec_sql;
drop table rec_emp;
drop function rec_tree;
drop package rec_nest;
drop function rec_sa;
drop package rec_a;
drop package rec_b;
drop package rec_pkg;
drop table rec_tab;
