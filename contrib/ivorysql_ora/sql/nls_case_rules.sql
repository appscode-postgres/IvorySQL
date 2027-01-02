--
-- NLS_UPPER, NLS_LOWER and NLS_INITCAP with the rules of extended sorts
--
SELECT NLS_UPPER('große') AS plain, NLS_UPPER('große', 'NLS_SORT = XGerman') AS xgerman,
  NLS_UPPER('große', 'NLS_SORT = German') AS german, NLS_UPPER('GROßE Maß', 'NLS_SORT=XSWISS_CI') AS swiss,
  NLS_LOWER('GROSSE', 'NLS_SORT=XGERMAN') AS lower, NLS_INITCAP('große STRAßE', 'NLS_SORT=XGERMAN') AS initcap FROM dual;
SELECT NLS_INITCAP('ijsland') AS plain, NLS_INITCAP('ijsland', 'NLS_SORT = XDutch') AS xdutch,
  NLS_INITCAP('DIJK IJZER vrijheid ij i j', 'NLS_SORT=XDUTCH') AS words, NLS_INITCAP('ijsland', 'NLS_SORT=DUTCH') AS dutch,
  NLS_UPPER('ijsland', 'NLS_SORT=XDUTCH') AS upper, NLS_LOWER('IJsland', 'NLS_SORT=XDUTCH') AS lower FROM dual;
SELECT NLS_UPPER('istanbul ılık', 'NLS_SORT=XTURKISH') AS upper, NLS_LOWER('ISPARTA İZMİR', 'NLS_SORT=XTURKISH') AS lower,
  NLS_INITCAP('istanbul ISPARTA İZMİR ılık (iki) 1i', 'NLS_SORT=XTURKISH') AS initcap FROM dual;
SELECT NLS_UPPER('istanbul ß', 'NLS_SORT=TURKISH') AS turkish, NLS_UPPER('istanbul ß', 'NLS_SORT=XTURKISH') AS xturkish,
  NLS_UPPER('istanbul ß', 'NLS_SORT=XAZERBAIJANI') AS xazerbaijani FROM dual;
-- the letters with an accent don't depend on the locale of the database
SELECT NLS_UPPER('été àß ǆ ω', 'NLS_SORT=XGERMAN') AS upper, NLS_LOWER('ÉTÉ ÀẞǄ Ω', 'NLS_SORT=XGERMAN') AS lower, NLS_INITCAP('éTÉ àß ǆ ωΩ ßa', 'NLS_SORT=XGERMAN') AS initcap FROM dual;
-- the other sorts have none
SELECT NLS_UPPER('straße ij i', 'NLS_SORT=XSPANISH') AS a, NLS_UPPER('straße ij i', 'NLS_SORT=BINARY_CI') AS b, NLS_UPPER('straße ij i', 'NLS_SORT=GENERIC_M') AS c FROM dual;
SELECT x.name FROM v$nls_valid_values v, LATERAL (SELECT v.value::text AS name) x
  WHERE v.parameter = 'SORT' AND NLS_UPPER('ß', 'NLS_SORT=' || v.value) <> NLS_UPPER('ß') ORDER BY x.name COLLATE pg_catalog."C";
SELECT NLS_UPPER('a', 'NLS_SORT=XKLINGON') FROM dual;
SELECT NLS_UPPER('a', 'XGERMAN') FROM dual;
SELECT NLS_UPPER(NULL, 'NLS_SORT=XGERMAN') AS n, NLS_UPPER('', 'NLS_SORT=XGERMAN') AS e, NLS_UPPER('ß', NULL) AS p FROM dual;

-- without the argument, the sort of the session decides
CREATE TABLE regress_case (id int, w varchar2(20), c clob);
INSERT INTO regress_case VALUES (1, 'GROSSE', 'ß');
INSERT INTO regress_case VALUES (2, 'Große', 'ijs');
INSERT INTO regress_case VALUES (3, 'große', 'ii');
CREATE INDEX regress_case_1 ON regress_case (NLS_UPPER(w));
CREATE INDEX regress_case_2 ON regress_case (NLS_UPPER(w, 'NLS_SORT = XGERMAN'));
CREATE FUNCTION regress_upper(w varchar2) RETURN varchar2 IS
BEGIN
  RETURN NLS_UPPER(w) || ' ' || NLS_INITCAP(w);
END;
/
CREATE VIEW regress_case_v AS SELECT id, NLS_UPPER(w) AS u FROM regress_case;
CREATE PROCEDURE regress_case_p IS
  n number;
BEGIN
  SELECT COUNT(*) INTO n FROM regress_case WHERE NLS_UPPER(w) = 'GROSSE';
  RAISE NOTICE '% rows', n;
END;
/
CALL regress_case_p();
SELECT regress_upper('ß ij i') FROM dual;
ALTER SESSION SET NLS_SORT = XGERMAN;
CALL regress_case_p();
SELECT regress_upper('ß ij i') FROM dual;
SELECT * FROM regress_case_v ORDER BY id;
SELECT id, NLS_UPPER(c) AS u FROM regress_case ORDER BY id;
SELECT NLS_UPPER('ß') || UPPER('ß') AS both FROM dual;
SET enable_seqscan = off;
EXPLAIN (COSTS OFF) SELECT id FROM regress_case WHERE NLS_UPPER(w, 'NLS_SORT = XGERMAN') = 'GROSSE';
SELECT id FROM regress_case WHERE NLS_UPPER(w, 'NLS_SORT = XGERMAN') = 'GROSSE' ORDER BY id;
RESET enable_seqscan;
ALTER SESSION SET NLS_SORT = XDUTCH;
SELECT regress_upper('ß ij i') FROM dual;
ALTER SESSION SET NLS_SORT = XTURKISH_AI;
SELECT regress_upper('ß ij i') FROM dual;
ALTER SESSION SET NLS_SORT = GERMAN;
SELECT regress_upper('ß ij i') FROM dual;
ALTER SESSION SET NLS_SORT = XGERMAN;
SELECT pg_get_indexdef('regress_case_1'::regclass) AS without, pg_get_indexdef('regress_case_2'::regclass) AS with_sort FROM dual;
SELECT pg_get_viewdef('regress_case_v'::regclass) AS definition FROM dual;
-- but not about the rows that a policy lets through
CREATE ROLE regress_case_user;
GRANT SELECT ON regress_case TO regress_case_user;
ALTER TABLE regress_case ENABLE ROW LEVEL SECURITY;
CREATE POLICY regress_case_policy ON regress_case USING (NLS_UPPER(w) = 'GROSSE');
SET ROLE regress_case_user;
SELECT id, NLS_UPPER(w) AS u FROM regress_case ORDER BY id;
RESET ROLE;
RESET NLS_SORT;
DROP PROCEDURE regress_case_p;
DROP VIEW regress_case_v;
DROP FUNCTION regress_upper;
DROP TABLE regress_case;
DROP ROLE regress_case_user;
