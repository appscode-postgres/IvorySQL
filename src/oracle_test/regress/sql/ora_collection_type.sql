--
-- Collection types: CREATE TYPE ... AS TABLE OF and AS VARRAY(n) OF,
-- TABLE(), MULTISET, COLLECT, MEMBER OF
--
CREATE SCHEMA coll;
SET search_path = coll;
SET client_min_messages = warning;

-- The types
CREATE TYPE nt AS TABLE OF NUMBER;
/
CREATE TYPE names IS TABLE OF VARCHAR2(5) NOT NULL;
CREATE TYPE va AS VARRAY(3) OF VARCHAR2(5);
CREATE TYPE vd AS VARYING ARRAY(2) OF DATE;
CREATE TYPE ob AS OBJECT (a NUMBER, b VARCHAR2(10));
/
CREATE TYPE obt AS TABLE OF ob;
CREATE TYPE nested AS TABLE OF nt;
SELECT typname, typcollkind, typcolllimit, typcollnotnull,
       format_type(typbasetype, typtypmod) AS base
  FROM pg_type WHERE typnamespace = 'coll'::regnamespace AND typcollkind <> 'n'
  ORDER BY typname COLLATE "C";

-- Errors
CREATE TYPE nt AS TABLE OF DATE;
CREATE TYPE bad AS VARRAY(0) OF NUMBER;
CREATE TYPE bad AS TABLE OF nosuch;
CREATE TYPE bad AS TABLE OF NUMBER[];
CREATE TYPE bad AS TABLE OF RECORD;
CREATE TYPE bad AS TABLE OF bad;
CREATE FUNCTION nt RETURN NUMBER IS BEGIN RETURN 1; END;
/
CREATE FUNCTION fn RETURN NUMBER IS BEGIN RETURN 1; END;
/
CREATE TYPE fn AS TABLE OF NUMBER;
ALTER DOMAIN va DROP CONSTRAINT va_check;
ALTER DOMAIN nt ADD CHECK (VALUE IS NOT NULL);

-- Constructors
SELECT nt(1, 2.5, NULL), nt(), nt(7), va('a', 'b'), obt(ob(1, 'x'), ob(2, 'y')),
       coll.nt(3), nested(nt(1), nt(2, 3)) FROM dual;
SELECT va('a', 'b', 'c', 'd') FROM dual;
SELECT va('too long') FROM dual;
SELECT names('a', NULL) FROM dual;
SELECT nt(DATE '2020-01-01') FROM dual;

-- TABLE()
SELECT * FROM TABLE(nt(3, 1, 2)) ORDER BY 1;
SELECT COLUMN_VALUE FROM TABLE(nt(3, 1, 2)) WHERE COLUMN_VALUE > 1;
SELECT t.COLUMN_VALUE, ROWNUM FROM TABLE(nt(3, 1, 2)) t;
SELECT * FROM TABLE(obt(ob(1, 'x'), ob(2, 'y')));
SELECT t.b, t.a, VALUE(t) FROM TABLE(obt(ob(1, 'x'), ob(2, 'y'))) t;
SELECT * FROM TABLE(nt(1, 2)) a JOIN TABLE(nt(2, 3)) b ON a.COLUMN_VALUE = b.COLUMN_VALUE;
SELECT * FROM TABLE(nt());
SELECT * FROM TABLE(CAST(NULL AS nt));
SELECT * FROM TABLE(3);

-- Columns
CREATE TABLE tab (id NUMBER, n nt DEFAULT nt(0), o obt, v va)
  NESTED TABLE n STORE AS n_store NESTED TABLE o STORE AS o_store RETURN AS VALUE;
CREATE TABLE bad (id NUMBER, v va) NESTED TABLE id STORE AS x;
CREATE TABLE bad (id NUMBER, v va) NESTED TABLE v STORE AS x;
CREATE TABLE bad (id NUMBER, v va) NESTED TABLE nosuch STORE AS x;

-- NESTED TABLE ... STORE AS for attributes, for nested tables in the elements, and
-- in other places
CREATE TYPE deep_item AS OBJECT (k NUMBER, c nt);
CREATE TYPE deep_items AS TABLE OF deep_item;
CREATE TYPE deep_obj AS OBJECT (id NUMBER, t nt, m deep_items, v va);
CREATE TYPE deep_outer AS OBJECT (n NUMBER, o deep_obj);
CREATE TABLE deep1 (id NUMBER, x deep_obj) NESTED TABLE x.t STORE AS deep1_t
  NESTED TABLE x.m STORE AS deep1_m (NESTED TABLE c STORE AS deep1_c);
