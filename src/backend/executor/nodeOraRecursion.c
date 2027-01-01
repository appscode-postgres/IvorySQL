/*-------------------------------------------------------------------------
 *
 * nodeOraRecursion.c
 *	  Routines to run a recursive WITH query with the rules of Oracle
 *
 * This is a part of the RecursiveUnion node.  It differs from the recursion of
 * PostgreSQL in two ways:
 *
 * 1. There is an endless loop if a row has the same values in some columns as
 * one of its ancestors.  Without a CYCLE clause, this is an error; the columns
 * are those that the recursive branch has in WHERE and ON.  With it, the row is
 * marked and has no descendants.
 *
 * 2. With a SEARCH clause, the rows come in the order of a search in breadth or
 * in depth, and are numbered.
 *
 * To find the ancestors, each row has a number.  The working table contains
 * it in a column that the recursive branch copies to its result.  We replace
 * it by the number of the new row, but remember the parent of each row here.
 *
 * Comparing the values with those of all ancestors would take a time that
 * grows with the square of the depth.  Instead, a hash table gives each
 * combination of values a number, and knows at which depths it occurs.  This
 * is done for each row of the first level and its descendants separately, as
 * the others don't matter.  In most queries without a loop, no combination
 * occurs at two depths then, and there is nothing else to do.  Otherwise we
 * look at the ancestors at these depths.  The rows have pointers that jump
 * over many ancestors, so that this takes only a few steps.
 *
 * All this stays in memory, and needs about 150 bytes for each row, and the
 * values of the columns.  The rows themselves are in tuplestores, and go to
 * temporary files if they are larger than work_mem.
 *
 * For a search in breadth, each level of the recursion is sorted by the
 * columns of SEARCH.  For a search in depth, each level is sorted by the
 * number of the parent first.  Thus the children of a row get consecutive
 * numbers in the right order.  When all rows are there, we know the number of
 * descendants of each row.  This gives the positions of all rows in the
 * result, and another sort puts them there.
 *
 *
 * Portions Copyright (c) 2023-2026, IvorySQL Global Development Team
 *
 * IDENTIFICATION
 *	  src/backend/executor/nodeOraRecursion.c
 *
 *-------------------------------------------------------------------------
 */
#include "postgres.h"

#include "access/htup_details.h"
#include "catalog/pg_operator_d.h"
#include "catalog/pg_type_d.h"
#include "common/hashfn.h"
#include "executor/executor.h"
#include "executor/nodeOraRecursion.h"
#include "miscadmin.h"
#include "utils/datum.h"
#include "utils/memutils.h"
#include "utils/numeric.h"
#include "utils/ora_errnum.h"
#include "utils/tuplesort.h"
#include "utils/tuplestore.h"
#include "utils/typcache.h"

/* A row of the result */
typedef struct RecursionRow
{
	int64		parent;			/* -1 in the first level */
	int64		jump;			/* some ancestor, or the row itself */
	int64		key;			/* number of the values, or -1 */
	int32		depth;
	bool		is_loop;
} RecursionRow;

/*
 * A combination of values of the columns that matter for loops, among the
 * descendants of a row of the first level
 */
typedef struct RecursionKey
{
	MinimalTuple tuple;
	int64		root;			/* number of the row of the first level */
	uint32		hash;
	int32		depth;			/* the greatest depth where it occurs, or -1 */
	int64		next;			/* next key in the bucket, or -1 */
	int64		older;			/* other depths, in "depths", or -1 */
	int32		num_depths;
} RecursionKey;

typedef struct RecursionDepth
{
	int64		older;			/* next smaller depth, or -1 */
	int32		depth;
} RecursionDepth;

/* What we need to compare the values */
typedef struct RecursionKeyColumn
{
	AttrNumber	attno;
	int16		typlen;
	bool		typbyval;
	Oid			collation;
	FmgrInfo   *eq_func;		/* NULL to compare the bytes */
	FmgrInfo   *hash_func;
} RecursionKeyColumn;

/* An array that grows */
#define ENSURE_ROOM(cxt, array, num, max) \
	do { \
		if ((num) >= (max)) \
		{ \
			(max) = Max((max) * 2, 64); \
			if ((array) == NULL) \
				(array) = MemoryContextAllocHuge(cxt, (max) * sizeof(*(array))); \
			else \
				(array) = repalloc_huge(array, (max) * sizeof(*(array))); \
		} \
	} while (0)

