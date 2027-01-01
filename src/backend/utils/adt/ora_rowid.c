/*-------------------------------------------------------------------------
 *
 * ora_rowid.c
 *	  The data types ROWID and UROWID, and the ROWIDs of ordinary tables
 *
 * In Oracle, every table has the pseudocolumn ROWID, and the ROWID of a row
 * stays the same when the row is updated.  Tables that were created WITH ROWID
 * have that here too, but they need extra space for it.  All other tables have
 * the ROWID that this file makes from what the table has anyway: the file
 * number of the table, and the place and the inserting transaction (xmin) of
 * the row version.
 *
 * So UPDATE changes the ROWID that a query returns for the row.  But programs
 * keep a ROWID, update the row, and use the same ROWID again.  That's why
 * parse analysis applies rowid_current() to a value that is compared with the
 * ROWID of a table (see parse_ora_rowid.c).  It follows the chain of updates
 * from the version that the value identifies to the one that the query sees.
 * When the chain has a gap since VACUUM or a page cleanup removed versions,
 * the row may have been updated or deleted, nobody can tell, and there is an
 * error.  A wrong answer could be a lost update, or an update of another row.
 *
 * What makes a physical ROWID safe is that no two row versions have the same
 * one.  Another version can only get the same place after the first one is
 * dead for everybody, when its transaction is finished.  Every transaction and
 * subtransaction has its own number, so the version that takes the place later
 * has another xmin:
 *
 * - Freezing a tuple sets flag bits only, and keeps the xmin.
 * - After 2^32 transactions, the numbers repeat.  A ROWID that is that old can
 *	 identify another row only if exactly the transaction with the same number
 *	 put a row in exactly the same place.
 * - Whatever moves the rows of a table to other places also gives the table a
 *	 new file number: VACUUM FULL, CLUSTER, TRUNCATE, rewrites by ALTER TABLE
 *	 and SET TABLESPACE.  ExecuteTruncateGuts() sees to it that this is also
 *	 true if the table was created by the same transaction.
 * - pg_upgrade keeps file numbers, places and transaction numbers.
 * - File numbers come from the OID counter.  A new table can have the number
 *	 of a dropped one only after the counter wrapped around.  Two tables in
 *	 different tablespaces can have the same number then too.  For the ROWID of
 *	 one to be valid in the other, the same transaction must have put a row in
 *	 the same place of both.
 * - Behind the first 16 GB of a table, a ROWID has only a part of the
 *	 transaction number, see rowid_check_mask().
 *
 *
 * Portions Copyright (c) 2023-2026, IvorySQL Global Development Team
 *
 * IDENTIFICATION
 *	  src/backend/utils/adt/ora_rowid.c
 *
 *-------------------------------------------------------------------------
 */
#include "postgres.h"

#include "access/heapam.h"
#include "access/htup_details.h"
#include "access/relation.h"
#include "access/subtrans.h"
#include "access/tableam.h"
#include "access/transam.h"
#include "access/xact.h"
#include "catalog/pg_am.h"
#include "catalog/pg_class.h"
#include "catalog/pg_inherits.h"
#include "catalog/pg_type.h"
#include "common/hashfn.h"
#include "libpq/pqformat.h"
#include "parser/parse_ora_rowid.h"
#include "storage/bufmgr.h"
#include "storage/predicate.h"
#include "storage/proc.h"
#include "storage/procarray.h"
#include "utils/array.h"
#include "utils/builtins.h"
#include "utils/inval.h"
#include "utils/lsyscache.h"
#include "utils/memutils.h"
#include "utils/ora_errnum.h"
#include "utils/ora_rowid.h"
#include "utils/rel.h"
#include "utils/relcache.h"
#include "utils/relmapper.h"
#include "utils/snapmgr.h"
#include "utils/syscache.h"

/*
 * The text form has 18 characters, each of which stands for a number from 0 to
 * 63, as in Oracle.  Oracle's drivers don't treat it as a text: the server
 * sends four numbers, the driver makes the text from them, and when a program
 * uses the ROWID again, it can send four numbers, too.  These are the object
 * with 32 bits in the characters 1 to 6, the file with 16 bits in 7 to 9, the
 * block with 32 bits in 10 to 15, and the row with 16 bits in 16 to 18.  So of
 * the 108 bits, only 96 come back from a driver, and the highest bits of each
 * of the numbers have to be zero in the text.
 *
 * We put the object in the first number, and 64 other bits in the rest.  For a
 * stored ROWID, they are the number of the row, and the highest bit is zero.
 * For a physical ROWID, that bit is one.  The remaining 63 bits are not enough
 * for block, offset and transaction.  But the numbers of most blocks are small,
 * so the next bit tells which of these follows:
 *
 * 0: transaction (32 bits), block (ROWID_SHORT_BITS), offset
 * 1: transaction (its lowest ROWID_SHORT_BITS), block (32 bits), offset
 *
 * The first one is for all blocks that fit, which is 16 GB of a table.
 */
