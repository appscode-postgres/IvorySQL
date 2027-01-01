--
-- The clauses of Oracle in CREATE USER and ALTER USER
--
-- ALTER USER ... REPLACE checks the old password of the current user, which
-- shows what the password is.
CREATE USER regress_cu_a IDENTIFIED BY tiger;
CREATE USER regress_cu_b IDENTIFIED BY TiGeR_$1# ACCOUNT UNLOCK;
CREATE USER regress_cu_c IDENTIFIED BY "TIGER";
CREATE USER regress_cu_d IDENTIFIED BY /* a keyword */ Select;
CREATE USER regress_cu_e IDENTIFIED BY "Two Words; 100%";
-- longer than an identifier, and no message shows it
CREATE USER regress_cu_f IDENTIFIED BY X234567890123456789012345678901234567890123456789012345678901234567890;

SET SESSION AUTHORIZATION regress_cu_a;
ALTER USER regress_cu_a IDENTIFIED BY x REPLACE TIGER;
ALTER USER regress_cu_a IDENTIFIED BY x REPLACE tiger;
ALTER USER regress_cu_a IDENTIFIED BY "X" REPLACE x;
ALTER USER regress_cu_a IDENTIFIED BY x REPLACE x;
ALTER USER regress_cu_a IDENTIFIED BY x REPLACE "X";
ALTER USER regress_cu_a IDENTIFIED BY y;
ALTER USER regress_cu_a IDENTIFIED BY x REPLACE x;
SET SESSION AUTHORIZATION regress_cu_b;
ALTER USER regress_cu_b IDENTIFIED BY x REPLACE tiger_$1#;
ALTER USER regress_cu_b IDENTIFIED BY x REPLACE TiGeR_$1#;
SET SESSION AUTHORIZATION regress_cu_c;
ALTER USER regress_cu_c IDENTIFIED BY x REPLACE tiger;
ALTER USER regress_cu_c IDENTIFIED BY x REPLACE TIGER;
SET SESSION AUTHORIZATION regress_cu_d;
ALTER USER regress_cu_d IDENTIFIED BY x REPLACE select;
ALTER USER regress_cu_d IDENTIFIED BY x REPLACE Select;
SET SESSION AUTHORIZATION regress_cu_e;
ALTER USER regress_cu_e IDENTIFIED BY x REPLACE "Two Words; 100%";
SET SESSION AUTHORIZATION regress_cu_f;
ALTER USER regress_cu_f IDENTIFIED BY x REPLACE X23456789012345678901234567890123456789012345678901234567890123;
ALTER USER regress_cu_f IDENTIFIED BY x REPLACE X234567890123456789012345678901234567890123456789012345678901234567890;
-- an ordinary user changes nothing but the own password
ALTER USER regress_cu_a IDENTIFIED BY x;
ALTER USER regress_cu_a IDENTIFIED BY x REPLACE x;
ALTER USER regress_cu_f ACCOUNT UNLOCK;
ALTER USER regress_cu_f QUOTA UNLIMITED ON users;
RESET SESSION AUTHORIZATION;
-- the old password is not checked for another user
ALTER USER regress_cu_a IDENTIFIED BY z REPLACE wrong;

-- wrong passwords
CREATE USER regress_cu_x IDENTIFIED BY 1abc;
CREATE USER regress_cu_x IDENTIFIED BY 1.5abc;
CREATE USER regress_cu_x IDENTIFIED BY 123;
CREATE USER regress_cu_x IDENTIFIED BY 'abc';
CREATE USER regress_cu_x IDENTIFIED BY p@ss;
CREATE USER regress_cu_x IDENTIFIED BY;
CREATE USER regress_cu_x IDENTIFIED BY "";
CREATE USER regress_cu_x IDENTIFIED BY "a""b";
CREATE USER regress_cu_x IDENTIFIED BY U&"ab";
CREATE USER regress_cu_x IDENTIFIED BY a IDENTIFIED BY b;
CREATE USER regress_cu_x IDENTIFIED BY a PASSWORD 'b';
CREATE USER regress_cu_x IDENTIFIED BY a REPLACE b;

-- not supported
CREATE USER regress_cu_x IDENTIFIED BY VALUES 'S:0123';
CREATE USER regress_cu_x IDENTIFIED EXTERNALLY;
CREATE USER regress_cu_x IDENTIFIED GLOBALLY AS 'CN=x';
CREATE USER regress_cu_x IDENTIFIED BY a PASSWORD EXPIRE;
ALTER USER regress_cu_a PASSWORD EXPIRE ACCOUNT UNLOCK;
CREATE ROLE regress_cu_x IDENTIFIED BY a;

-- ACCOUNT
CREATE USER regress_cu_g IDENTIFIED BY a ACCOUNT LOCK;
ALTER USER regress_cu_a ACCOUNT LOCK;
SELECT username, account_status FROM dba_users WHERE username IN ('REGRESS_CU_A', 'REGRESS_CU_B', 'REGRESS_CU_G') ORDER BY 1;
ALTER USER regress_cu_g ACCOUNT UNLOCK;
SELECT rolname, rolcanlogin FROM pg_roles WHERE rolname IN ('regress_cu_a', 'regress_cu_g') ORDER BY 1;
ALTER USER regress_cu_a ACCOUNT LOCK ACCOUNT UNLOCK;
ALTER USER regress_cu_a ACCOUNT CLOSE;

-- clauses without effect: one message per statement
CREATE USER regress_cu_h IDENTIFIED BY a DEFAULT TABLESPACE users TEMPORARY TABLESPACE temp
  QUOTA 10M ON users QUOTA UNLIMITED ON system QUOTA 5e ON x QUOTA 0 ON y QUOTA 5000000000 ON z
  PROFILE DEFAULT ACCOUNT UNLOCK;
ALTER USER regress_cu_h PROFILE app_user;
ALTER USER regress_cu_h LOCAL TEMPORARY TABLESPACE temp DEFAULT TABLESPACE "Users";
ALTER USER regress_cu_h QUOTA 10X ON users;
ALTER USER regress_cu_h QUOTA 1.5 ON users;
ALTER USER regress_cu_h QUOTA some ON users;

-- the new keywords are still good as names
CREATE TABLE account (identified number, quota number, profile varchar2(10));
INSERT INTO account VALUES (1, 2, 'x');
SELECT a.identified, quota, profile, 3 account FROM account a;
DECLARE
  account number;
  profile account.profile%TYPE;
BEGIN
  SELECT quota, a.profile INTO account, profile FROM account a WHERE identified = 1;
  RAISE NOTICE '% %', account, profile;
END;
/
DROP TABLE account;

DROP USER regress_cu_a;
DROP USER regress_cu_b;
DROP USER regress_cu_c;
DROP USER regress_cu_d;
DROP USER regress_cu_e;
DROP USER regress_cu_f;
DROP USER regress_cu_g;
DROP USER regress_cu_h;
