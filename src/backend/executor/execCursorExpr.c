/*-------------------------------------------------------------------------
 *
 * execCursorExpr.c
 *	  Evaluate Oracle's CURSOR(SELECT ...)
 *
 * Portions Copyright (c) 2026, IvorySQL Global Development Team
 *
 * IDENTIFICATION
 *	  src/backend/executor/execCursorExpr.c
 *
 *-------------------------------------------------------------------------
 */

#include "postgres.h"

#include "executor/execExpr.h"
#include "executor/executor.h"
#include "nodes/nodeFuncs.h"
#include "nodes/params.h"
#include "rewrite/rewriteHandler.h"
#include "tcop/pquery.h"
#include "tcop/tcopprot.h"
#include "utils/builtins.h"
#include "utils/datum.h"
#include "utils/lsyscache.h"
#include "utils/memutils.h"
#include "utils/plancache.h"
#include "utils/portal.h"
#include "utils/snapmgr.h"

static bool open_cursor_tables_walker(Node *node, EState *estate);
static CachedPlanSource *make_cursor_plansource(CursorExpr *cexpr,
												const char *source,
												MemoryContext mcxt);
static void drop_cursor_plansource(void *arg);

/*
 * Open the tables in the query of a CursorExpr when the execution starts.
 *
 * The query has been analyzed long before the cursor is opened, and it would be
 * wrong if somebody changed the tables in between.  Other sessions can't,
 * because the range table of the plan has these tables, too, so that they are
 * locked.  This session gets an error from ALTER TABLE if the table is open, as
 * it does for the other tables of a running query.
 */
void
ExecInitCursorExpr(CursorExpr *cexpr, EState *estate)
{
	(void) open_cursor_tables_walker(cexpr->query, estate);
}

static bool
open_cursor_tables_walker(Node *node, EState *estate)
{
	if (node == NULL)
		return false;
	if (IsA(node, RangeTblEntry))
	{
		RangeTblEntry *rte = (RangeTblEntry *) node;
		int			rti = 0;

		if (rte->rtekind != RTE_RELATION)
			return false;
		while ((rti = bms_next_member(estate->es_unpruned_relids, rti)) > 0)
		{
			RangeTblEntry *planned = exec_rt_fetch(rti, estate);

			if (planned->rtekind == RTE_RELATION &&
				planned->relid == rte->relid &&
				planned->rellockmode == rte->rellockmode)
			{
				(void) ExecGetRangeTableRelation(estate, rti, false);
				return false;
			}
		}
		elog(ERROR, "table %u of a CURSOR expression is missing in the plan",
			 rte->relid);
	}
	if (IsA(node, Query))
		return query_tree_walker((Query *) node, open_cursor_tables_walker,
								 estate, QTW_EXAMINE_RTES_BEFORE);
	if (IsA(node, CursorExpr) &&
		open_cursor_tables_walker(((CursorExpr *) node)->query, estate))
		return true;
	return expression_tree_walker(node, open_cursor_tables_walker, estate);
}

/*
 * Make an entry of the plan cache for the query of a CursorExpr.  It is dropped
 * together with the memory context mcxt, also after an error.
 */
static CachedPlanSource *
make_cursor_plansource(CursorExpr *cexpr, const char *source, MemoryContext mcxt)
{
	Query	   *query = castNode(Query, copyObject(cexpr->query));
	CachedPlanSource *plansource;
	MemoryContextCallback *callback;
	List	   *queries;
	Oid		   *argtypes = palloc_array(Oid, list_length(cexpr->args));
	int			nargs = 0;

	foreach_ptr(Node, arg, cexpr->args)
		argtypes[nargs++] = exprType(arg);

	plansource = CreateCachedPlanForQuery(query, source, CMDTAG_SELECT);
	AcquireRewriteLocks(query, true, false);
	queries = pg_rewrite_query(query);
	if (list_length(queries) != 1)
		elog(ERROR, "unexpected rewrite result for a CURSOR expression");

	/* All rows use one plan, which therefore knows no values of parameters. */
	CompleteCachedPlan(plansource, queries, NULL, argtypes, NULL, nargs,
					   NULL, NULL,
					   CURSOR_OPT_NO_SCROLL | CURSOR_OPT_GENERIC_PLAN, true);

	callback = MemoryContextAlloc(mcxt, sizeof(MemoryContextCallback));
	callback->func = drop_cursor_plansource;
	callback->arg = plansource;
	SaveCachedPlan(plansource);
	MemoryContextRegisterResetCallback(mcxt, callback);

	return plansource;
}

static void
drop_cursor_plansource(void *arg)
{
	DropCachedPlan((CachedPlanSource *) arg);
}

/*
 * Open a cursor for the query of a CursorExpr and return its name.
 *
 * The cursor sees the same rows as the query that contains the expression.  It
 * doesn't depend on that query any longer, as the client has usually read all
 * of its rows before it uses the cursors: it stays open until the end of the
 * transaction, unless it is closed.
 */
void
ExecEvalCursorExpr(ExprState *state, ExprEvalStep *op, ExprContext *econtext)
{
	CursorExpr *cexpr = op->d.cursorexpr.cexpr;
	CachedPlanSource *plansource;
	CachedPlan *cplan;
	const char *source = NULL;
	Portal		portal;
	ParamListInfo params = NULL;
	MemoryContext oldcontext;
	int			i = 0;

	if (state->parent != NULL)
		source = state->parent->state->es_sourceText;
	if (source == NULL)
		source = "CURSOR(SELECT ...)";

	if (op->d.cursorexpr.plansource == NULL)
		op->d.cursorexpr.plansource =
			make_cursor_plansource(cexpr, source, op->d.cursorexpr.mcxt);
	plansource = op->d.cursorexpr.plansource;

	portal = CreateNewPortal();

	oldcontext = MemoryContextSwitchTo(portal->portalContext);
	source = pstrdup(source);
	if (cexpr->args != NIL)
	{
		params = makeParamList(list_length(cexpr->args));
		foreach_ptr(Node, arg, cexpr->args)
		{
			ParamExternData *prm = &params->params[i];
			int16		typlen;
			bool		typbyval;

			prm->ptype = exprType(arg);
			prm->pflags = PARAM_FLAG_CONST;
			prm->isnull = op->d.cursorexpr.argnull[i];
			get_typlenbyval(prm->ptype, &typlen, &typbyval);
			prm->value = prm->isnull ? (Datum) 0 :
				datumCopy(op->d.cursorexpr.argvalue[i], typbyval, typlen);
			i++;
		}
	}
	MemoryContextSwitchTo(oldcontext);

	/*
	 * This takes the locks for the query, and plans it again if necessary.  Both
	 * are needed for each row: the query that contains the expression can be a
	 * cursor, and the rows before this one may have been read in a subtransaction
	 * that was rolled back, or by another role.
	 */
	cplan = GetCachedPlan(plansource, params, NULL, NULL);

	/* The portal releases the plan.  Nothing can fail in between. */
	PortalDefineQuery(portal, NULL, source, CMDTAG_SELECT, cplan->stmt_list,
					  cplan);

	portal->cursorOptions = CURSOR_OPT_NO_SCROLL;
	PortalStart(portal, params, 0, GetActiveSnapshot());

	*op->resvalue = CStringGetTextDatum(portal->name);
	*op->resnull = false;
}
