/*-------------------------------------------------------------------------
 *
 * nodeConnectBy.c
 *	  Routines to build the hierarchy of an Oracle CONNECT BY query
 *
 * The node reads all rows of its subplan and then walks the hierarchy depth
 * first, returning each row before its descendants.  The rows that satisfy
 * START WITH are the roots.  The children of a row are all the rows, whether
 * used elsewhere in the hierarchy or not, that satisfy the CONNECT BY
 * condition with this row as the parent.
 *
 * Expressions see the row in question as the outer tuple.  The pseudocolumns
 * and operators (LEVEL, PRIOR expressions, etc) are columns of a virtual
 * tuple, which is passed as the inner tuple.  Its layout is given by
 * plan->pseudoTlist.
 *
 * The state of the walk is a stack with a frame for each row on the way from
 * the root to the current row.  A frame does not keep the row, but only the
 * values of the PRIOR expressions and the length of the paths, so that deep
 * hierarchies are cheap: SELECT LEVEL FROM dual CONNECT BY LEVEL <= n is a
 * common way to generate rows, and makes a hierarchy of n levels.  For the
 * same reason nothing is computed ahead, except as far as is needed for
 * CONNECT_BY_ISLEAF, CONNECT_BY_ISCYCLE and ORDER SIBLINGS BY.  The hierarchy
 * may even be infinite if the outer query stops reading.
 *
 * The children are found with a hash table, if CONNECT BY contains conditions
 * like PRIOR id = parent_id.  Otherwise all rows are tried.  Rows beyond the
 * size of hash_mem are kept in a temporary file; only the hash table itself
 * always stays in memory.
 *
 * A row is a loop if the PRIOR expressions of the CONNECT BY condition have
 * the same values as for one of its ancestors.  Without such expressions there
 * are no loops.  We keep the frames in another hash table, chained from the
 * innermost to the outermost, to avoid comparing with every ancestor.
 *
 *
 * Portions Copyright (c) 2023-2026, IvorySQL Global Development Team
 *
 * IDENTIFICATION
 *	  src/backend/executor/nodeConnectBy.c
 *
 *-------------------------------------------------------------------------
 */
#include "postgres.h"

#include "access/htup_details.h"
#include "common/hashfn.h"
#include "executor/executor.h"
#include "executor/nodeConnectBy.h"
#include "executor/nodeHash.h"
#include "miscadmin.h"
#include "nodes/nodeFuncs.h"
#include "port/pg_bitutils.h"
#include "storage/buffile.h"
#include "utils/builtins.h"
#include "utils/datum.h"
#include "utils/lsyscache.h"
#include "utils/memutils.h"
#include "utils/numeric.h"
#include "utils/ora_errnum.h"
#include "utils/sortsupport.h"
#include "utils/typcache.h"
#include "varatt.h"

/* A row of the subplan */
typedef struct ConnectByRow
{
	MinimalTuple tuple;			/* NULL if in the temporary file */
	int			fileno;			/* position in the temporary file */
	pgoff_t		offset;
	int64		next;			/* next row in hash bucket, or -1 */
	uint32		hash;			/* hash value of the build keys */
	bool		hashable;		/* false if any build key is NULL */
} ConnectByRow;

/*
 * An ancestor of the current row, or the row itself.
 *
 * The frame at the bottom of the stack is a dummy that has the roots as its
 * children.
 */
typedef struct ConnectByFrame
{
	int64		row;			/* number of the row, or -1 in the dummy frame */

	/* Children that have been determined in advance */
	int64	   *children;		/* all of them, if gathered */
	int64		nchildren;
	int64		child_pos;		/* number of those already used */
	int64		pending;		/* the next one, or -1 */

	/* Search for further children */
	bool		gathered;		/* is the search complete? */
	int64		candidate;		/* next row to try, or -1 at the end */
	uint32		probe_hash;

	bool		is_cycle;		/* found a child that is an ancestor? */

	/* Hash table of the frames, for detecting loops */
	uint32		loop_hash;
	int64		loop_next;		/* next outer frame in bucket, or -1 */
} ConnectByFrame;

/* What we need to compare values of a PRIOR expression */
typedef struct ConnectByPrior
{
	int16		typlen;
	bool		typbyval;
	Oid			collation;
	FmgrInfo   *eq_func;		/* NULL to compare the bytes */
	FmgrInfo   *hash_func;
} ConnectByPrior;

/* A child to be sorted for ORDER SIBLINGS BY */
typedef struct ConnectBySibling
{
	int64		row;
	Datum	   *values;
	bool	   *nulls;
} ConnectBySibling;

static TupleTableSlot *ExecConnectBy(PlanState *pstate);
static void load_rows(ConnectByState *node);
static void add_row(ConnectByState *node, TupleTableSlot *slot);
static void build_row_hash(ConnectByState *node);
static void fetch_row(ConnectByState *node, int64 rowno);
static bool compute_hash(ConnectByState *node, List *keys, FmgrInfo *funcs,
						 uint32 *hash);