struct OraRecursionState
{
	OraRecursion *plan;
	TupleDesc	desc;			/* of the result */
	TupleTableSlot *result_slot;

	/* The current level */
	int32		depth;			/* 0 for the first branch */
	bool		finished;

	/* All rows by their number */
	MemoryContext row_cxt;		/* also for the keys */
	int64		num_rows;
	int64		max_rows;
	RecursionRow *rows;

	/* The values of the columns that matter for loops */
	int			num_key_cols;
	RecursionKeyColumn *key_cols;
	TupleDesc	key_desc;
	Datum	   *key_values;
	bool	   *key_nulls;
	TupleTableSlot *key_slot;
	int64		num_roots;
	int64		num_keys;
	int64		max_keys;
	RecursionKey *keys;
	int64		num_buckets;
	int64	   *buckets;
	int64		num_depths;
	int64		max_depths;
	RecursionDepth *depths;
	MemoryContext temp_cxt;		/* for comparisons and single values */

	/* Sorting a level */
	TupleDesc	sort_desc;		/* the result and the order of arrival */
	int			num_sort_keys;
	AttrNumber *sort_cols;
	Oid		   *sort_operators;
	Oid		   *sort_collations;
	bool	   *sort_nulls_first;
	Tuplesortstate *sort;
	TupleTableSlot *sort_in_slot;
	TupleTableSlot *sort_out_slot;
	TupleTableSlot *single_slot;	/* the row of a level with only one */
	bool		emitting;		/* returning rows of a sorted level? */
	int64		num_level_rows;
	int64		level_pos;
	int64		max_level_rows;
	RecursionRow *level_rows;	/* by their arrival */

	/* Search in depth */
	Tuplestorestate *all_rows;
	TupleTableSlot *all_slot;
	Tuplesortstate *final_sort;
};

static TupleTableSlot *next_row_of_level(RecursiveUnionState *node);
static bool start_next_level(RecursiveUnionState *node);
static void examine_row(OraRecursionState *state, TupleTableSlot *slot,
						RecursionRow *row);
static TupleTableSlot *number_row(RecursiveUnionState *node,
								  TupleTableSlot *slot, RecursionRow *row);
static void fill_result(OraRecursionState *state, TupleTableSlot *slot);
static int64 find_key(OraRecursionState *state, TupleTableSlot *slot,
					  int64 root);
static void enlarge_key_table(OraRecursionState *state);
static bool has_ancestor(OraRecursionState *state, int64 rowno, int64 key);
static TupleTableSlot *next_row_as_found(RecursiveUnionState *node);
static TupleTableSlot *next_row_sorted(RecursiveUnionState *node);
static void sort_level(RecursiveUnionState *node);
static void put_level_row(OraRecursionState *state, TupleTableSlot *slot,
						  int64 arrival);
static void search_depth(RecursiveUnionState *node);
static void free_sorts(OraRecursionState *state);


/* ----------------------------------------------------------------
 *		ExecOraRecursion
 *
 *		Returns the next row of the recursive query.
 * ----------------------------------------------------------------
 */
TupleTableSlot *
ExecOraRecursion(PlanState *pstate)
{
	RecursiveUnionState *node = castNode(RecursiveUnionState, pstate);
	OraRecursionState *state = node->oraState;

	CHECK_FOR_INTERRUPTS();

	if (state->plan->depthFirst)
	{
		TupleTableSlot *slot = state->result_slot;

		if (state->final_sort == NULL)
			search_depth(node);
		if (!tuplesort_gettupleslot(state->final_sort, true, false,
									state->all_slot, NULL))
			return ExecClearTuple(slot);

		/* The position in the result is in the column for the number. */
		fill_result(state, state->all_slot);
		MemoryContextReset(state->temp_cxt);
		if (state->plan->seqCol > 0)
		{
			MemoryContext oldcontext = MemoryContextSwitchTo(state->temp_cxt);
			int64		pos = DatumGetInt64(slot->tts_values[state->plan->idCol - 1]);

			slot->tts_values[state->plan->seqCol - 1] =
				NumericGetDatum(int64_to_numeric(pos + 1));
			slot->tts_isnull[state->plan->seqCol - 1] = false;
			MemoryContextSwitchTo(oldcontext);
		}
		return slot;
	}

	if (state->finished)
		return ExecClearTuple(state->result_slot);
	if (state->plan->searchCols != NIL)
		return next_row_sorted(node);
	return next_row_as_found(node);
}

