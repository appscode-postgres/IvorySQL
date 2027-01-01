/*-------------------------------------------------------------------------
 *
 * pl_open_record.c
 *		Records whose parts are changed in place.
 *
 * A record in a collection, or in another record, is a flat composite value.
 * To change one element of a collection in it, as in "a(i).list(j) := 1", it
 * would have to be taken apart, the collection converted from an array and
 * back, and the record put together again, each time.
 *
 * So a record with a big collection in it is opened at the first such change.
 * An open record is an expanded record that has its collections as expanded
 * ones and the records in it as open ones, as far as they have been changed.
 * These are its parts.  When somebody wants the value of a field that a part
 * stands for, the expanded record gets it from the part; see er_pending in
 * struct ExpandedRecordHeader.  So every reader sees the current value, and
 * to everybody else an open record is a composite value like any other.  A
 * copy of it, as datumCopy() makes it, is flat and independent.
 *
 * Portions Copyright (c) 2026, IvorySQL Global Development Team
 *
 * IDENTIFICATION
 *	  src/pl/plisql/src/pl_open_record.c
 *
 *-------------------------------------------------------------------------
 */

#include "postgres.h"

#include "access/htup_details.h"
#include "miscadmin.h"
#include "utils/memutils.h"
#include "utils/typcache.h"

#include "pl_collection.h"

/*
 * Smaller records are not opened.  Copying them takes little time, and an open
 * one needs some kilobytes, which matters if there are many.
 */
#define OPEN_RECORD_MIN_SIZE	2048

static Datum fetch_part(ExpandedRecordHeader *erh, int fnumber, void *arg,
						bool *isnull);

/*
 * Get the open record that value, which is a composite one, refers to, or NULL
 * if it is not an open record.
 */
PLiSQL_open_record *
plisql_datum_open_record(Datum value)
{
	ExpandedRecordHeader *erh;

	if (!VARATT_IS_EXTERNAL_EXPANDED(DatumGetPointer(value)))
		return NULL;
	erh = (ExpandedRecordHeader *) DatumGetEOHP(value);
	Assert(erh->er_magic == ER_MAGIC);

	return erh->er_fetch_pending == fetch_part ?
		(PLiSQL_open_record *) erh->er_fetch_arg : NULL;
}

/*
 * Does an open record still have the fields that its type has now?
 */
bool
plisql_open_record_is_valid(PLiSQL_open_record *rec)
{
	ExpandedRecordHeader *erh = rec->erh;
	TupleDesc	tupdesc = lookup_rowtype_tupdesc(erh->er_typeid, erh->er_typmod);
	bool		result = tupdesc == erh->er_tupdesc;

	ReleaseTupleDesc(tupdesc);
	return result;
}

/*
 * Open a record that is not NULL.  It becomes a child of parent.  Returns NULL
 * if that is not worth it.
 */
PLiSQL_open_record *
plisql_open_record(Datum value, Oid typid, int32 typmod, MemoryContext parent)
{
	HeapTupleHeader td;
	HeapTupleData tuple;
	ExpandedRecordHeader *erh;
	PLiSQL_open_record *rec;

	check_stack_depth();

	td = DatumGetHeapTupleHeader(value);
	if (HeapTupleHeaderGetDatumLength(td) < OPEN_RECORD_MIN_SIZE)
		return NULL;

	tuple.t_len = HeapTupleHeaderGetDatumLength(td);
	ItemPointerSetInvalid(&tuple.t_self);
	tuple.t_tableOid = InvalidOid;
	tuple.t_data = td;

	erh = make_expanded_record_from_typeid(typid, typmod, CurrentMemoryContext);
	if (ExpandedRecordIsDomain(erh))
	{
		/* each new value would have to be checked as a whole */
		DeleteExpandedObject(ExpandedRecordGetDatum(erh));
		return NULL;
	}
	expanded_record_set_tuple(erh, &tuple, true, true);
	deconstruct_expanded_record(erh);

	rec = MemoryContextAllocZero(erh->hdr.eoh_context,
								 sizeof(PLiSQL_open_record));
	rec->erh = erh;
	rec->parts = MemoryContextAllocZero(erh->hdr.eoh_context,
										erh->nfields * sizeof(PLiSQL_record_part));
	erh->er_fetch_pending = fetch_part;
	erh->er_fetch_arg = rec;

	/* it is complete now */
	MemoryContextSetParent(erh->hdr.eoh_context, parent);

	return rec;
}

