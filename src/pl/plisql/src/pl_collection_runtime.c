/*-------------------------------------------------------------------------
 *
 * pl_collection_runtime.c
 *		Sparse collection runtime for Oracle nested tables, VARRAYs and
 *		associative arrays.
 *
 * Implements the interface in pl_collection.h: an expanded-datum collection
 * holding present elements in a sorted entry vector, so that DELETE(i)
 * leaves a hole and EXISTS/NEXT/PRIOR can traverse across holes -- the
 * defining behavior of a nested table, which the dense array representation
 * in pl_collection.c cannot express.
 *
 * WHERE THE POLICY LIVES
 *
 * This file answers for what a collection IS -- what subscripts exist, what
 * a hole is, what each operation does to the entry vector.  It does not
 * decide which of those operations a particular declared collection is
 * allowed to ask for.  That belongs to the caller, because it varies by
 * collection kind:
 *
 *		set() will create an entry at any valid subscript, which is what an
 *		associative array needs.  A nested table may not be grown that way,
 *		so exec_stmt_coll_assign() requires the subscript to be one that
 *		EXTEND has allocated already.
 *
 *		delete() refuses on a VARRAY here, because "dense" is a property of
 *		the kind and the kind is recorded in meta.
 *
 * Keeping the split that way is what let the compiler migrate one operation
 * at a time without the runtime having to know how far along it was.
 *
 * Portions Copyright (c) 2026, IvorySQL Global Development Team
 *
 * IDENTIFICATION
 *	  src/pl/plisql/src/pl_collection_runtime.c
 *
 *-------------------------------------------------------------------------
 */

#include "postgres.h"

#include "access/detoast.h"
#include "common/int.h"
#include "catalog/pg_type_d.h"
#include "lib/stringinfo.h"
#include "miscadmin.h"
#include "utils/array.h"
#include "utils/builtins.h"
#include "utils/datum.h"
#include "utils/json.h"
#include "utils/lsyscache.h"
#include "utils/memutils.h"
#include "utils/ora_errnum.h"

#include "pl_collection.h"
#include "plisql.h"

const PLiSQL_lobs *plisql_element_lobs = NULL;

/* How many elements with LOBs of tables were read? */
uint64		plisql_element_lobs_read = 0;

static Size plisql_collection_get_flat_size(ExpandedObjectHeader *eohptr);
static void plisql_collection_flatten_into(ExpandedObjectHeader *eohptr,
										   void *result, Size allocated_size);
static void coll_build_flat(PLiSQL_expanded_collection *coll);
static void coll_check_same_type(const PLiSQL_coll_meta *a,
								 const PLiSQL_coll_meta *b);
static const PLiSQL_coll_meta *coll_copy_meta(const PLiSQL_coll_meta *meta,
											  MemoryContext cxt);
static void coll_invalidate_flat(PLiSQL_expanded_collection *coll);
static void coll_enlarge(PLiSQL_expanded_collection *coll, int needed);
static void coll_store_value(PLiSQL_expanded_collection *coll, int pos,
							 Datum value, bool isnull);
static void coll_validate_flat(struct varlena *flat);
static PLiSQL_expanded_collection *coll_from_internal_flat(struct varlena *flat,
																   const PLiSQL_coll_meta *meta,
																   MemoryContext parentcontext);
static text *coll_copy_string(PLiSQL_expanded_collection *coll,
							  const text *string);
static PLiSQL_expanded_collection *coll_copy(PLiSQL_expanded_collection *src,
											 MemoryContext parentcontext);

const ExpandedObjectMethods plisql_collection_methods =
{
	plisql_collection_get_flat_size,
	plisql_collection_flatten_into
};

/*
 * The subscripts that the elem[] form of a collection carries between its null
 * bitmap and its data if they are not 1 .. n; see coll_add_subscripts().
 */
typedef struct CollSubscripts
{
	uint32		magic;
	int32		tbl_kind;		/* a PLiSQL_tbl_kind value */
	int32		maxindex;		/* see ec_maxindex */

	/*
	 * The subscripts or, for string subscripts, the end of each one in the
	 * character data that follows this array.
	 */
	int32		index[FLEXIBLE_ARRAY_MEMBER];
}			CollSubscripts;

#define COLL_SUBSCRIPTS_MAGIC	0x7C0115C5
#define COLL_SUBSCRIPTS_SIZE(n) \
	(offsetof(CollSubscripts, index) + (Size) (n) * sizeof(int32))

static ArrayType *array_set_subscripts(ArrayType *arr,
									   const CollSubscripts *subs,
									   Size size);

/*
 * Raise if the collection was never initialized.  A NULL coll pointer is how
 * an atomically NULL collection is represented; see pl_collection.h.
 */
void
plisql_collection_check_initialized(PLiSQL_expanded_collection *coll,
								   const char *method)
{
	if (coll == NULL)
		ereport(ERROR,
				(errcode(ERRCODE_COLLECTION_IS_NULL),
				 errmsg("reference to uninitialized collection"),
				 errdetail("Collection method \"%s\" was applied to a collection that has not been initialized.",
						   method)));
}

/*
 * Raise if idx is not a legal subscript for this collection's kind.  EXISTS
 * deliberately does not call this: Oracle defines it never to raise, which
 * is what makes it usable as a guard.
 */
void
plisql_collection_check_subscript(const PLiSQL_coll_meta *meta, int32 idx)
{
	if (PLISQL_TBL_IS_ASSOC(meta->tbl_kind))
		return;					/* any integer will do */

	if (idx < 1)
		ereport(ERROR,
				(errcode(ERRCODE_SUBSCRIPT_OUTSIDE_LIMIT),
				 errmsg("subscript %d is outside the valid range for a collection",
						idx),
				 errdetail("Collection subscripts start at 1.")));

	if (meta->tbl_kind == PLISQL_TBL_VARRAY &&
		meta->varray_limit >= 0 && idx > meta->varray_limit)
		ereport(ERROR,
				(errcode(ERRCODE_SUBSCRIPT_OUTSIDE_LIMIT),
				 errmsg("subscript %d exceeds the declared VARRAY limit %d",
						idx, meta->varray_limit)));
}

/*
 * A collection value is always one-dimensional: every collection-producing
 * path builds it that way, and all of the operations on it interpret the
 * value through a single (lower bound .. upper bound) subscript range.  A
 * multidimensional value has no such range, so it must be rejected at every
 * entry point rather than at some of them.
 *
 * An empty collection (ARR_NDIM == 0) passes this check: it is legal, and
 * what it means differs per operation, so each caller handles it itself.
 */
void
plisql_collection_check_ndim(ArrayType *arr)
{
	if (ARR_NDIM(arr) > 1)
		ereport(ERROR,
				(errcode(ERRCODE_ARRAY_SUBSCRIPT_ERROR),
				 errmsg("collection must be one-dimensional"),
				 errdetail("This collection value has %d dimensions.",
						   ARR_NDIM(arr))));
}

/*
 * Binary search for idx.  Returns the position it occupies if present, or
 * the position it would be inserted at if not; *found says which.
 */
static int
coll_search(PLiSQL_expanded_collection *coll, int32 idx, bool *found)
{
	int			lo = 0;
	int			hi = coll->nentries;

	while (lo < hi)
	{
		int			mid = lo + (hi - lo) / 2;

		if (coll->entries[mid].index < idx)
			lo = mid + 1;
		else
			hi = mid;
	}

	*found = (lo < coll->nentries && coll->entries[lo].index == idx);
	return lo;
}

/*
 * Compare string subscripts, in the byte order that Oracle uses by default.
 */
static int
coll_compare_strings(const text *a, const text *b)
{
	int			la = VARSIZE_ANY_EXHDR(a);
	int			lb = VARSIZE_ANY_EXHDR(b);
	int			cmp = memcmp(VARDATA_ANY(a), VARDATA_ANY(b), Min(la, lb));

	return cmp != 0 ? cmp : pg_cmp_s32(la, lb);
}

/*
 * coll_search() for either kind of subscript.
 */
static int
coll_search_key(PLiSQL_expanded_collection *coll, const PLiSQL_coll_key *key,
				bool *found)
{
	int			lo = 0;
	int			hi = coll->nentries;

	if (coll->meta.tbl_kind != PLISQL_TBL_ASSOC_STRING)
		return coll_search(coll, key->index, found);

	/* it often is the last one or a new one after it */
	if (hi > 0 &&
		coll_compare_strings(coll->entries[hi - 1].string, key->string) < 0)
		lo = hi;

	while (lo < hi)
	{
		int			mid = lo + (hi - lo) / 2;

		if (coll_compare_strings(coll->entries[mid].string, key->string) < 0)
			lo = mid + 1;
		else
			hi = mid;
	}

	*found = (lo < coll->nentries &&
			  coll_compare_strings(coll->entries[lo].string, key->string) == 0);
	return lo;
}

/*
 * Ensure room for at least "needed" entries.  Growth is doubling, which is
 * what makes EXTEND amortized O(1) rather than unconditionally O(1).
 */
