# Writing to LOBs in tables while others change the same row

setup
{
  CREATE TABLE lob_iso (id int PRIMARY KEY, n int, c clob);
  INSERT INTO lob_iso VALUES (1, 0, 'start');
  CREATE PACKAGE lob_iso_p IS
    v clob;
    PROCEDURE fetch_plain;
    PROCEDURE append_to(s varchar2);
    PROCEDURE lock_and_append(s varchar2);
  END;
  CREATE PACKAGE BODY lob_iso_p IS
    PROCEDURE fetch_plain IS
    BEGIN
      SELECT c INTO v FROM lob_iso WHERE id = 1;
    END;
    PROCEDURE append_to(s varchar2) IS
    BEGIN
      DBMS_LOB.WRITEAPPEND(v, LENGTH(s), s);
    END;
    PROCEDURE lock_and_append(s varchar2) IS
      w clob;
    BEGIN
      SELECT c INTO w FROM lob_iso WHERE id = 1 FOR UPDATE;
      DBMS_LOB.WRITEAPPEND(w, LENGTH(s), s);
    END;
  END;
}

teardown
{
  DROP PACKAGE lob_iso_p;
  DROP TABLE lob_iso;
}

session s1
step s1_begin	{ BEGIN; }
step s1_append	{ CALL lob_iso_p.lock_and_append('+1'); }
step s1_update	{ UPDATE lob_iso SET c = 'new' WHERE id = 1; }
step s1_other	{ UPDATE lob_iso SET n = n + 1 WHERE id = 1; }
step s1_delete	{ DELETE FROM lob_iso WHERE id = 1; }
step s1_commit	{ COMMIT; }
step s1_rollback	{ ROLLBACK; }

session s2
step s2_begin	{ BEGIN; }
step s2_rr		{ BEGIN ISOLATION LEVEL REPEATABLE READ; }
step s2_append	{ CALL lob_iso_p.lock_and_append('+2'); }
step s2_fetch	{ CALL lob_iso_p.fetch_plain(); }
step s2_lock	{ SELECT id FROM lob_iso WHERE id = 1 FOR UPDATE; }
step s2_write	{ CALL lob_iso_p.append_to('+2'); }
step s2_other	{ UPDATE lob_iso SET n = n + 10 WHERE id = 1; }
step s2_commit	{ COMMIT; }
step s2_show	{ SELECT id, n, c::text FROM lob_iso; }

# both writes are kept, and a write isn't visible before the commit
permutation s1_begin s1_append s2_show s2_append s1_commit s2_show
permutation s1_begin s1_append s2_append s1_rollback s2_show
permutation s1_begin s1_update s2_append s1_commit s2_show
permutation s1_begin s1_delete s2_append s1_commit s2_show
permutation s1_begin s1_append s2_other s1_commit s2_show

# the LOB was selected without a lock: never write over what others did
permutation s2_begin s2_fetch s1_update s2_write s2_commit s2_show
permutation s2_begin s2_fetch s1_update s2_lock s2_write s2_commit s2_show
permutation s2_begin s2_fetch s1_other s2_lock s2_write s2_commit s2_show
permutation s2_begin s2_fetch s1_append s2_lock s2_write s2_commit s2_show
permutation s2_begin s2_fetch s2_lock s2_write s2_commit s2_show
permutation s2_begin s2_fetch s1_begin s1_other s2_write s1_commit s2_commit s2_show

permutation s2_rr s2_fetch s1_append s2_append s2_commit s2_show