static void set_pseudo_columns(ConnectByState *node, int64 parent, bool output);
static void push_frame(ConnectByState *node, int64 rowno);
static void pop_frame(ConnectByState *node);
static void start_search(ConnectByState *node, ConnectByFrame *frame);
static int64 next_child(ConnectByState *node);
static int64 search_child(ConnectByState *node);
static void gather_children(ConnectByState *node);
static bool is_loop(ConnectByState *node);
static uint32 hash_priors(ConnectByState *node, Datum *values, bool *nulls);
static void enlarge_loop_table(ConnectByState *node);
static void append_paths(ConnectByState *node);
static int	compare_siblings(const void *a, const void *b, void *arg);
static void reset_walk(ConnectByState *node);
static void discard_rows(ConnectByState *node);

#define FRAME_PRIORS(node, depth) \
	((node)->prior_values + (depth) * (node)->num_priors)
#define FRAME_PRIOR_NULLS(node, depth) \
	((node)->prior_nulls + (depth) * (node)->num_priors)
#define FRAME_PATH_LENS(node, depth) \
	((node)->path_lens + (depth) * (node)->num_paths)


/* ----------------------------------------------------------------
 *		ExecConnectBy
 *
 *		Returns the next row of the hierarchy.
 * ----------------------------------------------------------------
 */
static TupleTableSlot *
ExecConnectBy(PlanState *pstate)
{
	ConnectByState *node = castNode(ConnectByState, pstate);
	ExprContext *econtext = node->ps.ps_ExprContext;

	CHECK_FOR_INTERRUPTS();

	if (node->finished)
		return ExecClearTuple(node->ps.ps_ResultTupleSlot);

	if (!node->rows_loaded)
		load_rows(node);

	if (node->depth < 0)
		push_frame(node, -1);

	for (;;)
	{
		int64		child = next_child(node);

		if (child >= 0)
		{
			push_frame(node, child);
			break;
		}
		pop_frame(node);
		if (node->depth < 0)
		{
			node->finished = true;
			return ExecClearTuple(node->ps.ps_ResultTupleSlot);
		}
	}

	ResetExprContext(econtext);
	fetch_row(node, node->frames[node->depth].row);
	set_pseudo_columns(node, node->depth - 1, true);
	return ExecProject(node->ps.ps_ProjInfo);
}

/*
 * Read all rows of the subplan.
 */
static void
load_rows(ConnectByState *node)
{
	PlanState  *outerPlan = outerPlanState(node);

	for (;;)
	{
		TupleTableSlot *slot = ExecProcNode(outerPlan);

		if (TupIsNull(slot))
			break;
		add_row(node, slot);
	}

	if (node->build_keys != NIL)
		build_row_hash(node);
	node->rows_loaded = true;
}

static void
add_row(ConnectByState *node, TupleTableSlot *slot)
{
	MemoryContext oldcontext;
	ConnectByRow *row;
	MinimalTuple tuple;

	if (node->num_rows >= node->max_rows)
	{
		if (node->rows == NULL)
		{
			node->max_rows = 64;
			node->rows = MemoryContextAlloc(node->row_cxt,
											node->max_rows * sizeof(ConnectByRow));
		}
		else
		{
			node->max_rows *= 2;
			node->rows = repalloc_huge(node->rows,
									   node->max_rows * sizeof(ConnectByRow));
		}
	}
	row = &node->rows[node->num_rows++];
	row->next = -1;
	row->hash = 0;
	row->hashable = true;

	oldcontext = MemoryContextSwitchTo(node->row_cxt);
	tuple = ExecCopySlotMinimalTuple(slot);
	node->row_mem += GetMemoryChunkSpace(tuple);
	MemoryContextSwitchTo(oldcontext);

	ResetExprContext(node->ps.ps_ExprContext);
	if (node->build_keys != NIL)
	{
		ExecStoreMinimalTuple(tuple, node->row_slot, false);
		node->ps.ps_ExprContext->ecxt_outertuple = node->row_slot;
		row->hashable = compute_hash(node, node->build_keys, node->build_funcs,
									 &row->hash);
		ExecClearTuple(node->row_slot);
	}

	if (node->row_mem <= node->max_row_mem)
	{
		row->tuple = tuple;
		return;
	}

	/* No more room, so this row goes to the file. */
	if (node->row_file == NULL)
	{
		oldcontext = MemoryContextSwitchTo(node->row_cxt);
		node->row_file = BufFileCreateTemp(false);
		MemoryContextSwitchTo(oldcontext);
	}
	BufFileTell(node->row_file, &row->fileno, &row->offset);
	BufFileWrite(node->row_file, tuple, tuple->t_len);
	row->tuple = NULL;
	node->row_mem -= GetMemoryChunkSpace(tuple);
	pfree(tuple);
}

/*
 * Build the hash table that finds the children of a row.
 */
static void
build_row_hash(ConnectByState *node)
{
	uint64		nbuckets = pg_nextpower2_64(Max(node->num_rows, 16));

	/* the hash values have only 32 bits */
	nbuckets = Min(nbuckets, UINT64CONST(1) << 31);

	node->row_mask = nbuckets - 1;
	node->row_buckets = MemoryContextAllocHuge(node->row_cxt,
											   nbuckets * sizeof(int64));
	for (uint64 i = 0; i < nbuckets; i++)
		node->row_buckets[i] = -1;

	/* Go backwards, so that the children come in the order of the input. */
	for (int64 i = node->num_rows - 1; i >= 0; i--)
	{
		ConnectByRow *row = &node->rows[i];
		uint64		bucket = row->hash & node->row_mask;

		if (!row->hashable)
			continue;
		row->next = node->row_buckets[bucket];
		node->row_buckets[bucket] = i;
	}
}