/*
 * Get the next row of the current level from our subplans, or NULL.
 */
static TupleTableSlot *
next_row_of_level(RecursiveUnionState *node)
{
	TupleTableSlot *slot;

	slot = ExecProcNode(node->recursing ? innerPlanState(node) : outerPlanState(node));
	return TupIsNull(slot) ? NULL : slot;
}

/*
 * Make the rows of this level the input for the next one.  Returns false if
 * there is none.
 */
static bool
start_next_level(RecursiveUnionState *node)
{
	OraRecursionState *state = node->oraState;
	RecursiveUnion *plan = (RecursiveUnion *) node->ps.plan;
	PlanState  *innerPlan = innerPlanState(node);
	Tuplestorestate *swaptemp;

	if (node->intermediate_empty)
	{
		state->finished = true;
		return false;
	}

	tuplestore_clear(node->working_table);
	swaptemp = node->working_table;
	node->working_table = node->intermediate_table;
	node->intermediate_table = swaptemp;
	node->intermediate_empty = true;
	node->recursing = true;
	state->depth++;

	/* reset the recursive term */
	innerPlan->chgParam = bms_add_member(innerPlan->chgParam, plan->wtParam);
	return true;
}

/*
 * Find the parent of a new row, and out whether it is a loop.
 */
static void
examine_row(OraRecursionState *state, TupleTableSlot *slot, RecursionRow *row)
{
	RecursionKey *key;

	row->depth = state->depth;
	row->parent = -1;
	row->jump = -1;				/* set by number_row() */
	row->key = -1;
	row->is_loop = false;

	if (state->depth > 0)
	{
		bool		isnull;

		row->parent = DatumGetInt64(slot_getattr(slot, state->plan->idCol, &isnull));
		if (isnull || row->parent < 0 || row->parent >= state->num_rows)
			elog(ERROR, "wrong number of parent row in recursive query");
	}

	if (state->num_key_cols == 0)
	{
		/* nothing can distinguish the row from its parent */
		row->is_loop = state->depth > 0;
	}
	else
	{
		row->key = find_key(state, slot,
							state->depth == 0 ? state->num_roots++ :
							state->keys[state->rows[row->parent].key].root);
		key = &state->keys[row->key];
		if (key->depth >= 0 && state->depth > 0)
			row->is_loop = has_ancestor(state, row->parent, row->key);

		if (!row->is_loop && key->depth != state->depth)
		{
			/* remember that there is one at this depth */
			if (key->depth >= 0)
			{
				RecursionDepth *older;

				ENSURE_ROOM(state->row_cxt, state->depths, state->num_depths,
							state->max_depths);
				older = &state->depths[state->num_depths];
				older->depth = key->depth;
				older->older = key->older;
				key->older = state->num_depths++;
			}
			key->depth = state->depth;
			key->num_depths++;
		}
	}

	if (row->is_loop && state->plan->markCol == 0)
		ereport(ERROR,
				(ora_errcode(32044),
				 errmsg("ORA-32044: cycle detected while executing recursive WITH query"),
				 state->num_key_cols == 0 ?
				 errdetail("The recursive branch has no condition with a column of the query.") :
				 errdetail("A row has the same values as one of its ancestors in the columns that the conditions of the recursive branch contain."),
				 errhint("Use the CYCLE clause to mark such rows.")));
}

/*
 * Find an ancestor of a row, or the row itself, with the given key.
 */
static bool
has_ancestor(OraRecursionState *state, int64 rowno, int64 keyno)
{
	RecursionKey *key = &state->keys[keyno];
	RecursionRow *rows = state->rows;
	int32		depth = key->depth;
	int64		older = key->older;

	/* With many depths, it is faster to look at each ancestor. */
	if (key->num_depths > 16 && key->num_depths > state->depth / 16)
	{
		for (; rowno >= 0; rowno = rows[rowno].parent)
		{
			if (rows[rowno].key == keyno)
				return true;
		}
		return false;
	}

	for (;;)
	{
		/* go to the ancestor at this depth; the other rows have none yet */
		if (depth < state->depth)
		{
			while (rows[rowno].depth > depth)
			{
				int64		jump = rows[rowno].jump;

				rowno = rows[jump].depth >= depth ? jump : rows[rowno].parent;
			}
			if (rows[rowno].key == keyno)
				return true;
		}
		if (older < 0)
			return false;
		depth = state->depths[older].depth;
		older = state->depths[older].older;
	}
}