static void
coll_enlarge(PLiSQL_expanded_collection *coll, int needed)
{
	MemoryContext oldcxt;
	int64		newmax;

	if (needed <= coll->maxentries)
		return;

	/*
	 * Widen to int64 while doubling: needed can approach
	 * PLISQL_COLL_MAX_INDEX, and doubling an int past 2^30 overflows a
	 * 32-bit signed int, wrapping negative and then looping forever (the
	 * growth condition "newmax < needed" stays satisfied by a negative
	 * newmax).  AllocSizeIsValid() below is what actually turns "too big"
	 * into a clean error instead of a hang or a bogus allocation size.
	 */
	newmax = (coll->maxentries > 0) ? (int64) coll->maxentries * 2 : 16;
	while (newmax < needed)
		newmax *= 2;

	if (newmax > PG_INT32_MAX ||
		!AllocSizeIsValid((Size) newmax * sizeof(PLiSQL_collection_entry)))
		ereport(ERROR,
				(errcode(ERRCODE_PROGRAM_LIMIT_EXCEEDED),
				 errmsg("collection is too large")));

	oldcxt = MemoryContextSwitchTo(coll->ec_context);
	if (coll->entries == NULL)
		coll->entries = (PLiSQL_collection_entry *)
			palloc((Size) newmax * sizeof(PLiSQL_collection_entry));
	else
		coll->entries = (PLiSQL_collection_entry *)
			repalloc(coll->entries, (Size) newmax * sizeof(PLiSQL_collection_entry));
	MemoryContextSwitchTo(oldcxt);

	coll->maxentries = (int) newmax;
}

/*
 * Any mutation invalidates the cached flat value.
 *
 * The old copies are freed here rather than left to accumulate: every
 * consumer re-fetches through plisql_collection_flatten_sql() or the EOH
 * flatten methods before use (see their callers), and PL/iSQL execution is
 * single-threaded, so nothing can still be holding a reference to the
 * previous flat value once a mutation has invalidated it.
 *
 * An earlier version of this eager free was reverted after it appeared to
 * cause an intermittent pfree() assertion failure.  That crash is now
 * understood to have been plisql_collection_new() leaving fflat
 * uninitialized (fixed above): coll->fflat held garbage rather than NULL,
 * so "if (coll->fflat != NULL) pfree(coll->fflat)" here freed whatever
 * uninitialized memory happened to be there, not a real dangling reference.
 * With fflat properly NULL-initialized at construction, this is safe.
 */
static void
coll_invalidate_flat(PLiSQL_expanded_collection *coll)
{
	if (coll->fvalue != NULL)
	{
		pfree(coll->fvalue);
		coll->fvalue = NULL;
	}
	if (coll->fflat != NULL)
	{
		pfree(coll->fflat);
		coll->fflat = NULL;
	}
}

/*
 * Get a value of the element type as a collection that belongs to coll.
 *
 * A read-write pointer to an expanded collection means that the caller gives
 * it away.  Everything else is copied.
 */
static PLiSQL_expanded_collection *
coll_import_element(PLiSQL_expanded_collection *coll, Datum value)
{
	const PLiSQL_coll_meta *elemmeta = coll->meta.elemmeta;
	PLiSQL_expanded_collection *child;

	check_stack_depth();

	if (DatumIsExpandedCollection(value))
	{
		child = (PLiSQL_expanded_collection *) DatumGetEOHP(value);
		if (elemmeta != NULL)
			coll_check_same_type(&child->meta, elemmeta);
		if (!VARATT_IS_EXTERNAL_EXPANDED_RW(DatumGetPointer(value)))
			return coll_copy(child, coll->ec_context);
		MemoryContextSetParent(child->ec_context, coll->ec_context);
		return child;
	}
	if (coll->meta.elemtypoid != PLISQL_COLLECTIONOID)
		return plisql_collection_from_datum(value, false, elemmeta,
											coll->ec_context);
	if (elemmeta != NULL)
		return plisql_collection_from_internal(value, false, elemmeta,
											   coll->ec_context);
	return plisql_collection_ref(value, coll->ec_context);
}

/*
 * Copy an element value into the collection.  A value that is stored out of
 * line in a table has to be fetched: the collection can outlive the row, as
 * the variables of a package outlive the transaction.
 */
static Datum
coll_copy_value(PLiSQL_expanded_collection *coll, Datum value)
{
	MemoryContext oldcxt;

	if (PLISQL_COLL_IS_NESTED(&coll->meta))
		return EOHPGetRODatum(&coll_import_element(coll, value)->hdr);

	oldcxt = MemoryContextSwitchTo(coll->ec_context);
	if (coll->meta.elmlen == -1 &&
		VARATT_IS_EXTERNAL_NON_EXPANDED(DatumGetPointer(value)))
		value = PointerGetDatum(detoast_external_attr((struct varlena *)
													  DatumGetPointer(value)));
	else
	{
		/* datumCopy() already short-circuits the pass-by-value case */
		value = datumCopy(value, coll->meta.elmbyval, coll->meta.elmlen);
	}
	MemoryContextSwitchTo(oldcxt);

	return value;
}

/*
 * An associative array is never null, and so neither are those elements.
 */
static bool
coll_has_assoc_elements(PLiSQL_expanded_collection *coll)
{
	return coll->meta.elemmeta != NULL &&
		PLISQL_TBL_IS_ASSOC(coll->meta.elemmeta->tbl_kind);
}

static Datum
coll_empty_element(PLiSQL_expanded_collection *coll)
{
	return EOHPGetRODatum(&plisql_collection_new(coll->meta.elemmeta,
												 coll->ec_context)->hdr);
}

/*
 * Store value at position pos, copying a pass-by-reference datum into
 * ec_context so the object owns every element it holds.
 */
static void
coll_store_value(PLiSQL_expanded_collection *coll, int pos,
				 Datum value, bool isnull)
{
	coll->entries[pos].lobs = NULL;
	if (isnull && coll_has_assoc_elements(coll))
	{
		coll->entries[pos].value = coll_empty_element(coll);
		coll->entries[pos].isnull = false;
	}
	else if (isnull)
	{
		coll->entries[pos].value = (Datum) 0;
		coll->entries[pos].isnull = true;
	}
	else
	{
		coll->entries[pos].value = coll_copy_value(coll, value);
		coll->entries[pos].isnull = false;
	}
}

/*
 * Free entry's current value, which a mutation is about to overwrite or
 * drop.  A no-op for a NULL entry or a pass-by-value type, neither of which
 * owns any separate allocation.
 *
 * Freeing at once is safe because no stored value is handed out beyond the
 * runtime's own callers: plisql_collection_get() returns it to C code that
 * uses it before the next mutation, and the SQL-callable read adapter copies
 * it (see plisql_coll_get_internal()).
 */
static void
coll_free_value(PLiSQL_expanded_collection *coll, PLiSQL_collection_entry *entry)
{
	if (entry->isnull || coll->meta.elmbyval)
		return;

	if (PLISQL_COLL_IS_NESTED(&coll->meta))
	{
		plisql_collection_free((PLiSQL_expanded_collection *)
							   DatumGetEOHP(entry->value));
		return;
	}
	if (coll->meta.elmlen == -1 &&
		VARATT_IS_EXTERNAL_EXPANDED(DatumGetPointer(entry->value)))
	{
		plisql_open_record_free(plisql_datum_open_record(entry->value));
		return;
	}
	pfree(DatumGetPointer(entry->value));
}

/* Say what is known about the LOBs in the value of an entry */
void
plisql_collection_set_lobs(PLiSQL_expanded_collection *coll,
						   PLiSQL_collection_entry *entry,
						   const PLiSQL_lobs *lobs)
{
	PLiSQL_lobs *old = entry->lobs;

	entry->lobs = plisql_copy_lobs(coll->ec_context, lobs);
	if (old != NULL)
		pfree(old);
	if (lobs != NULL)
		coll->has_lobs = true;
}

/*
 * Free everything that the entries from "start" up to but not including "end"
 * own, and close the gap.
 */
static void
coll_remove_entries(PLiSQL_expanded_collection *coll, int start, int end)
{
	for (int i = start; i < end; i++)
	{
		coll_free_value(coll, &coll->entries[i]);
		plisql_collection_set_lobs(coll, &coll->entries[i], NULL);
		if (coll->entries[i].string != NULL)
			pfree(coll->entries[i].string);
	}
	if (end < coll->nentries)
		memmove(&coll->entries[start], &coll->entries[end],
				(coll->nentries - end) * sizeof(PLiSQL_collection_entry));
	coll->nentries -= end - start;
}

/*
 * Does the elem[] form need subscripts?
 */
static bool
coll_needs_subscripts(PLiSQL_expanded_collection *coll)
{
	int			n = coll->nentries;

	if (n == 0)
		return false;

	switch (coll->meta.tbl_kind)
	{
		case PLISQL_TBL_ASSOC_STRING:
			return true;
		case PLISQL_TBL_ASSOC_INT:
			return coll->entries[0].index != 1 || coll->entries[n - 1].index != n;
		default:
			return coll->ec_maxindex != n;
	}
}

/*
 * Add the subscripts of a sparse collection or associative array to its dense
 * elem[] form.
 *
 * Collections travel between routines as elem[] values: arguments, results
 * and OUT parameters.  The dense array alone would renumber the elements
 * after a hole, so the subscripts go into the space between the array's null
 * bitmap and its data.  ArrayType allows that: dataoffset says where the data
 * starts, and array functions rely on it rather than recomputing the size of
 * the header.  To everything but this file the result is a plain dense array,
 * and any array operation yields a new array without the subscripts.
 */
