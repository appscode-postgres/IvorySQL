# A type is replaced or dropped while another session has run code that uses it.
#
# The other session must use the new type at once, and must not read a value
# with the description of the old one.

setup
{
  CREATE TYPE iso_nt AS TABLE OF number;
}
setup
{
  CREATE FUNCTION iso_count RETURN number IS
    a iso_nt := iso_nt(1, 2);
  BEGIN
    a.EXTEND;
    RETURN a.COUNT;
  END;
}

teardown
{
  DROP FUNCTION iso_count;
  DROP TYPE IF EXISTS iso_nt;
}

session s1
step s1_call	{ SELECT iso_count() FROM dual; }
step s1_number	{ SELECT iso_nt(1, 2) AS nt FROM dual; }
step s1_string	{ SELECT iso_nt('x', 'y') AS nt FROM dual; }

session s2
step s2_replace	{ CREATE OR REPLACE TYPE iso_nt AS TABLE OF varchar2(10); }
step s2_varray	{ CREATE OR REPLACE TYPE iso_nt AS VARRAY(2) OF number; }
step s2_drop	{ DROP TYPE iso_nt; }
step s2_create	{ CREATE TYPE iso_nt AS TABLE OF number; }

permutation s1_call s1_number s2_replace s1_call s1_string s1_call
# EXTEND exceeds the limit of the new type
permutation s1_call s2_varray s1_call s1_number
permutation s1_call s2_drop s1_call s1_number s2_create s1_call
