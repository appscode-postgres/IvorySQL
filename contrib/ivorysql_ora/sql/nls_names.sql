--
-- Names with letters outside ASCII: without double quotes, upper and lower case
-- are the same, in all places that read names
--
SELECT getdatabaseencoding() <> 'UTF8' AS skip_test \gset
\if :skip_test
\quit
\endif
SET client_encoding = 'UTF8';
SET ivorysql.identifier_case_switch = interchange;
CREATE TABLE Größen (Größe NUMBER, "Straße" NUMBER, ÇİĞ NUMBER, Ёлка VARCHAR2(20), ΟΔΟΣ NUMBER);
INSERT INTO GRÖßEN (GRÖßE, "Straße", Çİğ, ЁЛКА, οδος) VALUES (1, 2, 3, 'ель', 5);
SELECT größe, "Straße", çİĞ, ёлка, ΟΔΟς, οδοσ FROM größen;
-- sharp s is not SS
SELECT GRÖSSE FROM größen;
-- the upper case of the Turkish dotless i is I, but the dotted I is another letter
SELECT ÇIĞ FROM größen;
SELECT ışık, IŞIK, işik, "IŞIK" FROM (SELECT 1 AS Işık FROM dual);
SELECT İŞIK FROM (SELECT 1 AS Işık FROM dual);
SELECT "ışık" FROM (SELECT 1 AS "ışık", 2 AS ışık FROM dual);
SELECT parse_ident('Şık.ışık'), DBMS_ASSERT.ENQUOTE_NAME('ışık') FROM dual;
-- in double quotes a name has the case of the dictionary
SELECT "GRÖßE", "Straße" FROM "GRÖßEN";
SELECT "größe" FROM größen;
SELECT "Größe" FROM größen;
CREATE TABLE "größe 1" ("ä" NUMBER, "Ä" NUMBER, Ö NUMBER);
SELECT table_name, column_name FROM user_tab_columns
  WHERE table_name IN ('GRÖßEN', 'größe 1') ORDER BY length(table_name), column_id;
INSERT INTO "größe 1" ("ä", Ä, ö) VALUES (1, 2, 3);
SELECT "ä", ä, "Ä", "Ö" FROM "größe 1";
DROP TABLE "größe 1";

-- the other settings for names in double quotes
SET ivorysql.identifier_case_switch = lowercase;
SELECT "GRÖßE", "größe", GRÖßE FROM "GRÖßEN";
SELECT "GRößE" FROM größen;
SET ivorysql.identifier_case_switch = normal;
SELECT "größe", GRÖßE FROM "größen";
SELECT "GRÖßE" FROM "größen";
SET ivorysql.identifier_case_switch = interchange;

-- names in strings
SELECT 'GRÖßEN'::regclass = '"GRÖßEN"'::regclass AS same;
SELECT parse_ident('Scott.GRÖßE');
SELECT DBMS_ASSERT.ENQUOTE_NAME('größe') FROM dual;
SELECT DBMS_ASSERT.SQL_OBJECT_NAME('größen') FROM dual;
CREATE SCHEMA ÜBER;
ALTER SESSION SET CURRENT_SCHEMA = über;
SELECT current_schema;
SET search_path = Über, public;
SELECT current_schema;

-- PL/iSQL
CREATE OR REPLACE FUNCTION zähle(Länge IN größen.GRÖßE%TYPE) RETURN NUMBER IS
  Zähler größen%ROWTYPE;
  n NUMBER;
BEGIN
  SELECT * INTO ZÄHLER FROM GRÖßEN;
  EXECUTE IMMEDIATE 'SELECT GRÖßE + :Länge FROM Größen' INTO n USING LÄNGE;
  RETURN n + zähler.GRÖßE;
END ZÄHLE;
/
SELECT ZÄHLE(10), zähle(LÄNGE => 20) FROM dual;
CREATE OR REPLACE PACKAGE Übung IS
  GRÖßE NUMBER := 7;
  PROCEDURE Öffne(Tür OUT NUMBER);
END ÜBUNG;
/
CREATE OR REPLACE PACKAGE BODY ÜBUNG IS
  PROCEDURE ÖFFNE(TÜR OUT NUMBER) IS
  BEGIN
    tür := größe;
  END öffne;
END übung;
/
DECLARE
  x NUMBER;
BEGIN
  übung.öffne(TÜR => x);
  RAISE INFO '%', x;
  FOR r IN (SELECT größe AS Höhe FROM größen) LOOP
    RAISE INFO '%', r.HÖHE;
  END LOOP;
END;
/
CREATE OR REPLACE TRIGGER Prüfe BEFORE UPDATE ON größen FOR EACH ROW
DECLARE
  col VARCHAR2(20) := 'größe';
BEGIN
  IF UPDATING('größe') AND UPDATING('GRÖßE') AND UPDATING(col) AND NOT UPDATING('Straße') THEN
    :NEW.GRÖßE := :old.größe + 100;
  END IF;
END;
/
UPDATE größen SET GRÖßE = 0;
SELECT größe FROM größen;
SELECT * FROM (SELECT größe, 'x' AS art FROM größen) PIVOT (MAX(GRÖßE) AS Größte FOR ART IN ('x' AS Äx));

-- a transaction that has failed
BEGIN;
SELECT GRÖSSE FROM größen;
SELECT GRÖßE FROM größen;
ROLLBACK;

-- a long name is cut at the end of a character
CREATE TABLE ÄÖÜÄÖÜÄÖÜÄÖÜÄÖÜÄÖÜÄÖÜÄÖÜÄÖÜÄÖÜÄÖÜÄÖÜ (a NUMBER);
SELECT count(*) FROM äöüäöüäöüäöüäöüäöüäöüäöüäöüäöüäöü;
DROP TABLE äöüäöüäöüäöüäöüäöüäöüäöüäöüäöüäöüäöü;

SELECT nspname, relname, relkind FROM pg_class c JOIN pg_namespace n ON n.oid = relnamespace
  WHERE relname LIKE 'grö%' AND relkind = 'r' ORDER BY 1, 2;

-- psql
\d GRÖß??
\d "größen"
\d größen
\sf ZÄHLE

-- PostgreSQL mode is as it was
SET ivorysql.compatible_mode = pg;
SELECT GRÖßE FROM größen;
SELECT größe FROM größen;
SET ivorysql.compatible_mode = oracle;

RESET search_path;
DROP TABLE größen;
DROP FUNCTION über.zähle(NUMBER);
DROP PACKAGE über.übung;
DROP SCHEMA über;
RESET ivorysql.identifier_case_switch;
