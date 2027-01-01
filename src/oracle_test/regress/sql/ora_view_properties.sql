--
-- A view that becomes invalid and is compiled again keeps all its properties
--
CREATE SCHEMA view_prop;
SET search_path = view_prop, public;
CREATE USER regress_view_prop1;
CREATE USER regress_view_prop2;
GRANT USAGE ON SCHEMA view_prop TO regress_view_prop1, regress_view_prop2;

CREATE TABLE base (a int, b int, "C" varchar2(10));
INSERT INTO base VALUES (1, 10, 'x');
CREATE VIEW v_barrier WITH (security_barrier = true, security_invoker = true) AS SELECT * FROM base;
CREATE VIEW v_local AS SELECT * FROM base WHERE a < 5 WITH LOCAL CHECK OPTION;
CREATE VIEW v_cascaded WITH (security_barrier) AS SELECT * FROM base WHERE a < 5 WITH CHECK OPTION;
CREATE VIEW v_read_only AS SELECT * FROM base WITH READ ONLY;
CREATE VIEW v_all AS SELECT * FROM base;
ALTER VIEW v_all SET (security_barrier = true);
ALTER VIEW v_all ALTER COLUMN b SET DEFAULT 42;
ALTER VIEW v_all ALTER COLUMN "C" SET DEFAULT 'def';
COMMENT ON VIEW v_all IS 'the view';
COMMENT ON COLUMN v_all.b IS 'the column b';
GRANT SELECT ON v_all TO regress_view_prop1 WITH GRANT OPTION;
GRANT SELECT (a), UPDATE ("C") ON v_all TO regress_view_prop2;
CREATE RULE v_all_del AS ON DELETE TO v_all DO INSTEAD NOTHING;
CREATE FUNCTION v_all_insert() RETURN trigger AS
BEGIN
	RAISE NOTICE 'insert a = %, b = %, c = %', new.a, new.b, new."C";
	RETURN new;
END;
/
CREATE TRIGGER v_all_insert INSTEAD OF INSERT ON v_all FOR EACH ROW EXECUTE FUNCTION v_all_insert();

-- everything that belongs to the views
CREATE VIEW props AS
SELECT c.relname, a.attnum, a.attname, c.relowner = (SELECT oid FROM pg_roles WHERE rolname = CURRENT_USER) AS own,
	c.reloptions, (SELECT string_agg(x.grantee::regrole || ':' || x.privilege_type || ':' || x.is_grantable, ' ' ORDER BY x.grantee::regrole::text COLLATE "C", x.privilege_type)
		FROM aclexplode(CASE WHEN a.attnum IS NULL THEN c.relacl ELSE a.attacl END) x
		WHERE a.attnum IS NOT NULL OR x.grantee <> c.relowner) AS acl,
	CASE WHEN a.attnum IS NULL THEN obj_description(c.oid, 'pg_class') ELSE col_description(c.oid, a.attnum) END AS "comment",
	pg_get_expr(d.adbin, d.adrelid) AS "default",
	(SELECT count(*) FROM pg_trigger t WHERE t.tgrelid = c.oid) AS triggers,
	(SELECT string_agg(r.rulename, ' ' ORDER BY r.rulename) FROM pg_rewrite r WHERE r.ev_class = c.oid) AS rules,
	(SELECT e.extname FROM pg_depend p JOIN pg_extension e ON e.oid = p.refobjid
		WHERE p.classid = 'pg_class'::regclass AND p.objid = c.oid AND p.deptype = 'e') AS "extension"
FROM pg_class c
	LEFT JOIN (SELECT attrelid, attnum, attname, attacl FROM pg_attribute WHERE NOT attisdropped
		UNION ALL SELECT oid, NULL, NULL, NULL FROM pg_class) a ON a.attrelid = c.oid
	LEFT JOIN pg_attrdef d ON d.adrelid = c.oid AND d.adnum = a.attnum
WHERE c.relnamespace = 'view_prop'::regnamespace AND substr(c.relname, 1, 2) = 'v_';
CREATE TABLE props_before AS SELECT * FROM props;
SELECT relname, attname, reloptions, acl, "comment", "default", triggers, rules, "extension" FROM props_before
	WHERE attnum IS NULL OR acl IS NOT NULL OR "default" IS NOT NULL OR "comment" IS NOT NULL ORDER BY relname COLLATE "C", attnum NULLS FIRST;

DROP TABLE base;
SELECT relname, relnatts, (SELECT count(*) FROM pg_attribute a WHERE attrelid = c.oid AND NOT attisdropped) AS columns,
	pg_get_viewdef(oid) LIKE '% WITH (%' AS options FROM pg_class c
	WHERE relnamespace = 'view_prop'::regnamespace AND substr(relname, 1, 2) = 'v_' ORDER BY relname COLLATE "C";