#if BLCKSZ <= 8192
#define ROWID_OFFSET_BITS	9
#elif BLCKSZ <= 16384
#define ROWID_OFFSET_BITS	10
#else
#define ROWID_OFFSET_BITS	11
#endif
#define ROWID_SHORT_BITS	(64 - 2 - 32 - ROWID_OFFSET_BITS)
#define ROWID_SHORT_LIMIT	((uint32) 1 << ROWID_SHORT_BITS)

#define ROWID_PHYSICAL_FLAG	(UINT64CONST(1) << 63)
#define ROWID_LARGE_FLAG	(UINT64CONST(1) << 62)

StaticAssertDecl(MaxHeapTuplesPerPage < (1 << ROWID_OFFSET_BITS),
				 "the offset of a row does not fit in the text of a ROWID");

static const char rowid_digits[] =
	"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";

/* A table whose rows can have a ROWID, see rowid_current() */
typedef struct RowIdTable
{
	uint32		object;
	uint16		kind;
	Oid			relid;
} RowIdTable;

/* What rowid_current() remembers between calls */
typedef struct RowIdCurrentCache
{
	/* the table in the query, and it or its partitions and children */
	Oid			tableoid;
	int			ntables;
	RowIdTable *tables;
	MemoryContext tables_cxt;

	/* the snapshot that the last result is for */
	LocalTransactionId lxid;
	TransactionId xmin;
	TransactionId xmax;
	uint32		xcnt;
	CommandId	curcid;

	/* the last argument and result, or NULL */
	void	   *arg;
	Size		argsize;
	void	   *result;
	Size		resultsize;
	MemoryContext result_cxt;
} RowIdCurrentCache;


/*
 * Input and output
 */

static int
rowid_digit_value(char c)
{
	if (c >= 'A' && c <= 'Z')
		return c - 'A';
	if (c >= 'a' && c <= 'z')
		return c - 'a' + 26;
	if (c >= '0' && c <= '9')
		return c - '0' + 52;
	if (c == '+')
		return 62;
	if (c == '/')
		return 63;
	return -1;
}

/*
 * The bits of the transaction that are in the ROWIDs of a block.  This is less
 * than the whole number only in the blocks after the first 16 GB of a table.
 * There, a ROWID can be mistaken for another row if its place was given to that
 * row, and the numbers of both transactions differ by a multiple of 2^21.
 */
static uint32
rowid_check_mask(BlockNumber block)
{
	return (block < ROWID_SHORT_LIMIT) ? PG_UINT32_MAX : ROWID_SHORT_LIMIT - 1;
}

/* Every value has to be equal to the one that its text is converted to */
static bool
rowid_is_valid(const RowIdData *rowid)
{
	if (!OidIsValid(rowid->object))
		return false;
	if (rowid->kind == ROWID_STORED)
		return rowid->offset == 0 && RowIdGetStoredNumber(rowid) <= PG_INT64_MAX;
	return rowid->kind == ROWID_PHYSICAL &&
		rowid->block != InvalidBlockNumber &&
		rowid->offset != InvalidOffsetNumber &&
		rowid->offset < (1 << ROWID_OFFSET_BITS) &&
		(rowid->check & ~rowid_check_mask(rowid->block)) == 0;
}

static void
rowid_to_text(const RowIdData *rowid, char *str)
{
	uint64		bits;
	uint32		fields[4];
	static const int ndigits[4] = {6, 3, 6, 3};

	if (rowid->kind == ROWID_STORED)
		bits = RowIdGetStoredNumber(rowid);
	else if (rowid->block < ROWID_SHORT_LIMIT)
		bits = ROWID_PHYSICAL_FLAG |
			((uint64) rowid->check << (ROWID_SHORT_BITS + ROWID_OFFSET_BITS)) |
			((uint64) rowid->block << ROWID_OFFSET_BITS) |
			rowid->offset;
	else
		bits = ROWID_PHYSICAL_FLAG | ROWID_LARGE_FLAG |
			((uint64) rowid->check << (32 + ROWID_OFFSET_BITS)) |
			((uint64) rowid->block << ROWID_OFFSET_BITS) |
			rowid->offset;

	fields[0] = rowid->object;
	fields[1] = (uint32) (bits >> 48);
	fields[2] = (uint32) (bits >> 16);
	fields[3] = (uint32) (bits & 0xFFFF);

	for (int i = 0; i < 4; i++)
	{
		for (int j = ndigits[i] - 1; j >= 0; j--)
			*str++ = rowid_digits[(fields[i] >> (6 * j)) & 63];
	}
	*str = '\0';
}

