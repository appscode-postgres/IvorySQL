/*-------------------------------------------------------------------------
 *
 * oraWindowAgg.c
 *	  Aggregates over a whole window partition
 *
 * In Oracle mode, aggregates with DISTINCT, ORDER BY or KEEP and ordered-set
 * aggregates can be used as window functions, if the window has nothing but
 * PARTITION BY.  The result is then the same for all rows of a partition, and
 * the same as that of the aggregate for a group with these rows.  So we let an
 * Agg node calculate it, and there is nothing to keep in step with nodeAgg.c.
 * The input of the Agg node is a little scan node, which reads the partition
 * from the tuplestore of the WindowAgg node.
 *
 * Portions Copyright (c) 1996-2026, PostgreSQL Global Development Group
 *
 * IDENTIFICATION
 *	  src/backend/executor/oraWindowAgg.c
 *
 *-------------------------------------------------------------------------
 */
#include "postgres.h"

#include "access/htup_details.h"
#include "catalog/pg_aggregate.h"
#include "executor/executor.h"
#include "executor/oraWindowAgg.h"
#include "nodes/extensible.h"
#include "nodes/makefuncs.h"
#include "nodes/nodeFuncs.h"
#include "parser/parse_agg.h"
#include "utils/builtins.h"
#include "utils/datum.h"
#include "utils/lsyscache.h"
#include "utils/syscache.h"

struct OraWindowAggState
{
	PlanState  *aggstate;		/* the Agg node */
	struct PartitionScanState *scan;	/* its input */
	bool		started;		/* has the Agg node been used? */
	bool		valid;			/* do we have a result for the partition? */
	Datum		value;
	bool		isnull;
	int16		typlen;
	bool		typbyval;
};

typedef struct PartitionScanState
{
	CustomScanState css;
	Tuplestorestate *store;
	int			readptr;
} PartitionScanState;

static Node *partition_scan_create(CustomScan *cscan);
static void partition_scan_begin(CustomScanState *node, EState *estate,
								 int eflags);
static TupleTableSlot *partition_scan_exec(CustomScanState *node);
static void partition_scan_end(CustomScanState *node);
static void partition_scan_rescan(CustomScanState *node);

static const CustomScanMethods partition_scan_methods = {
	.CustomName = "Window Partition",
	.CreateCustomScanState = partition_scan_create
};

static const CustomExecMethods partition_exec_methods = {
	.CustomName = "Window Partition",
	.BeginCustomScan = partition_scan_begin,
	.ExecCustomScan = partition_scan_exec,
	.EndCustomScan = partition_scan_end,
	.ReScanCustomScan = partition_scan_rescan
};

static Node *
partition_scan_create(CustomScan *cscan)
{
	PartitionScanState *state = palloc0_object(PartitionScanState);

	NodeSetTag(state, T_CustomScanState);
	state->css.methods = &partition_exec_methods;
	state->css.slotOps = &TTSOpsMinimalTuple;
	return (Node *) state;
}

static void
partition_scan_begin(CustomScanState *node, EState *estate, int eflags)
{
}

static TupleTableSlot *
partition_scan_exec(CustomScanState *node)
{
	PartitionScanState *state = (PartitionScanState *) node;
	TupleTableSlot *slot = node->ss.ss_ScanTupleSlot;

	tuplestore_select_read_pointer(state->store, state->readptr);
	if (!tuplestore_gettupleslot(state->store, true, false, slot))
		return ExecClearTuple(slot);
	return slot;
}

static void
partition_scan_end(CustomScanState *node)
{
}

static void
partition_scan_rescan(CustomScanState *node)
{
	/* The caller has already let it read the next partition. */
}

/*
 * The aggregate that a WindowFunc stands for
 */
static Aggref *
make_partition_aggref(WindowFunc *wfunc)
{
	Aggref	   *aggref = makeNode(Aggref);
	Oid			argtypes[FUNC_MAX_ARGS];
	HeapTuple	tuple;
	Form_pg_aggregate aggform;
	int			nargs;
	int			argno = 0;

	aggref->aggfnoid = wfunc->winfnoid;
	aggref->aggtype = wfunc->wintype;
	aggref->aggcollid = wfunc->wincollid;
	aggref->inputcollid = wfunc->inputcollid;
	aggref->aggorder = wfunc->winorder;
	aggref->aggdistinct = wfunc->windistinct;
	aggref->aggfilter = wfunc->aggfilter;
	aggref->aggstar = wfunc->winstar;
	aggref->aggkind = wfunc->winaggkind;
	aggref->aggkeep = wfunc->winkeep;
	aggref->aggsplit = AGGSPLIT_SIMPLE;
	aggref->location = wfunc->location;

	foreach_ptr(Expr, arg, wfunc->args)
	{
		if (argno < wfunc->winnargs)
			aggref->aggargtypes = lappend_oid(aggref->aggargtypes,
											  exprType((Node *) arg));
		argno++;
		if (argno <= wfunc->winndirectargs)
			aggref->aggdirectargs = lappend(aggref->aggdirectargs, arg);
		else
		{
			TargetEntry *tle;

			tle = makeTargetEntry(arg, argno - wfunc->winndirectargs, NULL,
								  argno > wfunc->winnargs);
			tle->ressortgroupref = argno;
			aggref->args = lappend(aggref->args, tle);
		}
	}

	/* The planner does this for other aggregates, see preprocess_aggref(). */
	tuple = SearchSysCache1(AGGFNOID, ObjectIdGetDatum(aggref->aggfnoid));
	if (!HeapTupleIsValid(tuple))
		elog(ERROR, "cache lookup failed for aggregate %u", aggref->aggfnoid);
	aggform = (Form_pg_aggregate) GETSTRUCT(tuple);
	nargs = get_aggregate_argtypes(aggref, argtypes);
	aggref->aggtranstype = resolve_aggregate_transtype(aggref->aggfnoid,
													   aggform->aggtranstype,
													   argtypes, nargs);
	ReleaseSysCache(tuple);
	aggref->aggno = 0;
	aggref->aggtransno = 0;

	return aggref;
}

