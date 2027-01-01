--
-- The ALL_ and USER_ views check their own conditions before those of the query
--
SET client_min_messages = warning;
CREATE USER regress_vs_owner;
CREATE USER regress_vs_user;
CREATE USER regress_vs_other;
CREATE SCHEMA vs_obj_s AUTHORIZATION regress_vs_owner;
SET ROLE regress_vs_owner;
SET search_path = vs_obj_s, public;
CREATE SEQUENCE vs_obj_seq;
CREATE TABLE vs_obj_t (vs_obj_id number GENERATED ALWAYS AS IDENTITY, vs_obj_c varchar2(10) DEFAULT 'vs_obj',
	CONSTRAINT vs_obj_pk PRIMARY KEY (vs_obj_id), CONSTRAINT vs_obj_ck CHECK (vs_obj_c <> 'vs_obj_x'));
COMMENT ON TABLE vs_obj_t IS 'vs_obj comment';
COMMENT ON COLUMN vs_obj_t.vs_obj_c IS 'vs_obj comment';
CREATE INDEX vs_obj_i ON vs_obj_t (upper(vs_obj_c));
CREATE TABLE vs_obj_p (vs_obj_id number) PARTITION BY RANGE (vs_obj_id) (PARTITION vs_obj_p1 VALUES LESS THAN (10));
CREATE INDEX vs_obj_pi ON vs_obj_p (vs_obj_id);
CREATE VIEW vs_obj_v AS SELECT vs_obj_id FROM vs_obj_t;
CREATE MATERIALIZED VIEW vs_obj_mv AS SELECT vs_obj_id FROM vs_obj_t;
CREATE SYNONYM vs_obj_syn FOR vs_obj_t;
CREATE FUNCTION vs_obj_f(vs_obj_arg number) RETURN number IS BEGIN RETURN 1; END;
/
REVOKE ALL ON FUNCTION vs_obj_f(number) FROM PUBLIC;
CREATE PACKAGE vs_obj_pkg IS
	TYPE vs_obj_rec IS RECORD (vs_obj_a number);
	TYPE vs_obj_tab IS TABLE OF number INDEX BY pls_integer;
	PROCEDURE vs_obj_proc(vs_obj_arg number);
END;
/
CREATE PACKAGE BODY vs_obj_pkg IS
	PROCEDURE vs_obj_proc(vs_obj_arg number) IS BEGIN NULL; END;
END;
/
CREATE TYPE vs_obj_type AS OBJECT (vs_obj_attr number);
/
CREATE TYPE vs_obj_coll AS TABLE OF number;
/
REVOKE ALL ON TYPE vs_obj_type FROM PUBLIC;
REVOKE ALL ON TYPE vs_obj_coll FROM PUBLIC;
CREATE TRIGGER vs_obj_trg BEFORE INSERT ON vs_obj_t FOR EACH ROW BEGIN NULL; END;
/
GRANT SELECT (vs_obj_id) ON vs_obj_t TO regress_vs_other;
GRANT INSERT ON vs_obj_t TO regress_vs_other;
BEGIN
	DBMS_SCHEDULER.CREATE_PROGRAM('vs_obj_prog', 'STORED_PROCEDURE', 'vs_obj_s.vs_obj_pkg.vs_obj_proc', 1, false);
	DBMS_SCHEDULER.DEFINE_PROGRAM_ARGUMENT('vs_obj_prog', 1, 'vs_obj_arg', 'number', 'vs_obj');
	DBMS_SCHEDULER.CREATE_SCHEDULE('vs_obj_sched', NULL, 'FREQ=YEARLY', NULL, 'vs_obj');
	DBMS_SCHEDULER.CREATE_JOB(job_name => 'vs_obj_job2', job_type => 'STORED_PROCEDURE',
		job_action => 'vs_obj_s.vs_obj_pkg.vs_obj_proc', number_of_arguments => 1, enabled => false);
	DBMS_SCHEDULER.SET_JOB_ARGUMENT_VALUE('vs_obj_job2', 1, 'vs_obj');
	DBMS_SCHEDULER.CREATE_JOB(job_name => 'vs_obj_job', job_type => 'PLSQL_BLOCK', job_action => 'BEGIN NULL; /* vs_obj */ END;', enabled => false);
