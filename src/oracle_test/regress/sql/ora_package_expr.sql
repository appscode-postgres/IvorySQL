--
-- Functions of packages in columns, indexes, conditions and other expressions
--
CREATE SCHEMA regress_pe;
SET search_path = regress_pe, public;

CREATE PACKAGE pe IS
  FUNCTION det(n number) RETURN number DETERMINISTIC;
  FUNCTION vol(n number) RETURN number;
  FUNCTION late(n number) RETURN number;
  FUNCTION bool(n number) RETURN boolean;
  FUNCTION rows_now RETURN number;
END;
/
CREATE PACKAGE BODY pe IS
  FUNCTION det(n number) RETURN number DETERMINISTIC IS
  BEGIN
    RETURN NVL(n, 0) * 2;
  END;
  FUNCTION vol(n number) RETURN number IS
  BEGIN
    RETURN NVL(n, 0) * 2;
  END;
  FUNCTION late(n number) RETURN number DETERMINISTIC IS
  BEGIN
    RETURN n;
  END;
  FUNCTION bool(n number) RETURN boolean IS
  BEGIN
    RETURN n > 1;
  END;
  FUNCTION rows_now RETURN number IS
    c number;
  BEGIN
    SELECT COUNT(*) INTO c FROM counted;
    RETURN c;
  END;
END;
/
CREATE TYPE pe_obj AS OBJECT (n number, MEMBER FUNCTION m RETURN number DETERMINISTIC);
/
CREATE TYPE BODY pe_obj AS
  MEMBER FUNCTION m RETURN number DETERMINISTIC IS
  BEGIN
    RETURN self.n;
  END;
END;
/

CREATE TABLE t (a number);
CREATE TABLE s (a number);
INSERT INTO t SELECT i FROM generate_series(1, 20) i;
INSERT INTO s VALUES (1), (NULL);

-- Virtual columns and row filters can't call package functions.
CREATE TABLE t_virt (a number, b number GENERATED ALWAYS AS (pe.det(a)) VIRTUAL);
CREATE TABLE t_virt (a number, b number GENERATED ALWAYS AS (1 + NVL(pe.det(a), 0)));
CREATE TABLE t_virt (a number, b number GENERATED ALWAYS AS (pe_obj(a).m()) VIRTUAL);
ALTER TABLE t ADD (b number GENERATED ALWAYS AS (pe.det(a)) VIRTUAL);
CREATE PUBLICATION regress_pe_pub FOR TABLE t WHERE (pe.det(a) > 1);
CREATE PUBLICATION regress_pe_pub FOR TABLE t WHERE (a = 1 OR pe.bool(a));
CREATE PUBLICATION regress_pe_pub FOR TABLE t WHERE (pe_obj(a).m() = 1);

-- Stored columns, indexes and partition keys can if they are DETERMINISTIC.
CREATE TABLE t_stored (a number, b number GENERATED ALWAYS AS (pe.vol(a)) STORED);
CREATE TABLE t_stored (a number, b number GENERATED ALWAYS AS (pe.det(a)) STORED);
INSERT INTO t_stored (a) VALUES (1), (NULL);
SELECT * FROM t_stored ORDER BY a;
CREATE INDEX t_vol ON t (pe.vol(a));
CREATE INDEX t_bool ON t (a) WHERE pe.bool(a);
CREATE INDEX t_det ON t (pe.det(a));
CREATE UNIQUE INDEX t_part ON t (a) WHERE pe.det(a) > 2;
CREATE INDEX t_obj ON t (pe_obj(a).m());
CREATE TABLE p_vol (a number) PARTITION BY RANGE ((pe.vol(a)));
-- The clause has to be in the declaration, whether the body is loaded or not.
DISCARD ALL;
SET search_path = regress_pe, public;
CREATE INDEX t_late ON t (pe.late(a));
SELECT pe.late(1) FROM dual;
CREATE INDEX t_late ON t (pe.late(a));
CREATE TABLE t_late (a number, b number GENERATED ALWAYS AS (pe.late(a)) STORED);
CREATE TABLE p_det (a number) PARTITION BY RANGE ((pe.det(a)));
CREATE TABLE p_det_1 PARTITION OF p_det FOR VALUES FROM (0) TO (10);
CREATE TABLE p_det_2 PARTITION OF p_det FOR VALUES FROM (10) TO (20);
INSERT INTO p_det VALUES (1), (7);
SELECT tableoid::regclass, a FROM p_det ORDER BY a;

-- The same for a copy of a table, whose expressions come from the catalog
CREATE TABLE t_like (LIKE t_stored INCLUDING ALL);
CREATE TABLE t_like2 (LIKE t INCLUDING ALL);
INSERT INTO t_like (a) VALUES (4);
SELECT * FROM t_like;

-- The index is used.
SET enable_seqscan = off;
SET enable_bitmapscan = off;
EXPLAIN (COSTS OFF) SELECT a FROM t WHERE pe.det(a) = 6;
SELECT a FROM t WHERE pe.det(a) = 6;
RESET enable_seqscan;
RESET enable_bitmapscan;

-- COPY calls a function in a default value for one row after the other.
CREATE TABLE counted (a number, c number DEFAULT pe.rows_now());
COPY counted (a) FROM stdin;
1
2
3
\.
SELECT * FROM counted ORDER BY a;

DROP TABLE t_stored, t_like, t_like2, p_det, counted;

-- a BOOLEAN function as a condition
SELECT a FROM t WHERE pe.bool(a) AND a < 4 ORDER BY a;
SELECT COUNT(*) FROM t WHERE NOT pe.bool(a);
UPDATE t SET a = a WHERE pe.bool(a) AND a < 3;
CREATE INDEX t_not_null ON t (a) WHERE a IS NOT NULL;
SELECT a FROM t WHERE pe.bool(a) AND a < 4 ORDER BY a;
SELECT t.a, s.a FROM s LEFT JOIN t ON pe.bool(t.a) AND t.a = s.a + 1 ORDER BY 1;
WITH FUNCTION w(n number) RETURN boolean IS BEGIN RETURN n = 2; END;
SELECT a FROM t WHERE w(a);
/

-- A package function is called with NULL, too, and its result can be a value.
SELECT s.a, d.x FROM s LEFT JOIN (SELECT a, pe.det(a) + 1 AS x FROM t WHERE a = 1) d
  ON d.a = s.a ORDER BY 1;
CREATE FUNCTION strict_det(n number) RETURNS number LANGUAGE sql STRICT AS $$SELECT pe.det(n)$$;
/
SELECT a, strict_det(a), pe.det(a) FROM s ORDER BY a;
SELECT x.v, y.v FROM (SELECT pe.det(a) v FROM t WHERE a < 3) x
  FULL JOIN (SELECT pe.det(a) v FROM t WHERE a BETWEEN 2 AND 3) y ON x.v = y.v
  WHERE COALESCE(x.v, y.v) > 0 ORDER BY 1, 2;

DROP FUNCTION strict_det(number);

DROP TABLE t, s;
DROP TYPE pe_obj;
DROP PACKAGE pe;
DROP SCHEMA regress_pe;
