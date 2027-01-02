--
-- The linguistic sorts of NLS_SORT, whose letters are in nls_sort_rules.txt
--
SET client_min_messages = error;	-- not every database has a binary locale
CREATE TABLE regress_sorts (name varchar2(30), words varchar2(400));
INSERT INTO regress_sorts VALUES ('WEST_EUROPEAN', 'Zug zug Äpfel Apfel apfel ähre straße strasse œuvre ofen œil ñandu nein 1a a1');
INSERT INTO regress_sorts VALUES ('XWEST_EUROPEAN', 'œuvre ofen œil oder straße strasse strand æon adler afrika');
INSERT INTO regress_sorts VALUES ('XGERMAN', 'maße masse mast Maß über unter ufer');
INSERT INTO regress_sorts VALUES ('GERMAN_DIN', 'Müller Muller Mueller Mutter');
INSERT INTO regress_sorts VALUES ('XGERMAN_DIN', 'Müller Muller Mueller Mutter Göthe Goethe Gotha');
INSERT INTO regress_sorts VALUES ('XGERMAN_S', 'maße MASZ masse mast MAẞE MASSE');
INSERT INTO regress_sorts VALUES ('XGERMAN_DIN_S', 'maße MASZ masse mast MAẞE MASSE Müller Mueller');
INSERT INTO regress_sorts VALUES ('SWISS', 'zürich zug masse maße mast');
INSERT INTO regress_sorts VALUES ('XSWISS', 'zürich zug masse maße mast');
INSERT INTO regress_sorts VALUES ('XFRENCH', 'côté côte coté cote œuf ogre oeil');
INSERT INTO regress_sorts VALUES ('ITALIAN', 'città cibo però pera perù');
INSERT INTO regress_sorts VALUES ('SPANISH', 'ñu nube nz oso chico cuna llama luz Ñandú Ícaro Ignacio Irene');
INSERT INTO regress_sorts VALUES ('XSPANISH', 'ñu nube nz oso chico cuna llama luz CHICO Chico dos');
INSERT INTO regress_sorts VALUES ('CATALAN', 'çanta cel cotó ela');
INSERT INTO regress_sorts VALUES ('XCATALAN', 'llum lot luna çanta');
INSERT INTO regress_sorts VALUES ('DANISH', 'åben æble øl zebra aand Ø ø abe þing thy tid');
INSERT INTO regress_sorts VALUES ('XDANISH', 'åben æble øl zebra aand abe Aarhus Århus');
INSERT INTO regress_sorts VALUES ('NORWEGIAN', 'åre ære øre zoo ape');
INSERT INTO regress_sorts VALUES ('SWEDISH', 'öl ärta ål zon adam vit wok x ü y z');
INSERT INTO regress_sorts VALUES ('FINNISH', 'öljy äiti åbo zorro aamu þ zz ŋa nb na');
INSERT INTO regress_sorts VALUES ('ICELANDIC', 'þú ær ör ást at áður eð ed é ef zeta Írland iðn íz');
INSERT INTO regress_sorts VALUES ('DUTCH', 'ijs ik yoga idee');
INSERT INTO regress_sorts VALUES ('XDUTCH', 'ijs ik yoga idee zee xi IJssel');
INSERT INTO regress_sorts VALUES ('POLISH', 'łoś lot luz ćma cud cena żaba źle zupa ósmy oko osa');
INSERT INTO regress_sorts VALUES ('CZECH', 'čas cena chata hora had ikona řeka rok škola sova žena zub');
INSERT INTO regress_sorts VALUES ('XCZECH', 'čas cena chata hora had ikona řeka rok škola sova žena zub Chata');
INSERT INTO regress_sorts VALUES ('SLOVAK', 'äs az auto bok ôsmy oz pes');
INSERT INTO regress_sorts VALUES ('XSLOVAK', 'džem dzban duša chata hora ikona');
INSERT INTO regress_sorts VALUES ('SLOVENIAN', 'čaj cena ćevap dan đak šola sol žaba zob');
INSERT INTO regress_sorts VALUES ('XSLOVENIAN', 'čaj cena ćevap dan đak maße masse mast');
INSERT INTO regress_sorts VALUES ('CROATIAN', 'džep dan dva đak ljeto luk njiva nos');
INSERT INTO regress_sorts VALUES ('XCROATIAN', 'džep dan dva đak ljeto luk njiva nos');
INSERT INTO regress_sorts VALUES ('HUNGARIAN', 'öröm orom ősz ozora üveg uzsonna űr cukor csak');
INSERT INTO regress_sorts VALUES ('XHUNGARIAN', 'cukor csak citrom dal gyors gzip szép suta tyúk tuba zseb zug');
INSERT INTO regress_sorts VALUES ('ROMANIAN', 'ână ăla az apa bun în iz sus șase țap tu');
INSERT INTO regress_sorts VALUES ('ESTONIAN', 'šokk suvi zoo žanr taevas õun ära öö üks vesi x');
INSERT INTO regress_sorts VALUES ('LATVIAN', 'āda auto čau cena ēna eža ģimene gads iela yoga īss jā ķīna kaķis āzis ābele azote Īle Ila Izaks');
INSERT INTO regress_sorts VALUES ('LITHUANIAN', 'yla ilgas į jau čia cukrus šuo sodas žmogus zoo ėda ęda eda ėdb eza ūsas ųsas usas uza ýa yb ia ib');
INSERT INTO regress_sorts VALUES ('TURKISH', 'ılık Irmak ince İzmir hava jale çay cuma göz ğ gün öküz oya şeker su üzüm uzun');
INSERT INTO regress_sorts VALUES ('XTURKISH', 'ılık Irmak ince İzmir hava jale');
INSERT INTO regress_sorts VALUES ('AZERBAIJANI', 'əsas ev fil xəbər hava ışıq qara kitab lalə');
INSERT INTO regress_sorts VALUES ('XAZERBAIJANI', 'əsas ev fil xəbər hava');
INSERT INTO regress_sorts VALUES ('RUSSIAN', 'ёлка елка ель жук яма Анна анна zebra йод икра ўсе усы ґа га гб да');
INSERT INTO regress_sorts VALUES ('UKRAINIAN', 'ґанок гора дім є ель їжак іній икс йод');
INSERT INTO regress_sorts VALUES ('BULGARIAN', 'ябълка ъгъл щъркел вода');
INSERT INTO regress_sorts VALUES ('GREEK', 'άλφα αλφα βήτα Ωμέγα ωμέγα σας σασ τέλος υα ϋα ΰα ύβ ταΐζω ταιζω ταα');
INSERT INTO regress_sorts VALUES ('HEBREW', 'שלום אבא מלך מלכה בית');
INSERT INTO regress_sorts VALUES ('ARABIC', 'ياسر أحمد باب آدم كتاب سلمى إبراهيم ٣ 2 تب ةا تا ىب يا');
INSERT INTO regress_sorts VALUES ('BENGALI', 'কলম আম বই ইলিশ কাক ড়ক ডখ ডক ৰ ৱ র ল শ');
INSERT INTO regress_sorts VALUES ('THAI_DICTIONARY', 'เกม กา แก ขา ไก่ กิน เขา ก้าง กาง');
INSERT INTO regress_sorts VALUES ('VIETNAMESE', 'mạ mã má mả mà ma mă mâ đa da dz ơn ôn on ưa ua một mua mốt môt mật mặt mạt Việt viet vua va');
INSERT INTO regress_sorts VALUES ('INDONESIAN', 'buku apa Apa');
INSERT INTO regress_sorts VALUES ('MALAY', 'buku apa Apa');
INSERT INTO regress_sorts VALUES ('LATIN', 'ünus unus vir');