/*
 * OraInitWindowAgg
 *		Prepare to calculate an aggregate for each partition of a WindowAgg
 *
 * input is the targetlist of the plan below the WindowAgg node.  The arguments
 * of the function refer to its columns as OUTER_VAR, as do those of an
 * aggregate in an Agg node, so they can be used as they are.
 */
OraWindowAggState *
OraInitWindowAgg(WindowFunc *wfunc, List *input, EState *estate, int eflags)
{
	OraWindowAggState *state = palloc0_object(OraWindowAggState);
	CustomScan *scan = makeNode(CustomScan);
	Agg		   *agg = makeNode(Agg);
	AttrNumber	attno = 0;

	foreach_node(TargetEntry, tle, input)
	{
		Node	   *expr = (Node *) tle->expr;
		Var		   *var;

		attno++;
		var = makeVar(INDEX_VAR, attno, exprType(expr), exprTypmod(expr),
					  exprCollation(expr), 0);
		scan->scan.plan.targetlist = lappend(scan->scan.plan.targetlist,
											 makeTargetEntry((Expr *) var, attno,
															 tle->resname, false));
	}
	scan->custom_scan_tlist = input;
	scan->methods = &partition_scan_methods;

	agg->plan.targetlist =
		list_make1(makeTargetEntry((Expr *) make_partition_aggref(wfunc), 1,
								   NULL, false));
	agg->plan.lefttree = &scan->scan.plan;
	agg->aggstrategy = AGG_PLAIN;
	agg->aggsplit = AGGSPLIT_SIMPLE;
	agg->numGroups = 1;

	/* The input can be read only once, and only forward. */
	eflags &= ~(EXEC_FLAG_REWIND | EXEC_FLAG_BACKWARD | EXEC_FLAG_MARK);
	state->aggstate = ExecInitNode(&agg->plan, estate, eflags);
	state->scan = (PartitionScanState *) outerPlanState(state->aggstate);
	get_typlenbyval(wfunc->wintype, &state->typlen, &state->typbyval);

	return state;
}

/*
 * OraEvalWindowAgg
 *		Return the result for the current partition
 *
 * When this is called for the first row of a partition, the tuplestore has all
 * rows of it, and the read pointer is at the first one.
 */
Datum
OraEvalWindowAgg(OraWindowAggState *state, Tuplestorestate *store, int readptr,
				 MemoryContext partcontext, bool *isnull)
{
	if (!state->valid)
	{
		TupleTableSlot *slot;
		MemoryContext oldcontext;

		state->scan->store = store;
		state->scan->readptr = readptr;
		if (state->started)
			ExecReScan(state->aggstate);
		state->started = true;

		slot = ExecProcNode(state->aggstate);
		if (TupIsNull(slot))
			elog(ERROR, "aggregate for a window partition returned no row");

		oldcontext = MemoryContextSwitchTo(partcontext);
		state->value = slot_getattr(slot, 1, &state->isnull);
		if (!state->isnull)
			state->value = datumCopy(state->value, state->typbyval,
									 state->typlen);
		MemoryContextSwitchTo(oldcontext);
		state->valid = true;
	}

	*isnull = state->isnull;
	return state->value;
}

/* Is the result for the current partition still to be calculated? */
bool
OraWindowAggNeedsInput(OraWindowAggState *state)
{
	return !state->valid;
}

/* Forget the result, whose memory is that of the partition. */
void
OraResetWindowAgg(OraWindowAggState *state)
{
	state->valid = false;
	state->value = (Datum) 0;
	state->isnull = true;
}

/* Let expressions in the arguments know about changed parameters. */
void
OraReScanWindowAgg(OraWindowAggState *state, Bitmapset *chgParam)
{
	/* Not UpdateChangedParamSet(), as our plan has no list of parameters. */
	state->aggstate->chgParam = bms_add_members(state->aggstate->chgParam,
												chgParam);
}

void
OraEndWindowAgg(OraWindowAggState *state)
{
	ExecEndNode(state->aggstate);
}