/*
 * Give a row its number, and make the result from it.
 *
 * It also goes to the table for the next level, unless it is a loop.
 */
static TupleTableSlot *
number_row(RecursiveUnionState *node, TupleTableSlot *slot, RecursionRow *row)
{
	OraRecursionState *state = node->oraState;
	OraRecursion *plan = state->plan;
	TupleTableSlot *result = state->result_slot;
	int64		rowno = state->num_rows;

	ENSURE_ROOM(state->row_cxt, state->rows, state->num_rows, state->max_rows);

	/*
	 * The jump pointer of a row goes to its parent or to the target of the
	 * target of the parent's pointer, such that each ancestor can be reached
	 * in a number of steps that is logarithmic in the depth.
	 */
	if (row->parent < 0)
		row->jump = rowno;
	else
	{
		RecursionRow *parent = &state->rows[row->parent];
		RecursionRow *jump = &state->rows[parent->jump];

		if (parent->depth > 0 &&
			parent->depth - jump->depth == jump->depth - state->rows[jump->jump].depth)
			row->jump = jump->jump;
		else
			row->jump = row->parent;
	}
	state->rows[rowno] = *row;
	state->num_rows++;

	MemoryContextReset(state->temp_cxt);
	fill_result(state, slot);
	result->tts_values[plan->idCol - 1] = Int64GetDatum(rowno);
	result->tts_isnull[plan->idCol - 1] = false;
	if (row->is_loop)
	{
		Const	   *mark = castNode(Const, plan->markValue);

		result->tts_values[plan->markCol - 1] = mark->constvalue;
		result->tts_isnull[plan->markCol - 1] = mark->constisnull;
	}
	if (plan->seqCol > 0 && !plan->depthFirst)
	{
		MemoryContext oldcontext = MemoryContextSwitchTo(state->temp_cxt);

		result->tts_values[plan->seqCol - 1] =
			NumericGetDatum(int64_to_numeric(rowno + 1));
		result->tts_isnull[plan->seqCol - 1] = false;
		MemoryContextSwitchTo(oldcontext);
	}

	if (!row->is_loop)
	{
		node->intermediate_empty = false;
		tuplestore_puttupleslot(node->intermediate_table, result);
	}
	return result;
}

/*
 * Let the slot of the result refer to the values in another slot.
 */
static void
fill_result(OraRecursionState *state, TupleTableSlot *slot)
{
	TupleTableSlot *result = state->result_slot;
	int			natts = state->desc->natts;

	ExecClearTuple(result);
	slot_getsomeattrs(slot, natts);
	memcpy(result->tts_values, slot->tts_values, natts * sizeof(Datum));
	memcpy(result->tts_isnull, slot->tts_isnull, natts * sizeof(bool));
	ExecStoreVirtualTuple(result);
}

/*
 * Find the number of the values that a row has in the columns that matter for
 * loops.  NULLs are equal.  "root" is the ancestor in the first level.
 */
