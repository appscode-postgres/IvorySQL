# The tables in the query of CURSOR(SELECT ...) can't be changed while the query
# that contains it is executed, also if its plan was made before.

setup
{
  CREATE TABLE ce_outer (i number);
  CREATE TABLE ce_inner (a number, b number);
  INSERT INTO ce_outer VALUES (1);
  INSERT INTO ce_inner VALUES (2, 3);
}
setup
{
  CREATE FUNCTION ce_first(c sys_refcursor) RETURN varchar2 IS
    x number;
    y number;
    z number;
  BEGIN
    FETCH c INTO x, y, z;
    CLOSE c;
    RETURN x || ' ' || y || ' ' || z;
  END;
}
setup
{
  CREATE FUNCTION ce_nested(c sys_refcursor) RETURN varchar2 IS
    d sys_refcursor;
  BEGIN
    FETCH c INTO d;
    CLOSE c;
    RETURN ce_first(d);
  END;
}

teardown
{
  DROP FUNCTION ce_nested(sys_refcursor);
  DROP FUNCTION ce_first(sys_refcursor);
  DROP TABLE ce_inner;
  DROP TABLE ce_outer;
}

session s1
setup
{
  SET plan_cache_mode = force_generic_plan;
  PREPARE q AS SELECT pg_advisory_xact_lock(7) IS NULL AS waited,
    ce_first(CURSOR(SELECT a, b, b + 1 FROM ce_inner)) AS result FROM ce_outer;
  PREPARE n AS SELECT pg_advisory_xact_lock(7) IS NULL AS waited,
    ce_nested(CURSOR(SELECT CURSOR(SELECT a, b, b + 1 FROM ce_inner) FROM dual)) AS result
    FROM ce_outer;
}
# make the plans
step s1plan	{ EXECUTE q; EXECUTE n; }
step s1q	{ EXECUTE q; }
step s1n	{ EXECUTE n; }
teardown	{ DEALLOCATE ALL; }

session s2
step s2alter	{ ALTER TABLE ce_inner DROP COLUMN b; }
step s2add	{ ALTER TABLE ce_inner ADD b varchar2(5) DEFAULT '5'; }

session s3
step s3lock	{ SELECT pg_advisory_lock(7) IS NULL AS locked; }
step s3unlock	{ SELECT pg_advisory_unlock(7) AS unlocked; }

permutation s1plan s3lock s1q s2alter s3unlock s2add s1q
permutation s1plan s3lock s1n s2alter s3unlock s2add s1n