/* The reverse of rowid_to_text(), for a string of ROWID_TEXT_LEN characters */
static bool
rowid_from_text(const char *str, RowIdData *rowid)
{
	uint64		fields[4] = {0};
	uint64		bits;
	static const int ndigits[4] = {6, 3, 6, 3};
	static const int nbits[4] = {32, 16, 32, 16};

	for (int i = 0; i < 4; i++)
	{
		for (int j = 0; j < ndigits[i]; j++)
		{
			int			digit = rowid_digit_value(*str++);

			if (digit < 0)
				return false;
			fields[i] = (fields[i] << 6) | digit;
		}
		if (fields[i] >> nbits[i] != 0)
			return false;
	}

	bits = (fields[1] << 48) | (fields[2] << 16) | fields[3];
	rowid->object = (uint32) fields[0];
	if ((bits & ROWID_PHYSICAL_FLAG) == 0)
	{
		rowid->kind = ROWID_STORED;
		rowid->block = (uint32) (bits >> 32);
		rowid->check = (uint32) bits;
		rowid->offset = 0;
	}
	else
	{
		rowid->kind = ROWID_PHYSICAL;
		rowid->offset = bits & ((1 << ROWID_OFFSET_BITS) - 1);
		bits >>= ROWID_OFFSET_BITS;
		if ((bits & (ROWID_LARGE_FLAG >> ROWID_OFFSET_BITS)) == 0)
		{
			rowid->block = bits & (ROWID_SHORT_LIMIT - 1);
			rowid->check = (uint32) (bits >> ROWID_SHORT_BITS);
		}
		else
		{
			rowid->block = (uint32) bits;
			rowid->check = (bits >> 32) & (ROWID_SHORT_LIMIT - 1);

			/* There is only one text for each ROWID */
			if (rowid->block < ROWID_SHORT_LIMIT)
				return false;
		}
	}
	return rowid_is_valid(rowid);
}

/*
 * ROWIDs used to have the text form (table_oid,number), and dumps of old
 * versions contain that.  These were all stored ROWIDs.
 */
static bool
rowid_from_old_text(const char *str, RowIdData *rowid)
{
	char	   *end;
	unsigned long object;
	uint64		number;

	if (*str++ != '(' || *str < '0' || *str > '9')
		return false;
	errno = 0;
	object = strtoul(str, &end, 10);
	if (errno != 0 || object > PG_UINT32_MAX || *end != ',')
		return false;
	str = end + 1;
	if (*str < '0' || *str > '9')
		return false;
	number = strtou64(str, &end, 10);
	if (errno != 0 || strcmp(end, ")") != 0)
		return false;

	rowid->object = (uint32) object;
	rowid->block = (uint32) (number >> 32);
	rowid->check = (uint32) number;
	rowid->offset = 0;
	rowid->kind = ROWID_STORED;
	return rowid_is_valid(rowid);
}

Datum
rowidin(PG_FUNCTION_ARGS)
{
	char	   *str = PG_GETARG_CSTRING(0);
	RowId		result = palloc_object(RowIdData);
	int			len = strlen(str);

	/* CHAR values can have blanks at the end */
	while (len > 0 && str[len - 1] == ' ')
		len--;

	if ((len == ROWID_TEXT_LEN && rowid_from_text(str, result)) ||
		rowid_from_old_text(str, result))
		PG_RETURN_ROWID(result);

	ereturn(fcinfo->context, (Datum) 0,
			(ora_errcode(1410),
			 errmsg("ORA-01410: invalid ROWID"),
			 errdetail("\"%s\" is not the text of a ROWID.", str)));
}

Datum
rowidout(PG_FUNCTION_ARGS)
{
	RowId		rowid = PG_GETARG_ROWID(0);
	char	   *result = palloc(ROWID_TEXT_LEN + 1);

	rowid_to_text(rowid, result);
	PG_RETURN_CSTRING(result);
}

Datum
rowidrecv(PG_FUNCTION_ARGS)
{
	StringInfo	buf = (StringInfo) PG_GETARG_POINTER(0);
	RowId		result = palloc_object(RowIdData);

	result->kind = pq_getmsgint(buf, 2);
	result->object = pq_getmsgint(buf, 4);
	result->block = pq_getmsgint(buf, 4);
	result->offset = pq_getmsgint(buf, 2);
	result->check = pq_getmsgint(buf, 4);
	if (!rowid_is_valid(result))
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_BINARY_REPRESENTATION),
				 errmsg("invalid ROWID in external value")));
	PG_RETURN_ROWID(result);
}

Datum
rowidsend(PG_FUNCTION_ARGS)
{
	RowId		rowid = PG_GETARG_ROWID(0);
	StringInfoData buf;

	pq_begintypsend(&buf);
	pq_sendint16(&buf, rowid->kind);
	pq_sendint32(&buf, rowid->object);
	pq_sendint32(&buf, rowid->block);
	pq_sendint16(&buf, rowid->offset);
	pq_sendint32(&buf, rowid->check);
	PG_RETURN_BYTEA_P(pq_endtypsend(&buf));
}


/*
 * Comparison
 */