static int64
find_key(OraRecursionState *state, TupleTableSlot *slot, int64 root)
{
	uint32		hash = hash_bytes_uint32((uint32) root);
	int64		keyno;
	RecursionKey *key;
	MemoryContext oldcontext;

	MemoryContextReset(state->temp_cxt);
	oldcontext = MemoryContextSwitchTo(state->temp_cxt);

	for (int i = 0; i < state->num_key_cols; i++)
	{
		RecursionKeyColumn *col = &state->key_cols[i];
		uint32		value_hash = 0;

		state->key_values[i] = slot_getattr(slot, col->attno, &state->key_nulls[i]);
		if (state->key_nulls[i])
			 /* leave it at zero */ ;
		else if (col->hash_func)
			value_hash = DatumGetUInt32(FunctionCall1Coll(col->hash_func,
														  col->collation,
														  state->key_values[i]));
		else if (!col->eq_func)
			value_hash = datum_image_hash(state->key_values[i], col->typbyval,
										  col->typlen);
		hash = hash_combine(hash, value_hash);
	}
	hash = murmurhash32(hash);

	if (state->num_buckets > 0)
	{
		for (keyno = state->buckets[hash & (state->num_buckets - 1)];
			 keyno >= 0;
			 keyno = key->next)
		{
			int			i;

			key = &state->keys[keyno];
			if (key->hash != hash || key->root != root)
				continue;
			ExecStoreMinimalTuple(key->tuple, state->key_slot, false);
			slot_getallattrs(state->key_slot);
			for (i = 0; i < state->num_key_cols; i++)
			{
				RecursionKeyColumn *col = &state->key_cols[i];
				Datum		value = state->key_slot->tts_values[i];

				if (state->key_nulls[i] != state->key_slot->tts_isnull[i])
					break;
				if (state->key_nulls[i])
					continue;
				if (col->eq_func ?
					!DatumGetBool(FunctionCall2Coll(col->eq_func, col->collation,
													state->key_values[i], value)) :
					!datum_image_eq(state->key_values[i], value, col->typbyval,
									col->typlen))
					break;
			}
			if (i >= state->num_key_cols)
			{
				MemoryContextSwitchTo(oldcontext);
				return keyno;
			}
		}
	}

	/* There is none yet. */
	ENSURE_ROOM(state->row_cxt, state->keys, state->num_keys, state->max_keys);
	if (state->num_keys >= state->num_buckets)
		enlarge_key_table(state);
	keyno = state->num_keys++;
	key = &state->keys[keyno];
	MemoryContextSwitchTo(state->row_cxt);
	key->tuple = heap_form_minimal_tuple(state->key_desc, state->key_values,
										 state->key_nulls, 0);
	MemoryContextSwitchTo(oldcontext);
	key->root = root;
	key->hash = hash;
	key->depth = -1;
	key->older = -1;
	key->num_depths = 0;
	key->next = state->buckets[hash & (state->num_buckets - 1)];
	state->buckets[hash & (state->num_buckets - 1)] = keyno;
	return keyno;
}

static void
enlarge_key_table(OraRecursionState *state)
{
	int64		num_buckets = Max(state->num_buckets * 2, 256);

	if (state->buckets)
		pfree(state->buckets);
	state->buckets = MemoryContextAllocHuge(state->row_cxt,
											num_buckets * sizeof(int64));
	state->num_buckets = num_buckets;
	for (int64 i = 0; i < num_buckets; i++)
		state->buckets[i] = -1;
	for (int64 i = 0; i < state->num_keys; i++)
	{
		int64	   *bucket = &state->buckets[state->keys[i].hash & (num_buckets - 1)];

		state->keys[i].next = *bucket;
		*bucket = i;
	}
}

/*
 * Return the next row without a SEARCH clause.
 */
static TupleTableSlot *
next_row_as_found(RecursiveUnionState *node)
{
	OraRecursionState *state = node->oraState;

	for (;;)
	{
		TupleTableSlot *slot = next_row_of_level(node);
		RecursionRow row;

		if (slot != NULL)
		{
			examine_row(state, slot, &row);
			return number_row(node, slot, &row);
		}
		if (!start_next_level(node))
			return ExecClearTuple(state->result_slot);
	}
}

/*
 * Return the next row, where the rows of each level are sorted.
 */
static TupleTableSlot *
next_row_sorted(RecursiveUnionState *node)
{
	OraRecursionState *state = node->oraState;

	for (;;)
	{
		if (!state->emitting)
		{
			sort_level(node);
			state->emitting = true;
		}

		if (state->level_pos < state->num_level_rows)
		{
			TupleTableSlot *slot = state->single_slot;
			int64		arrival = 0;

			state->level_pos++;
			if (state->num_level_rows > 1)
			{
				bool		isnull;

				slot = state->sort_out_slot;
				if (!tuplesort_gettupleslot(state->sort, true, false, slot, NULL))
					elog(ERROR, "missing row in recursive query");
				arrival = DatumGetInt64(slot_getattr(slot, state->sort_desc->natts,
													 &isnull));
			}
			return number_row(node, slot, &state->level_rows[arrival]);
		}

		state->emitting = false;
		if (!start_next_level(node))
			return ExecClearTuple(state->result_slot);
	}
}