/*
 * Make a row the outer tuple of our expressions.
 */
static void
fetch_row(ConnectByState *node, int64 rowno)
{
	ConnectByRow *row = &node->rows[rowno];

	if (row->tuple != NULL)
		ExecStoreMinimalTuple(row->tuple, node->row_slot, false);
	else
	{
		MinimalTuple tuple;
		uint32		len;

		if (BufFileSeek(node->row_file, row->fileno, row->offset, SEEK_SET) != 0)
			ereport(ERROR,
					(errcode_for_file_access(),
					 errmsg("could not seek in temporary file of a hierarchical query")));
		BufFileReadExact(node->row_file, &len, sizeof(len));
		tuple = MemoryContextAlloc(node->row_slot->tts_mcxt, len);
		tuple->t_len = len;
		BufFileReadExact(node->row_file, (char *) tuple + sizeof(len),
						 len - sizeof(len));
		ExecStoreMinimalTuple(tuple, node->row_slot, true);
	}
	node->ps.ps_ExprContext->ecxt_outertuple = node->row_slot;
}

/*
 * Compute the hash value of a list of keys.  Returns false if one is NULL,
 * which means that there is no match, since all the operators are strict.
 *
 * This runs in the per-tuple context, because hash functions may leak memory.
 */
static bool
compute_hash(ConnectByState *node, List *keys, FmgrInfo *funcs, uint32 *hash)
{
	ExprContext *econtext = node->ps.ps_ExprContext;
	MemoryContext oldcontext;
	bool		result = true;
	int			i = 0;

	*hash = 0;
	oldcontext = MemoryContextSwitchTo(econtext->ecxt_per_tuple_memory);
	foreach_ptr(ExprState, key, keys)
	{
		Datum		value;
		bool		isnull;

		value = ExecEvalExpr(key, econtext, &isnull);
		if (isnull)
		{
			result = false;
			break;
		}
		*hash = hash_combine(*hash,
							 DatumGetUInt32(FunctionCall1Coll(&funcs[i],
															  node->hash_collations[i],
															  value)));
		i++;
	}
	MemoryContextSwitchTo(oldcontext);
	*hash = murmurhash32(*hash);
	return result;
}

/*
 * Fill in the pseudocolumns for a child of the frame "parent".
 *
 * Some of them are only known when the row is returned.
 */
static void
set_pseudo_columns(ConnectByState *node, int64 parent, bool output)
{
	ConnectBy  *plan = (ConnectBy *) node->ps.plan;
	TupleTableSlot *slot = node->pseudo_slot;
	MemoryContext oldcontext;
	int			col = 0;
	int			prior = 0;
	int			root = 0;
	int			path = 0;

	ExecClearTuple(slot);
	oldcontext = MemoryContextSwitchTo(node->ps.ps_ExprContext->ecxt_per_tuple_memory);

	foreach_node(TargetEntry, tle, plan->pseudoTlist)
	{
		Datum		value = (Datum) 0;
		bool		isnull = false;

		switch (castNode(ConnectByExpr, tle->expr)->op)
		{
			case CBOP_LEVEL:
				value = NumericGetDatum(int64_to_numeric(parent + 1));
				break;
			case CBOP_ROWNUM:
				value = Int64GetDatum(node->num_returned + 1);
				break;
			case CBOP_ISLEAF:
				if (output)
				{
					ConnectByFrame *frame = &node->frames[node->depth];

					value = NumericGetDatum(int64_to_numeric(frame->pending < 0 &&
															 frame->nchildren == 0));
				}
				else
					isnull = true;
				break;
			case CBOP_ISCYCLE:
				if (output)
					value = NumericGetDatum(int64_to_numeric(node->frames[node->depth].is_cycle));
				else
					isnull = true;
				break;
			case CBOP_PRIOR:
				value = FRAME_PRIORS(node, parent)[prior];
				isnull = FRAME_PRIOR_NULLS(node, parent)[prior];
				prior++;
				break;
			case CBOP_ROOT:
				if (output)
				{
					value = node->root_values[root];
					isnull = node->root_nulls[root];
				}
				else
					isnull = true;
				root++;
				break;
			case CBOP_PATH:
				if (output)
				{
					/* The buffer starts with room for the length word. */
					StringInfo	buf = &node->paths[path];

					SET_VARSIZE(buf->data, buf->len);
					value = PointerGetDatum(buf->data);
				}
				else
					isnull = true;
				path++;
				break;
		}

		slot->tts_values[col] = value;
		slot->tts_isnull[col] = isnull;
		col++;
	}

	MemoryContextSwitchTo(oldcontext);
	ExecStoreVirtualTuple(slot);
	node->ps.ps_ExprContext->ecxt_innertuple = slot;
}

/*
 * Descend to a row.  With rowno = -1, set up the frame above the roots.
 */