INSERT INTO deep1 VALUES (1, deep_obj(1, nt(1, 2), deep_items(deep_item(5, nt(3)), deep_item(6, nt())), va('v')));
SELECT d.id, c.COLUMN_VALUE FROM deep1 d, TABLE(d.x.t) c ORDER BY 1, 2;
SELECT d.id, m.k, c.COLUMN_VALUE FROM deep1 d, TABLE(d.x.m) m, TABLE(m.c) c;
CREATE TABLE deep2 (o deep_outer, n nested) NESTED TABLE O.o.T STORE AS deep2_t RETURN AS VALUE
  NESTED TABLE o.o.m STORE AS deep2_m (NESTED TABLE c STORE AS deep2_c RETURN VALUE) RETURN AS VALUE
  NESTED TABLE n STORE AS deep2_n (NESTED TABLE COLUMN_VALUE STORE AS deep2_v);
CREATE TABLE deep3 OF deep_obj NESTED TABLE t STORE AS deep3_t
  NESTED TABLE m STORE AS deep3_m (TABLESPACE pg_default NESTED TABLE c STORE AS deep3_c);
CREATE TABLE deep4 (id NUMBER, n nt) PCTFREE 10
  NESTED TABLE n STORE AS deep4_n PARTITION BY RANGE (id) (PARTITION p1 VALUES LESS THAN (10));
CREATE TABLE IF NOT EXISTS deep7 (id NUMBER, n nt) TABLESPACE pg_default NESTED TABLE n STORE AS deep7_n PCTFREE 10;
CREATE TABLE deep5 NESTED TABLE n STORE AS deep5_n AS SELECT 1 AS id, nt(1, 2) AS n FROM dual;
CREATE TABLE deep6 (id, m) NESTED TABLE m STORE AS deep6_n (NESTED TABLE c STORE AS deep6_c)
  AS SELECT 1, deep_items() FROM dual WITH NO DATA;
ALTER TABLE deep6 ADD (x deep_obj, y nt) NESTED TABLE x.t STORE AS deep6_t NESTED TABLE y STORE AS deep6_y
  NESTED TABLE x.m STORE AS deep6_m (NESTED TABLE c STORE AS deep6_c2);
ALTER TABLE deep6 ADD z nt NESTED TABLE z STORE AS deep6_z;
SELECT * FROM deep5;
SELECT * FROM deep6;
DROP TABLE deep1, deep2, deep3, deep4, deep5, deep7;
CREATE TABLE deep8 (n nt) NESTED TABLE n STORE AS s (TABLESPACE nosuch);
DROP TABLE deep8;
-- what has no storage table to work on
CREATE TABLE bad (n deep_items) NESTED TABLE n STORE AS s ((PRIMARY KEY (nested_table_id, k)) ORGANIZATION INDEX COMPRESS);
CREATE TABLE bad (n deep_items) NESTED TABLE n STORE AS s ((k NOT NULL, UNIQUE (k)) TABLESPACE pg_default);
CREATE TABLE bad (n nt) NESTED TABLE n STORE AS s RETURN AS LOCATOR;
CREATE TABLE bad (n nt) NESTED TABLE n STORE AS s RETURN AS other;
-- each name must be a nested table
CREATE TABLE bad (x deep_obj) NESTED TABLE x STORE AS s;
CREATE TABLE bad (x deep_obj) NESTED TABLE x.id STORE AS s;
CREATE TABLE bad (x deep_obj) NESTED TABLE x.v STORE AS s;
CREATE TABLE bad (x deep_obj) NESTED TABLE x.nosuch STORE AS s;
CREATE TABLE bad (x deep_obj) NESTED TABLE x.t.y STORE AS s;
CREATE TABLE bad (x deep_obj) NESTED TABLE nosuch.t STORE AS s;
CREATE TABLE bad (x deep_obj) NESTED TABLE x.m STORE AS s (NESTED TABLE k STORE AS s2);
CREATE TABLE bad (x deep_obj) NESTED TABLE x.m STORE AS s (NESTED TABLE COLUMN_VALUE STORE AS s2);
CREATE TABLE bad (n nt) NESTED TABLE n STORE AS s (NESTED TABLE COLUMN_VALUE STORE AS s2);
CREATE TABLE bad (n nt) NESTED TABLE COLUMN_VALUE STORE AS s;
CREATE TABLE bad OF deep_obj NESTED TABLE v STORE AS s;
CREATE TABLE bad NESTED TABLE id STORE AS s AS SELECT 1 AS id, nt(1, 2) AS n FROM dual;
ALTER TABLE deep6 ADD bad NUMBER NESTED TABLE bad STORE AS s;
ALTER TABLE deep6 ADD (bad nt) NESTED TABLE z STORE AS s;
CREATE MATERIALIZED VIEW bad NESTED TABLE n STORE AS s AS SELECT nt(1, 2) AS n FROM dual;
DROP TABLE deep6;
DROP TYPE deep_outer;
DROP TYPE deep_obj;
DROP TYPE deep_items;
DROP TYPE deep_item;