/*
 * Read and sort all rows of a level.
 *
 * Many recursive queries just count, so that each level has a single row.  We
 * don't bother the sort with it.
 */
static void
sort_level(RecursiveUnionState *node)
{
	OraRecursionState *state = node->oraState;
	TupleTableSlot *slot;

	state->num_level_rows = 0;
	state->level_pos = 0;
	while ((slot = next_row_of_level(node)) != NULL)
	{
		int64		arrival = state->num_level_rows;

		ENSURE_ROOM(state->row_cxt, state->level_rows, arrival,
					state->max_level_rows);
		examine_row(state, slot, &state->level_rows[arrival]);
		state->num_level_rows++;

		if (arrival == 0)
		{
			ExecCopySlot(state->single_slot, slot);
			continue;
		}
		if (arrival == 1)
		{
			if (state->sort)
				tuplesort_reset(state->sort);
			else
				state->sort = tuplesort_begin_heap(state->sort_desc,
												   state->num_sort_keys,
												   state->sort_cols,
												   state->sort_operators,
												   state->sort_collations,
												   state->sort_nulls_first,
												   work_mem, NULL,
												   TUPLESORT_NONE);
			put_level_row(state, state->single_slot, 0);
		}
		put_level_row(state, slot, arrival);
	}
	if (state->num_level_rows > 1)
		tuplesort_performsort(state->sort);
}

/*
 * Put a row into the sort, together with the order of its arrival.
 */
static void
put_level_row(OraRecursionState *state, TupleTableSlot *slot, int64 arrival)
{
	TupleTableSlot *sort_slot = state->sort_in_slot;
	int			natts = state->desc->natts;

	slot_getsomeattrs(slot, natts);
	ExecClearTuple(sort_slot);
	memcpy(sort_slot->tts_values, slot->tts_values, natts * sizeof(Datum));
	memcpy(sort_slot->tts_isnull, slot->tts_isnull, natts * sizeof(bool));
	sort_slot->tts_values[natts] = Int64GetDatum(arrival);
	sort_slot->tts_isnull[natts] = false;
	ExecStoreVirtualTuple(sort_slot);
	tuplesort_puttupleslot(state->sort, sort_slot);
}

/*
 * Get all rows, and sort them in the order of a search in depth.
 */
static void
search_depth(RecursiveUnionState *node)
{
	OraRecursionState *state = node->oraState;
	AttrNumber	sort_col = state->plan->idCol;
	Oid			sort_operator = Int8LessOperator;
	Oid			sort_collation = InvalidOid;
	bool		nulls_first = false;
	int64		num_rows;
	int64	   *sizes;
	int64	   *positions;
	int64		next_root = 0;

	/* If we failed here before, we start again. */
	tuplestore_clear(state->all_rows);
	while (!state->finished)
	{
		TupleTableSlot *slot = next_row_sorted(node);

		CHECK_FOR_INTERRUPTS();
		if (TupIsNull(slot))
			break;
		tuplestore_puttupleslot(state->all_rows, slot);
	}

	/*
	 * Count the descendants of each row, including itself.  The children have
	 * greater numbers than their parent.
	 */
	num_rows = state->num_rows;
	sizes = MemoryContextAllocHuge(state->row_cxt, Max(num_rows, 1) * sizeof(int64));
	positions = MemoryContextAllocHuge(state->row_cxt, Max(num_rows, 1) * sizeof(int64));
	for (int64 i = 0; i < num_rows; i++)
		sizes[i] = 1;
	for (int64 i = num_rows - 1; i >= 0; i--)
	{
		if (state->rows[i].parent >= 0)
			sizes[state->rows[i].parent] += sizes[i];
	}

	/*
	 * Each row comes after its parent and the preceding siblings with their
	 * descendants.  The position of a row, which its children don't need
	 * anymore after they have got theirs, is kept in "sizes".
	 */
	for (int64 i = 0; i < num_rows; i++)
	{
		int64	   *next = state->rows[i].parent >= 0 ?
			&positions[state->rows[i].parent] : &next_root;
		int64		pos = *next;

		*next += sizes[i];
		positions[i] = pos + 1; /* of the first child */
		sizes[i] = pos;
	}

	state->final_sort = tuplesort_begin_heap(state->desc, 1, &sort_col,
											 &sort_operator, &sort_collation,
											 &nulls_first, work_mem, NULL,
											 TUPLESORT_NONE);
	for (int64 i = 0; i < num_rows; i++)
	{
		TupleTableSlot *slot = state->result_slot;

		CHECK_FOR_INTERRUPTS();
		if (!tuplestore_gettupleslot(state->all_rows, true, false, state->all_slot))
			elog(ERROR, "missing row in recursive query");
		fill_result(state, state->all_slot);
		slot->tts_values[state->plan->idCol - 1] = Int64GetDatum(sizes[i]);
		tuplesort_puttupleslot(state->final_sort, slot);
	}
	ExecClearTuple(state->result_slot);
	tuplesort_performsort(state->final_sort);

	/* We don't need all that anymore. */
	tuplestore_clear(state->all_rows);
	MemoryContextReset(state->row_cxt);
	state->rows = NULL;
	state->num_rows = state->max_rows = 0;
	state->keys = NULL;
	state->num_roots = state->num_keys = state->max_keys = 0;
	state->buckets = NULL;
	state->num_buckets = 0;
	state->depths = NULL;
	state->num_depths = state->max_depths = 0;
	state->level_rows = NULL;
	state->max_level_rows = 0;
}