static void
push_frame(ConnectByState *node, int64 rowno)
{
	ExprContext *econtext = node->ps.ps_ExprContext;
	ConnectByFrame *frame;
	Datum	   *priors;
	bool	   *prior_nulls;
	MemoryContext oldcontext;
	int			i;

	Assert((rowno < 0) == (node->depth < 0));

	/* Make room */
	if (node->depth + 1 >= node->max_depth)
	{
		int64		max_depth = Max(node->max_depth * 2, 16);

		oldcontext = MemoryContextSwitchTo(node->walk_cxt);
		if (node->frames == NULL)
		{
			node->frames = palloc_array(ConnectByFrame, max_depth);
			node->prior_values = palloc_array(Datum, max_depth * node->num_priors + 1);
			node->prior_nulls = palloc_array(bool, max_depth * node->num_priors + 1);
			node->path_lens = palloc_array(int, max_depth * node->num_paths + 1);
		}
		else
		{
			node->frames = repalloc_huge(node->frames,
										 max_depth * sizeof(ConnectByFrame));
			node->prior_values = repalloc_huge(node->prior_values,
											   (max_depth * node->num_priors + 1) * sizeof(Datum));
			node->prior_nulls = repalloc_huge(node->prior_nulls,
											  (max_depth * node->num_priors + 1) * sizeof(bool));
			node->path_lens = repalloc_huge(node->path_lens,
											(max_depth * node->num_paths + 1) * sizeof(int));
		}
		MemoryContextSwitchTo(oldcontext);
		node->max_depth = max_depth;
	}

	frame = &node->frames[node->depth + 1];
	memset(frame, 0, sizeof(ConnectByFrame));
	frame->row = rowno;
	frame->pending = -1;
	frame->loop_next = -1;
	priors = FRAME_PRIORS(node, node->depth + 1);
	prior_nulls = FRAME_PRIOR_NULLS(node, node->depth + 1);

	if (rowno < 0)
	{
		/* The roots have no parent */
		for (i = 0; i < node->num_priors; i++)
		{
			priors[i] = (Datum) 0;
			prior_nulls[i] = true;
		}
		for (i = 0; i < node->num_paths; i++)
			FRAME_PATH_LENS(node, node->depth + 1)[i] = VARHDRSZ;
		node->depth++;
		start_search(node, frame);
		if (node->num_sort_keys > 0)
			gather_children(node);
		return;
	}

	ResetExprContext(econtext);
	fetch_row(node, rowno);
	set_pseudo_columns(node, node->depth, false);

	/* Keep what the descendants need to know about this row */
	for (i = 0; i < node->num_priors; i++)
	{
		Datum		value;

		value = ExecEvalExprSwitchContext(node->prior_exprs[i], econtext,
										  &prior_nulls[i]);
		if (!prior_nulls[i] && !node->priors[i].typbyval)
		{
			oldcontext = MemoryContextSwitchTo(node->walk_cxt);
			value = datumCopy(value, false, node->priors[i].typlen);
			MemoryContextSwitchTo(oldcontext);
		}
		priors[i] = value;
	}

	if (node->depth == 0 && node->num_roots > 0)
	{
		MemoryContextReset(node->root_cxt);
		for (i = 0; i < node->num_roots; i++)
		{
			Datum		value;

			value = ExecEvalExprSwitchContext(node->root_exprs[i], econtext,
											  &node->root_nulls[i]);
			if (!node->root_nulls[i])
			{
				oldcontext = MemoryContextSwitchTo(node->root_cxt);
				value = datumCopy(value, node->root_byval[i],
								  node->root_typlen[i]);
				MemoryContextSwitchTo(oldcontext);
			}
			node->root_values[i] = value;
		}
	}

	if (node->num_paths > 0)
		append_paths(node);

	node->depth++;
	node->num_returned++;

	if (node->num_loop_priors > 0)
	{
		int64	   *bucket;

		if (node->depth >= node->num_loop_buckets)
			enlarge_loop_table(node);
		oldcontext = MemoryContextSwitchTo(econtext->ecxt_per_tuple_memory);
		frame->loop_hash = hash_priors(node, priors, prior_nulls);
		MemoryContextSwitchTo(oldcontext);
		bucket = &node->loop_buckets[frame->loop_hash &
									 (node->num_loop_buckets - 1)];
		frame->loop_next = *bucket;
		*bucket = node->depth;
	}

	start_search(node, frame);
	if (node->num_sort_keys > 0 || node->need_cycle)
		gather_children(node);
	else if (node->need_leaf)
		frame->pending = search_child(node);
}

/*
 * Go back to the parent of the current row.
 */
static void
pop_frame(ConnectByState *node)
{
	ConnectByFrame *frame = &node->frames[node->depth];

	if (frame->children)
		pfree(frame->children);

	if (node->depth > 0)
	{
		Datum	   *priors = FRAME_PRIORS(node, node->depth);
		bool	   *nulls = FRAME_PRIOR_NULLS(node, node->depth);

		/* We are the innermost frame, so we are first in the bucket. */
		if (node->num_loop_priors > 0)
		{
			int64	   *bucket = &node->loop_buckets[frame->loop_hash &
													 (node->num_loop_buckets - 1)];

			Assert(*bucket == node->depth);
			*bucket = frame->loop_next;
		}

		for (int i = 0; i < node->num_priors; i++)
		{
			if (!nulls[i] && !node->priors[i].typbyval)
				pfree(DatumGetPointer(priors[i]));
		}
	}
	node->depth--;
}

