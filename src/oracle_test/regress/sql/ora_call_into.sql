--
-- CALL function(...) INTO variable in the extended protocol
--
-- The result is a row with the value, like that of a procedure with output
-- arguments.  The variable is a parameter whose value isn't used.
--
CREATE FUNCTION call_into_f(a int, b varchar2 DEFAULT 'b') RETURN varchar2 IS
BEGIN
  RETURN a || b;
END;
/
CREATE PACKAGE call_into_pkg IS
  FUNCTION f(a date) RETURN date;
  FUNCTION g RETURN number;
  FUNCTION h(a IN OUT int) RETURN int;
END;
/
CREATE PACKAGE BODY call_into_pkg IS
  FUNCTION f(a date) RETURN date IS BEGIN RETURN a + 1; END;
  FUNCTION g RETURN number IS BEGIN RETURN 2.5; END;
  FUNCTION h(a IN OUT int) RETURN int IS BEGIN a := a + 1; RETURN a; END;
END;
/
CREATE FUNCTION call_into_out(a int, b OUT int) RETURN int IS
BEGIN
  b := a;
  RETURN a;
END;
/
CREATE PROCEDURE call_into_p(a int) IS BEGIN NULL; END;
/

CALL call_into_f(:a) INTO :x \bind 5 '' \g
CALL call_into_f(:a, :b) INTO :x \bind 5 z '' \g
CALL call_into_f($1) INTO $2 \bind 5 '' \g
CALL call_into_pkg.f(:a) INTO :x \bind '2024-01-01' '' \g

-- without a type from the client, the variable has the type of the function
CALL call_into_pkg.g INTO :x \parse call_into_q
SELECT parameter_types, result_types FROM pg_prepared_statements WHERE name = 'call_into_q';
\bind_named call_into_q '' \g
DEALLOCATE call_into_q;

-- errors
CALL call_into_f(:x) INTO :x \bind 5 '' \g
CALL call_into_p(:a) INTO :x \bind 5 '' \g
CALL call_into_out(:a, :b) INTO :x \bind 5 '' '' \g
CALL call_into_pkg.h(:a) INTO :x \bind 5 '' \g
CALL call_into_f(5) INTO $1;

-- psql has variables of its own
VARIABLE call_into_v varchar2(10)
CALL call_into_f(6) INTO :call_into_v;
PRINT call_into_v

DROP FUNCTION call_into_f;
DROP FUNCTION call_into_out;
DROP PACKAGE call_into_pkg;
DROP PROCEDURE call_into_p;