CREATE VIEW regress_sort_words AS SELECT name, regexp_split_to_table(words, ' ') AS w FROM regress_sorts;
SELECT name, LISTAGG(w, ' ') WITHIN GROUP (ORDER BY NLSSORT(w, 'NLS_SORT=' || name), w COLLATE pg_catalog."C") AS words
  FROM regress_sort_words GROUP BY name ORDER BY name COLLATE pg_catalog."C";

-- ß is the same as ss in the sorts that list it as an expanding character
SELECT x.name, NLSSORT('Maße', 'NLS_SORT=' || x.name) = NLSSORT('Masse', 'NLS_SORT=' || x.name) AS same,
    NLSSORT('Maße', 'NLS_SORT=' || x.name || '_CI') = NLSSORT('MASSE', 'NLS_SORT=' || x.name || '_CI') AS ci,
    NLSSORT('Maße', 'NLS_SORT=' || x.name || '_AI') = NLSSORT('MÂSSE', 'NLS_SORT=' || x.name || '_AI') AS ai,
    NLSSORT('Maße', 'NLS_SORT=' || x.name) = NLSSORT('MaSse', 'NLS_SORT=' || x.name) AS other_case,
    NLSSORT('MAẞE', 'NLS_SORT=' || x.name) = NLSSORT('MASSE', 'NLS_SORT=' || x.name) AS capital
  FROM v$nls_valid_values v, LATERAL (SELECT v.value::text AS name) x
  WHERE v.parameter = 'SORT' AND v.value NOT LIKE '%\_M' ESCAPE '\' AND v.value NOT LIKE 'UCA%' AND v.value NOT LIKE 'BINARY%' AND v.value NOT LIKE '%\_CI' ESCAPE '\' AND v.value NOT LIKE '%\_AI' ESCAPE '\'
    AND NLSSORT('Maße', 'NLS_SORT=' || v.value) = NLSSORT('Masse', 'NLS_SORT=' || v.value)
  ORDER BY x.name COLLATE pg_catalog."C";