int
rowid_compare(const RowIdData *a, const RowIdData *b)
{
	if (a->kind != b->kind)
		return (a->kind < b->kind) ? -1 : 1;
	if (a->object != b->object)
		return (a->object < b->object) ? -1 : 1;
	if (a->block != b->block)
		return (a->block < b->block) ? -1 : 1;
	if (a->offset != b->offset)
		return (a->offset < b->offset) ? -1 : 1;
	if (a->check != b->check)
		return (a->check < b->check) ? -1 : 1;
	return 0;
}

Datum
rowideq(PG_FUNCTION_ARGS)
{
	PG_RETURN_BOOL(rowid_compare(PG_GETARG_ROWID(0), PG_GETARG_ROWID(1)) == 0);
}

Datum
rowidne(PG_FUNCTION_ARGS)
{
	PG_RETURN_BOOL(rowid_compare(PG_GETARG_ROWID(0), PG_GETARG_ROWID(1)) != 0);
}

Datum
rowidlt(PG_FUNCTION_ARGS)
{
	PG_RETURN_BOOL(rowid_compare(PG_GETARG_ROWID(0), PG_GETARG_ROWID(1)) < 0);
}

Datum
rowidle(PG_FUNCTION_ARGS)
{
	PG_RETURN_BOOL(rowid_compare(PG_GETARG_ROWID(0), PG_GETARG_ROWID(1)) <= 0);
}

Datum
rowidgt(PG_FUNCTION_ARGS)
{
	PG_RETURN_BOOL(rowid_compare(PG_GETARG_ROWID(0), PG_GETARG_ROWID(1)) > 0);
}

Datum
rowidge(PG_FUNCTION_ARGS)
{
	PG_RETURN_BOOL(rowid_compare(PG_GETARG_ROWID(0), PG_GETARG_ROWID(1)) >= 0);
}

Datum
btrowidcmp(PG_FUNCTION_ARGS)
{
	PG_RETURN_INT32(rowid_compare(PG_GETARG_ROWID(0), PG_GETARG_ROWID(1)));
}

Datum
rowidlarger(PG_FUNCTION_ARGS)
{
	RowId		a = PG_GETARG_ROWID(0);
	RowId		b = PG_GETARG_ROWID(1);

	PG_RETURN_ROWID(rowid_compare(a, b) >= 0 ? a : b);
}

Datum
rowidsmaller(PG_FUNCTION_ARGS)
{
	RowId		a = PG_GETARG_ROWID(0);
	RowId		b = PG_GETARG_ROWID(1);

	PG_RETURN_ROWID(rowid_compare(a, b) <= 0 ? a : b);
}

Datum
hashrowid(PG_FUNCTION_ARGS)
{
	return hash_any((unsigned char *) PG_GETARG_ROWID(0), sizeof(RowIdData));
}

Datum
hashrowidextended(PG_FUNCTION_ARGS)
{
	return hash_any_extended((unsigned char *) PG_GETARG_ROWID(0),
							 sizeof(RowIdData), PG_GETARG_INT64(1));
}


/*
 * The parts of a stored ROWID.  ROWID used to be a composite type with these
 * attributes, and (r).rowno calls the function rowno(r) when r is not of a
 * composite type.
 */
static RowId
get_stored_rowid(RowId rowid)
{
	if (rowid->kind != ROWID_STORED)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("the ROWID is not from a table WITH ROWID")));
	return rowid;
}

Datum
rowid_rowoid(PG_FUNCTION_ARGS)
{
	PG_RETURN_OID(get_stored_rowid(PG_GETARG_ROWID(0))->object);
}

Datum
rowid_rowno(PG_FUNCTION_ARGS)
{
	RowId		rowid = get_stored_rowid(PG_GETARG_ROWID(0));

	PG_RETURN_INT64((int64) RowIdGetStoredNumber(rowid));
}

/* The ROWID of the row with the given number in a table WITH ROWID */
Datum
make_stored_rowid(PG_FUNCTION_ARGS)
{
	Oid			relid = PG_GETARG_OID(0);
	uint64		number = (uint64) PG_GETARG_INT64(1);
	RowId		result = palloc_object(RowIdData);

	result->object = relid;
	result->block = (uint32) (number >> 32);
	result->check = (uint32) number;
	result->offset = 0;
	result->kind = ROWID_STORED;
	if (!rowid_is_valid(result))
		ereport(ERROR,
				(ora_errcode(1410),
				 errmsg("ORA-01410: invalid ROWID"),
				 errdetail("There is no row number %" PRId64 " in a table with the OID %u.",
						   (int64) number, relid)));
	PG_RETURN_ROWID(result);
}


/*
 * The pseudocolumn
 */

/*
 * Does this table have the pseudocolumn ROWID although it was not created
 * WITH ROWID?  The ROWIDs are made from how heap tables work.  Views can pass on
 * the ROWIDs of a table, and have no catalog entry for the column either.
 */
