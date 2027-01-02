--
-- NLS_SORT in REGEXP_LIKE, REGEXP_INSTR, REGEXP_SUBSTR, REGEXP_REPLACE and
-- REGEXP_COUNT, with each value of NLS_COMP
--
SET client_min_messages = error;	-- not every database has a binary locale
CREATE TABLE regress_regexp (c varchar2(4));
INSERT INTO regress_regexp VALUES ('a'), ('A'), ('ä'), ('Ä'), ('b'), ('B'), ('c'), ('C'), ('ç'), ('d'), ('e'), ('E'), ('é'), ('ñ'), ('o'), ('ö'), ('z'), ('5'), ('-'), ('ω'), ('я');
-- which of these match a pattern
CREATE FUNCTION regress_regexp_f(pattern varchar2, options varchar2 := NULL) RETURN varchar2 AS
  result varchar2(200);
BEGIN
  SELECT LISTAGG(c, '') WITHIN GROUP (ORDER BY ASCII(c)) INTO result FROM regress_regexp WHERE REGEXP_LIKE(c, '^' || pattern || '$', options);
  RETURN result;
EXCEPTION
  WHEN others THEN RETURN SQLERRM;
END;
/
CREATE PROCEDURE regress_regexp_show(options varchar2 := NULL) IS
  TYPE names IS TABLE OF varchar2(40);
  patterns names := names('e', '[ae]', '[^ae]', '[a-c]', '[A-C]', '[a-Z]', '[Z-a]', '[c-a]', '[0-9]');
  sorts names := names('BINARY', 'BINARY_CI', 'BINARY_AI', 'GERMAN', 'GERMAN_CI', 'GERMAN_AI', 'GENERIC_M', 'GENERIC_M_CI', 'GENERIC_M_AI', 'UCA1210_DUCET_S3_VN_BN_NY_EN_FN_HN_DN_MN');
  result varchar2(200);
  last_result varchar2(200);
  used varchar2(200);
BEGIN
  FOR p IN 1 .. patterns.COUNT LOOP
    used := NULL;
    FOR s IN 1 .. sorts.COUNT LOOP
      EXECUTE IMMEDIATE 'ALTER SESSION SET NLS_SORT = ' || sorts(s);
      result := regress_regexp_f(patterns(p), options);
      IF NLSSORT(result, 'NLS_SORT=BINARY') <> NLSSORT(last_result, 'NLS_SORT=BINARY') THEN
        RAISE INFO '% finds % with %', patterns(p), last_result, used;
        used := NULL;
      END IF;
      used := used || CASE WHEN used IS NOT NULL THEN ', ' END || SUBSTR(sorts(s), 1, 16);
      last_result := result;
    END LOOP;
    RAISE INFO '% finds % with %', patterns(p), result, used;
    last_result := NULL;
  END LOOP;
END;
/
CALL regress_regexp_show();
-- c switches off the suffix of the sort, and i adds it
CALL regress_regexp_show('c');
CALL regress_regexp_show('i');

-- the other functions
ALTER SESSION SET NLS_SORT = BINARY_CI;
SELECT REGEXP_INSTR('xaBc', 'b') AS i3, REGEXP_SUBSTR('xaBc', '[a-b]+') AS "aB", REGEXP_REPLACE('xaBcb', 'b', '-') AS "xa-c-", REGEXP_COUNT('aBbéÉ', 'b', 1) AS n2, REGEXP_COUNT('aBbéÉ', 'é', 1) AS n2 FROM dual;
SELECT REGEXP_INSTR('xaBc', 'b', 1, 1, 0, 'c') AS i0, REGEXP_SUBSTR('xaBc', '[a-b]+', 1, 1, 'c') AS "a", REGEXP_REPLACE('xaBcb', 'b', '-', 1, 0, 'c') AS "xaBc-", REGEXP_COUNT('aBb', 'b', 1, 'c') AS n1,
  REGEXP_COUNT('aBb', 'b', 1, 'ci') AS n2, REGEXP_COUNT('aBb', 'b', 1, 'ic') AS n1 FROM dual;
ALTER SESSION SET NLS_SORT = GENERIC_M_AI NLS_COMP = LINGUISTIC;
SELECT REGEXP_INSTR('xaÉc', 'e') AS i3, REGEXP_SUBSTR('xaÉc', '[a-e]+') AS "aÉc", REGEXP_REPLACE('xÉcé', 'e', '-') AS "x-c-", REGEXP_COUNT('aEeéÉ', 'é', 1) AS n4 FROM dual;
-- a class doesn't ignore the case
SELECT REGEXP_LIKE('a', '[[:lower:]]') AS t, REGEXP_LIKE('A', '[[:lower:]]') AS f, REGEXP_LIKE('A', '[[:lower:]A-C]') AS t FROM dual;
-- back references
SELECT REGEXP_SUBSTR('xeÉy', '(e)\1') AS "eÉ", REGEXP_SUBSTR('xeÉy', '(e)\1', 1, 1, 'c') AS n FROM dual;
ALTER SESSION SET NLS_SORT = BINARY_CI;
SELECT REGEXP_SUBSTR('xeÉy', '(e)\1') AS n, REGEXP_SUBSTR('xeEy', '(e)\1') AS "eE" FROM dual;
ALTER SESSION SET NLS_SORT = GERMAN;
SELECT REGEXP_SUBSTR('xeEy', '(e)\1') AS n, REGEXP_SUBSTR('xeEy', '(e)\1', 1, 1, 'i') AS "eE" FROM dual;