/* ----------------------------------------------------------------
 *		ExecInitOraRecursion
 *
 *		Called after the subplans and the type of the result have been
 *		initialized.
 * ----------------------------------------------------------------
 */
void
ExecInitOraRecursion(RecursiveUnionState *node)
{
	OraRecursion *plan = ((RecursiveUnion *) node->ps.plan)->oraRecursion;
	OraRecursionState *state = palloc0_object(OraRecursionState);
	EState	   *estate = node->ps.state;
	int			i;

	node->oraState = state;
	state->plan = plan;
	state->desc = ExecGetResultType(&node->ps);
	ExecInitResultSlot(&node->ps, &TTSOpsVirtual);
	state->result_slot = node->ps.ps_ResultTupleSlot;

	state->row_cxt = AllocSetContextCreate(CurrentMemoryContext,
										   "OraRecursion rows",
										   ALLOCSET_DEFAULT_SIZES);
	state->temp_cxt = AllocSetContextCreate(CurrentMemoryContext,
											"OraRecursion temporary",
											ALLOCSET_DEFAULT_SIZES);

	/* Columns that matter for loops */
	state->num_key_cols = list_length(plan->cycleCols);
	if (state->num_key_cols > 0)
	{
		state->key_cols = palloc0_array(RecursionKeyColumn, state->num_key_cols);
		state->key_values = palloc_array(Datum, state->num_key_cols);
		state->key_nulls = palloc_array(bool, state->num_key_cols);
		state->key_desc = CreateTemplateTupleDesc(state->num_key_cols);
		i = 0;
		foreach_int(attno, plan->cycleCols)
		{
			RecursionKeyColumn *col = &state->key_cols[i];
			CompactAttribute *att = TupleDescCompactAttr(state->desc, attno - 1);
			Form_pg_attribute attr = TupleDescAttr(state->desc, attno - 1);
			TypeCacheEntry *typentry;

			TupleDescCopyEntry(state->key_desc, i + 1, state->desc, attno);
			typentry = lookup_type_cache(attr->atttypid,
										 TYPECACHE_EQ_OPR_FINFO |
										 TYPECACHE_HASH_PROC_FINFO);
			col->attno = attno;
			col->typlen = att->attlen;
			col->typbyval = att->attbyval;
			col->collation = attr->attcollation;
			if (OidIsValid(typentry->eq_opr_finfo.fn_oid) &&
				(OidIsValid(col->collation) || !OidIsValid(typentry->typcollation)))
			{
				/* without a hash function, all values are in one bucket */
				col->eq_func = &typentry->eq_opr_finfo;
				if (OidIsValid(typentry->hash_proc_finfo.fn_oid))
					col->hash_func = &typentry->hash_proc_finfo;
			}
			i++;
		}
		TupleDescFinalize(state->key_desc);
		state->key_slot = ExecInitExtraTupleSlot(estate, state->key_desc,
												 &TTSOpsMinimalTuple);
	}

	/* Sorting */
	if (plan->searchCols != NIL)
	{
		int			natts = state->desc->natts;
		ListCell   *lcc,
				   *lco,
				   *lcl,
				   *lcn;

		state->sort_desc = CreateTemplateTupleDesc(natts + 1);
		for (i = 1; i <= natts; i++)
			TupleDescCopyEntry(state->sort_desc, i, state->desc, i);
		TupleDescInitBuiltinEntry(state->sort_desc, natts + 1, "arrival",
								  INT8OID, -1, 0);
		TupleDescFinalize(state->sort_desc);

		state->sort_cols = palloc_array(AttrNumber, list_length(plan->searchCols) + 2);
		state->sort_operators = palloc_array(Oid, list_length(plan->searchCols) + 2);
		state->sort_collations = palloc_array(Oid, list_length(plan->searchCols) + 2);
		state->sort_nulls_first = palloc_array(bool, list_length(plan->searchCols) + 2);
		i = 0;
		if (plan->depthFirst)
		{
			state->sort_cols[i] = plan->idCol;
			state->sort_operators[i] = Int8LessOperator;
			state->sort_collations[i] = InvalidOid;
			state->sort_nulls_first[i++] = false;
		}
		forfour(lcc, plan->searchCols, lco, plan->searchOperators,
				lcl, plan->searchCollations, lcn, plan->searchNullsFirst)
		{
			state->sort_cols[i] = lfirst_int(lcc);
			state->sort_operators[i] = lfirst_oid(lco);
			state->sort_collations[i] = lfirst_oid(lcl);
			state->sort_nulls_first[i++] = lfirst_int(lcn) != 0;
		}
		state->sort_cols[i] = natts + 1;
		state->sort_operators[i] = Int8LessOperator;
		state->sort_collations[i] = InvalidOid;
		state->sort_nulls_first[i++] = false;
		state->num_sort_keys = i;

		state->single_slot = ExecInitExtraTupleSlot(estate, state->desc,
													&TTSOpsMinimalTuple);
		state->sort_in_slot = ExecInitExtraTupleSlot(estate, state->sort_desc,
													 &TTSOpsVirtual);
		state->sort_out_slot = ExecInitExtraTupleSlot(estate, state->sort_desc,
													  &TTSOpsMinimalTuple);
	}
	if (plan->depthFirst)
	{
		state->all_rows = tuplestore_begin_heap(false, false, work_mem);
		state->all_slot = ExecInitExtraTupleSlot(estate, state->desc,
												 &TTSOpsMinimalTuple);
	}
}

