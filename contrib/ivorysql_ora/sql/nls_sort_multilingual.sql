--
-- The multilingual sorts of NLS_SORT, whose letters are in nls_uca_rules.txt
--
SET client_min_messages = error;	-- not every database has a binary locale
CREATE TABLE regress_multi (id int, w varchar2(60));
INSERT INTO regress_multi SELECT level, REGEXP_SUBSTR('cote côte coté côté Cote co-op coop CO-OP a1 ab 1a Ωμέγα ωραία анна Яна ёлка שלום 日本 中国 한국 가 ñandu nube nz chico cuna llama luz åben aand æble zebra øl über uber', '[^ ]+', 1, level)
  FROM dual CONNECT BY level <= 34;
CREATE TABLE regress_names (id int, name varchar2(60));
INSERT INTO regress_names VALUES (1, 'GENERIC_M');
INSERT INTO regress_names VALUES (2, 'FRENCH_M');
INSERT INTO regress_names VALUES (3, 'CANADIAN_M');
INSERT INTO regress_names VALUES (4, 'DANISH_M');
INSERT INTO regress_names VALUES (5, 'SPANISH_M');
INSERT INTO regress_names VALUES (6, 'THAI_M');
INSERT INTO regress_names VALUES (7, 'UCA1210_DUCET');
INSERT INTO regress_names VALUES (8, 'UCA1210_CFRENCH');
INSERT INTO regress_names VALUES (9, 'UCA1210_DANISH');
INSERT INTO regress_names VALUES (10, 'UCA1210_SPANISH');
INSERT INTO regress_names VALUES (11, 'UCA0700_TSPANISH');
INSERT INTO regress_names VALUES (12, 'UCA0620_THAI');
SELECT name, LISTAGG(w, ' ') WITHIN GROUP (ORDER BY NLSSORT(w, 'NLS_SORT=' || name), w COLLATE "C") AS words
  FROM regress_names n CROSS JOIN regress_multi GROUP BY n.id, name ORDER BY n.id;

-- blanks and punctuation
CREATE TABLE regress_punct (w varchar2(20));
INSERT INTO regress_punct VALUES ('de luge');
INSERT INTO regress_punct VALUES ('de-luge');
INSERT INTO regress_punct VALUES ('deluge');
INSERT INTO regress_punct VALUES ('de Luge');
INSERT INTO regress_punct VALUES ('deLuge');
INSERT INTO regress_punct VALUES ('demark');
INSERT INTO regress_punct VALUES ('de');
SELECT name, LISTAGG(w, ', ') WITHIN GROUP (ORDER BY NLSSORT(w, 'NLS_SORT=' || name), w COLLATE "C") AS words,
  COUNT(DISTINCT NLSSORT(w, 'NLS_SORT=' || name)) AS keys
  FROM (SELECT 1 AS id, 'GENERIC_M' AS name FROM dual UNION ALL SELECT 2, 'UCA1210_DUCET' FROM dual
    UNION ALL SELECT 3, 'UCA1210_DUCET_S4_VN_BN_NY_EN_FN_HN_DN_MN' FROM dual UNION ALL SELECT 4, 'UCA1210_DUCET_S4_VB_BN_NY_EN_FN_HN_DN_MN' FROM dual
    UNION ALL SELECT 5, 'uca1210_ducet_s3_vs_bn_ny_en_fn_hn_dn_mn' FROM dual UNION ALL SELECT 6, 'UCA1210_DUCET_CI' FROM dual) n CROSS JOIN regress_punct GROUP BY id, name ORDER BY id;

-- _CI and _AI
SELECT CASE WHEN NLSSORT('Côté', 'NLS_SORT=GENERIC_M_CI') = NLSSORT('côTÉ', 'NLS_SORT=GENERIC_M_CI') THEN 1 END AS ci,
  CASE WHEN NLSSORT('Côté', 'NLS_SORT=GENERIC_M_CI') = NLSSORT('cote', 'NLS_SORT=GENERIC_M_CI') THEN 1 END AS ci_accent,
  CASE WHEN NLSSORT('Côté', 'NLS_SORT=GENERIC_M_AI') = NLSSORT('cote', 'NLS_SORT=GENERIC_M_AI') THEN 1 END AS ai,
  CASE WHEN NLSSORT('a', 'NLS_SORT=UCA1210_DUCET_AI') = NLSSORT('a', 'NLS_SORT=UCA1210_DUCET_S1_VS_BN_NY_EN_FN_HN_DN_MN') THEN 1 END AS s1 FROM dual;