INSERT INTO tab VALUES (1, nt(1, 2), obt(ob(1, 'x'), ob(2, 'y')), va('v'));
INSERT INTO tab (id) VALUES (2);
INSERT INTO tab VALUES (3, NULL, obt(), va());
SELECT * FROM tab ORDER BY id;
SELECT t.id, c.COLUMN_VALUE FROM tab t, TABLE(t.n) c ORDER BY 1, 2;
SELECT t.id, c.a, c.b FROM tab t, TABLE(t.o) c ORDER BY 1, 2;
SELECT t.id, c.COLUMN_VALUE FROM tab t LEFT JOIN TABLE(t.n) c ON 1 = 1 ORDER BY 1, 2;
SELECT * FROM TABLE(SELECT n FROM tab WHERE id = 1);
SELECT id, (SELECT COUNT(*) FROM TABLE(t.o)) cnt FROM tab t ORDER BY id;
SELECT id FROM tab t WHERE EXISTS (SELECT 1 FROM TABLE(t.n) WHERE COLUMN_VALUE = 2);
UPDATE tab SET n = nt(7, 8) WHERE id = 2;
SELECT id, n IS EMPTY AS e, n IS NOT EMPTY AS ne, n IS NULL AS isnull, CARDINALITY(n), CARDINALITY(o)
  FROM tab ORDER BY id;

-- MEMBER OF, and comparisons
SELECT id FROM tab WHERE 7 MEMBER OF n;
SELECT id FROM tab WHERE 7 NOT MEMBER OF n;
SELECT id FROM tab WHERE NOT 7 MEMBER OF n;
SELECT CASE WHEN 1 MEMBER OF nt() THEN 'yes' ELSE 'no' END FROM dual;
SELECT nt(1, 2) = nt(2, 1) AS t1, nt(1, 2) <> nt(2, 1) AS f1, nt(1, 2, 2) = nt(1, 1, 2) AS f2,
       nt(1) = nt(1, NULL) AS f3, nt(1, NULL) = nt(NULL, 1) AS n1,
       nt(1, 2) IN (nt(3), nt(2, 1)) AS t2
  FROM dual;
-- as in Oracle, objects need a MAP or ORDER method for this
SELECT obt(ob(1, 'x'), ob(2, 'y')) = obt(ob(2, 'y'), ob(1, 'x')) FROM dual;
SELECT ob(1, 'x') MEMBER OF obt(ob(1, 'x'), ob(2, 'y')) AS m FROM dual;
SELECT nt(2, 1) MEMBER OF nested(nt(3), nt(1, 2)) AS m FROM dual;
SELECT nt(1) < nt(2) FROM dual;
SELECT DISTINCT n FROM tab;
SELECT n FROM tab ORDER BY n;
SELECT n, COUNT(*) FROM tab GROUP BY n;
-- these words are not reserved
CREATE TABLE member (member NUMBER, store NUMBER, varray NUMBER, empty NUMBER);
SELECT member, store, varray, empty FROM member member WHERE NOT member = 1;
DROP TABLE member;

-- CAST(MULTISET()) and COLLECT
SELECT CAST(MULTISET(SELECT id FROM tab ORDER BY id DESC) AS nt) FROM dual;
SELECT CAST(MULTISET(SELECT id, 'n' || id FROM tab ORDER BY id) AS obt) FROM dual;
SELECT CAST(MULTISET(SELECT ob(id, 'z') FROM tab ORDER BY id) AS obt) FROM dual;
SELECT CAST(MULTISET(SELECT id FROM tab WHERE 1 = 0) AS nt) FROM dual;
SELECT t.id, CAST(MULTISET(SELECT COLUMN_VALUE * 2 FROM TABLE(t.n)) AS nt) AS doubled FROM tab t ORDER BY id;
SELECT CAST(MULTISET(SELECT id, id FROM tab) AS nt) FROM dual;
SELECT CAST(MULTISET(SELECT id, id, id FROM tab) AS obt) FROM dual;
SELECT CAST(MULTISET(SELECT 'too long' FROM dual) AS va) FROM dual;
SELECT CAST(MULTISET(SELECT id FROM tab) AS NUMBER) FROM dual;
SELECT CAST(COLLECT(id ORDER BY id DESC) AS nt) FROM tab;
SELECT MOD(id, 2) AS k, CAST(COLLECT(id ORDER BY id) AS nt) AS ids FROM tab GROUP BY MOD(id, 2) ORDER BY k;
SELECT CAST(COLLECT(DISTINCT MOD(id, 2)) AS nt) FROM tab;
SELECT CAST(COLLECT(id) AS nt) FROM tab WHERE 1 = 0;
SELECT CAST(COLLECT(ob(id, 'c') ORDER BY id) AS obt) FROM tab;
SELECT CAST(COLLECT('too long' || id) AS va) FROM tab;
SELECT CAST(MULTISET(SELECT n FROM tab ORDER BY id) AS nested) FROM dual;