/*
 * Prepare to look for the children of the current row.
 */
static void
start_search(ConnectByState *node, ConnectByFrame *frame)
{
	if (node->depth == 0 || node->probe_keys == NIL)
	{
		frame->candidate = node->num_rows > 0 ? 0 : -1;
		return;
	}

	ResetExprContext(node->ps.ps_ExprContext);
	set_pseudo_columns(node, node->depth, false);
	if (compute_hash(node, node->probe_keys, node->probe_funcs,
					 &frame->probe_hash))
		frame->candidate = node->row_buckets[frame->probe_hash & node->row_mask];
	else
		frame->candidate = -1;
}

/*
 * Get the next child of the current row, or -1 if there are no more.
 */
static int64
next_child(ConnectByState *node)
{
	ConnectByFrame *frame = &node->frames[node->depth];

	if (frame->pending >= 0)
	{
		int64		result = frame->pending;

		frame->pending = -1;
		return result;
	}
	if (frame->gathered)
	{
		if (frame->child_pos < frame->nchildren)
			return frame->children[frame->child_pos++];
		return -1;
	}
	return search_child(node);
}

/*
 * Search for the next child of the current row.
 *
 * On success, the child is still set up as the current row of our expressions.
 */
static int64
search_child(ConnectByState *node)
{
	ConnectByFrame *frame = &node->frames[node->depth];
	bool		roots = node->depth == 0;
	ExprState  *qual = roots ? node->start_with : node->condition;

	while (frame->candidate >= 0)
	{
		int64		rowno = frame->candidate;
		ConnectByRow *row = &node->rows[rowno];

		CHECK_FOR_INTERRUPTS();

		if (roots || node->probe_keys == NIL)
			frame->candidate = rowno + 1 < node->num_rows ? rowno + 1 : -1;
		else
		{
			frame->candidate = row->next;
			if (row->hash != frame->probe_hash)
				continue;
		}

		ResetExprContext(node->ps.ps_ExprContext);
		fetch_row(node, rowno);
		set_pseudo_columns(node, node->depth, false);
		if (!ExecQual(qual, node->ps.ps_ExprContext))
			continue;

		if (!roots && node->num_loop_priors > 0 && is_loop(node))
		{
			if (!node->nocycle)
				ereport(ERROR,
						(ora_errcode(1436),
						 errmsg("ORA-01436: CONNECT BY loop in user data"),
						 errhint("Use CONNECT BY NOCYCLE to return the rows without the loops.")));
			frame->is_cycle = true;
			continue;
		}
		return rowno;
	}
	return -1;
}

/*
 * Determine all children of the current row, and sort them if needed.
 */
static void
gather_children(ConnectByState *node)
{
	ConnectByFrame *frame = &node->frames[node->depth];
	ExprContext *econtext = node->ps.ps_ExprContext;
	int			nkeys = node->num_sort_keys;
	ConnectBySibling *siblings = NULL;
	int64		max_children = 0;
	int64		rowno;
	MemoryContext oldcontext;

	while ((rowno = search_child(node)) >= 0)
	{
		if (frame->nchildren >= max_children)
		{
			if (frame->children == NULL)
			{
				max_children = 8;
				frame->children = MemoryContextAlloc(node->walk_cxt,
													 max_children * sizeof(int64));
				if (nkeys > 0)
					siblings = MemoryContextAlloc(node->sort_cxt,
												  max_children * sizeof(ConnectBySibling));
			}
			else
			{
				max_children *= 2;
				frame->children = repalloc_huge(frame->children,
												max_children * sizeof(int64));
				if (nkeys > 0)
					siblings = repalloc_huge(siblings,
											 max_children * sizeof(ConnectBySibling));
			}
		}

		if (nkeys > 0)
		{
			ConnectBySibling *sibling = &siblings[frame->nchildren];

			sibling->row = rowno;
			sibling->values = MemoryContextAlloc(node->sort_cxt,
												 nkeys * (sizeof(Datum) + sizeof(bool)));
			sibling->nulls = (bool *) (sibling->values + nkeys);
			for (int i = 0; i < nkeys; i++)
			{
				Datum		value;

				value = ExecEvalExprSwitchContext(node->sort_exprs[i], econtext,
												  &sibling->nulls[i]);
				if (!sibling->nulls[i])
				{
					oldcontext = MemoryContextSwitchTo(node->sort_cxt);
					value = datumCopy(value, node->sort_byval[i],
									  node->sort_typlen[i]);
					MemoryContextSwitchTo(oldcontext);
				}
				sibling->values[i] = value;
			}
		}
		else
			frame->children[frame->nchildren] = rowno;
		frame->nchildren++;
	}
	frame->gathered = true;

	if (nkeys > 0 && frame->nchildren > 0)
	{
		/* comparison functions may leak memory, too */
		oldcontext = MemoryContextSwitchTo(node->sort_cxt);
		qsort_interruptible(siblings, frame->nchildren, sizeof(ConnectBySibling),
							compare_siblings, node);
		MemoryContextSwitchTo(oldcontext);
		for (int64 i = 0; i < frame->nchildren; i++)
			frame->children[i] = siblings[i].row;
		MemoryContextReset(node->sort_cxt);
	}
}