END;
/
RESET ROLE;
RESET search_path;

-- A condition with the lowest cost, which remembers the values that it gets
CREATE FUNCTION vs_seen(a text) RETURNS boolean LANGUAGE plpgsql STABLE COST 0.0001 AS $$
BEGIN
	IF a ~* ('vs_' || 'obj') THEN
		PERFORM set_config('vs.found', 'yes', false);
	END IF;
	RETURN true;
END $$;
/
CREATE FUNCTION vs_views_without_barrier(pattern text) RETURNS SETOF text LANGUAGE plpgsql AS $$
DECLARE
	v record;
BEGIN
	FOR v IN SELECT c.relname, array_agg(a.attname ORDER BY a.attnum) AS columns
		FROM pg_class c JOIN pg_attribute a ON a.attrelid = c.oid JOIN pg_type t ON t.oid = a.atttypid
		WHERE c.relnamespace = 'sys'::regnamespace AND c.relkind = 'v' AND c.relname ~ pattern
			AND a.attnum > 0 AND (t.typcategory = 'S' OR t.typname IN ('long', 'clob'))
			AND has_table_privilege(c.oid, 'SELECT')
		GROUP BY c.relname ORDER BY c.relname
	LOOP
		PERFORM set_config('vs.found', 'no', false);
		FOR i IN 1 .. array_length(v.columns, 1) LOOP
			EXECUTE format('SELECT count(*) FROM sys.%I x WHERE public.vs_seen(x.%s::text)', v.relname, v.columns[i]);
			IF current_setting('vs.found') = 'yes' THEN
				RETURN NEXT v.relname;
				EXIT;
			END IF;
		END LOOP;
	END LOOP;
END $$;
/

SET ROLE regress_vs_user;
SELECT vs_views_without_barrier('^(all|user)_');
RESET ROLE;

-- Each of these views has an object of the test
SET ROLE regress_vs_owner;
SELECT vs_views_without_barrier('^user_');
RESET ROLE;

-- All of these views have this option, also if the test has no object for them
SELECT c.relname FROM pg_class c
	WHERE c.relnamespace = 'sys'::regnamespace AND c.relkind = 'v' AND c.relname ~ '^(all|user)_'
		AND NOT COALESCE(c.reloptions @> '{security_barrier=true}', false);

-- The usual conditions are still applied in the scan of the catalog, together
-- with those of the view
DO $$
DECLARE
	line text;
BEGIN
	FOR line IN EXECUTE 'EXPLAIN SELECT column_name FROM all_tab_columns WHERE owner = ''SCOTT'' AND table_name = ''EMP''' LOOP
		IF line ~ 'Filter: .*_ora_rel_visible.*SCOTT.*EMP' THEN
			RAISE WARNING 'found';
		END IF;
	END LOOP;
END $$ LANGUAGE plpgsql;
/

DROP FUNCTION vs_views_without_barrier(text);
DROP FUNCTION vs_seen(text);
SET ROLE regress_vs_owner;
BEGIN
	DBMS_SCHEDULER.DROP_JOB('vs_obj_job');
	DBMS_SCHEDULER.DROP_JOB('vs_obj_job2');
	DBMS_SCHEDULER.DROP_SCHEDULE('vs_obj_sched');
	DBMS_SCHEDULER.DROP_PROGRAM('vs_obj_prog');
END;
/
RESET ROLE;
DROP SCHEMA vs_obj_s CASCADE;
DROP USER regress_vs_owner, regress_vs_user, regress_vs_other;
RESET client_min_messages;