CREATE TABLE regress_sharp_s (id int, w varchar2(20));
INSERT INTO regress_sharp_s VALUES (1, 'Maße'), (2, 'Masse'), (3, 'Mast'), (4, 'MASSE'), (5, 'Mase'), (6, 'Massf'), (7, 'Masz'), (8, 'Maßd'), (9, 'ß'), (10, 'ss'), (11, 's');
ALTER SESSION SET NLS_SORT = XGERMAN;
SELECT LISTAGG(w, ' ') WITHIN GROUP (ORDER BY w, id) AS words FROM regress_sharp_s;
SELECT id, w, COUNT(*) OVER (PARTITION BY w) AS n FROM regress_sharp_s WHERE id < 5 ORDER BY id;
ALTER SESSION SET NLS_COMP = LINGUISTIC;
SELECT id FROM regress_sharp_s WHERE w = 'Maße' ORDER BY id;
SELECT a.id, b.id AS other FROM regress_sharp_s a JOIN regress_sharp_s b ON a.w = b.w WHERE a.id < b.id ORDER BY 1, 2;
SELECT COUNT(DISTINCT w) AS words FROM regress_sharp_s;
SELECT COUNT(*) AS n FROM (SELECT w FROM regress_sharp_s GROUP BY w);
SELECT id FROM regress_sharp_s WHERE w IN ('ß', 'Mast') ORDER BY id;
SELECT id FROM regress_sharp_s WHERE w LIKE 'Mas%e' ORDER BY id;
SELECT id FROM regress_sharp_s WHERE w LIKE 'Maß%' ORDER BY id;
SELECT INSTR('Masse', 'ß') AS i, INSTR('Maße', 'ss') AS j, REPLACE('Maße', 'ß', 'x') AS r, REPLACE('Masse', 'ß', 'x') AS t FROM dual;
ALTER SESSION SET NLS_SORT = XGERMAN_CI;
SELECT id FROM regress_sharp_s WHERE w = 'maSSe' ORDER BY id;
SELECT MIN(id) AS id, COUNT(*) AS n FROM regress_sharp_s GROUP BY w HAVING COUNT(*) > 1 ORDER BY 1;
ALTER SESSION SET NLS_SORT = GERMAN;
SELECT id FROM regress_sharp_s WHERE w = 'Maße' ORDER BY id;
ALTER SESSION SET NLS_COMP = BINARY;
ALTER SESSION SET NLS_SORT = BINARY;
CREATE UNIQUE INDEX regress_sharp_s_w ON regress_sharp_s (NLSSORT(w, 'NLS_SORT=XGERMAN'));
DELETE FROM regress_sharp_s WHERE id IN (2, 10);
CREATE UNIQUE INDEX regress_sharp_s_w ON regress_sharp_s (NLSSORT(w, 'NLS_SORT=XGERMAN'));
INSERT INTO regress_sharp_s VALUES (12, 'Masse');
DROP TABLE regress_sharp_s;
-- a former number
SELECT sys._ora_sort_key('a', 5) FROM dual;

