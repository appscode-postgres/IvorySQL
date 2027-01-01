/***************************************************************
 *
 * Make the ALL_ and USER_ views security barriers, after all were created
 *
 * contrib/ivorysql_ora/src/sysview/view_security--1.1--1.2.sql
 *
 ***************************************************************/

/*
 * The conditions of a query are checked after the filter of the view.  Those
 * like  owner = 'SCOTT' AND table_name = 'EMP'  are still checked in the scan
 * of the catalog, as their operators are leakproof, and so must be the
 * functions that calculate these columns.
 */
DO $$
DECLARE
	viewname pg_catalog.name;
BEGIN
	FOR viewname IN SELECT c.relname FROM pg_catalog.pg_class c
		WHERE c.relnamespace = 'sys'::pg_catalog.regnamespace AND c.relkind = 'v'
			AND c.relname ~ '^(all|user)_'
	LOOP
		EXECUTE pg_catalog.format('ALTER VIEW sys.%I SET (security_barrier = true)', viewname);
	END LOOP;
END
$$ LANGUAGE plpgsql;
