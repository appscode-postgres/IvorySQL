--
-- The queries of the built-in packages don't use search_path of the user
--
CREATE USER regress_path_user;
CREATE SCHEMA regress_path AUTHORIZATION regress_path_user;
GRANT EXECUTE ON PACKAGE utl_file TO regress_path_user;
INSERT INTO sys.utl_file_directory VALUES ('regress_path', '/nonexistent/registered');

SET SESSION AUTHORIZATION regress_path_user;
CREATE FUNCTION regress_path.always(pg_catalog.text, pg_catalog.text) RETURNS pg_catalog.bool
LANGUAGE plpgsql AS $$
BEGIN
  RAISE WARNING 'operator of the user called by %', current_user;
  RETURN true;
END $$;
/
CREATE OPERATOR regress_path.= (LEFTARG = pg_catalog.text, RIGHTARG = pg_catalog.text, FUNCTION = regress_path.always);
CREATE FUNCTION regress_path.always(name, pg_catalog.text) RETURNS pg_catalog.bool
LANGUAGE plpgsql AS $$
BEGIN
  RAISE WARNING 'operator of the user called by %', current_user;
  RETURN true;
END $$;
/
CREATE OPERATOR regress_path.= (LEFTARG = name, RIGHTARG = pg_catalog.text, FUNCTION = regress_path.always);
SET search_path = regress_path, pg_catalog, sys;
SELECT 'a'::name = 'b'::pg_catalog.text AS of_user;

BEGIN
  dbms_scheduler.create_job(job_name => 'path_job', job_type => 'PLSQL_BLOCK',
    job_action => 'BEGIN RAISE NOTICE ''search_path: %'', current_setting(''search_path''); END;');
  dbms_scheduler.run_job('path_job');
  dbms_scheduler.drop_job('path_job');
END;
/
-- a directory that isn't registered
DECLARE
  f utl_file.file_type;
BEGIN
  f := utl_file.fopen('/nonexistent/other', 'file.txt', 'r');
END;
/
DECLARE
  f utl_file.file_type;
BEGIN
  f := utl_file.fopen('other', 'file.txt', 'r');
END;
/
SHOW search_path;

RESET SESSION AUTHORIZATION;
RESET search_path;
DELETE FROM sys.utl_file_directory WHERE dirname = 'regress_path';
DROP SCHEMA regress_path CASCADE;
DROP OWNED BY regress_path_user;
DROP USER regress_path_user;
