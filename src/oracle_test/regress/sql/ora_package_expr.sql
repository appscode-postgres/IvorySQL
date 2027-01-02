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

DROP TABLE t, s;
DROP TYPE pe_obj;
DROP PACKAGE pe;
DROP SCHEMA regress_pe;