static ArrayType *
coll_add_subscripts(PLiSQL_expanded_collection *coll, ArrayType *dense)
{
	int			n = coll->nentries;
	Size		size = COLL_SUBSCRIPTS_SIZE(n);
	bool		strings = (coll->meta.tbl_kind == PLISQL_TBL_ASSOC_STRING);
	ArrayType  *result;
	CollSubscripts *subs;

	if (strings)
	{
		for (int i = 0; i < n; i++)
			size += VARSIZE_ANY_EXHDR(coll->entries[i].string);
	}
	if (!AllocSizeIsValid(size))
		ereport(ERROR,
				(errcode(ERRCODE_PROGRAM_LIMIT_EXCEEDED),
				 errmsg("collection is too large")));

	subs = (CollSubscripts *) palloc0(size);
	subs->magic = COLL_SUBSCRIPTS_MAGIC;
	subs->tbl_kind = coll->meta.tbl_kind;
	subs->maxindex = coll->ec_maxindex;
	if (strings)
	{
		char	   *chars = (char *) &subs->index[n];
		int32		end = 0;

		for (int i = 0; i < n; i++)
		{
			text	   *str = coll->entries[i].string;

			memcpy(chars + end, VARDATA_ANY(str), VARSIZE_ANY_EXHDR(str));
			end += VARSIZE_ANY_EXHDR(str);
			subs->index[i] = end;
		}
	}
	else
	{
		for (int i = 0; i < n; i++)
			subs->index[i] = coll->entries[i].index;
	}

	result = array_set_subscripts(dense, subs, size);
	pfree(subs);
	pfree(dense);

	return result;
}

/*
 * Copy a one-dimensional array, with the given subscripts between its null
 * bitmap and its data.
 */
static ArrayType *
array_set_subscripts(ArrayType *arr, const CollSubscripts *subs, Size size)
{
	int			n = ARR_DIMS(arr)[0];
	Size		datalen = ARR_SIZE(arr) - ARR_DATA_OFFSET(arr);
	Size		subsoff = ARR_OVERHEAD_WITHNULLS(1, n);
	Size		dataoff = MAXALIGN(subsoff + size);
	ArrayType  *result;
	uint8	   *oldbitmap = ARR_NULLBITMAP(arr);
	uint8	   *nullbitmap;

	if (!AllocSizeIsValid(dataoff + datalen))
		ereport(ERROR,
				(errcode(ERRCODE_PROGRAM_LIMIT_EXCEEDED),
				 errmsg("collection is too large")));

	array_gaps_used = true;

	result = (ArrayType *) palloc0(dataoff + datalen);
	SET_VARSIZE(result, dataoff + datalen);
	result->ndim = 1;
	result->dataoffset = dataoff;
	result->elemtype = ARR_ELEMTYPE(arr);
	ARR_DIMS(result)[0] = n;
	ARR_LBOUND(result)[0] = 1;
	nullbitmap = (uint8 *) result + sizeof(ArrayType) + 2 * sizeof(int);
	if (oldbitmap != NULL)
		memcpy(nullbitmap, oldbitmap, (n + 7) / 8);
	else
		memset(nullbitmap, 0xFF, (n + 7) / 8);
	memcpy((char *) result + subsoff, subs, size);
	memcpy(ARR_DATA_PTR(result), ARR_DATA_PTR(arr), datalen);

	return result;
}

/*
 * The subscripts that coll_add_subscripts() stored in an array, or NULL if it
 * is an ordinary one.
 */
static CollSubscripts *
array_get_subscripts(ArrayType *arr)
{
	CollSubscripts *subs;
	int			n;
	Size		subsoff;
	Size		end;

	if (ARR_NDIM(arr) != 1 || !ARR_HASNULL(arr))
		return NULL;
	n = ARR_DIMS(arr)[0];
	subsoff = ARR_OVERHEAD_WITHNULLS(1, n);
	end = subsoff + COLL_SUBSCRIPTS_SIZE(n);
	if (ARR_DATA_OFFSET(arr) < end)
		return NULL;
	subs = (CollSubscripts *) ((char *) arr + subsoff);
	if (subs->magic != COLL_SUBSCRIPTS_MAGIC)
		return NULL;

	for (int i = 0; i < n; i++)
	{
		bool		ok;

		if (subs->tbl_kind == PLISQL_TBL_ASSOC_STRING)
			ok = subs->index[i] >= (i > 0 ? subs->index[i - 1] : 0) &&
				(Size) subs->index[i] <= ARR_DATA_OFFSET(arr) - end;
		else
			ok = (i == 0 || subs->index[i] > subs->index[i - 1]) &&
				(subs->tbl_kind == PLISQL_TBL_ASSOC_INT ||
				 (subs->index[i] >= 1 && subs->index[i] <= subs->maxindex));
		if (!ok)
			elog(ERROR, "invalid subscripts in collection value");
	}
	return subs;
}

/*
 * Give an array the subscripts of the one that it was converted from: a
 * coercion of the elements to their declared length builds a plain array.
 */
Datum
plisql_collection_array_keep_subscripts(Datum value, Datum original)
{
	ArrayType  *arr;
	ArrayType  *orig;
	CollSubscripts *subs;

	if (DatumGetPointer(value) == DatumGetPointer(original))
		return value;

	if (VARATT_IS_EXTERNAL_EXPANDED(DatumGetPointer(original)))
	{
		ExpandedObjectHeader *eohptr = DatumGetEOHP(original);
		bool		isnull;

		if (eohptr->eoh_methods != &plisql_collection_methods ||
			!coll_needs_subscripts((PLiSQL_expanded_collection *) eohptr))
			return value;
		original = plisql_collection_flatten_sql((PLiSQL_expanded_collection *) eohptr,
												 &isnull);
	}

	orig = DatumGetArrayTypeP(original);
	subs = array_get_subscripts(orig);
	if (subs == NULL)
		return value;

	arr = DatumGetArrayTypeP(value);
	if (array_get_subscripts(arr) != NULL)
		return value;
	if (ARR_NDIM(arr) != 1 || ARR_DIMS(arr)[0] != ARR_DIMS(orig)[0])
		elog(ERROR, "converted collection has another number of elements");

	return PointerGetDatum(array_set_subscripts(arr, subs,
												ARR_DATA_OFFSET(orig) -
												ARR_OVERHEAD_WITHNULLS(1, ARR_DIMS(orig)[0])));
}

/*
 * Return a collection's elem[] form without subscripts of a sparse
 * collection, for a value that came out of a query.  Like Oracle, a query
 * result is always dense.
 */
Datum
plisql_collection_array_densify(Datum value)
{
	if (VARATT_IS_EXTERNAL_EXPANDED(DatumGetPointer(value)))
		return value;

	return PointerGetDatum(array_drop_gap(DatumGetArrayTypeP(value)));
}

/*
 * Build the flat elem[] representation: present elements in ascending index
 * order, contiguous and 1-based.  If that loses subscripts, they are added to
 * the array for the benefit of plisql_collection_from_datum().
 */
static void
coll_build_flat(PLiSQL_expanded_collection *coll)
{
	MemoryContext oldcxt;
	ArrayType  *flat;
	Datum	   *values;
	Datum	   *elems;
	bool	   *nulls;
	int			dims[1];
	int			lbs[1];
	int			i;

	oldcxt = MemoryContextSwitchTo(coll->ec_context);

	if (coll->nentries == 0)
	{
		coll->fvalue = construct_empty_array(coll->meta.elemtypoid);
		MemoryContextSwitchTo(oldcxt);
		return;
	}

	values = (Datum *) palloc(coll->nentries * sizeof(Datum));
	elems = (Datum *) palloc(coll->nentries * sizeof(Datum));
	nulls = (bool *) palloc(coll->nentries * sizeof(bool));
	for (i = 0; i < coll->nentries; i++)
	{
		values[i] = plisql_collection_entry_value(coll, &coll->entries[i]);
		elems[i] = values[i];
		nulls[i] = coll->entries[i].isnull;
	}

	dims[0] = coll->nentries;
	lbs[0] = 1;

	flat = construct_md_array(elems, nulls, 1, dims, lbs,
							  coll->meta.elemtypoid,
							  coll->meta.elmlen,
							  coll->meta.elmbyval,
							  coll->meta.elmalign);

	/* It has put detoasted copies into elems, which nobody else would free */
	if (!coll->meta.elmbyval)
	{
		for (i = 0; i < coll->nentries; i++)
		{
			if (!nulls[i] && elems[i] != values[i])
				pfree(DatumGetPointer(elems[i]));
		}
	}

	/* Nor are the flat forms of inner collections needed any more */
	if (PLISQL_COLL_IS_NESTED(&coll->meta))
	{
		for (i = 0; i < coll->nentries; i++)
		{
			if (!nulls[i])
				coll_invalidate_flat((PLiSQL_expanded_collection *)
									 DatumGetEOHP(coll->entries[i].value));
		}
	}

	if (coll_needs_subscripts(coll))
		flat = coll_add_subscripts(coll, flat);
	coll->fvalue = flat;

	pfree(values);
	pfree(elems);
	pfree(nulls);
	MemoryContextSwitchTo(oldcxt);
}

/*
 * Offset of the values array within the internal flat form.
 */
static Size
coll_flat_array_offset(int nentries)
{
	return MAXALIGN(sizeof(PLiSQL_coll_flat_header) + nentries * sizeof(int32));
}

/*
 * Build the INTERNAL flat form: self-describing, holes preserved.
 *
 * PostgreSQL may flatten an expanded datum whenever it wants a flat one, and
 * such an implicit flattening must not change the value.  That is why this
 * carries the subscript vector rather than densifying the way the explicit
 * SQL boundary does.
 */