bool
relation_has_physical_rowid(Oid relid)
{
	HeapTuple	tuple;
	Form_pg_class classform;
	bool		result;

	tuple = SearchSysCache1(RELOID, ObjectIdGetDatum(relid));
	if (!HeapTupleIsValid(tuple))
		return false;
	classform = (Form_pg_class) GETSTRUCT(tuple);

	result = !classform->relhasrowid &&
		(classform->relkind == RELKIND_PARTITIONED_TABLE ||
		 ((classform->relkind == RELKIND_RELATION ||
		   classform->relkind == RELKIND_MATVIEW) &&
		  classform->relam == HEAP_TABLE_AM_OID));
	if (classform->relkind != RELKIND_VIEW)
	{
		ReleaseSysCache(tuple);
		return result;
	}
	ReleaseSysCache(tuple);

	return OidIsValid(ViewRowIdTable(relid));
}

/*
 * The value of the pseudocolumn for a tuple.  It is null for a tuple that is
 * not in a table yet.
 */
Datum
heap_tuple_get_rowid(HeapTuple tuple, bool *isnull)
{
	RowId		rowid;
	Relation	rel;

	*isnull = false;

	if (!OidIsValid(tuple->t_tableOid))
	{
		*isnull = true;
		return (Datum) 0;
	}

	/* The query has a lock on the table, so this can't change */
	rel = RelationIdGetRelation(tuple->t_tableOid);
	if (!RelationIsValid(rel))
		elog(ERROR, "could not open relation with OID %u",
			 tuple->t_tableOid);

	/*
	 * The flag in the tuple is not enough.  Older versions left it set, with
	 * the number 0 in all rows, in ALTER TABLE ... SET WITHOUT ROWID.
	 */
	if (rel->rd_rel->relhasrowid &&
		(tuple->t_data->t_infomask & HEAP_HASROWID))
	{
		uint64		number = (uint64) HeapTupleGetRowId(tuple);

		rowid = palloc_object(RowIdData);
		rowid->object = tuple->t_tableOid;
		rowid->block = (uint32) (number >> 32);
		rowid->check = (uint32) number;
		rowid->offset = 0;
		rowid->kind = ROWID_STORED;
	}
	else if (ItemPointerIsValid(&tuple->t_self))
	{
		rowid = palloc_object(RowIdData);
		rowid->object = rel->rd_locator.relNumber;
		rowid->block = ItemPointerGetBlockNumber(&tuple->t_self);
		rowid->check = HeapTupleHeaderGetRawXmin(tuple->t_data) &
			rowid_check_mask(rowid->block);
		rowid->offset = ItemPointerGetOffsetNumber(&tuple->t_self);
		rowid->kind = ROWID_PHYSICAL;
	}
	else
		rowid = NULL;
	RelationClose(rel);

	if (rowid == NULL)
	{
		*isnull = true;
		return (Datum) 0;
	}

	return RowIdGetDatum(rowid);
}


/*
 * Finding the current version of a row
 */

pg_noreturn static void
rowid_stale_error(const RowIdData *rowid, Oid relid)
{
	char		str[ROWID_TEXT_LEN + 1];
	char	   *relname = get_rel_name(relid);

	rowid_to_text(rowid, str);
	ereport(ERROR,
			(ora_errcode(1410),
			 errmsg("ORA-01410: invalid ROWID"),
			 errdetail("The row version that ROWID %s identifies is not in table \"%s\" any more, so the row was either updated or deleted.",
					   str, relname ? relname : "?"),
			 errhint("UPDATE changes the ROWID of a row. Query the ROWID again, use RETURNING ROWID in the UPDATE, or have the table store ROWIDs that don't change with ALTER TABLE ... SET WITH ROWID.")));
}

pg_noreturn static void
rowid_other_table_error(const RowIdData *rowid, Oid relid)
{
	char		str[ROWID_TEXT_LEN + 1];
	char	   *relname = get_rel_name(relid);

	rowid_to_text(rowid, str);
	ereport(ERROR,
			(ora_errcode(1410),
			 errmsg("ORA-01410: invalid ROWID"),
			 errdetail("ROWID %s is not from table \"%s\", or the table was rewritten since.",
					   str, relname ? relname : "?"),
			 errhint("TRUNCATE, VACUUM FULL, CLUSTER, ALTER TABLE, and restoring a dump can change the ROWIDs of all rows. Query the ROWID again.")));
}

static int
rowid_table_cmp(const void *a, const void *b)
{
	const RowIdTable *ta = a;
	const RowIdTable *tb = b;

	if (ta->kind != tb->kind)
		return (ta->kind < tb->kind) ? -1 : 1;
	if (ta->object != tb->object)
		return (ta->object < tb->object) ? -1 : 1;
	return 0;
}