-- a compiled pattern doesn't stay when the sort changes, nor does a plan
PREPARE regress_regexp_p AS SELECT COUNT(*) AS n FROM regress_regexp WHERE REGEXP_LIKE(c, '[a-c]');
EXPLAIN (ANALYZE, COSTS OFF, TIMING OFF, SUMMARY OFF, BUFFERS OFF) EXECUTE regress_regexp_p;
ALTER SESSION SET NLS_SORT = BINARY;
EXPLAIN (ANALYZE, COSTS OFF, TIMING OFF, SUMMARY OFF, BUFFERS OFF) EXECUTE regress_regexp_p;
DEALLOCATE regress_regexp_p;

-- what belongs to a table doesn't follow the session
ALTER SESSION SET NLS_SORT = BINARY_CI;
CREATE DOMAIN regress_regexp_d AS varchar2(4) CHECK (REGEXP_LIKE(VALUE, '[0-9a-c]'));
CREATE TABLE regress_regexp_t (id int, c varchar2(10) CHECK (REGEXP_LIKE(c, '^[a-z]')), g varchar2(10) GENERATED ALWAYS AS (REGEXP_SUBSTR(c, '[a-c]+')) STORED, d regress_regexp_d);
INSERT INTO regress_regexp_t (id, c, d) VALUES (1, 'abc', 'a'), (2, 'xaB', '1');
INSERT INTO regress_regexp_t (id, c, d) VALUES (3, 'ABC', 'a');
INSERT INTO regress_regexp_t (id, c, d) VALUES (3, 'abc', 'B');
ALTER SESSION SET NLS_SORT = GERMAN_AI;
INSERT INTO regress_regexp_t (id, c, d) VALUES (3, 'xabä', 'a'), (4, 'bÄ', 'a');
INSERT INTO regress_regexp_t (id, c, d) VALUES (5, 'ä', 'a');
SELECT id, c, g FROM regress_regexp_t ORDER BY id;

-- sessions with another sort don't use an index on such a function
CREATE INDEX regress_regexp_i ON regress_regexp_t (REGEXP_SUBSTR(c, '[a-c]+'));
\d regress_regexp_i
SET enable_seqscan = off;
SET enable_bitmapscan = off;
EXPLAIN (COSTS OFF) SELECT id FROM regress_regexp_t WHERE REGEXP_SUBSTR(c, '[a-c]+') = 'abä';
SELECT id FROM regress_regexp_t WHERE REGEXP_SUBSTR(c, '[a-c]+') = 'abä';
ALTER SESSION SET NLS_SORT = BINARY;
EXPLAIN (COSTS OFF) SELECT id FROM regress_regexp_t WHERE REGEXP_SUBSTR(c, '[a-c]+') = 'ab';
SELECT id FROM regress_regexp_t WHERE REGEXP_SUBSTR(c, '[a-c]+') = 'ab';
SELECT id FROM regress_regexp_t WHERE REGEXP_SUBSTR(c, '[a-c]+') = 'abä';
RESET enable_seqscan;
RESET enable_bitmapscan;

-- nor do policies and views with security_barrier
CREATE USER regress_regexp_u;
GRANT SELECT ON regress_regexp_t TO regress_regexp_u;
CREATE POLICY regress_regexp_rows ON regress_regexp_t USING (REGEXP_LIKE(c, '^[a-c]+$'));
ALTER TABLE regress_regexp_t ENABLE ROW LEVEL SECURITY;
CREATE VIEW regress_regexp_b WITH (security_barrier) AS SELECT id, c FROM regress_regexp_t WHERE REGEXP_LIKE(c, '^[a-c]+$');
ALTER SESSION SET NLS_SORT = BINARY_AI NLS_COMP = LINGUISTIC;
SELECT id, c FROM regress_regexp_b ORDER BY id;
SET ROLE regress_regexp_u;
SELECT id, c FROM regress_regexp_t ORDER BY id;
ALTER SESSION SET NLS_COMP = BINARY;
SELECT id, c FROM regress_regexp_t ORDER BY id;
RESET ROLE;
DROP VIEW regress_regexp_b;

-- COLLATE comes first, and the operators of PostgreSQL stay as they are
ALTER SESSION SET NLS_SORT = BINARY_CI;
SELECT REGEXP_LIKE('A' COLLATE pg_catalog."C", 'a') AS f, 'A' ~ 'a' AS f, 'A' ~ '[a-z]' AS f FROM dual;
CREATE VIEW regress_regexp_v AS SELECT REGEXP_COUNT('aA', 'a', 1) AS n FROM dual;
SELECT pg_get_viewdef('regress_regexp_v') AS def FROM dual;
SELECT n AS n2 FROM regress_regexp_v;
ALTER SESSION SET NLS_SORT = BINARY NLS_COMP = BINARY;
SELECT n AS n1 FROM regress_regexp_v;

-- a range of characters that the sorts don't order
ALTER SESSION SET NLS_SORT = GERMAN_CI;
SELECT REGEXP_COUNT('中文abcäÖ', '[一-龥]', 1) AS n2, REGEXP_COUNT('中文', '中', 1) AS n1, REGEXP_COUNT('aÄ中-', '[^一-龥]', 1) AS n3 FROM dual;

ALTER SESSION SET NLS_SORT = BINARY;
DROP VIEW regress_regexp_v;
DROP TABLE regress_regexp, regress_regexp_t;
DROP DOMAIN regress_regexp_d;
DROP USER regress_regexp_u;
DROP PROCEDURE regress_regexp_show(varchar2);
DROP FUNCTION regress_regexp_f(varchar2, varchar2);