static void
coll_build_internal_flat(PLiSQL_expanded_collection *coll)
{
	MemoryContext oldcxt;
	PLiSQL_coll_flat_header *hdr;
	Size		arroff;
	Size		total;
	char	   *base;
	int32	   *indexes;
	ArrayType  *values;
	int			i;

	if (coll->fvalue == NULL)
		coll_build_flat(coll);	/* the dense value array, reused here */

	values = coll->fvalue;
	arroff = coll_flat_array_offset(coll->nentries);
	total = arroff + VARSIZE(values);

	oldcxt = MemoryContextSwitchTo(coll->ec_context);
	base = (char *) palloc0(total);
	MemoryContextSwitchTo(oldcxt);

	hdr = (PLiSQL_coll_flat_header *) base;
	SET_VARSIZE(hdr, total);
	hdr->version = PLISQL_COLL_FLAT_VERSION;
	hdr->elemtypoid = coll->meta.elemtypoid;
	hdr->elemtypmod = coll->meta.elemtypmod;
	hdr->elemcollation = coll->meta.elemcollation;
	hdr->varray_limit = coll->meta.varray_limit;
	hdr->tbl_kind = (int32) coll->meta.tbl_kind;
	hdr->nentries = coll->nentries;
	hdr->maxindex = coll->ec_maxindex;

	indexes = (int32 *) (base + sizeof(PLiSQL_coll_flat_header));
	for (i = 0; i < coll->nentries; i++)
		indexes[i] = coll->entries[i].index;

	memcpy(base + arroff, values, VARSIZE(values));

	coll->fflat = (struct varlena *) base;
}

/*
 * EOH methods.  These produce the INTERNAL flat form, not the SQL one: see
 * the comment on fvalue/fflat in pl_collection.h.
 */
static Size
plisql_collection_get_flat_size(ExpandedObjectHeader *eohptr)
{
	PLiSQL_expanded_collection *coll = (PLiSQL_expanded_collection *) eohptr;

	Assert(coll->ec_magic == PLISQL_EC_MAGIC);

	if (coll->fflat == NULL)
		coll_build_internal_flat(coll);

	return VARSIZE(coll->fflat);
}

static void
plisql_collection_flatten_into(ExpandedObjectHeader *eohptr,
							   void *result, Size allocated_size)
{
	PLiSQL_expanded_collection *coll = (PLiSQL_expanded_collection *) eohptr;

	Assert(coll->ec_magic == PLISQL_EC_MAGIC);

	if (coll->fflat == NULL)
		coll_build_internal_flat(coll);

	Assert(allocated_size == VARSIZE(coll->fflat));
	memcpy(result, coll->fflat, allocated_size);
}

/*
 * Rebuild a collection from the internal flat form, holes and all.
 */
static void
coll_validate_flat(struct varlena *flat)
{
	PLiSQL_coll_flat_header *hdr = (PLiSQL_coll_flat_header *) flat;
	Size		sz = VARSIZE(flat);
	Size		arroff;
	ArrayType  *values;
	int32	   *indexes;
	int			i;

	/*
	 * A malformed internal value must raise, never be reinterpreted -- in
	 * particular never as a dense array, which is how the same bytes would
	 * read if this encoding were ever confused with the elem[] one.
	 */
	if (sz < sizeof(PLiSQL_coll_flat_header))
		elog(ERROR, "plisql collection flat value is truncated (%zu bytes)", sz);

	if (hdr->version != PLISQL_COLL_FLAT_VERSION)
		elog(ERROR, "unrecognized plisql collection flat version %d",
			 hdr->version);

	if (hdr->nentries < 0)
		elog(ERROR, "plisql collection flat value has negative entry count %d",
			 hdr->nentries);

	if (hdr->tbl_kind != (int32) PLISQL_TBL_NESTED_TABLE &&
		hdr->tbl_kind != (int32) PLISQL_TBL_VARRAY &&
		!PLISQL_TBL_IS_ASSOC(hdr->tbl_kind))
		elog(ERROR, "plisql collection flat value has unrecognized kind %d",
			 hdr->tbl_kind);

	if (hdr->tbl_kind == (int32) PLISQL_TBL_VARRAY &&
		hdr->varray_limit >= 0 && hdr->nentries > hdr->varray_limit)
		elog(ERROR, "plisql collection flat value has %d entries, exceeding its VARRAY limit %d",
			 hdr->nentries, hdr->varray_limit);

	if (!OidIsValid(hdr->elemtypoid))
		elog(ERROR, "plisql collection flat value has invalid element type");

	/* payload bounds: header + subscripts + a complete array must fit */
	arroff = coll_flat_array_offset(hdr->nentries);
	if (arroff > sz || sz - arroff < VARHDRSZ)
		elog(ERROR, "plisql collection flat value is truncated before its values");

	values = (ArrayType *) ((char *) flat + arroff);
	if (VARSIZE(values) > sz - arroff)
		elog(ERROR, "plisql collection flat value's payload overruns the datum");

	if (ARR_NDIM(values) > 1)
		elog(ERROR, "plisql collection flat value has a %d-dimensional payload",
			 ARR_NDIM(values));

	/* the values of an associative array carry its subscripts */
	if (PLISQL_TBL_IS_ASSOC(hdr->tbl_kind))
		return;

	/* subscripts must be ascending, unique and legal */
	indexes = (int32 *) ((char *) flat + sizeof(PLiSQL_coll_flat_header));
	for (i = 0; i < hdr->nentries; i++)
	{
		if (indexes[i] < 1)
			elog(ERROR, "plisql collection flat value has invalid subscript %d",
				 indexes[i]);
		if (i > 0 && indexes[i] <= indexes[i - 1])
			elog(ERROR, "plisql collection flat value has out-of-order or duplicate subscripts (%d after %d)",
				 indexes[i], indexes[i - 1]);
	}

	/*
	 * The high-water mark may exceed the highest present subscript -- that
	 * is what records a deleted last element -- but it can never be below
	 * it, which would say a present element was never allocated.
	 */
	if (hdr->maxindex < 0)
		elog(ERROR, "plisql collection flat value has negative maxindex %d",
			 hdr->maxindex);
	if (hdr->nentries > 0 && hdr->maxindex < indexes[hdr->nentries - 1])
		elog(ERROR, "plisql collection flat value has maxindex %d below its highest subscript %d",
			 hdr->maxindex, indexes[hdr->nentries - 1]);
}

static PLiSQL_expanded_collection *
coll_from_internal_flat(struct varlena *flat, const PLiSQL_coll_meta *meta,
						MemoryContext parentcontext)
{
	PLiSQL_coll_flat_header *hdr = (PLiSQL_coll_flat_header *) flat;
	PLiSQL_expanded_collection *coll;
	PLiSQL_coll_meta flatmeta;
	int32	   *indexes;
	ArrayType  *values;
	Datum	   *elems;
	bool	   *nulls;
	int			nelems;
	int			i;

	coll_validate_flat(flat);

	/* the flat form is self-describing, so its identity can be checked */
	flatmeta = *meta;
	flatmeta.elemtypoid = hdr->elemtypoid;
	flatmeta.elemtypmod = hdr->elemtypmod;
	flatmeta.elemcollation = hdr->elemcollation;
	flatmeta.tbl_kind = (char) hdr->tbl_kind;
	flatmeta.varray_limit = hdr->varray_limit;
	coll_check_same_type(&flatmeta, meta);

	if (PLISQL_TBL_IS_ASSOC(meta->tbl_kind))
		return plisql_collection_from_datum(PointerGetDatum((char *) flat +
															coll_flat_array_offset(hdr->nentries)),
											false, meta, parentcontext);

	coll = plisql_collection_new(meta, parentcontext);
	coll->ec_maxindex = hdr->maxindex;
	if (hdr->nentries == 0)
		return coll;

	indexes = (int32 *) ((char *) flat + sizeof(PLiSQL_coll_flat_header));
	values = (ArrayType *) ((char *) flat + coll_flat_array_offset(hdr->nentries));

	deconstruct_array(values, meta->elemtypoid,
					  meta->elmlen, meta->elmbyval, meta->elmalign,
					  &elems, &nulls, &nelems);

	if (nelems != hdr->nentries)
		elog(ERROR, "plisql collection flat form is inconsistent: %d subscripts, %d values",
			 hdr->nentries, nelems);

	coll_enlarge(coll, nelems);
	for (i = 0; i < nelems; i++)
	{
		coll->entries[i].index = indexes[i];
		coll->entries[i].string = NULL;
		coll_store_value(coll, i, elems[i], nulls[i]);
	}
	coll->nentries = nelems;

	pfree(elems);
	pfree(nulls);

	return coll;
}

/*
 * Bring in a value of the INTERNAL collection type -- expanded or flat.
 *
 * Kept separate from plisql_collection_from_datum(), which imports the
 * SQL-visible elem[] form, because the two flat encodings are not reliably
 * distinguishable by inspection and the caller always knows which declared
 * type it is holding.  Conflating them would let a misrouted value decode as
 * garbage instead of raising.
 */