/* Make the list of the tables that can have the rows of cache->tableoid */
static void
rowid_list_tables(RowIdCurrentCache *cache)
{
	List	   *relids;
	MemoryContext oldcxt;

	/* So that we see what was committed before we got our locks */
	AcceptInvalidationMessages();

	cache->ntables = 0;
	cache->tables = NULL;
	MemoryContextReset(cache->tables_cxt);

	oldcxt = MemoryContextSwitchTo(cache->tables_cxt);

	if (has_subclass(cache->tableoid) ||
		get_rel_relkind(cache->tableoid) == RELKIND_PARTITIONED_TABLE)
		relids = find_all_inheritors(cache->tableoid, NoLock, NULL);
	else
		relids = list_make1_oid(cache->tableoid);

	cache->tables = palloc_array(RowIdTable, list_length(relids));
	foreach_oid(relid, relids)
	{
		HeapTuple	tuple = SearchSysCache1(RELOID, ObjectIdGetDatum(relid));
		Form_pg_class classform;
		RowIdTable *table;

		/* ignore partitions that were dropped */
		if (!HeapTupleIsValid(tuple))
			continue;
		classform = (Form_pg_class) GETSTRUCT(tuple);

		if (RELKIND_HAS_STORAGE(classform->relkind))
		{
			table = &cache->tables[cache->ntables++];
			table->relid = relid;
			if (classform->relhasrowid)
			{
				table->kind = ROWID_STORED;
				table->object = relid;
			}
			else
			{
				table->kind = ROWID_PHYSICAL;
				table->object = classform->relfilenode;
				if (!RelFileNumberIsValid(table->object))
					table->object =
						RelationMapOidToFilenumber(relid, classform->relisshared);
			}
		}
		ReleaseSysCache(tuple);
	}
	qsort(cache->tables, cache->ntables, sizeof(RowIdTable), rowid_table_cmp);

	MemoryContextSwitchTo(oldcxt);
}

/*
 * Open the table that the ROWID is from.  Returns NULL for a stored ROWID,
 * which needs no further checks.
 */
static Relation
rowid_open_table(const RowIdData *rowid, RowIdCurrentCache *cache)
{
	RowIdTable	key;

	key.kind = rowid->kind;
	key.object = rowid->object;
	key.relid = InvalidOid;

	for (int attempt = 0; attempt < 2; attempt++)
	{
		RowIdTable *table;
		Relation	rel;

		/* The list can be outdated, so make a new one before giving up */
		if (attempt > 0 || cache->tables == NULL)
			rowid_list_tables(cache);

		table = bsearch(&key, cache->tables, cache->ntables,
						sizeof(RowIdTable), rowid_table_cmp);
		if (table == NULL)
			continue;
		if (rowid->kind == ROWID_STORED)
			return NULL;

		rel = try_relation_open(table->relid, AccessShareLock);
		if (rel == NULL)
			continue;
		if (rel->rd_locator.relNumber == rowid->object &&
			!rel->rd_rel->relhasrowid &&
			rel->rd_rel->relam == HEAP_TABLE_AM_OID)
			return rel;
		relation_close(rel, AccessShareLock);
	}

	rowid_other_table_error(rowid, cache->tableoid);
}

/* Did the snapshot see the insertion of this row version? */
static bool
rowid_inserter_visible(HeapTupleHeader tuple, Snapshot snapshot)
{
	TransactionId xmin = HeapTupleHeaderGetRawXmin(tuple);

	if (HeapTupleHeaderXminFrozen(tuple))
		return true;
	if (HeapTupleHeaderXminInvalid(tuple))
		return false;
	if (TransactionIdIsCurrentTransactionId(xmin))
		return HeapTupleHeaderGetCmin(tuple) < snapshot->curcid;
	return !XidInMVCCSnapshot(xmin, snapshot) && TransactionIdDidCommit(xmin);
}

/*
 * Get the tuple at this place if the given transaction made it, as far as the
 * bits in "mask" tell.  The caller has a lock on the buffer.
 */
static bool
rowid_get_version(Relation rel, Buffer buffer, ItemPointer tid,
				  TransactionId xmin, uint32 mask, HeapTuple tuple)
{
	Page		page = BufferGetPage(buffer);
	OffsetNumber offset = ItemPointerGetOffsetNumber(tid);
	ItemId		lp;

	if (offset < FirstOffsetNumber || offset > PageGetMaxOffsetNumber(page))
		return false;
	lp = PageGetItemId(page, offset);

	/*
	 * A redirect remains when a page cleanup removes the first versions of a
	 * row and keeps a later one in the same page.  It has no transaction
	 * number, so in general we can't know if the place was given to another
	 * row before that, which then was updated too.  But if the transaction
	 * that made our version also made the one that the redirect leads to,
	 * then this is the same row:  the place can't be given to another row
	 * before the transaction is finished, and then it can't make the new
	 * version of the other row any more.
	 */
	if (ItemIdIsRedirected(lp))
	{
		offset = ItemIdGetRedirect(lp);
		if (offset < FirstOffsetNumber || offset > PageGetMaxOffsetNumber(page))
			return false;
		lp = PageGetItemId(page, offset);
	}
	if (!ItemIdIsNormal(lp))
		return false;

	tuple->t_data = (HeapTupleHeader) PageGetItem(page, lp);
	tuple->t_len = ItemIdGetLength(lp);
	tuple->t_tableOid = RelationGetRelid(rel);
	ItemPointerSet(&tuple->t_self, BufferGetBlockNumber(buffer), offset);

	return ((HeapTupleHeaderGetRawXmin(tuple->t_data) ^ xmin) & mask) == 0;
}