static int
compare_siblings(const void *a, const void *b, void *arg)
{
	const ConnectBySibling *sa = a;
	const ConnectBySibling *sb = b;
	ConnectByState *node = arg;

	for (int i = 0; i < node->num_sort_keys; i++)
	{
		int			cmp = ApplySortComparator(sa->values[i], sa->nulls[i],
											  sb->values[i], sb->nulls[i],
											  &node->sort_keys[i]);

		if (cmp != 0)
			return cmp;
	}

	/* Keep the order of the input */
	return (sa->row > sb->row) - (sa->row < sb->row);
}

/*
 * Would the row that is currently set up for our expressions close a loop as a
 * child of the current row?
 */
static bool
is_loop(ConnectByState *node)
{
	ExprContext *econtext = node->ps.ps_ExprContext;
	MemoryContext oldcontext;
	Datum	   *values;
	bool	   *nulls;
	uint32		hash;
	bool		result = false;

	oldcontext = MemoryContextSwitchTo(econtext->ecxt_per_tuple_memory);
	values = palloc_array(Datum, node->num_loop_priors);
	nulls = palloc_array(bool, node->num_loop_priors);
	for (int i = 0; i < node->num_loop_priors; i++)
		values[i] = ExecEvalExpr(node->prior_exprs[i], econtext, &nulls[i]);
	hash = hash_priors(node, values, nulls);

	for (int64 depth = node->loop_buckets[hash & (node->num_loop_buckets - 1)];
		 depth > 0 && !result;
		 depth = node->frames[depth].loop_next)
	{
		Datum	   *frame_values = FRAME_PRIORS(node, depth);
		bool	   *frame_nulls = FRAME_PRIOR_NULLS(node, depth);

		CHECK_FOR_INTERRUPTS();

		if (node->frames[depth].loop_hash != hash)
			continue;

		result = true;
		for (int i = 0; i < node->num_loop_priors && result; i++)
		{
			ConnectByPrior *prior = &node->priors[i];

			if (nulls[i] || frame_nulls[i])
				result = nulls[i] && frame_nulls[i];
			else if (prior->eq_func)
				result = DatumGetBool(FunctionCall2Coll(prior->eq_func,
														prior->collation,
														values[i],
														frame_values[i]));
			else
				result = datum_image_eq(values[i], frame_values[i],
										prior->typbyval, prior->typlen);
		}
	}

	MemoryContextSwitchTo(oldcontext);
	return result;
}

/*
 * Compute the hash value of the PRIOR expressions that define a loop.
 */
static uint32
hash_priors(ConnectByState *node, Datum *values, bool *nulls)
{
	uint32		hash = 0;

	for (int i = 0; i < node->num_loop_priors; i++)
	{
		ConnectByPrior *prior = &node->priors[i];
		uint32		value_hash = 0;

		if (nulls[i])
			 /* leave it at zero */ ;
		else if (prior->eq_func)
			value_hash = DatumGetUInt32(FunctionCall1Coll(prior->hash_func,
														  prior->collation,
														  values[i]));
		else
			value_hash = datum_image_hash(values[i], prior->typbyval,
										  prior->typlen);
		hash = hash_combine(hash, value_hash);
	}
	return murmurhash32(hash);
}

/*
 * Make the hash table of the frames larger.  The current frame is not in the
 * table yet.
 */
static void
enlarge_loop_table(ConnectByState *node)
{
	int64		nbuckets = Max(node->num_loop_buckets * 2, 256);

	if (node->loop_buckets)
		pfree(node->loop_buckets);
	node->loop_buckets = MemoryContextAllocHuge(node->walk_cxt,
												nbuckets * sizeof(int64));
	node->num_loop_buckets = nbuckets;
	for (int64 i = 0; i < nbuckets; i++)
		node->loop_buckets[i] = -1;

	/* Outermost first, as they were entered originally */
	for (int64 depth = 1; depth < node->depth; depth++)
	{
		ConnectByFrame *frame = &node->frames[depth];
		int64	   *bucket = &node->loop_buckets[frame->loop_hash & (nbuckets - 1)];

		frame->loop_next = *bucket;
		*bucket = depth;
	}
}

/*
 * Extend the paths of SYS_CONNECT_BY_PATH by the row that is currently set up
 * for our expressions, a child of the current row.
 *
 * There is only one buffer for each path: a sibling's part is overwritten.
 */
static void
append_paths(ConnectByState *node)
{
	int		   *parent_lens = FRAME_PATH_LENS(node, node->depth);
	int		   *lens = FRAME_PATH_LENS(node, node->depth + 1);

	for (int i = 0; i < node->num_paths; i++)
	{
		StringInfo	buf = &node->paths[i];
		const char *separator = node->path_separators[i];
		Datum		value;
		bool		isnull;

		buf->len = parent_lens[i];
		buf->data[buf->len] = '\0';
		appendStringInfoString(buf, separator);

		value = ExecEvalExprSwitchContext(node->path_exprs[i],
										  node->ps.ps_ExprContext, &isnull);
		if (!isnull)
		{
			char	   *str = TextDatumGetCString(value);

			/* Oracle insists that the path can be taken apart again. */
			if (strstr(str, separator) != NULL)
				ereport(ERROR,
						(ora_errcode(30004),
						 errmsg("ORA-30004: when using SYS_CONNECT_BY_PATH function, cannot have separator as part of column value"),
						 errdetail("The value is \"%s\" and the separator is \"%s\".",
								   str, separator)));
			appendStringInfoString(buf, str);
			pfree(str);
		}
		lens[i] = buf->len;
	}
}

