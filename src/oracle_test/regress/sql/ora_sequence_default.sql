--
-- sequence.NEXTVAL and sequence.CURRVAL as the default of a column
--
CREATE SEQUENCE osd;
CREATE SCHEMA osd_s;
CREATE SEQUENCE osd_s.osd2 START WITH 100;
CREATE SYNONYM osd_syn FOR osd_s.osd2;
CREATE TABLE osd_t (
  id NUMBER DEFAULT osd.NEXTVAL NOT NULL,
  cur INT DEFAULT osd.CURRVAL,
  s VARCHAR2(10) DEFAULT 'k' || osd_s.osd2.NEXTVAL,
  syn NUMBER(10) DEFAULT osd_syn.NEXTVAL + 1000,
  n INT
);
\d osd_t
INSERT INTO osd_t (n) VALUES (0);
INSERT INTO osd_t (n) VALUES (0), (0);
INSERT INTO osd_t (id, n) VALUES (50, 0);
-- an explicit reference in the row gets the value of the default
INSERT INTO osd_t (n) VALUES (osd.NEXTVAL);
INSERT INTO osd_t VALUES (DEFAULT, DEFAULT, 'x', 0, osd.CURRVAL);
BEGIN
  INSERT INTO osd_t (n) VALUES (osd.NEXTVAL);
END;
/
SELECT * FROM osd_t;
UPDATE osd_t SET id = DEFAULT, n = osd.NEXTVAL WHERE id = 1;
SELECT id, n FROM osd_t WHERE cur = 1;

-- ALTER TABLE
ALTER TABLE osd_t ADD a NUMBER DEFAULT osd.NEXTVAL;
SELECT COUNT(DISTINCT a) AS a, COUNT(*) AS rows FROM osd_t;
ALTER TABLE osd_t MODIFY n DEFAULT osd_syn.CURRVAL;
ALTER TABLE osd_t MODIFY (a DEFAULT 5 NOT NULL, cur NUMBER(8) DEFAULT osd_s.osd2.NEXTVAL NULL);
ALTER TABLE osd_t MODIFY s VARCHAR2(20) DEFAULT 'none';
\d osd_t
ALTER TABLE osd_t MODIFY cur DEFAULT 'x';	-- error

-- the sequence is found when the default is created, not when it is used
CREATE TABLE osd_b (a INT DEFAULT osd.NEXTVAL, b INT DEFAULT osd_syn.NEXTVAL);
ALTER SEQUENCE osd RENAME TO osd_renamed;
CREATE SEQUENCE osd START WITH 1000000;
CREATE SEQUENCE osd_other START WITH 2000000;
CREATE OR REPLACE SYNONYM osd_syn FOR osd_other;
INSERT INTO osd_b DEFAULT VALUES;
SELECT a < 1000000 AS a, b < 1000000 AS b FROM osd_b;
SELECT pg_get_expr(adbin, adrelid) AS expr FROM pg_attrdef
WHERE adrelid = 'osd_b'::regclass ORDER BY adnum;
DROP SEQUENCE osd;
DROP SEQUENCE osd_renamed RESTRICT;	-- error, the defaults need it

-- errors
CREATE TABLE osd_e (a INT DEFAULT osd_none.NEXTVAL);
CREATE TABLE osd_e (a INT DEFAULT osd_t.NEXTVAL);
CREATE TABLE osd_e (a INT, b INT DEFAULT a);
CREATE TABLE osd_e (a INT, b INT DEFAULT osd_e.a);

DROP TABLE osd_t;
DROP TABLE osd_b;
DROP SYNONYM osd_syn;
DROP SEQUENCE osd_renamed;
DROP SEQUENCE osd_other;
DROP SCHEMA osd_s CASCADE;
