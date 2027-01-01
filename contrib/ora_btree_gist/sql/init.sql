-- The plans depend on the size of the rows, so without the number for ROWID
ALTER DATABASE :"DBNAME" SET ivorysql.default_with_rowids = off;
CREATE EXTENSION ora_btree_gist;

-- Check whether any of our opclasses fail amvalidate
SELECT amname, opcname
FROM pg_opclass opc LEFT JOIN pg_am am ON am.oid = opcmethod
WHERE opc.oid >= 16384 AND NOT amvalidate(opc.oid);