PLiSQL_expanded_collection *
plisql_collection_from_internal(Datum value, bool isnull,
								const PLiSQL_coll_meta *meta,
								MemoryContext parentcontext)
{
	if (isnull)
		return NULL;

	if (VARATT_IS_EXTERNAL_EXPANDED(DatumGetPointer(value)))
	{
		ExpandedObjectHeader *eohptr = DatumGetEOHP(value);
		PLiSQL_expanded_collection *src;

		if (eohptr->eoh_methods != &plisql_collection_methods)
			elog(ERROR, "expanded datum is not a plisql collection");

		src = (PLiSQL_expanded_collection *) eohptr;
		Assert(src->ec_magic == PLISQL_EC_MAGIC);
		coll_check_same_type(&src->meta, meta);
		return coll_copy(src, parentcontext);
	}

	return coll_from_internal_flat((struct varlena *) PG_DETOAST_DATUM(value),
								   meta, parentcontext);
}


/*
 * Construction and import
 */

/*
 * Copy the description of inner collections, which belongs to a type that can
 * go away earlier than the collection.
 */
static const PLiSQL_coll_meta *
coll_copy_meta(const PLiSQL_coll_meta *meta, MemoryContext cxt)
{
	PLiSQL_coll_meta *result;

	if (meta == NULL)
		return NULL;
	result = MemoryContextAlloc(cxt, sizeof(PLiSQL_coll_meta));
	*result = *meta;
	result->elemmeta = coll_copy_meta(meta->elemmeta, cxt);

	return result;
}

PLiSQL_expanded_collection *
plisql_collection_new(const PLiSQL_coll_meta *meta, MemoryContext parentcontext)
{
	MemoryContext objcxt;
	PLiSQL_expanded_collection *coll;

	objcxt = AllocSetContextCreate(parentcontext,
								   "PL/iSQL collection",
								   ALLOCSET_SMALL_SIZES);

	coll = (PLiSQL_expanded_collection *)
		MemoryContextAlloc(objcxt, sizeof(PLiSQL_expanded_collection));

	EOH_init_header(&coll->hdr, &plisql_collection_methods, objcxt);
	coll->ec_magic = PLISQL_EC_MAGIC;
	coll->meta = *meta;
	coll->meta.elemmeta = coll_copy_meta(meta->elemmeta, objcxt);
	coll->entries = NULL;
	coll->nentries = 0;
	coll->maxentries = 0;
	coll->ec_maxindex = 0;
	coll->nopened = 0;
	coll->ec_context = objcxt;
	coll->fvalue = NULL;
	coll->fflat = NULL;
	coll->has_lobs = false;

	return coll;
}

/*
 * Adoption guard: ec_magic identifies this implementation, not the
 * collection's type, so the type identity has to be checked separately.
 *
 * For PostgreSQL, all collections of collections declared in PL/iSQL have the
 * same type, so a user can cause such a mismatch.
 */
static void
coll_check_same_type(const PLiSQL_coll_meta *a, const PLiSQL_coll_meta *b)
{
	if (a->elemtypoid != b->elemtypoid ||
		a->elemtypmod != b->elemtypmod ||
		a->elemcollation != b->elemcollation ||
		a->tbl_kind != b->tbl_kind ||
		a->varray_limit != b->varray_limit)
		ereport(ERROR,
				(errcode(ERRCODE_DATATYPE_MISMATCH),
				 errmsg("collection has another type than expected")));
	if (a->elemmeta != NULL && b->elemmeta != NULL)
		coll_check_same_type(a->elemmeta, b->elemmeta);
}

/*
 * Copy a string subscript into the collection.
 */
static text *
coll_copy_string(PLiSQL_expanded_collection *coll, const text *string)
{
	text	   *result;
	int			len;

	if (string == NULL)
		return NULL;

	len = VARSIZE_ANY_EXHDR(string);
	result = (text *) MemoryContextAlloc(coll->ec_context, len + VARHDRSZ);
	SET_VARSIZE(result, len + VARHDRSZ);
	memcpy(VARDATA(result), VARDATA_ANY(string), len);

	return result;
}

/*
 * Raise if a value with the given subscripts, NULL meaning 1 .. n, cannot
 * become a collection of the given kind.  Oracle rejects such an assignment
 * when it compiles it.
 */
static void
coll_check_subscripts_kind(const CollSubscripts *subs, char tbl_kind)
{
	bool		from_string = (subs && subs->tbl_kind == PLISQL_TBL_ASSOC_STRING);

	if (from_string != (tbl_kind == PLISQL_TBL_ASSOC_STRING))
		ereport(ERROR,
				(errcode(ERRCODE_DATATYPE_MISMATCH),
				 from_string ?
				 errmsg("cannot assign an associative array indexed by strings to a collection of another type") :
				 errmsg("cannot assign a collection without string subscripts to an associative array indexed by strings")));

	if (subs && subs->tbl_kind == PLISQL_TBL_ASSOC_INT &&
		tbl_kind != PLISQL_TBL_ASSOC_INT)
		ereport(ERROR,
				(errcode(ERRCODE_DATATYPE_MISMATCH),
				 errmsg("cannot assign an associative array to a nested table or VARRAY")));
}

/*
 * Copy an expanded collection, preserving holes, into a new object under
 * parentcontext.
 *
 * Copying rather than adopting the incoming object outright is the
 * conservative choice: the source may be a read-only expanded pointer, or
 * owned by a context that outlives or underlives the destination.  A
 * transfer fast path for the case where the caller holds a read-write
 * pointer it owns (TransferExpandedObject, no copy) is a worthwhile
 * optimization once the transfer sites are all converted, but correctness
 * does not depend on it.
 */
static PLiSQL_expanded_collection *
coll_copy(PLiSQL_expanded_collection *src, MemoryContext parentcontext)
{
	PLiSQL_expanded_collection *coll;
	int			i;

	coll = plisql_collection_new(&src->meta, parentcontext);

	/*
	 * Carry the high-water mark across.  Without it a transfer would forget
	 * that the highest subscript had been deleted, and reading it in the
	 * copy would report "out of bounds" where the original said
	 * NO_DATA_FOUND.
	 */
	coll->ec_maxindex = src->ec_maxindex;

	if (src->nentries == 0)
		return coll;

	coll_enlarge(coll, src->nentries);
	for (i = 0; i < src->nentries; i++)
	{
		coll->entries[i].index = src->entries[i].index;
		coll->entries[i].string = coll_copy_string(coll, src->entries[i].string);
		coll_store_value(coll, i, src->entries[i].value, src->entries[i].isnull);
		plisql_collection_set_lobs(coll, &coll->entries[i], src->entries[i].lobs);
	}
	coll->nentries = src->nentries;
	coll->has_lobs = src->has_lobs;

	return coll;
}

PLiSQL_expanded_collection *
plisql_collection_from_datum(Datum value, bool isnull,
							 const PLiSQL_coll_meta *meta,
							 MemoryContext parentcontext)
{
	PLiSQL_expanded_collection *coll;
	ArrayType  *arr;
	Datum	   *elems;
	bool	   *nulls;
	int			nelems;
	CollSubscripts *subs;
	int32		lb;
	int			i;

	/* An atomically NULL collection: no object at all.  See the header. */
	if (isnull)
		return NULL;

	/* Already one of ours?  Adopt it with its holes intact. */
	if (VARATT_IS_EXTERNAL_EXPANDED(DatumGetPointer(value)))
	{
		ExpandedObjectHeader *eohptr = DatumGetEOHP(value);

		if (eohptr->eoh_methods == &plisql_collection_methods)
		{
			PLiSQL_expanded_collection *src;

			src = (PLiSQL_expanded_collection *) eohptr;
			Assert(src->ec_magic == PLISQL_EC_MAGIC);
			coll_check_same_type(&src->meta, meta);
			return coll_copy(src, parentcontext);
		}
		/* some other expanded object (an expanded array): fall through */
	}

	/*
	 * A flat or expanded array arriving from SQL.  This is the one place a
	 * foreign array value enters the runtime, so it is the one place the
	 * one-dimensional invariant has to be enforced.
	 */
	arr = DatumGetArrayTypeP(value);

	plisql_collection_check_ndim(arr);

	coll = plisql_collection_new(meta, parentcontext);

	if (ARR_NDIM(arr) == 0)
		return coll;			/* initialized but empty */

	lb = ARR_LBOUND(arr)[0];
	subs = array_get_subscripts(arr);

	/*
	 * A VARRAY is dense and 1-based by definition (see the invariants on
	 * PLiSQL_expanded_collection), and nothing downstream re-derives that
	 * from the entries -- EXTEND and the VARRAY limit check both reason
	 * directly from ec_maxindex as if it were the element count.  A foreign
	 * array with any other lower bound would import as a VARRAY whose
	 * indexes don't start at 1, silently breaking that.  A nested table has
	 * no such invariant, so it keeps whatever origin the incoming array
	 * carries.
	 */
	coll_check_subscripts_kind(subs, meta->tbl_kind);

	if (meta->tbl_kind == PLISQL_TBL_VARRAY)
		subs = NULL;			/* a sparse nested table becomes dense */
	if (meta->tbl_kind == PLISQL_TBL_VARRAY && lb != 1)
		ereport(ERROR,
				(errcode(ERRCODE_ARRAY_SUBSCRIPT_ERROR),
				 errmsg("VARRAY subscripts must start at 1"),
				 errdetail("The imported array's lower bound is %d.", lb)));

	/*
	 * The array carries its own subscript origin, and an array built outside
	 * the runtime can have one the runtime would never produce.  Validate
	 * the whole resulting index range rather than silently renumbering it.
	 */
	plisql_collection_check_subscript(meta, lb);
	plisql_collection_check_subscript(meta, lb + ARR_DIMS(arr)[0] - 1);

	deconstruct_array(arr, meta->elemtypoid,
					  meta->elmlen, meta->elmbyval, meta->elmalign,
					  &elems, &nulls, &nelems);

	coll_enlarge(coll, nelems);
	for (i = 0; i < nelems; i++)
	{
		coll->entries[i].index = subs ? subs->index[i] : lb + i;
		coll->entries[i].string = NULL;
		coll_store_value(coll, i, elems[i], nulls[i]);
	}
	if (meta->tbl_kind == PLISQL_TBL_ASSOC_STRING)
	{
		char	   *chars = (char *) &subs->index[nelems];

		for (i = 0; i < nelems; i++)
		{
			int32		start = i > 0 ? subs->index[i - 1] : 0;
			text	   *str = cstring_to_text_with_len(chars + start,
													   subs->index[i] - start);

			coll->entries[i].index = 0;
			coll->entries[i].string = coll_copy_string(coll, str);
			pfree(str);
			if (i > 0 && coll_compare_strings(coll->entries[i - 1].string,
											  coll->entries[i].string) >= 0)
				elog(ERROR, "invalid subscripts in collection value");
		}
	}
	coll->nentries = nelems;
	if (!PLISQL_TBL_IS_ASSOC(meta->tbl_kind))
		coll->ec_maxindex = subs ? subs->maxindex : lb + nelems - 1;

	pfree(elems);
	pfree(nulls);

	return coll;
}


