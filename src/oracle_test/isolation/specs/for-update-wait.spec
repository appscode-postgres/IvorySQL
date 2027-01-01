# SELECT ... FOR UPDATE WAIT n, FOR UPDATE OF column, and LOCK TABLE ... WAIT n

setup
{
  CREATE TABLE fuw_dept (deptno number PRIMARY KEY, dname varchar2(10));
  CREATE TABLE fuw_emp (empno number PRIMARY KEY, sal number, deptno number);
  INSERT INTO fuw_dept VALUES (10, 'A');
  INSERT INTO fuw_emp VALUES (1, 100, 10);
  INSERT INTO fuw_emp VALUES (2, 200, 10);
}

teardown
{
  DROP TABLE fuw_emp;
  DROP TABLE fuw_dept;
}

session s1
setup		{ BEGIN; }
step s1emp	{ SELECT sal FROM fuw_emp WHERE empno = 1 FOR UPDATE; }
step s1upd	{ UPDATE fuw_emp SET sal = sal + 1 WHERE empno = 1; }
step s1dept	{ SELECT dname FROM fuw_emp e, fuw_dept d WHERE e.deptno = d.deptno AND empno = 1 FOR UPDATE OF dname; }
step s1tab	{ LOCK TABLE fuw_emp IN EXCLUSIVE MODE; }
step s1c	{ COMMIT; }

session s2
setup		{ BEGIN; }
step s2w0	{ SELECT sal FROM fuw_emp WHERE empno = 1 FOR UPDATE WAIT 0; }
step s2w1	{ SELECT sal FROM fuw_emp WHERE empno = 1 FOR UPDATE WAIT 1; }
step s2w60	{ SELECT sal FROM fuw_emp WHERE empno = 1 FOR UPDATE WAIT 60; }
step s2skip	{ SELECT empno FROM fuw_emp ORDER BY empno FOR UPDATE OF sal SKIP LOCKED; }
step s2of1	{ SELECT dname FROM fuw_emp e, fuw_dept d WHERE e.deptno = d.deptno AND empno = 1 FOR UPDATE OF e.sal NOWAIT; }
step s2of2	{ SELECT dname FROM fuw_emp e, fuw_dept d WHERE e.deptno = d.deptno AND empno = 1 FOR UPDATE OF e.sal, dname WAIT 1; }
step s2tab	{ LOCK TABLE fuw_emp IN EXCLUSIVE MODE WAIT 1; }
step s2set	{ SET LOCAL lock_timeout = 200; }
# the time limit ends with the statement, also after an error
step s2pl
{
  DECLARE
    CURSOR c IS SELECT * FROM fuw_emp WHERE empno = 1 FOR UPDATE OF sal WAIT 1;
    busy EXCEPTION;
    PRAGMA EXCEPTION_INIT(busy, -30006);
  BEGIN
    BEGIN
      FOR r IN c LOOP
        RAISE NOTICE 'locked';
      END LOOP;
    EXCEPTION
      WHEN busy THEN
        RAISE NOTICE '% %', SQLCODE, SQLERRM;
    END;
  END;
}
step s2upd	{ UPDATE fuw_emp SET sal = sal + 10 WHERE empno = 1; }
step s2c	{ COMMIT; }

session s3
step s3sleep	{ SELECT pg_sleep(1.5) IS NULL AS slept FROM dual; }

permutation s1emp s2w0 s2c s1c
permutation s1emp s2w1 s2c s1c
permutation s1upd s2w60 s1c s2c
permutation s1emp s2skip s1c s2c
permutation s1dept s2of1 s1c s2c
permutation s1dept s2of2 s2c s1c
permutation s1tab s2tab s2c s1c
permutation s1emp s2set s2w60 s2c s1c
# the update waits longer than the limit of the statement before it
permutation s1emp s2pl s2upd s3sleep s1c s2c