/*
 * Find the version of the row that the snapshot sees, and return its ROWID.
 * If the row was deleted, or inserted after the snapshot, return the argument,
 * which no row that the snapshot sees has.
 */
static void
rowid_find_current(const RowIdData *rowid, RowIdCurrentCache *cache,
				   Snapshot snapshot, RowId result)
{
	Relation	rel;
	BlockNumber nblocks;
	ItemPointerData tid;
	TransactionId xmin = rowid->check;
	uint32		mask = rowid_check_mask(rowid->block);

	*result = *rowid;

	rel = rowid_open_table(rowid, cache);
	if (rel == NULL)
		return;

	ItemPointerSet(&tid, rowid->block, rowid->offset);
	nblocks = RelationGetNumberOfBlocks(rel);

	for (;;)
	{
		Buffer		buffer;
		HeapTupleData tuple;
		bool		visible;
		bool		done = false;

		CHECK_FOR_INTERRUPTS();

		/* VACUUM can truncate the table */
		if (ItemPointerGetBlockNumber(&tid) >= nblocks)
			rowid_stale_error(rowid, RelationGetRelid(rel));

		buffer = ReadBuffer(rel, ItemPointerGetBlockNumber(&tid));
		LockBuffer(buffer, BUFFER_LOCK_SHARE);

		if (!rowid_get_version(rel, buffer, &tid, xmin, mask, &tuple))
		{
			UnlockReleaseBuffer(buffer);
			rowid_stale_error(rowid, RelationGetRelid(rel));
		}

		/* From here on, we have the whole number */
		xmin = HeapTupleHeaderGetRawXmin(tuple.t_data);
		mask = PG_UINT32_MAX;

		visible = HeapTupleSatisfiesVisibility(&tuple, snapshot, buffer);
		HeapCheckForSerializableConflictOut(visible, rel, &tuple, buffer,
											snapshot);

		if (visible)
		{
			result->block = ItemPointerGetBlockNumber(&tuple.t_self);
			result->offset = ItemPointerGetOffsetNumber(&tuple.t_self);
			result->check = xmin & rowid_check_mask(result->block);
			done = true;
		}
		else if (!rowid_inserter_visible(tuple.t_data, snapshot))
		{
			bool		committed = TransactionIdDidCommit(xmin);
			bool		updated = (tuple.t_data->t_infomask & HEAP_UPDATED) != 0;

			UnlockReleaseBuffer(buffer);

			/*
			 * This version is too new for the snapshot, which can see an older
			 * one if this is the result of an UPDATE.  Nothing leads from
			 * here to there.  An UPDATE that moves a row to another partition
			 * does an INSERT there.
			 */
			if (committed && IsolationUsesXactSnapshot() &&
				(updated || rel->rd_rel->relispartition))
				ereport(ERROR,
						(errcode(ERRCODE_T_R_SERIALIZATION_FAILURE),
						 errmsg("could not serialize access due to concurrent update")));
			if (updated)
				rowid_stale_error(rowid, RelationGetRelid(rel));
			break;
		}
		else if (HeapTupleHeaderIndicatesMovedPartitions(tuple.t_data))
		{
			UnlockReleaseBuffer(buffer);
			ereport(ERROR,
					(ora_errcode(1410),
					 errmsg("ORA-01410: invalid ROWID"),
					 errdetail("The row was moved to another partition by an update."),
					 errhint("Query the ROWID again.")));
		}
		else if (ItemPointerEquals(&tuple.t_self, &tuple.t_data->t_ctid))
			done = true;		/* the row was deleted */
		else
		{
			/* The row was updated, and the snapshot can see that */
			tid = tuple.t_data->t_ctid;
			xmin = HeapTupleHeaderGetUpdateXid(tuple.t_data);
		}

		UnlockReleaseBuffer(buffer);
		if (done)
			break;
	}

	relation_close(rel, AccessShareLock);
}

/*
 * Get what earlier calls remembered.  The result of the last call is kept if
 * the snapshot still sees the same.
 */
