--
-- Methods of an object that an expression returns
--
CREATE TYPE method_point AS OBJECT (
	a int, b int,
	MEMBER FUNCTION total RETURN int,
	MEMBER FUNCTION add(n int) RETURN method_point,
	STATIC FUNCTION make(x int) RETURN method_point
);
/
CREATE TYPE BODY method_point AS
	MEMBER FUNCTION total RETURN int IS BEGIN RETURN a + b; END;
	MEMBER FUNCTION add(n int) RETURN method_point IS BEGIN RETURN method_point(a + n, b); END;
	STATIC FUNCTION make(x int) RETURN method_point IS BEGIN RETURN method_point(x, x); END;
END;
/
CREATE FUNCTION method_f RETURN method_point IS BEGIN RETURN method_point(8, 9); END;
/
CREATE TABLE method_t (p method_point);
INSERT INTO method_t VALUES (method_point(1, 2));
INSERT INTO method_t VALUES (NULL);

SELECT method_point(1, 2).total() AS a, method_point(1, 2).add(5).total() AS b,
	method_point.make(3).total() AS c, method_f().total() AS d, method_f().a AS e,
	method_point(1, 2).add(n => 5).a AS f FROM dual;
SELECT z.p.add(1).total() AS a, (p).total() AS b, z.p.add(1).add(2).a AS c FROM method_t z ORDER BY 1;
SELECT (SELECT p FROM method_t WHERE p IS NOT NULL).add(1).total() AS a FROM dual;
CREATE VIEW method_v AS SELECT z.p.add(1).total() AS a, method_point(1, 2).add(5).total() AS b FROM method_t z;
SELECT pg_get_viewdef('method_v');
SELECT * FROM method_v ORDER BY 1;

-- errors
SELECT method_point(1, 2).nothing() FROM dual;
SELECT method_point(1, 2).total(1) FROM dual;
SELECT method_point(1, 2).add(5 ORDER BY 1) FROM dual;
SELECT method_f()() FROM dual;
SELECT (method_f()).a() FROM dual;

-- nobody gets around the privileges for the type
CREATE USER regress_method_user;
REVOKE ALL ON TYPE method_point FROM PUBLIC;
SET ROLE regress_method_user;
SELECT method_f().total() FROM dual;
RESET ROLE;
DROP USER regress_method_user;

DECLARE
	TYPE tt IS TABLE OF method_point;
	t tt := tt(method_point(1, 2), method_point(3, 4));
	p method_point := method_point(5, 6);
	n int;
BEGIN
	n := method_point(1, 2).add(3).total();
	RAISE INFO '%', n;
	RAISE INFO '% % %', p.add(3).total(), t(2).total(), t(2).add(1).total();
	IF method_f().total() = 17 THEN
		RAISE INFO '% %', p.add(3).a, t.COUNT();
	END IF;
END;
/

DROP VIEW method_v;
DROP TABLE method_t;
DROP FUNCTION method_f;
DROP TYPE method_point;