-- MULTISET operators and SET()
SELECT nt(1, 2, 2) MULTISET UNION nt(2, 3) AS u, nt(1, 2, 2) MULTISET UNION ALL nt(2, 3) AS ua,
       nt(1, 2, 2, NULL, NULL) MULTISET UNION DISTINCT nt(2, 3) AS ud FROM dual;
SELECT nt(1, 2, 2, NULL, 3) MULTISET EXCEPT nt(2) AS e,
       nt(1, 1, 2, 2, NULL, NULL) MULTISET EXCEPT DISTINCT nt(2) AS ed FROM dual;
SELECT nt(1, 2, 2, NULL, 3) MULTISET INTERSECT nt(2, 2, 2, NULL, NULL) AS i,
       nt(1, 2, 2, NULL, 3) MULTISET INTERSECT DISTINCT nt(2, 2, NULL) AS id FROM dual;
SELECT SET(nt(3, 1, 3, NULL, NULL)) AS s, CAST(NULL AS nt) MULTISET UNION nt(1) AS n FROM dual;
SELECT * FROM TABLE(nt(1, 2) MULTISET UNION nt(3)) WHERE COLUMN_VALUE > 1;
SELECT nt(1) MULTISET UNION nt(2) MULTISET EXCEPT nt(1) AS r FROM dual;

-- Views
CREATE VIEW vw AS
  SELECT t.id, c.COLUMN_VALUE, nt(1, 2) AS arr,
         CAST(MULTISET(SELECT id, 'abc' FROM tab ORDER BY id) AS obt) AS m, n = nt(2, 1) AS eq
    FROM tab t, TABLE(t.n) c WHERE 1 MEMBER OF n;
SELECT * FROM vw ORDER BY 2;
SELECT pg_get_viewdef('vw');
DROP VIEW vw;

-- OR REPLACE keeps the owner and the grants, but not if the type is used
CREATE ROLE regress_coll_user;
CREATE TYPE free AS TABLE OF NUMBER;
GRANT EXECUTE ON free TO regress_coll_user;
CREATE OR REPLACE TYPE free AS VARRAY(2) OF VARCHAR2(3);
SELECT typcollkind, has_type_privilege('regress_coll_user', oid, 'usage') FROM pg_type WHERE typname = 'free';
SELECT free('a') FROM dual;
CREATE OR REPLACE TYPE nt AS TABLE OF NUMBER;
\set VERBOSITY terse
CREATE OR REPLACE TYPE nt AS TABLE OF DATE;
CREATE OR REPLACE TYPE ob AS TABLE OF NUMBER;

-- Privileges: as for an object type, other users need a grant
GRANT USAGE ON SCHEMA coll TO regress_coll_user;
GRANT SELECT ON tab TO regress_coll_user;
CREATE FUNCTION get_nt RETURN nt IS BEGIN RETURN nt(4, 5); END;
/
SET ROLE regress_coll_user;
SELECT nt(1) FROM dual;
SELECT CAST(NULL AS nt) FROM dual;
SELECT CAST(MULTISET(SELECT 1 FROM dual) AS nt) FROM dual;
CREATE TEMP TABLE bad (n nt);
DROP TYPE nt;
SELECT * FROM TABLE(get_nt());
SELECT c.COLUMN_VALUE FROM tab t, TABLE(t.n) c WHERE t.id = 1;
RESET ROLE;
GRANT EXECUTE ON nt TO regress_coll_user;
SET ROLE regress_coll_user;
SELECT nt(1) FROM dual;
RESET ROLE;
REVOKE EXECUTE ON nt FROM regress_coll_user;
SET ROLE regress_coll_user;
SELECT nt(1) FROM dual;
RESET ROLE;

-- Synonyms
CREATE SYNONYM syn FOR coll.nt;
SELECT syn(1, 2), CAST(MULTISET(SELECT 3 FROM dual) AS syn) FROM dual;
DROP SYNONYM syn;

-- PostgreSQL mode can use such types, but not make them
SET ivorysql.compatible_mode = pg;
SELECT ARRAY[1, 2]::nt AS n, '{a,b}'::va AS v;
SELECT '{a,b,c,d}'::va;
CREATE TYPE bad AS TABLE OF int;
SELECT id FROM tab, unnest(n) u WHERE u = 2;
SET ivorysql.compatible_mode = oracle;

DROP TYPE nt;
DROP TYPE nested;
DROP SCHEMA coll CASCADE;
DROP ROLE regress_coll_user;
\set VERBOSITY default
RESET client_min_messages;
RESET search_path;
