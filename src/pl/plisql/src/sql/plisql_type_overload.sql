--
-- Overloaded routines with %TYPE parameters
--
CREATE TABLE rd_types (a NUMBER, b VARCHAR2(10), c DATE);
CREATE FUNCTION rd_over(x rd_types.a%TYPE) RETURN VARCHAR2 IS BEGIN RETURN 'number'; END;
/
CREATE FUNCTION rd_over(x rd_types.b%TYPE) RETURN VARCHAR2 IS BEGIN RETURN 'varchar2'; END;
/
CREATE FUNCTION rd_over(x rd_types.c%TYPE) RETURN VARCHAR2 IS BEGIN RETURN 'date'; END;
/
SELECT count(*) FROM pg_proc WHERE proname = 'rd_over';
SELECT rd_over(1::number) FROM dual;
SELECT rd_over('a'::varchar2(5)) FROM dual;
DROP FUNCTION rd_over(rd_types.b%TYPE);
SELECT count(*) FROM pg_proc WHERE proname = 'rd_over';
-- %TYPE parameters by name
CREATE FUNCTION rd_named(p1 rd_types.a%TYPE, p2 rd_types.b%TYPE, p3 int DEFAULT 7) RETURN VARCHAR2 IS
BEGIN
  RETURN p1 || p2 || p3;
END;
/
SELECT rd_named(p2 => 'b'::varchar2(5), p1 => 1::number) FROM dual;
SELECT rd_named(p3 => 9, p2 => 'b'::varchar2(5), p1 => 1::number) FROM dual;
DROP FUNCTION rd_named;
DROP TABLE rd_types CASCADE;