/* Free the sorts. */
static void
free_sorts(OraRecursionState *state)
{
	if (state->sort)
		tuplesort_end(state->sort);
	state->sort = NULL;
	if (state->final_sort)
		tuplesort_end(state->final_sort);
	state->final_sort = NULL;
}

/* ----------------------------------------------------------------
 *		ExecEndOraRecursion
 * ----------------------------------------------------------------
 */
void
ExecEndOraRecursion(RecursiveUnionState *node)
{
	OraRecursionState *state = node->oraState;

	free_sorts(state);
	if (state->all_rows)
		tuplestore_end(state->all_rows);
	MemoryContextDelete(state->row_cxt);
	MemoryContextDelete(state->temp_cxt);
}

/* ----------------------------------------------------------------
 *		ExecReScanOraRecursion
 *
 *		The caller resets the tables of the RecursiveUnion node.
 * ----------------------------------------------------------------
 */
void
ExecReScanOraRecursion(RecursiveUnionState *node)
{
	OraRecursionState *state = node->oraState;

	ExecClearTuple(state->result_slot);
	if (state->sort_out_slot)
		ExecClearTuple(state->sort_out_slot);
	if (state->all_slot)
		ExecClearTuple(state->all_slot);
	if (state->key_slot)
		ExecClearTuple(state->key_slot);
	free_sorts(state);
	if (state->all_rows)
		tuplestore_clear(state->all_rows);

	MemoryContextReset(state->row_cxt);
	state->rows = NULL;
	state->num_rows = state->max_rows = 0;
	state->keys = NULL;
	state->num_roots = state->num_keys = state->max_keys = 0;
	state->buckets = NULL;
	state->num_buckets = 0;
	state->depths = NULL;
	state->num_depths = state->max_depths = 0;
	state->level_rows = NULL;
	state->num_level_rows = state->max_level_rows = 0;
	state->level_pos = 0;
	state->emitting = false;
	state->finished = false;
	state->depth = 0;
}
