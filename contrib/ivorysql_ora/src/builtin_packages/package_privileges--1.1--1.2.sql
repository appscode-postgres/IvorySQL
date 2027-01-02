/***************************************************************
 *
 * Privileges on the packages, after all of them were created
 *
 * contrib/ivorysql_ora/src/builtin_packages/package_privileges--1.1--1.2.sql
 *
 ***************************************************************/

/*
 * As in Oracle, everybody can use these packages.  They only work on their
 * arguments and the session, and have the rights of the caller.  The others with
 * this privilege have it from their own scripts.
 */
DO $do$
DECLARE
	old_mode text := pg_catalog.current_setting('ivorysql.compatible_mode');
	name text;
BEGIN
	PERFORM pg_catalog.set_config('ivorysql.compatible_mode', 'oracle', true);
	FOREACH name IN ARRAY ARRAY['dbms_output', 'dbms_utility', 'utl_encode', 'utl_match', 'utl_url'] LOOP
		EXECUTE pg_catalog.format('GRANT EXECUTE ON PACKAGE sys.%I TO PUBLIC', name);
	END LOOP;
	PERFORM pg_catalog.set_config('ivorysql.compatible_mode', old_mode, true);
END $do$ LANGUAGE plpgsql;

/*
 * pg_dump only dumps the privileges that differ from those of a new extension.
 * In an existing database the GRANTs to PUBLIC of this update recorded those
 * that the administrator had granted before, too, and they would be missing
 * after a restore.  So keep only what the extension itself granted.
 */
UPDATE pg_catalog.pg_init_privs i
	SET initprivs = (SELECT pg_catalog.array_agg(a) FROM pg_catalog.unnest(i.initprivs) a
		WHERE (SELECT pg_catalog.bool_and(x.grantee IN (0, p.pkgowner))
			FROM pg_catalog.aclexplode(ARRAY[a]) x))
	FROM pg_catalog.pg_package p
	WHERE i.classoid = 'pg_catalog.pg_package'::pg_catalog.regclass AND i.objoid = p.oid
		AND p.pkgnamespace = 'sys'::pg_catalog.regnamespace AND i.privtype = 'e';