-- a capital letter with an accent is at the place of the letter without it
SELECT name FROM regress_sorts WHERE name <> 'ICELANDIC' AND name <> 'ROMANIAN'
  AND NOT (NLSSORT('Íb', 'NLS_SORT=' || name) < NLSSORT('Ic', 'NLS_SORT=' || name) AND NLSSORT('Ia', 'NLS_SORT=' || name) < NLSSORT('Íb', 'NLS_SORT=' || name));

-- ORDER BY has the same order, and each sort has the variants _CI and _AI, whose
-- keys never distinguish more
DECLARE
  n number;
BEGIN
  FOR r IN (SELECT name, v.suffix FROM regress_sorts, (VALUES (''), ('_CI'), ('_AI')) v (suffix) ORDER BY 1, 2) LOOP
    EXECUTE IMMEDIATE 'ALTER SESSION SET NLS_SORT = ' || r.name || r.suffix;
    EXECUTE IMMEDIATE 'SELECT COUNT(*) FROM (SELECT NLSSORT(w) AS k, NLSSORT(w, ''NLS_SORT=' || r.name || r.suffix || ''') AS k2,
      LAG(NLSSORT(w)) OVER (ORDER BY w) AS l FROM regress_sort_words) s WHERE k <> k2 OR k < l' INTO n;
    IF n > 0 THEN
      DBMS_OUTPUT.PUT_LINE(r.name || r.suffix || ': ' || n);
    END IF;
  END LOOP;
END;
/
ALTER SESSION SET NLS_SORT = BINARY;

-- the case, and accents
SELECT s AS sort, NLSSORT('Éa-b', 'NLS_SORT=' || s) = NLSSORT('éA-B', 'NLS_SORT=' || s) AS other_case,
  NLSSORT('Éa-b', 'NLS_SORT=' || s) = NLSSORT('Ea-b', 'NLS_SORT=' || s) AS other_accent,
  NLSSORT('Éa-b', 'NLS_SORT=' || s) = NLSSORT('Éa+b', 'NLS_SORT=' || s) AS other_sign
  FROM (VALUES ('BINARY'), ('BINARY_CI'), ('BINARY_AI'), ('FRENCH'), ('FRENCH_CI'), ('FRENCH_AI'), ('XSPANISH_CI'), ('XSPANISH_AI')) v (s);
SELECT NLSSORT('ÄPFEL', 'NLS_SORT=BINARY_CI') AS ci, NLSSORT('ÄPFEL', 'NLS_SORT=BINARY_AI') AS ai FROM dual;
-- also with many marks, whose order doesn't matter if they have different places
SELECT CASE WHEN NLSSORT(RPAD('a', 31, 'a') || UNISTR('\D834\DD65\D834\DD6D') || 'b', 'NLS_SORT=BINARY_AI')
    = NLSSORT(RPAD('a', 31, 'a') || UNISTR('\D834\DD6D\D834\DD65') || 'b', 'NLS_SORT=BINARY_AI') THEN 1 END AS same,
  CASE WHEN NLSSORT('a' || RPAD(UNISTR('\0301\0323'), 600, UNISTR('\0301\0323')) || 'b', 'NLS_SORT=BINARY_AI')
    = NLSSORT('ab', 'NLS_SORT=BINARY_AI') THEN 1 END AS without FROM dual;
CREATE TABLE regress_sort_ci (id int, w varchar2(20));
INSERT INTO regress_sort_ci SELECT level, CASE MOD(level, 4) WHEN 0 THEN 'B' WHEN 1 THEN 'a' WHEN 2 THEN 'Ä' ELSE 'b' END FROM dual CONNECT BY level <= 8;
ALTER SESSION SET NLS_SORT = BINARY_CI;
SHOW nls_sort;
SELECT LISTAGG(w, ' ') WITHIN GROUP (ORDER BY w, id) AS words FROM regress_sort_ci;
ALTER SESSION SET NLS_SORT = BINARY_AI;
SELECT LISTAGG(w, ' ') WITHIN GROUP (ORDER BY w, id) AS words FROM regress_sort_ci;
ALTER SESSION SET NLS_SORT = swedish_ci;
SELECT LISTAGG(w, ' ') WITHIN GROUP (ORDER BY w, id) AS words FROM regress_sort_ci;
ALTER SESSION SET NLS_SORT = swedish_ai;
SELECT LISTAGG(w, ' ') WITHIN GROUP (ORDER BY w, id) AS words FROM regress_sort_ci;

-- an index
SET nls_sort = xspanish_ci;
CREATE INDEX regress_sort_ci_w ON regress_sort_ci (NLSSORT(w, 'NLS_SORT=XSPANISH_CI'));
SET enable_seqscan = off;
SET enable_sort = off;
EXPLAIN (COSTS OFF) SELECT w FROM regress_sort_ci ORDER BY w;
RESET enable_seqscan;
RESET enable_sort;
-- its definition has the number of the sort, and so the order that it has now
SELECT pg_get_indexdef('regress_sort_ci_w'::regclass) AS definition FROM dual;
CREATE INDEX regress_sort_ci_w2 ON regress_sort_ci (UPPER(NLSSORT(w, CAST('NLS_SORT=SWEDISH' AS varchar2(20))) || 'x'), id);
CREATE INDEX regress_sort_ci_w3 ON regress_sort_ci (NLSSORT(w, 'NLS_SORT=BINARY'), NLSSORT(w));
SELECT pg_get_indexdef('regress_sort_ci_w2'::regclass, 1, true) AS nested, pg_get_indexdef('regress_sort_ci_w3'::regclass, 1, true) AS bin,
  pg_get_indexdef('regress_sort_ci_w3'::regclass, 2, true) AS none FROM dual;

-- other names
SET nls_sort = klingon;
SET nls_sort = spanish_xx;
ALTER SESSION SET NLS_SORT = EBCDIC;
SELECT NLSSORT('a', 'NLS_SORT=GBK') FROM dual;
SELECT sys._ora_sort_key('a', 999) FROM dual;
SELECT sys._ora_sort_key('a', 12289) FROM dual;

RESET nls_sort;
DROP TABLE regress_sort_ci;
DROP VIEW regress_sort_words;
DROP TABLE regress_sorts;

-- every language sets a sort that exists
CREATE TABLE regress_language_sorts (language varchar2(64), wanted varchar2(64), sort varchar2(64));
DO $$
DECLARE
  l record;
BEGIN
  FOR l IN SELECT name, value FROM sys.nls_locale_data WHERE kind = 'LANGUAGE' AND field = 'DEFAULT_SORT' ORDER BY name LOOP
    EXECUTE IMMEDIATE 'ALTER SESSION SET NLS_LANGUAGE = ''' || l.name || '''';
    INSERT INTO regress_language_sorts VALUES (l.name, l.value, current_setting('nls_sort'));
  END LOOP;
END;
$$ LANGUAGE plisql;
ALTER SESSION SET NLS_LANGUAGE = AMERICAN;
SELECT COUNT(*) AS languages, COUNT(CASE WHEN sort = wanted THEN 1 END) AS same,
  COUNT(CASE WHEN sort NOT IN (SELECT value FROM v$nls_valid_values WHERE parameter = 'SORT') THEN 1 END) AS unknown FROM regress_language_sorts;
SELECT wanted, sort, COUNT(*) AS languages FROM regress_language_sorts WHERE sort <> wanted GROUP BY wanted, sort ORDER BY wanted;
-- and each sort of the view can be used
SELECT COUNT(*) AS sorts, COUNT(NLSSORT('a', 'NLS_SORT=' || value)) AS keys FROM v$nls_valid_values WHERE parameter = 'SORT';
DROP TABLE regress_language_sorts;