/*
 * Datum boundaries
 */

Datum
plisql_collection_get_expanded(PLiSQL_expanded_collection *coll, bool *isnull)
{
	if (coll == NULL)
	{
		*isnull = true;
		return (Datum) 0;
	}

	*isnull = false;
	return EOHPGetRWDatum(&coll->hdr);
}

Datum
plisql_collection_flatten_sql(PLiSQL_expanded_collection *coll, bool *isnull)
{
	if (coll == NULL)
	{
		*isnull = true;
		return (Datum) 0;
	}

	if (coll->fvalue == NULL)
		coll_build_flat(coll);

	*isnull = false;
	return PointerGetDatum(coll->fvalue);
}


/*
 * Operations
 */

Datum
plisql_collection_get(PLiSQL_expanded_collection *coll, int32 idx, bool *isnull)
{
	return plisql_collection_get_key(coll, &(PLiSQL_coll_key) {.index = idx},
									 isnull);
}

Datum
plisql_collection_get_key(PLiSQL_expanded_collection *coll,
						  const PLiSQL_coll_key *key, bool *isnull)
{
	int32		idx = key->index;
	int			pos;
	bool		found;

	plisql_collection_check_initialized(coll, "coll(i)");
	plisql_collection_check_subscript(&coll->meta, idx);

	pos = coll_search_key(coll, key, &found);
	if (!found)
	{
		if (coll->meta.tbl_kind == PLISQL_TBL_ASSOC_STRING)
			ereport(ERROR,
					(errcode(ERRCODE_NO_DATA_FOUND),
					 errmsg("no data found at collection subscript \"%s\"",
							text_to_cstring(key->string))));
		if (coll->meta.tbl_kind == PLISQL_TBL_ASSOC_INT)
			ereport(ERROR,
					(errcode(ERRCODE_NO_DATA_FOUND),
					 errmsg("no data found at collection subscript %d", idx)));

		/*
		 * Oracle distinguishes these: a subscript that was allocated and
		 * then deleted names a hole (NO_DATA_FOUND), while one that was
		 * never allocated is out of bounds (SUBSCRIPT_BEYOND_COUNT).  That
		 * is what ec_maxindex is for -- the surviving entries cannot tell
		 * them apart once the deleted element was the first or the last.
		 */
		if (idx <= coll->ec_maxindex)
			ereport(ERROR,
					(errcode(ERRCODE_NO_DATA_FOUND),
					 errmsg("no data found at collection subscript %d", idx),
					 errdetail("The element at that subscript has been deleted.")));

		ereport(ERROR,
				(errcode(ERRCODE_SUBSCRIPT_BEYOND_COUNT),
				 errmsg("subscript %d is outside the current collection bounds",
						idx)));
	}

	plisql_element_lobs = coll->entries[pos].lobs;
	if (plisql_element_lobs != NULL)
		plisql_element_lobs_read++;
	*isnull = coll->entries[pos].isnull;
	return coll->entries[pos].value;
}

/*
 * Get the entry with the given subscript, or NULL.
 */
PLiSQL_collection_entry *
plisql_collection_find_entry(PLiSQL_expanded_collection *coll,
							 const PLiSQL_coll_key *key)
{
	bool		found;
	int			pos = coll_search_key(coll, key, &found);

	return found ? &coll->entries[pos] : NULL;
}

/*
 * An open record needs much more memory than a flat one.  If a collection with
 * many of them gets this big, they are all closed, and only those that are
 * still in use are opened again.  This is checked each time after the given
 * number of records has been opened, so that it takes little time even if the
 * records are changed in turn.
 */
#define OPEN_RECORDS_MAX_MEMORY		((Size) 256 * 1024 * 1024)
#define OPEN_RECORDS_CHECK_INTERVAL	256

static void
coll_close_records(PLiSQL_expanded_collection *coll)
{
	for (int i = 0; i < coll->nentries; i++)
	{
		PLiSQL_collection_entry *entry = &coll->entries[i];
		Datum		value;

		if (entry->isnull || plisql_datum_open_record(entry->value) == NULL)
			continue;
		value = coll_copy_value(coll, entry->value);
		coll_free_value(coll, entry);
		entry->value = value;
	}
}

/*
 * This doesn't change the value.
 */
PLiSQL_open_record *
plisql_collection_open_entry(PLiSQL_expanded_collection *coll,
							 PLiSQL_collection_entry *entry)
{
	PLiSQL_open_record *rec = plisql_datum_open_record(entry->value);

	if (rec != NULL && plisql_open_record_is_valid(rec))
		return rec;

	if (coll->nopened >= OPEN_RECORDS_CHECK_INTERVAL)
	{
		coll->nopened = 0;
		if (MemoryContextMemAllocated(coll->ec_context, true) >
			OPEN_RECORDS_MAX_MEMORY)
			coll_close_records(coll);
	}

	rec = plisql_open_record(entry->value, coll->meta.elemtypoid,
							 coll->meta.elemtypmod, coll->ec_context);
	if (rec != NULL)
	{
		coll_free_value(coll, entry);
		entry->value = plisql_open_record_datum(rec);
		coll->nopened++;
	}
	return rec;
}

/*
 * Nested collections, see pl_collection.h
 */
Datum
plisql_collection_entry_value(PLiSQL_expanded_collection *coll,
							  const PLiSQL_collection_entry *entry)
{
	bool		isnull;

	/* Whoever wants a flat plisql_collection gets that from the EOH methods */
	if (entry->isnull || !PLISQL_COLL_IS_NESTED(&coll->meta) ||
		coll->meta.elemtypoid == PLISQL_COLLECTIONOID)
		return entry->value;

	return plisql_collection_flatten_sql((PLiSQL_expanded_collection *)
										 DatumGetEOHP(entry->value),
										 &isnull);
}

PLiSQL_expanded_collection *
plisql_collection_get_child(PLiSQL_expanded_collection *coll,
							const PLiSQL_coll_key *key)
{
	Datum		value;
	bool		isnull;

	value = plisql_collection_get_key(coll, key, &isnull);
	Assert(PLISQL_COLL_IS_NESTED(&coll->meta));

	return isnull ? NULL : (PLiSQL_expanded_collection *) DatumGetEOHP(value);
}

void
plisql_collection_child_changes(PLiSQL_expanded_collection *coll)
{
	coll_invalidate_flat(coll);
}

/*
 * Indexed assignment.
 *
 * Deliberately permissive: this creates an entry at any valid subscript,
 * including one beyond LAST and one whose element was DELETEd.
 *
 * A nested table or VARRAY permits only the latter.  That is enforced by the
 * caller, exec_stmt_coll_assign(); see "WHERE THE POLICY LIVES" at the top of
 * this file.
 */
void
plisql_collection_set(PLiSQL_expanded_collection *coll, int32 idx,
					  Datum value, bool isnull)
{
	plisql_collection_set_key(coll, &(PLiSQL_coll_key) {.index = idx},
							  value, isnull);
}