static RowIdCurrentCache *
get_rowid_current_cache(FunctionCallInfo fcinfo, Oid tableoid,
						Snapshot snapshot)
{
	RowIdCurrentCache *cache = fcinfo->flinfo->fn_extra;

	if (cache == NULL)
	{
		cache = MemoryContextAllocZero(fcinfo->flinfo->fn_mcxt,
									   sizeof(RowIdCurrentCache));
		cache->tables_cxt = AllocSetContextCreate(fcinfo->flinfo->fn_mcxt,
												  "tables of a ROWID",
												  ALLOCSET_SMALL_SIZES);
		cache->result_cxt = AllocSetContextCreate(fcinfo->flinfo->fn_mcxt,
												  "current ROWIDs",
												  ALLOCSET_SMALL_SIZES);
		fcinfo->flinfo->fn_extra = cache;
	}

	if (cache->tableoid != tableoid ||
		cache->lxid != MyProc->vxid.lxid ||
		cache->xmin != snapshot->xmin || cache->xmax != snapshot->xmax ||
		cache->xcnt != snapshot->xcnt || cache->curcid != snapshot->curcid)
	{
		cache->arg = NULL;
		cache->result = NULL;
		MemoryContextReset(cache->result_cxt);
		if (cache->tableoid != tableoid || cache->lxid != MyProc->vxid.lxid)
			cache->tables = NULL;

		cache->tableoid = tableoid;
		cache->lxid = MyProc->vxid.lxid;
		cache->xmin = snapshot->xmin;
		cache->xmax = snapshot->xmax;
		cache->xcnt = snapshot->xcnt;
		cache->curcid = snapshot->curcid;
	}

	return cache;
}

static Snapshot
get_rowid_snapshot(void)
{
	Snapshot	snapshot = GetActiveSnapshot();

	if (snapshot->snapshot_type != SNAPSHOT_MVCC)
		elog(ERROR, "ROWIDs need an MVCC snapshot");
	return snapshot;
}

static void *
find_cached_result(RowIdCurrentCache *cache, const void *arg, Size argsize)
{
	if (cache->arg != NULL && cache->argsize == argsize &&
		memcmp(cache->arg, arg, argsize) == 0)
	{
		void	   *result = palloc(cache->resultsize);

		memcpy(result, cache->result, cache->resultsize);
		return result;
	}
	return NULL;
}

static void
remember_result(RowIdCurrentCache *cache, const void *arg, Size argsize,
				const void *result, Size resultsize)
{
	if (cache->arg == NULL || cache->argsize != argsize ||
		cache->resultsize != resultsize)
	{
		cache->arg = NULL;
		MemoryContextReset(cache->result_cxt);
		cache->result = MemoryContextAlloc(cache->result_cxt, resultsize);
		cache->arg = MemoryContextAlloc(cache->result_cxt, argsize);
		cache->argsize = argsize;
		cache->resultsize = resultsize;
	}
	memcpy(cache->arg, arg, argsize);
	memcpy(cache->result, result, resultsize);
}

/*
 * rowid_current(rowid, regclass) returns rowid
 *
 * The ROWID that the row has in the version that the current snapshot sees.
 * Parse analysis adds calls of this.
 */
Datum
rowid_current(PG_FUNCTION_ARGS)
{
	RowId		rowid = PG_GETARG_ROWID(0);
	Snapshot	snapshot = get_rowid_snapshot();
	RowIdCurrentCache *cache;
	RowId		result;

	cache = get_rowid_current_cache(fcinfo, PG_GETARG_OID(1), snapshot);
	result = find_cached_result(cache, rowid, sizeof(RowIdData));
	if (result == NULL)
	{
		result = palloc_object(RowIdData);
		rowid_find_current(rowid, cache, snapshot, result);
		remember_result(cache, rowid, sizeof(RowIdData),
						result, sizeof(RowIdData));
	}
	PG_RETURN_ROWID(result);
}

/* The same for the elements of an array */
Datum
rowid_current_array(PG_FUNCTION_ARGS)
{
	ArrayType  *array = PG_GETARG_ARRAYTYPE_P(0);
	Snapshot	snapshot = get_rowid_snapshot();
	RowIdCurrentCache *cache;
	ArrayType  *result;

	cache = get_rowid_current_cache(fcinfo, PG_GETARG_OID(1), snapshot);
	result = find_cached_result(cache, array, VARSIZE(array));
	if (result == NULL)
	{
		Datum	   *elems;
		bool	   *nulls;
		int			nelems;
		RowId		current;

		/* the array can also be of type urowid[] */
		deconstruct_array(array, ARR_ELEMTYPE(array), sizeof(RowIdData),
						  false, TYPALIGN_INT, &elems, &nulls, &nelems);
		if (nelems == 0)
			PG_RETURN_ARRAYTYPE_P(array);

		current = palloc_array(RowIdData, nelems);
		for (int i = 0; i < nelems; i++)
		{
			if (nulls[i])
				continue;
			rowid_find_current(DatumGetRowId(elems[i]), cache, snapshot,
							   &current[i]);
			elems[i] = RowIdGetDatum(&current[i]);
		}
		result = construct_md_array(elems, nulls, ARR_NDIM(array),
									ARR_DIMS(array), ARR_LBOUND(array),
									ARR_ELEMTYPE(array), sizeof(RowIdData),
									false, TYPALIGN_INT);
		remember_result(cache, array, VARSIZE(array),
						result, VARSIZE(result));
	}
	PG_RETURN_ARRAYTYPE_P(result);
}