\d v_all
CREATE TABLE base (a int, b int, "C" varchar2(10));
INSERT INTO base VALUES (1, 10, 'x');
SELECT * FROM v_all;
SELECT count(*) FROM v_barrier;
SELECT count(*) FROM v_cascaded;
ALTER VIEW v_read_only COMPILE;
-- a statement that changes the data compiles the view, too
INSERT INTO v_local VALUES (7, 7, 'x');
(SELECT * FROM props EXCEPT SELECT * FROM props_before) UNION ALL (SELECT * FROM props_before EXCEPT SELECT * FROM props);
SELECT (SELECT count(*) FROM props) = (SELECT count(*) FROM props_before) AS same;
INSERT INTO v_cascaded VALUES (7, 7, 'x');
INSERT INTO v_read_only VALUES (7, 7, 'x');
INSERT INTO v_all (a) VALUES (2);
SET ROLE regress_view_prop2;
SELECT a FROM v_all;
SELECT b FROM v_all;
SELECT a FROM v_barrier;
RESET ROLE;

-- privileges that are revoked while the view is invalid don't come back, and
-- a new owner is the grantor
DROP TABLE base;
REVOKE ALL ON v_all FROM regress_view_prop2;
REVOKE GRANT OPTION FOR SELECT ON v_all FROM regress_view_prop1;
GRANT SELECT ON v_all TO regress_view_prop2;
CREATE TABLE base (a int, b int, "C" varchar2(10));
SELECT * FROM v_all;
SELECT relname, attname, acl FROM props WHERE acl IS NOT NULL;
GRANT UPDATE (b) ON v_all TO regress_view_prop2;
DROP TABLE base;
ALTER VIEW v_all OWNER TO regress_view_prop1;
CREATE TABLE base (a int, b int, "C" varchar2(10));
GRANT SELECT ON base TO regress_view_prop1;
SELECT * FROM v_all;
SELECT attname, x.grantor::regrole, x.grantee::regrole, x.privilege_type FROM pg_attribute, aclexplode(attacl) x
	WHERE attrelid = 'v_all'::regclass;
DROP TABLE base;
DROP OWNED BY regress_view_prop2;
CREATE TABLE base (a int, b int, "C" varchar2(10));
GRANT SELECT ON base TO regress_view_prop1;
SELECT * FROM v_all;
SELECT count(*) FROM pg_attribute WHERE attrelid = 'v_all'::regclass AND attacl IS NOT NULL;
DROP USER regress_view_prop2;

-- with other columns, each keeps what belongs to its name
GRANT UPDATE (b) ON v_all TO regress_view_prop1 WITH GRANT OPTION;
COMMENT ON COLUMN v_all."C" IS 'the column C';
CREATE OR REPLACE FORCE VIEW v_all AS SELECT "C", b, 1 AS n FROM base2;
CREATE TABLE base2 (b varchar2(5), "C" int);
GRANT SELECT ON base2 TO regress_view_prop1;
SELECT * FROM v_all;
SELECT attname, attnum, acl, "comment", "default" FROM props WHERE relname = 'v_all' AND attnum IS NOT NULL ORDER BY attnum;

-- the same with a view that is replaced as a whole
DROP TABLE base2;
CREATE OR REPLACE VIEW v_all AS SELECT 1 AS b;
SELECT attname, attnum, acl, "comment", "default" FROM props WHERE relname = 'v_all' AND attnum IS NOT NULL ORDER BY attnum;

-- nothing is left of a view that is dropped while it is invalid
CREATE TABLE base3 (a int);
CREATE VIEW v_drop AS SELECT * FROM base3;
ALTER VIEW v_drop ALTER COLUMN a SET DEFAULT 1;
COMMENT ON COLUMN v_drop.a IS 'column';
GRANT SELECT (a) ON v_drop TO regress_view_prop1;
SELECT 'v_drop'::regclass::oid AS v_drop \gset
DROP TABLE base3;
DROP VIEW v_drop;
SELECT (SELECT count(*) FROM pg_attribute WHERE attrelid = :v_drop) + (SELECT count(*) FROM pg_attrdef WHERE adrelid = :v_drop) +
	(SELECT count(*) FROM pg_description WHERE objoid = :v_drop) + (SELECT count(*) FROM pg_depend WHERE objid = :v_drop OR refobjid = :v_drop) +
	(SELECT count(*) FROM pg_shdepend WHERE objid = :v_drop) AS "left";

-- a view of an extension
CREATE TABLE base4 (a int);
CREATE VIEW v_ext AS SELECT * FROM base4;
ALTER EXTENSION ivorysql_ora ADD VIEW v_ext;
ALTER TABLE base4 ALTER COLUMN a TYPE bigint;
SELECT pg_get_viewdef('v_ext') LIKE 'CREATE FORCE%' AS invalid;
SELECT * FROM v_ext;
SELECT "extension" FROM props WHERE relname = 'v_ext' AND attnum IS NULL;
ALTER EXTENSION ivorysql_ora DROP VIEW v_ext;

RESET search_path;
DROP SCHEMA view_prop CASCADE;
DROP USER regress_view_prop1;
