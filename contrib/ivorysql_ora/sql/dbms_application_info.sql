--
-- DBMS_APPLICATION_INFO, and the session attributes of other interfaces
--
SET ivorysql.compatible_mode = oracle;
SET application_name = 'regress prog';

-- MODULE is the program until something else is set
SELECT SYS_CONTEXT('USERENV', 'MODULE') AS module, SYS_CONTEXT('USERENV', 'ACTION') AS action,
	SYS_CONTEXT('USERENV', 'CLIENT_INFO') AS client_info,
	SYS_CONTEXT('USERENV', 'CLIENT_IDENTIFIER') AS client_identifier FROM dual;
DECLARE
	m varchar2(64) := 'x';
	a varchar2(64) := 'x';
BEGIN
	DBMS_APPLICATION_INFO.READ_MODULE(m, a);
	RAISE INFO '% %', m, a;
END;
/

-- An ordinary user can set them
CREATE USER regress_appinfo;
GRANT CREATE SESSION TO regress_appinfo;
SET ROLE regress_appinfo;
CALL DBMS_APPLICATION_INFO.SET_MODULE('billing', 'start');
CALL DBMS_APPLICATION_INFO.SET_CLIENT_INFO('terminal 7');
CALL DBMS_SESSION.SET_IDENTIFIER('ann');
RESET ROLE;
CREATE VIEW session_info AS
	SELECT SYS_CONTEXT('USERENV', 'MODULE') AS module, SYS_CONTEXT('USERENV', 'ACTION') AS action,
		SYS_CONTEXT('USERENV', 'CLIENT_INFO') AS client_info,
		SYS_CONTEXT('USERENV', 'CLIENT_IDENTIFIER') AS client_identifier FROM dual;
SELECT * FROM session_info;
SELECT program, module, action, client_info, client_identifier FROM v$session WHERE sid = pg_backend_pid();

-- They don't belong to a transaction, and a read-only one can set them
BEGIN;
SET TRANSACTION READ ONLY;
CALL DBMS_APPLICATION_INFO.SET_ACTION('in transaction');
ROLLBACK;
SELECT * FROM session_info;

DECLARE
	m varchar2(64);
	a varchar2(64);
	c varchar2(64);
BEGIN
	DBMS_APPLICATION_INFO.READ_MODULE(m, a);
	DBMS_APPLICATION_INFO.READ_CLIENT_INFO(c);
	RAISE INFO '% % %', m, a, c;
	DBMS_APPLICATION_INFO.SET_MODULE(module_name => 'next', action_name => NULL);
	DBMS_APPLICATION_INFO.READ_MODULE(m, a);
	RAISE INFO '% %', m, a;
	DBMS_APPLICATION_INFO.SET_MODULE(NULL, NULL);
	DBMS_APPLICATION_INFO.READ_MODULE(m, a);
	RAISE INFO '% %', m, a;
END;
/

-- Long values are cut off, but not within a character
CALL DBMS_APPLICATION_INFO.SET_MODULE(RPAD('m', 100, 'm'), RPAD('a', 100, 'a'));
CALL DBMS_APPLICATION_INFO.SET_CLIENT_INFO('x' || RPAD('ä', 100, 'ä'));
CALL DBMS_SESSION.SET_IDENTIFIER(RPAD('i', 64, 'i'));
CALL DBMS_SESSION.SET_IDENTIFIER(RPAD('j', 65, 'j'));
SELECT LENGTHB(module) AS module, LENGTHB(action) AS action, LENGTHB(client_info) AS client_info,
	LENGTHB(client_identifier) AS client_identifier, LENGTH(client_info) AS characters FROM session_info;

-- The function for gateways
SELECT ora_set_session_info('module', 'gw'), ora_set_session_info('ACTION', ''),
	ora_set_session_info('Client_Info', NULL), ora_set_session_info('CLIENT_IDENTIFIER', 'bob') FROM dual;
SELECT * FROM session_info;
SELECT ora_set_session_info('USER', 'x') FROM dual;
CALL DBMS_SESSION.CLEAR_IDENTIFIER();
SELECT * FROM session_info;

-- The module is not the program, whose name everybody can see
SELECT application_name FROM pg_stat_activity WHERE pid = pg_backend_pid();
SELECT program, module, action FROM v$session WHERE sid = pg_backend_pid();

-- A pool can clear everything
DISCARD ALL;
SET ivorysql.compatible_mode = oracle;
SET application_name = 'regress prog';
SELECT * FROM session_info;

-- Long operations
DECLARE
	rindex BINARY_INTEGER := DBMS_APPLICATION_INFO.SET_SESSION_LONGOPS_NOHINT;
	slno BINARY_INTEGER;
	first_slno BINARY_INTEGER;
BEGIN
	FOR i IN 1..3 LOOP
		DBMS_APPLICATION_INFO.SET_SESSION_LONGOPS(rindex, slno, 'Load', 42, 7, i, 4, 'files', 'pieces');
		first_slno := NVL(first_slno, slno);
	END LOOP;
	RAISE INFO 'same operation: %', first_slno = slno;
	rindex := DBMS_APPLICATION_INFO.SET_SESSION_LONGOPS_NOHINT;
	DBMS_APPLICATION_INFO.SET_SESSION_LONGOPS(rindex => rindex, slno => slno, op_name => 'Check', sofar => 0.5, totalwork => 2);
	RAISE INFO 'new operation: %', first_slno <> slno;
END;
/
SELECT opname, target, target_desc, sofar, totalwork, units, context, message, username = user AS mine
	FROM v$session_longops WHERE sid = pg_backend_pid() ORDER BY opname;

DROP VIEW session_info;
DROP OWNED BY regress_appinfo;
DROP USER regress_appinfo;
RESET application_name;
RESET ivorysql.compatible_mode;
