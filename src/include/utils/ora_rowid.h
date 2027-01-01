/*-------------------------------------------------------------------------
 *
 * ora_rowid.h
 *	  The data types ROWID and UROWID
 *
 * Portions Copyright (c) 2023-2026, IvorySQL Global Development Team
 *
 * src/include/utils/ora_rowid.h
 *
 *-------------------------------------------------------------------------
 */
#ifndef ORA_ROWID_H
#define ORA_ROWID_H

#include "access/htup.h"
#include "fmgr.h"

/*
 * There are two kinds of ROWIDs.
 *
 * A physical ROWID identifies a row version of an ordinary table.  "object"
 * is the file number of the table, "block" and "offset" are the place in the
 * file, and "check" is the transaction that made the version, see
 * rowid_check_mask() for very large tables.  VACUUM can give the place to
 * another row, but that row has another transaction, so the old ROWID doesn't
 * get mistaken for it.
 *
 * A stored ROWID identifies a row of a table that was created WITH ROWID, and
 * does not change as long as the row lives.  "object" is the OID of the table,
 * and "block" and "check" are the two halves of the number of the row, which
 * is never negative.
 *
 * ROWIDs are stored in tables, and there must not be any padding bytes.
 */
typedef struct RowIdData
{
	uint32		object;
	uint32		block;
	uint32		check;
	uint16		offset;
	uint16		kind;
} RowIdData;

typedef RowIdData *RowId;

#define ROWID_PHYSICAL	0
#define ROWID_STORED	1

/* number of characters of the text form */
#define ROWID_TEXT_LEN	18

StaticAssertDecl(sizeof(RowIdData) == 16, "RowIdData has padding bytes");

static inline RowId
DatumGetRowId(Datum X)
{
	return (RowId) DatumGetPointer(X);
}

static inline Datum
RowIdGetDatum(const RowIdData *X)
{
	return PointerGetDatum(X);
}

#define PG_GETARG_ROWID(n)	DatumGetRowId(PG_GETARG_DATUM(n))
#define PG_RETURN_ROWID(x)	return RowIdGetDatum(x)

static inline uint64
RowIdGetStoredNumber(const RowIdData *rowid)
{
	return ((uint64) rowid->block << 32) | rowid->check;
}

extern Datum heap_tuple_get_rowid(HeapTuple tuple, bool *isnull);
extern int	rowid_compare(const RowIdData *a, const RowIdData *b);
extern bool relation_has_physical_rowid(Oid relid);

#endif							/* ORA_ROWID_H */