/*
 * The expanded record wants to know the value of a field that has a part.
 */
static Datum
fetch_part(ExpandedRecordHeader *erh, int fnumber, void *arg, bool *isnull)
{
	PLiSQL_record_part *part = &((PLiSQL_open_record *) arg)->parts[fnumber - 1];

	check_stack_depth();

	*isnull = part->isnull;
	if (part->isnull)
		return (Datum) 0;
	if (part->rec != NULL)
		return plisql_open_record_datum(part->rec);
	if (part->coll == NULL)
		elog(ERROR, "no part found for field %d of a record", fnumber);
	return plisql_collection_flatten_sql(part->coll, isnull);
}

static void
drop_part(PLiSQL_open_record *rec, int fnumber)
{
	PLiSQL_record_part old = rec->parts[fnumber - 1];

	memset(&rec->parts[fnumber - 1], 0, sizeof(PLiSQL_record_part));
	plisql_collection_free(old.coll);
	plisql_open_record_free(old.rec);
}

/*
 * Get the value of a field.  A collection can be an expanded one, and it must
 * not be changed.
 */
Datum
plisql_open_record_get(PLiSQL_open_record *rec, int fnumber, bool *isnull)
{
	PLiSQL_record_part *part = &rec->parts[fnumber - 1];

	*isnull = part->isnull;
	if (part->isnull)
		return (Datum) 0;
	if (part->coll != NULL)
		return plisql_collection_get_expanded_ro(part->coll, isnull);
	if (part->rec != NULL)
		return plisql_open_record_datum(part->rec);
	return expanded_record_get_field(rec->erh, fnumber, isnull);
}

/*
 * Get the collection in a field, or NULL if that is a NULL value.  It must not
 * be changed unless it is used as described at plisql_open_record_change().
 */
PLiSQL_expanded_collection *
plisql_open_record_collection(PLiSQL_open_record *rec, int fnumber,
							  const PLiSQL_coll_meta *meta)
{
	PLiSQL_record_part *part = &rec->parts[fnumber - 1];
	Datum		value;
	bool		isnull;

	if (part->coll != NULL)
		return part->coll;

	value = expanded_record_get_field(rec->erh, fnumber, &isnull);
	if (!isnull)
		part->coll = plisql_collection_from_datum(value, false, meta,
												  rec->erh->hdr.eoh_context);
	else if (PLISQL_TBL_IS_ASSOC(meta->tbl_kind))
	{
		/* it is never null, but stays so for others until it is changed */
		part->coll = plisql_collection_new(meta, rec->erh->hdr.eoh_context);
		part->isnull = true;
	}
	return part->coll;
}

/*
 * Get the record in a field as an open one, or NULL if it is a NULL value or
 * not worth opening.
 */
PLiSQL_open_record *
plisql_open_record_record(PLiSQL_open_record *rec, int fnumber, Oid typid,
						  int32 typmod)
{
	PLiSQL_record_part *part = &rec->parts[fnumber - 1];
	Datum		value;
	bool		isnull;

	if (part->rec != NULL && plisql_open_record_is_valid(part->rec))
		return part->rec;

	value = expanded_record_get_field(rec->erh, fnumber, &isnull);
	drop_part(rec, fnumber);
	if (!isnull)
		part->rec = plisql_open_record(value, typid, typmod,
									   rec->erh->hdr.eoh_context);
	return part->rec;
}

/*
 * The part of a field is going to be changed.
 *
 * This comes before the change, as it can fail.  If the change fails then, the
 * field has the same value as before, although the record asks for it again.
 * Only plisql_open_record_changed() tells that a NULL value is not one any
 * more.
 */
void
plisql_open_record_change(PLiSQL_open_record *rec, int fnumber)
{
	expanded_record_set_pending(rec->erh, fnumber, fetch_part, rec);
}

void
plisql_open_record_changed(PLiSQL_open_record *rec, int fnumber)
{
	rec->parts[fnumber - 1].isnull = false;
}

/*
 * Assign to a field as a whole.
 */
void
plisql_open_record_set(PLiSQL_open_record *rec, int fnumber, Datum value,
					   bool isnull)
{
	expanded_record_set_field_internal(rec->erh, fnumber, value, isnull,
									   true, false);
	drop_part(rec, fnumber);
}

void
plisql_open_record_free(PLiSQL_open_record *rec)
{
	if (rec != NULL)
		DeleteExpandedObject(ExpandedRecordGetDatum(rec->erh));
}