void
plisql_collection_set_key(PLiSQL_expanded_collection *coll,
						  const PLiSQL_coll_key *key, Datum value, bool isnull)
{
	int32		idx = key->index;
	text	   *string = NULL;
	int			pos;
	bool		found;

	plisql_collection_check_initialized(coll, "coll(i) := ...");
	plisql_collection_check_subscript(&coll->meta, idx);

	pos = coll_search_key(coll, key, &found);

	if (!found)
	{
		if (coll->meta.tbl_kind == PLISQL_TBL_VARRAY &&
			coll->meta.varray_limit >= 0 &&
			coll->nentries + 1 > coll->meta.varray_limit)
			ereport(ERROR,
					(errcode(ERRCODE_SUBSCRIPT_OUTSIDE_LIMIT),
					 errmsg("VARRAY limit exceeded: declared %d",
							coll->meta.varray_limit)));
	}

	/*
	 * Copy the element BEFORE touching the entries vector.  datumCopy() can
	 * fail, and doing it after the structural insert would leave behind an
	 * entry at this subscript holding whatever the slot happened to contain
	 * -- so a failed assignment would have created a garbage element that
	 * EXISTS and COUNT would then report.
	 *
	 * What remains below can still fail -- coll_enlarge() calls repalloc()
	 * -- but only before nentries changes, so the collection is either fully
	 * updated or exactly as it was.  (A copy stranded by such a failure is
	 * harmless: it belongs to ec_context and dies with the object.)
	 */
	if (!isnull)
		value = coll_copy_value(coll, value);
	else if (coll_has_assoc_elements(coll))
	{
		value = coll_empty_element(coll);
		isnull = false;
	}

	if (!found)
	{
		if (coll->meta.tbl_kind == PLISQL_TBL_ASSOC_STRING)
			string = coll_copy_string(coll, key->string);
		coll_enlarge(coll, coll->nentries + 1);
		if (pos < coll->nentries)
			memmove(&coll->entries[pos + 1], &coll->entries[pos],
					(coll->nentries - pos) * sizeof(PLiSQL_collection_entry));
		coll->entries[pos].index = idx;
		coll->entries[pos].string = string;
		coll->nentries++;
		if (idx > coll->ec_maxindex &&
			!PLISQL_TBL_IS_ASSOC(coll->meta.tbl_kind))
			coll->ec_maxindex = idx;
	}

	if (found)
	{
		coll_free_value(coll, &coll->entries[pos]);
		plisql_collection_set_lobs(coll, &coll->entries[pos], NULL);
	}
	else
		coll->entries[pos].lobs = NULL;

	if (isnull)
	{
		coll->entries[pos].value = (Datum) 0;
		coll->entries[pos].isnull = true;
	}
	else
	{
		coll->entries[pos].value = value;
		coll->entries[pos].isnull = false;
	}

	coll_invalidate_flat(coll);
}

/*
 * Replace the value of the entry at the given position, by one that has the
 * same LOBs.
 */
void
plisql_collection_set_entry(PLiSQL_expanded_collection *coll, int pos,
							Datum value)
{
	Assert(pos >= 0 && pos < coll->nentries);

	value = coll_copy_value(coll, value);
	coll_free_value(coll, &coll->entries[pos]);
	coll->entries[pos].value = value;
	coll->entries[pos].isnull = false;
	coll_invalidate_flat(coll);
}

/*
 * Add an element after the last one.
 */
void
plisql_collection_append(PLiSQL_expanded_collection *coll, Datum value,
						 bool isnull)
{
	int32		last = coll->ec_maxindex;

	Assert(coll->meta.tbl_kind != PLISQL_TBL_ASSOC_STRING);

	if (coll->meta.tbl_kind == PLISQL_TBL_ASSOC_INT)
		last = coll->nentries > 0 ? coll->entries[coll->nentries - 1].index : 0;
	if (last == PLISQL_COLL_MAX_INDEX)
		ereport(ERROR,
				(errcode(ERRCODE_PROGRAM_LIMIT_EXCEEDED),
				 errmsg("collection is too large")));

	plisql_collection_set(coll, last + 1, value, isnull);
}

/*
 * Remove all but the first nkeep elements of a collection that was only
 * appended to.
 */
void
plisql_collection_truncate(PLiSQL_expanded_collection *coll, int nkeep)
{
	if (coll->nentries <= nkeep)
		return;

	while (coll->nentries > nkeep)
	{
		PLiSQL_collection_entry *entry = &coll->entries[--coll->nentries];

		coll_free_value(coll, entry);
		plisql_collection_set_lobs(coll, entry, NULL);
	}
	coll->ec_maxindex = nkeep;
	coll_invalidate_flat(coll);
}

bool
plisql_collection_was_deleted(PLiSQL_expanded_collection *coll, int32 idx)
{
	bool		found;

	if (coll == NULL || idx < 1 || idx > coll->ec_maxindex)
		return false;

	(void) coll_search(coll, idx, &found);
	return !found;
}

bool
plisql_collection_exists(PLiSQL_expanded_collection *coll, int32 idx)
{
	return plisql_collection_exists_key(coll, &(PLiSQL_coll_key) {.index = idx});
}

bool
plisql_collection_exists_key(PLiSQL_expanded_collection *coll,
							 const PLiSQL_coll_key *key)
{
	bool		found;

	/*
	 * EXISTS never raises -- not on an uninitialized collection, not on a
	 * subscript outside the legal range.  That is precisely what makes it
	 * usable as a guard before touching either.
	 */
	if (coll == NULL)
		return false;

	(void) coll_search_key(coll, key, &found);
	return found;
}

void
plisql_collection_delete(PLiSQL_expanded_collection *coll, int32 idx)
{
	plisql_collection_delete_key(coll, &(PLiSQL_coll_key) {.index = idx});
}

void
plisql_collection_delete_key(PLiSQL_expanded_collection *coll,
							 const PLiSQL_coll_key *key)
{
	int			pos;
	bool		found;

	plisql_collection_check_initialized(coll, "DELETE(i)");

	/*
	 * A VARRAY is dense by definition: it has no way to represent the hole
	 * DELETE(i) would leave, and Oracle likewise allows only TRIM and the
	 * argument-less DELETE on one.
	 */
	if (coll->meta.tbl_kind == PLISQL_TBL_VARRAY)
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("DELETE of an individual element is not allowed for a VARRAY"),
				 errhint("Use TRIM to remove trailing elements, or DELETE with no argument to clear the collection.")));

	plisql_collection_check_subscript(&coll->meta, key->index);

	pos = coll_search_key(coll, key, &found);
	if (!found)
		return;					/* deleting an absent index is a no-op */

	coll_remove_entries(coll, pos, pos + 1);
	coll_invalidate_flat(coll);
}

/*
 * DELETE(first, last).  Deletes nothing if first is greater than last.
 */
void
plisql_collection_delete_range(PLiSQL_expanded_collection *coll,
							   const PLiSQL_coll_key *first,
							   const PLiSQL_coll_key *last)
{
	int			start;
	int			end;
	bool		found;

	plisql_collection_check_initialized(coll, "DELETE(m, n)");

	if (coll->meta.tbl_kind == PLISQL_TBL_VARRAY)
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("DELETE of an individual element is not allowed for a VARRAY"),
				 errhint("Use TRIM to remove trailing elements, or DELETE with no argument to clear the collection.")));

	start = coll_search_key(coll, first, &found);
	end = coll_search_key(coll, last, &found);
	if (found)
		end++;
	if (start >= end)
		return;

	coll_remove_entries(coll, start, end);
	coll_invalidate_flat(coll);
}

void
plisql_collection_delete_all(PLiSQL_expanded_collection *coll)
{
	plisql_collection_check_initialized(coll, "DELETE");

	coll_remove_entries(coll, 0, coll->nentries);

	/*
	 * Clearing the collection is not the same as punching holes in it: there
	 * is nothing left to be a hole, so every subscript is out of bounds
	 * again rather than NO_DATA_FOUND.
	 */
	coll->ec_maxindex = 0;
	coll->has_lobs = false;

	coll_invalidate_flat(coll);
}

int32
plisql_collection_count(PLiSQL_expanded_collection *coll)
{
	plisql_collection_check_initialized(coll, "COUNT");

	return coll->nentries;
}

/*
 * FIRST, LAST, NEXT and PRIOR: the entry they lead to, or NULL.
 */
const PLiSQL_collection_entry *
plisql_collection_first_entry(PLiSQL_expanded_collection *coll)
{
	plisql_collection_check_initialized(coll, "FIRST");

	return coll->nentries > 0 ? &coll->entries[0] : NULL;
}

const PLiSQL_collection_entry *
plisql_collection_last_entry(PLiSQL_expanded_collection *coll)
{
	plisql_collection_check_initialized(coll, "LAST");

	return coll->nentries > 0 ? &coll->entries[coll->nentries - 1] : NULL;
}

const PLiSQL_collection_entry *
plisql_collection_next_entry(PLiSQL_expanded_collection *coll,
							 const PLiSQL_coll_key *key)
{
	int			pos;
	bool		found;

	plisql_collection_check_initialized(coll, "NEXT");

	/*
	 * The search returns the first entry with a subscript >= key, so the
	 * first entry strictly greater is that one when key is absent, and the
	 * one after it when key is present.  key itself need not be present.
	 */
	pos = coll_search_key(coll, key, &found);
	if (found)
		pos++;

	return pos < coll->nentries ? &coll->entries[pos] : NULL;
}

const PLiSQL_collection_entry *
plisql_collection_prior_entry(PLiSQL_expanded_collection *coll,
							  const PLiSQL_coll_key *key)
{
	int			pos;
	bool		found;

	plisql_collection_check_initialized(coll, "PRIOR");

	/* the entry before the first one with a subscript >= key */
	pos = coll_search_key(coll, key, &found);

	return pos > 0 ? &coll->entries[pos - 1] : NULL;
}

/*
 * The same for integer subscripts.  These return false if there is no such
 * entry.
 */
static bool
coll_entry_index(const PLiSQL_collection_entry *entry, int32 *idx_out)
{
	if (entry == NULL)
		return false;

	*idx_out = entry->index;
	return true;
}

bool
plisql_collection_first(PLiSQL_expanded_collection *coll, int32 *idx_out)
{
	return coll_entry_index(plisql_collection_first_entry(coll), idx_out);
}

bool
plisql_collection_last(PLiSQL_expanded_collection *coll, int32 *idx_out)
{
	return coll_entry_index(plisql_collection_last_entry(coll), idx_out);
}

