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

-- also with many marks, whose order doesn't matter if they have different places
SELECT name, CASE WHEN NLSSORT('a' || RPAD(UNISTR('\0301'), 300, UNISTR('\0301')) || RPAD(UNISTR('\0323'), 300, UNISTR('\0323')) || 'b', 'NLS_SORT=' || name)
    = NLSSORT('a' || RPAD(UNISTR('\0323\0301'), 600, UNISTR('\0323\0301')) || 'b', 'NLS_SORT=' || name) THEN 1 END AS same
  FROM (SELECT 'GENERIC_M' AS name FROM dual UNION ALL SELECT 'DANISH_M' FROM dual UNION ALL SELECT 'BINARY_AI' FROM dual) n ORDER BY name;

-- Lines of the files CollationTest_SHIFTED_SHORT.txt and CollationTest_NON_IGNORABLE_SHORT.txt
-- of Unicode 12.1 (https://www.unicode.org/Public/UCA/12.1.0/CollationTest.zip), whose keys must
-- not decrease.  To run all of them, load the strings with their line numbers into this table,
-- except those with a surrogate or U+0000, which a string can't have.
CREATE TABLE regress_conform (sort varchar2(60), line int, s varchar2(200));
INSERT INTO regress_conform SELECT 'UCA1210_DUCET', level, REGEXP_SUBSTR(UNISTR(
    '\1B5E\003F|\2295\0021|\27C9\0021|\4DCB\0021|\135E\003F|\33FE\0021|\0387\0061|\27F9\0061|\09FD\0041|\2A7F'
    || '\0041|\0659\0041|\22B4\0062|\4DF5\0062|\FF45\0061|\A7B0\0021|\0050\0307\0334|\1D7E\0021|\1F14\0334|\2C82'
    || '\003F|\04B1\0062|\10F8\003F|\FB68\0041|\FC38\003F|\0791\0061|\1323\0061|\0A90\0061|\0D48\0041|\0E42\0E12'
    || '\0062|\0EC4\0E98\003F|\AA9F\0041|\A849\0062|\106F\0021|\19B6\0001\1981\0061|\18A2\0021|\148E\0041|\1630\0041|'
    || '\A5A1\0041|\1156\0061|\3310\0062|\A007\0062|\A1B1\0062|\A35B\0062|\2F0A\0062|\2F6D\0062|\340A\0062|\35B4'
    || '\0062|\375E\0062|\3908\0062|\3AB2\0062|\3C5B\0062|\3E05\0062|\3FAF\0062|\4157\0062|\4301\0062|\44AB\0062|'
    || '\4655\0062|\47FF\0062|\49A9\0062|\4B53\0062|\4CFD\0062'),
  '[^|]+', 1, level) FROM dual CONNECT BY level <= 60;
INSERT INTO regress_conform SELECT 'UCA1210_DUCET_S4_VN_BN_NY_EN_FN_HN_DN_MN', level, REGEXP_SUBSTR(UNISTR(
    '\2004\0021|\073F\003F|\3019\0021|\19E0\0061|\22B1\0061|\252F\0062|\26E8\0062|\29E4\0062|\2B98\0061|\4DEE'
    || '\0061|\24F5\0041|\0668\0041|\20E9\0061|\0238\003F|\006A\0021|\020E\0061|\00DA\003F|\1FB8\0021|\1F61\0342\0345'
    || '\0334|\04E9\0308\0334|\10B3\0061|\0755\0041|\FED2\003F|\0860\0061|\12EA\0061|\0A38\0A3C\0334|\0D0E\0062|\0E41'
    || '\0E07\0062|\0EC3\0EDF\003F|\AABC\AA93\0041|\1C04\0062|\100C\0021|\19B7\19A3\0021|\A9B4\0061|\144B\0041|\15ED'
    || '\0041|\A562\0041|\1136\003F|\3048\0061|\31A7\0062|\A18D\0062|\A337\0062|\3281\003F|\F933\0062|\340A\0062|'
    || '\35B4\0062|\375E\0062|\3908\0062|\3AB2\0062|\3C5B\0062|\3E05\0062|\3FAF\0062|\4157\0062|\4301\0062|\44AB'
    || '\0062|\4655\0062|\47FF\0062|\49A9\0062|\4B53\0062|\4CFD\0062'),
  '[^|]+', 1, level) FROM dual CONNECT BY level <= 60;
SELECT sort, COUNT(s) AS lines, COUNT(CASE WHEN k < before THEN 1 END) AS faults
  FROM (SELECT sort, s, k, LAG(k) OVER (PARTITION BY sort ORDER BY line) AS before
    FROM (SELECT sort, line, s, NLSSORT(s, 'NLS_SORT=' || sort) AS k FROM regress_conform) x) y GROUP BY sort ORDER BY sort;
DROP TABLE regress_conform;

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