-- a letter and its accents are the same in every form, also if other marks are between them
SELECT CASE WHEN NLSSORT(UNISTR('\1EA5'), 'NLS_SORT=GENERIC_M') = NLSSORT(UNISTR('a\0302\0301'), 'NLS_SORT=GENERIC_M') THEN 1 END AS form,
  CASE WHEN NLSSORT(UNISTR('a\0323\030A') || 'b', 'NLS_SORT=DANISH_M') = NLSSORT(UNISTR('\00E5\0323') || 'b', 'NLS_SORT=DANISH_M') THEN 1 END AS between,
  CASE WHEN NLSSORT(UNISTR('\AC00'), 'NLS_SORT=GENERIC_M') = NLSSORT(UNISTR('\1100\1161'), 'NLS_SORT=GENERIC_M') THEN 1 END AS hangul FROM dual;

-- keys don't change
SELECT NLSSORT('Ab-é', 'NLS_SORT=GENERIC_M') AS m, NLSSORT('Ab-é', 'NLS_SORT=UCA1210_DUCET') AS uca FROM dual;
SELECT LENGTH(NLSSORT(RPAD('a', 3000, 'b'), 'NLS_SORT=GENERIC_M')) <= 4000 AS short, NLSSORT(NULL, 'NLS_SORT=GENERIC_M') IS NULL AS none FROM dual;

-- the sort of the session, with a key and with the operators
ALTER SESSION SET NLS_SORT = 'uca1210_ducet_s4_vn_bn_ny_en_fn_hn_dn_mn';
SHOW nls_sort;
SELECT w FROM regress_punct ORDER BY w;
ALTER SESSION SET NLS_SORT = SPANISH_M;
SHOW nls_sort;
SELECT LISTAGG(w, ' ') WITHIN GROUP (ORDER BY w) AS words FROM regress_multi;
CREATE FUNCTION regress_multi_f(s varchar2) RETURN varchar2 IS BEGIN RETURN s; END;
/
SELECT COUNT(*) AS differences FROM (SELECT RANK() OVER (ORDER BY w) AS a, RANK() OVER (ORDER BY regress_multi_f(w)) AS b, regress_multi_f(w) AS f FROM regress_multi) WHERE a <> b;
CREATE INDEX regress_multi_i ON regress_multi (NLSSORT(w, 'NLS_SORT=SPANISH_M'));
SET enable_seqscan = off;
SET enable_sort = off;
EXPLAIN (COSTS OFF) SELECT w FROM regress_multi ORDER BY w;
RESET enable_seqscan;
RESET enable_sort;
\d regress_multi_i
ALTER SESSION SET NLS_SORT = BINARY;

-- a name with a blank
ALTER SESSION SET NLS_SORT = 'CANADIAN FRENCH';
SHOW nls_sort;
SELECT CASE WHEN NLSSORT('côte', 'NLS_SORT = ''Canadian French'' ') = NLSSORT('côte', 'NLS_SORT=CANADIAN_M') THEN 1 END AS same FROM dual;
ALTER SESSION SET NLS_SORT = BINARY;

-- not supported
SELECT NLSSORT('a', 'NLS_SORT=JAPANESE_M') FROM dual;
SELECT NLSSORT('a', 'NLS_SORT=UCA1210_DUCET_S4_VS_BY_NY_EN_FN_HN_DN_MN') FROM dual;
SELECT NLSSORT('a', 'NLS_SORT=UCA1210_DUCET_S5_VS_BN_NY_EN_FN_HN_DN_MN') FROM dual;
SELECT NLSSORT('a', 'NLS_SORT=UCA1210_DUCET_S4') FROM dual;
SELECT sys._ora_sort_key('a', 106) FROM dual;
SELECT sys._ora_sort_key('a', 100 + 4096 * 12) FROM dual;
ALTER SESSION SET NLS_SORT = SCHINESE_PINYIN_M;

DROP TABLE regress_multi, regress_names, regress_punct;
DROP FUNCTION regress_multi_f(varchar2);
