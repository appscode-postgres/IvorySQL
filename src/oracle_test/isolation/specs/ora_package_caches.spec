# A session keeps expressions with functions of packages in its caches while
# another one replaces the package.

setup
{
  CREATE PACKAGE ipc IS FUNCTION f(n NUMBER) RETURN NUMBER DETERMINISTIC; END;
}
setup
{
  CREATE PACKAGE BODY ipc IS FUNCTION f(n NUMBER) RETURN NUMBER DETERMINISTIC IS BEGIN RETURN n + 1; END; END;
}
setup
{
  CREATE TABLE ipc_t (a NUMBER);
  CREATE INDEX ipc_i ON ipc_t (ipc.f(a));
  CREATE INDEX ipc_p ON ipc_t (a) WHERE ipc.f(a) > 0;
  CREATE TABLE ipc_r (a NUMBER) PARTITION BY RANGE ((ipc.f(a)));
  CREATE TABLE ipc_r1 PARTITION OF ipc_r FOR VALUES FROM (0) TO (100);
  CREATE DOMAIN ipc_d AS NUMBER CHECK (ipc.f(VALUE) < 100);
  CREATE TABLE ipc_dt (a ipc_d);
}

teardown
{
  DROP TABLE ipc_t, ipc_r, ipc_dt;
  DROP DOMAIN ipc_d;
  DROP PACKAGE ipc;
}

session s1
step ins	{ INSERT INTO ipc_t VALUES (1); INSERT INTO ipc_r VALUES (1); INSERT INTO ipc_r1 VALUES (1); INSERT INTO ipc_dt VALUES (1); }
step b1		{ BEGIN; }
step c1		{ COMMIT; }
step open	{ DECLARE c CURSOR FOR SELECT ipc.f(a) AS x, a::ipc_d AS d FROM ipc_t; }
step fetch	{ FETCH 1 FROM c; }
step count	{ SELECT (SELECT COUNT(*) FROM ipc_t) AS t, (SELECT COUNT(*) FROM ipc_r) AS r, (SELECT COUNT(*) FROM ipc_dt) AS d; }

session s2
step spec	{ CREATE OR REPLACE PACKAGE ipc IS FUNCTION f(n NUMBER, m NUMBER DEFAULT 1) RETURN NUMBER DETERMINISTIC; END; }
step body	{ CREATE OR REPLACE PACKAGE BODY ipc IS FUNCTION f(n NUMBER, m NUMBER DEFAULT 1) RETURN NUMBER DETERMINISTIC IS BEGIN RETURN n + m; END; END; }
step nobody	{ DROP PACKAGE BODY ipc; }
step old	{ CREATE OR REPLACE PACKAGE BODY ipc IS FUNCTION f(n NUMBER) RETURN NUMBER DETERMINISTIC IS BEGIN RETURN n + 1; END; END; }

permutation ins spec body ins ins count
permutation ins ins spec ins body ins count
permutation ins b1 ins spec body ins c1 ins count
permutation ins ins b1 open fetch spec body fetch ins c1 ins count
permutation ins nobody ins old ins count
