--
-- All references to a sequence in a row of a statement get one value
--
CREATE SEQUENCE osr;
CREATE SEQUENCE osr2 START WITH 100;
CREATE TABLE osr_t (a INT, b INT, c INT);

-- INSERT with one and several rows
INSERT INTO osr_t VALUES (osr.NEXTVAL, osr.NEXTVAL, osr.CURRVAL);
INSERT INTO osr_t VALUES (osr.CURRVAL, osr.NEXTVAL, osr2.NEXTVAL);
INSERT INTO osr_t VALUES (osr.NEXTVAL, osr.NEXTVAL + 10, osr.CURRVAL),
  (osr.CURRVAL, osr.NEXTVAL, 0), (osr.NEXTVAL, 0, 0), (0, 0, osr.CURRVAL);
-- rows with a subquery are evaluated in another way
INSERT INTO osr_t VALUES (osr.NEXTVAL, (SELECT -1 FROM dual), osr.CURRVAL),
  (osr.CURRVAL, (SELECT -2 FROM dual), osr.NEXTVAL);
SELECT * FROM osr_t;
TRUNCATE TABLE osr_t;

-- INSERT SELECT, UPDATE and MERGE
INSERT INTO osr_t SELECT osr.CURRVAL, osr.NEXTVAL, osr.NEXTVAL FROM generate_series(1, 2);
SELECT * FROM osr_t;
UPDATE osr_t SET a = osr.NEXTVAL, b = osr.NEXTVAL, c = osr.CURRVAL;
SELECT * FROM osr_t;
MERGE INTO osr_t USING (SELECT 1 x FROM dual UNION ALL SELECT 2 FROM dual) s ON (osr_t.c = -s.x)
  WHEN NOT MATCHED THEN INSERT (a, b, c) VALUES (osr.NEXTVAL, osr.NEXTVAL, osr.CURRVAL);
SELECT * FROM osr_t;

-- SELECT, with several sequences and with references that are not evaluated
SELECT osr.NEXTVAL AS a, osr.NEXTVAL AS b, osr2.NEXTVAL AS c, osr2.CURRVAL AS d
FROM generate_series(1, 2);
SELECT CASE WHEN 1 = 0 THEN osr.NEXTVAL END AS a, osr.NEXTVAL AS b FROM dual;

-- PL/iSQL
BEGIN
  FOR i IN 1..2 LOOP
    INSERT INTO osr_t VALUES (osr.NEXTVAL, osr.NEXTVAL, osr.CURRVAL);
  END LOOP;
END;
/
SELECT * FROM osr_t ORDER BY a DESC LIMIT 2;

-- the functions still advance the sequence at each call
SELECT nextval('osr') - nextval('osr') AS diff FROM dual;

-- CURRVAL alone doesn't advance the sequence
CREATE SEQUENCE osr3;
SELECT osr3.CURRVAL, osr3.CURRVAL FROM dual;

DROP TABLE osr_t;
DROP SEQUENCE osr;
DROP SEQUENCE osr2;
DROP SEQUENCE osr3;
