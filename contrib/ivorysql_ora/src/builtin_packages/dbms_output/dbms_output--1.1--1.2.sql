/***************************************************************
 *
 * DBMS_OUTPUT Package: the collection types of GET_LINES, and intervals
 *
 * contrib/ivorysql_ora/src/builtin_packages/dbms_output/dbms_output--1.1--1.2.sql
 *
 ***************************************************************/

/* The update can run with ivorysql.compatible_mode = pg */
DO $do$
DECLARE
	old_mode text := pg_catalog.current_setting('ivorysql.compatible_mode');
BEGIN
PERFORM pg_catalog.set_config('ivorysql.compatible_mode', 'oracle', true);

/* CHARARR also takes a variable of the type VARCHAR2[] */
EXECUTE $pkg$
CREATE OR REPLACE PACKAGE sys.dbms_output AUTHID CURRENT_USER IS
  TYPE chararr IS TABLE OF VARCHAR2(32767) INDEX BY BINARY_INTEGER;

  PROCEDURE enable(buffer_size INTEGER DEFAULT 20000);
  PROCEDURE disable;
  PROCEDURE put_line(a TEXT);
  PROCEDURE put_line(a INTERVAL DAY TO SECOND);
  PROCEDURE put_line(a INTERVAL YEAR TO MONTH);
  PROCEDURE put(a TEXT);
  PROCEDURE put(a INTERVAL DAY TO SECOND);
  PROCEDURE put(a INTERVAL YEAR TO MONTH);
  PROCEDURE new_line;
  PROCEDURE get_line(line OUT TEXT, status OUT INTEGER);
  PROCEDURE get_line(line OUT VARCHAR2, status OUT INTEGER);
  PROCEDURE get_lines(lines OUT TEXT[], numlines IN OUT INTEGER);
  PROCEDURE get_lines(lines OUT chararr, numlines IN OUT INTEGER);
  PROCEDURE get_lines(lines OUT sys.dbmsoutput_linesarray, numlines IN OUT INTEGER);
END;
$pkg$;

EXECUTE $pkg$
CREATE OR REPLACE PACKAGE BODY sys.dbms_output IS
  PROCEDURE enable(buffer_size INTEGER DEFAULT 20000) IS
  BEGIN
    PERFORM sys.ora_dbms_output_enable(buffer_size);
  END;

  PROCEDURE disable IS
  BEGIN
    PERFORM sys.ora_dbms_output_disable();
  END;

  PROCEDURE put_line(a TEXT) IS
  BEGIN
    PERFORM sys.ora_dbms_output_put_line(a);
  END;

  PROCEDURE put_line(a INTERVAL DAY TO SECOND) IS
  BEGIN
    PERFORM sys.ora_dbms_output_put_line(sys.to_char(a));
  END;

  PROCEDURE put_line(a INTERVAL YEAR TO MONTH) IS
  BEGIN
    PERFORM sys.ora_dbms_output_put_line(sys.to_char(a));
  END;

  PROCEDURE put(a TEXT) IS
  BEGIN
    PERFORM sys.ora_dbms_output_put(a);
  END;

  PROCEDURE put(a INTERVAL DAY TO SECOND) IS
  BEGIN
    PERFORM sys.ora_dbms_output_put(sys.to_char(a));
  END;

  PROCEDURE put(a INTERVAL YEAR TO MONTH) IS
  BEGIN
    PERFORM sys.ora_dbms_output_put(sys.to_char(a));
  END;

  PROCEDURE new_line IS
  BEGIN
    PERFORM sys.ora_dbms_output_new_line();
  END;

  PROCEDURE get_line(line OUT TEXT, status OUT INTEGER) IS
    result sys.dbms_output_line;
  BEGIN
    SELECT * INTO result FROM sys.ora_dbms_output_get_line();
    line := result.line;
    status := result.status;
  END;

  PROCEDURE get_line(line OUT VARCHAR2, status OUT INTEGER) IS
    result sys.dbms_output_line;
  BEGIN
    SELECT * INTO result FROM sys.ora_dbms_output_get_line();
    line := result.line;
    status := result.status;
  END;

  PROCEDURE get_lines(lines OUT TEXT[], numlines IN OUT INTEGER) IS
    result sys.dbms_output_lines;
  BEGIN
    SELECT * INTO result FROM sys.ora_dbms_output_get_lines(numlines);
    lines := result.lines;
    numlines := result.numlines;
  END;

  PROCEDURE get_lines(lines OUT chararr, numlines IN OUT INTEGER) IS
    result sys.dbms_output_lines;
  BEGIN
    SELECT * INTO result FROM sys.ora_dbms_output_get_lines(numlines);
    numlines := result.numlines;
    FOR i IN 1 .. numlines LOOP
      lines(i) := result.lines[i];
    END LOOP;
  END;

  PROCEDURE get_lines(lines OUT sys.dbmsoutput_linesarray, numlines IN OUT INTEGER) IS
    result sys.dbms_output_lines;
  BEGIN
    SELECT * INTO result FROM sys.ora_dbms_output_get_lines(numlines);
    lines := result.lines;
    numlines := result.numlines;
  END;
END;
$pkg$;

PERFORM pg_catalog.set_config('ivorysql.compatible_mode', old_mode, true);
END $do$ LANGUAGE plpgsql;