/*
 * Prepare to start from the first root again.
 */
static void
reset_walk(ConnectByState *node)
{
	ExecClearTuple(node->row_slot);
	ExecClearTuple(node->pseudo_slot);
	MemoryContextReset(node->walk_cxt);
	MemoryContextReset(node->root_cxt);
	MemoryContextReset(node->sort_cxt);

	node->frames = NULL;
	node->prior_values = NULL;
	node->prior_nulls = NULL;
	node->path_lens = NULL;
	node->loop_buckets = NULL;
	node->num_loop_buckets = 0;
	node->max_depth = 0;
	node->depth = -1;
	node->num_returned = 0;
	node->finished = false;
}

/*
 * Forget the rows of the subplan.
 */
static void
discard_rows(ConnectByState *node)
{
	if (node->row_file)
		BufFileClose(node->row_file);
	node->row_file = NULL;
	MemoryContextReset(node->row_cxt);
	node->rows = NULL;
	node->row_buckets = NULL;
	node->num_rows = 0;
	node->max_rows = 0;
	node->row_mem = 0;
	node->rows_loaded = false;
}

/* ----------------------------------------------------------------
 *		ExecInitConnectBy
 * ----------------------------------------------------------------
 */
ConnectByState *
ExecInitConnectBy(ConnectBy *node, EState *estate, int eflags)
{
	ConnectByState *state;
	TupleDesc	outerDesc;
	int			i;

	/* check for unsupported flags */
	Assert(!(eflags & (EXEC_FLAG_BACKWARD | EXEC_FLAG_MARK)));

	/*
	 * create state structure
	 */
	state = makeNode(ConnectByState);
	state->ps.plan = (Plan *) node;
	state->ps.state = estate;
	state->ps.ExecProcNode = ExecConnectBy;

	ExecAssignExprContext(estate, &state->ps);

	/*
	 * initialize child nodes
	 *
	 * We keep the rows, so the child need not be able to rescan cheaply.
	 */
	outerPlanState(state) = ExecInitNode(outerPlan(node), estate,
										 eflags & ~EXEC_FLAG_REWIND);
	outerDesc = ExecGetResultType(outerPlanState(state));

	/*
	 * Our expressions don't see the child's slot but our copy of the row.
	 */
	state->ps.outerops = &TTSOpsMinimalTuple;
	state->ps.outeropsfixed = true;
	state->ps.outeropsset = true;
	state->row_slot = ExecInitExtraTupleSlot(estate, outerDesc,
											 &TTSOpsMinimalTuple);
	state->pseudo_slot = ExecInitExtraTupleSlot(estate,
												ExecTypeFromTL(node->pseudoTlist),
												&TTSOpsVirtual);

	ExecInitResultTupleSlotTL(&state->ps, &TTSOpsVirtual);
	ExecAssignProjectionInfo(&state->ps, NULL);

	/*
	 * initialize child expressions
	 */
	state->start_with = ExecInitQual(node->startWith, (PlanState *) state);
	state->condition = ExecInitQual(node->condition, (PlanState *) state);
	state->nocycle = node->nocycle;

	/* hash table for finding children */
	state->build_keys = ExecInitExprList(node->buildKeys, (PlanState *) state);
	state->probe_keys = ExecInitExprList(node->probeKeys, (PlanState *) state);
	state->build_funcs = palloc_array(FmgrInfo, list_length(node->buildKeys));
	state->probe_funcs = palloc_array(FmgrInfo, list_length(node->buildKeys));
	state->hash_collations = palloc_array(Oid, list_length(node->buildKeys));
	for (i = 0; i < list_length(node->buildKeys); i++)
	{
		fmgr_info(list_nth_oid(node->buildHashFuncs, i), &state->build_funcs[i]);
		fmgr_info(list_nth_oid(node->probeHashFuncs, i), &state->probe_funcs[i]);
		state->hash_collations[i] = list_nth_oid(node->hashCollations, i);
	}

	/* PRIOR */
	state->num_priors = list_length(node->priorExprs);
	state->num_loop_priors = node->numLoopPriors;
	state->prior_exprs = palloc_array(ExprState *, state->num_priors);
	state->priors = palloc_array(ConnectByPrior, state->num_priors);
	i = 0;
	foreach_ptr(Expr, expr, node->priorExprs)
	{
		ConnectByPrior *prior = &state->priors[i];
		TypeCacheEntry *typentry;

		state->prior_exprs[i] = ExecInitExpr(expr, (PlanState *) state);
		typentry = lookup_type_cache(exprType((Node *) expr),
									 TYPECACHE_EQ_OPR_FINFO |
									 TYPECACHE_HASH_PROC_FINFO);
		prior->typlen = typentry->typlen;
		prior->typbyval = typentry->typbyval;
		prior->collation = exprCollation((Node *) expr);
		if (OidIsValid(typentry->eq_opr_finfo.fn_oid) &&
			OidIsValid(typentry->hash_proc_finfo.fn_oid) &&
			(OidIsValid(prior->collation) || !OidIsValid(typentry->typcollation)))
		{
			prior->eq_func = &typentry->eq_opr_finfo;
			prior->hash_func = &typentry->hash_proc_finfo;
		}
		else
		{
			/* We are only interested in getting back to the same row anyway. */
			prior->eq_func = NULL;
			prior->hash_func = NULL;
		}
		i++;
	}

	/* CONNECT_BY_ROOT */
	state->num_roots = list_length(node->rootExprs);
	state->root_exprs = palloc_array(ExprState *, state->num_roots);
	state->root_values = palloc_array(Datum, state->num_roots);
	state->root_nulls = palloc_array(bool, state->num_roots);
	state->root_typlen = palloc_array(int16, state->num_roots);
	state->root_byval = palloc_array(bool, state->num_roots);
	i = 0;
	foreach_ptr(Expr, expr, node->rootExprs)
	{
		state->root_exprs[i] = ExecInitExpr(expr, (PlanState *) state);
		get_typlenbyval(exprType((Node *) expr),
						&state->root_typlen[i], &state->root_byval[i]);
		i++;
	}

	/* SYS_CONNECT_BY_PATH */
	state->num_paths = list_length(node->pathExprs);
	state->path_exprs = palloc_array(ExprState *, state->num_paths);
	state->path_separators = palloc_array(char *, state->num_paths);
	state->paths = palloc_array(StringInfoData, state->num_paths);
	for (i = 0; i < state->num_paths; i++)
	{
		state->path_exprs[i] = ExecInitExpr(list_nth(node->pathExprs, i),
											(PlanState *) state);
		state->path_separators[i] =
			TextDatumGetCString(list_nth_node(Const, node->pathSeparators, i)->constvalue);
		initStringInfo(&state->paths[i]);
	}

	/* ORDER SIBLINGS BY */
	state->num_sort_keys = node->numSiblingCols;
	state->sort_exprs = palloc_array(ExprState *, state->num_sort_keys);
	state->sort_keys = palloc0_array(SortSupportData, state->num_sort_keys);
	state->sort_typlen = palloc_array(int16, state->num_sort_keys);
	state->sort_byval = palloc_array(bool, state->num_sort_keys);
	i = 0;
	foreach_ptr(Expr, expr, node->siblingExprs)
	{
		SortSupport ssup = &state->sort_keys[i];

		state->sort_exprs[i] = ExecInitExpr(expr, (PlanState *) state);
		get_typlenbyval(exprType((Node *) expr),
						&state->sort_typlen[i], &state->sort_byval[i]);
		ssup->ssup_cxt = CurrentMemoryContext;
		ssup->ssup_collation = node->siblingCollations[i];
		ssup->ssup_nulls_first = node->siblingNullsFirst[i];
		ssup->ssup_attno = i + 1;
		PrepareSortSupportFromOrderingOp(node->siblingOperators[i], ssup);
		i++;
	}

	/* These need to look at the children before a row is returned. */
	foreach_node(TargetEntry, tle, node->pseudoTlist)
	{
		ConnectByOp op = castNode(ConnectByExpr, tle->expr)->op;

		if (op == CBOP_ISLEAF)
			state->need_leaf = true;
		else if (op == CBOP_ISCYCLE)
			state->need_cycle = true;
	}

	state->row_cxt = AllocSetContextCreate(CurrentMemoryContext,
										   "ConnectBy rows",
										   ALLOCSET_DEFAULT_SIZES);
	state->walk_cxt = AllocSetContextCreate(CurrentMemoryContext,
											"ConnectBy walk",
											ALLOCSET_DEFAULT_SIZES);
	state->root_cxt = AllocSetContextCreate(CurrentMemoryContext,
											"ConnectBy root",
											ALLOCSET_SMALL_SIZES);
	state->sort_cxt = AllocSetContextCreate(CurrentMemoryContext,
											"ConnectBy siblings",
											ALLOCSET_DEFAULT_SIZES);
	state->max_row_mem = get_hash_memory_limit();
	discard_rows(state);
	reset_walk(state);

	return state;
}

/* ----------------------------------------------------------------
 *		ExecEndConnectBy
 * ----------------------------------------------------------------
 */
void
ExecEndConnectBy(ConnectByState *node)
{
	ExecClearTuple(node->row_slot);
	discard_rows(node);
	MemoryContextDelete(node->row_cxt);
	MemoryContextDelete(node->walk_cxt);
	MemoryContextDelete(node->root_cxt);
	MemoryContextDelete(node->sort_cxt);

	ExecEndNode(outerPlanState(node));
}

/* ----------------------------------------------------------------
 *		ExecReScanConnectBy
 * ----------------------------------------------------------------
 */
void
ExecReScanConnectBy(ConnectByState *node)
{
	PlanState  *outerPlan = outerPlanState(node);

	ExecClearTuple(node->ps.ps_ResultTupleSlot);
	reset_walk(node);

	/*
	 * The rows, and the hash table built of them, are still valid unless the
	 * subplan depends on a parameter that has changed.
	 */
	if (outerPlan->chgParam != NULL)
	{
		/* the subplan will be rescanned by the first ExecProcNode */
		discard_rows(node);
	}
	else if (!node->rows_loaded)
	{
		discard_rows(node);
		ExecReScan(outerPlan);
	}
}