bool
plisql_collection_next(PLiSQL_expanded_collection *coll, int32 idx,
					   int32 *idx_out)
{
	PLiSQL_coll_key key = {.index = idx};

	return coll_entry_index(plisql_collection_next_entry(coll, &key), idx_out);
}

bool
plisql_collection_prior(PLiSQL_expanded_collection *coll, int32 idx,
						int32 *idx_out)
{
	PLiSQL_coll_key key = {.index = idx};

	return coll_entry_index(plisql_collection_prior_entry(coll, &key), idx_out);
}

/*
 * EXTEND and TRIM do not apply to associative arrays.
 */
static void
coll_check_not_assoc(PLiSQL_expanded_collection *coll, const char *method)
{
	if (PLISQL_TBL_IS_ASSOC(coll->meta.tbl_kind))
		ereport(ERROR,
				(errcode(ERRCODE_WRONG_OBJECT_TYPE),
				 errmsg("collection method %s cannot be applied to an associative array",
						method)));
}

void
plisql_collection_extend(PLiSQL_expanded_collection *coll, int32 n)
{
	int32		nextidx;
	int			i;

	plisql_collection_check_initialized(coll, "EXTEND");
	coll_check_not_assoc(coll, "EXTEND");

	if (n < 0)
		ereport(ERROR,
				(errcode(ERRCODE_ARRAY_SUBSCRIPT_ERROR),
				 errmsg("EXTEND count must not be negative")));

	if (n == 0)
		return;

	if (coll->meta.tbl_kind == PLISQL_TBL_VARRAY &&
		coll->meta.varray_limit >= 0 &&
		n > coll->meta.varray_limit - coll->ec_maxindex)
	{
		/*
		 * ec_maxindex + n can itself overflow int32 (that is exactly what is
		 * being rejected), so compute the reported target in int64 and cap
		 * it for display rather than let the message print a wrapped value.
		 */
		int64		reach = (int64) coll->ec_maxindex + n;

		ereport(ERROR,
				(errcode(ERRCODE_SUBSCRIPT_OUTSIDE_LIMIT),
				 errmsg("VARRAY limit exceeded: declared %d, EXTEND would reach %d",
						coll->meta.varray_limit,
						(int32) Min(reach, PLISQL_COLL_MAX_INDEX))));
	}

	if (coll->ec_maxindex > PLISQL_COLL_MAX_INDEX - n)
		ereport(ERROR,
				(errcode(ERRCODE_SUBSCRIPT_OUTSIDE_LIMIT),
				 errmsg("EXTEND would exceed the maximum collection subscript %d",
						PLISQL_COLL_MAX_INDEX)));

	/* New elements go after the allocated range, including deleted holes. */
	nextidx = (coll->ec_maxindex == 0) ? 1 : coll->ec_maxindex + 1;

	coll_enlarge(coll, coll->nentries + n);
	for (i = 0; i < n; i++)
	{
		coll->entries[coll->nentries + i].index = nextidx + i;
		coll->entries[coll->nentries + i].string = NULL;
		coll_store_value(coll, coll->nentries + i, (Datum) 0, true);
	}
	coll->nentries += n;
	{
		/*
		 * The check above guarantees nextidx + n - 1 <= PLISQL_COLL_MAX_INDEX
		 * (== INT32_MAX), but computing it directly in int32 can still
		 * overflow the intermediate "nextidx + n" sum before the final
		 * value is reached; int64 keeps the intermediate step in range.
		 */
		int64		newmaxindex = (int64) nextidx + n - 1;

		if (newmaxindex > coll->ec_maxindex)
			coll->ec_maxindex = (int32) newmaxindex;
	}

	coll_invalidate_flat(coll);
}

/*
 * EXTEND(n, i): append n copies of element i.
 */
void
plisql_collection_extend_copy(PLiSQL_expanded_collection *coll, int32 n,
							  int32 idx)
{
	Datum		value;
	bool		isnull;
	int			first;
	const PLiSQL_lobs *lobs;

	value = plisql_collection_get(coll, idx, &isnull);
	lobs = plisql_element_lobs;
	first = coll->nentries;
	plisql_collection_extend(coll, n);
	for (int i = first; i < coll->nentries; i++)
	{
		coll_store_value(coll, i, value, isnull);
		if (lobs != NULL)
			plisql_collection_set_lobs(coll, &coll->entries[i], lobs);
	}
}

void
plisql_collection_trim(PLiSQL_expanded_collection *coll, int32 n)
{
	int32		newmaxindex;
	int			nkeep;

	plisql_collection_check_initialized(coll, "TRIM");
	coll_check_not_assoc(coll, "TRIM");

	if (n < 0)
		ereport(ERROR,
				(errcode(ERRCODE_ARRAY_SUBSCRIPT_ERROR),
				 errmsg("TRIM count must not be negative")));

	if (n > coll->ec_maxindex)
		ereport(ERROR,
				(errcode(ERRCODE_SUBSCRIPT_BEYOND_COUNT),
				 errmsg("TRIM count %d exceeds the collection's current size %d",
						n, coll->ec_maxindex)));

	/*
	 * Oracle's TRIM works off the collection's internal size, which counts
	 * every subscript ever allocated -- including ones DELETE(i) has since
	 * punched holes in -- not just the PRESENT entries.  ec_maxindex tracks
	 * that internal size (DELETE(i) deliberately leaves it alone), so TRIM
	 * shrinks it directly and then drops any PRESENT entries that fall in
	 * the trimmed-away range.
	 */
	newmaxindex = coll->ec_maxindex - n;

	nkeep = coll->nentries;
	while (nkeep > 0 && coll->entries[nkeep - 1].index > newmaxindex)
	{
		nkeep--;
		coll_free_value(coll, &coll->entries[nkeep]);
	}
	coll->nentries = nkeep;

	coll->ec_maxindex = newmaxindex;

	coll_invalidate_flat(coll);
}


/*
 * Borrow the collection behind an internal-type Datum, without copying.
 *
 * For read-only operations (coll(i), EXISTS, COUNT, FIRST, LAST) reached from
 * an expression: the value was produced by the collection-context param-eval
 * bridge and is owned by the expression context, so there is nothing to adopt
 * and no ownership to take.  A flat value is expanded into cxt.
 *
 * Unlike plisql_collection_from_internal(), this takes no expected metadata
 * and performs no type-identity check: the caller is an adapter that only
 * reads.  Anything that keeps or mutates the result must go through
 * from_internal() instead, so the identity check is not skipped.
 */
PLiSQL_expanded_collection *
plisql_collection_ref(Datum value, MemoryContext cxt)
{
	if (VARATT_IS_EXTERNAL_EXPANDED(DatumGetPointer(value)))
	{
		ExpandedObjectHeader *eohptr = DatumGetEOHP(value);
		PLiSQL_expanded_collection *coll;

		if (eohptr->eoh_methods != &plisql_collection_methods)
			elog(ERROR, "expanded datum is not a plisql collection");

		coll = (PLiSQL_expanded_collection *) eohptr;
		Assert(coll->ec_magic == PLISQL_EC_MAGIC);
		return coll;
	}

	/*
	 * A flat internal value: rebuild it.  Its own header is the only
	 * available metadata, so pass it as its own expectation -- the structural
	 * validation in coll_validate_flat() still applies.
	 */
	{
		struct varlena *flat = (struct varlena *) PG_DETOAST_DATUM(value);
		PLiSQL_coll_flat_header *hdr = (PLiSQL_coll_flat_header *) flat;
		PLiSQL_coll_meta meta;

		coll_validate_flat(flat);

		meta.elemtypoid = hdr->elemtypoid;
		meta.elemtypmod = hdr->elemtypmod;
		meta.elemcollation = hdr->elemcollation;
		meta.tbl_kind = (char) hdr->tbl_kind;
		meta.varray_limit = hdr->varray_limit;
		meta.arraytypoid = get_array_type(hdr->elemtypoid);
		meta.elemmeta = plisql_collection_type_meta(hdr->elemtypoid);
		get_typlenbyvalalign(hdr->elemtypoid, &meta.elmlen, &meta.elmbyval,
							 &meta.elmalign);

		return coll_from_internal_flat(flat, &meta, cxt);
	}
}

/*
 * Read-only expanded pointer.
 *
 * The collection-context param-eval bridge hands expressions a R/O pointer:
 * an expression evaluation must not be able to mutate a collection, and a R/W
 * pointer is exactly the authorization to do so in place.
 */
Datum
plisql_collection_get_expanded_ro(PLiSQL_expanded_collection *coll, bool *isnull)
{
	if (coll == NULL)
	{
		*isnull = true;
		return (Datum) 0;
	}

	*isnull = false;
	return EOHPGetRODatum(&coll->hdr);
}


/*
 * Public copy, for an adapter handed a read-only collection it must mutate.
 * Read-only is not advisory: the caller copies, then mutates the copy.
 */
PLiSQL_expanded_collection *
plisql_collection_copy(PLiSQL_expanded_collection *src, MemoryContext cxt)
{
	return coll_copy(src, cxt);
}

void
plisql_collection_free(PLiSQL_expanded_collection *coll)
{
	if (coll == NULL)
		return;

	Assert(coll->ec_magic == PLISQL_EC_MAGIC);

	/*
	 * Deleting the object's context is the whole of it.  Do not try to
	 * DeleteExpandedObject() instead: that is for objects reached through a
	 * read-write Datum, and a collection owned by a PLiSQL variable is
	 * reached through the C pointer.
	 */
	MemoryContextDelete(coll->ec_context);
}
