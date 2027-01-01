/*-------------------------------------------------------------------------
 *
 * prepreturning.c
 *	  Aggregates in the RETURNING clause of Oracle
 *
 * In Oracle, the RETURNING clause of UPDATE and DELETE can have aggregates,
 * which are calculated over all rows that the command has changed:
 *
 *		UPDATE emp SET sal = sal * 1.1 WHERE deptno = 10
 *			RETURNING SUM(sal), COUNT(*) INTO total, n;
 *
 * We plan this like
 *
 *		WITH changes AS (UPDATE emp ... RETURNING sal)
 *		SELECT SUM(changes.sal), COUNT(*) FROM changes
 *
 * but for the executor it still is an UPDATE, which counts the changed rows
 * and returns the only row of the SELECT.
 *
 * Portions Copyright (c) 1996-2026, PostgreSQL Global Development Group
 *
 * IDENTIFICATION
 *	  src/backend/optimizer/prep/prepreturning.c
 *
 *-------------------------------------------------------------------------
 */
#include "postgres.h"

#include "nodes/makefuncs.h"
#include "nodes/nodeFuncs.h"
#include "optimizer/prep.h"
#include "optimizer/tlist.h"
#include "rewrite/rewriteManip.h"

/*
 * Add an expression to the list of columns of the command, and return a
 * reference to it.
 */
static Expr *
returning_column(Expr *expr, List **columns)
{
	TargetEntry *tle = NULL;

	if (IsA(expr, Var))
		tle = tlist_member(expr, *columns);
	if (tle == NULL)
	{
		AttrNumber	resno = list_length(*columns) + 1;

		tle = makeTargetEntry(expr, resno, psprintf("column%d", resno), false);
		*columns = lappend(*columns, tle);
	}
	return (Expr *) makeVarFromTargetEntry(1, tle);
}

/*
 * Replace the arguments of the aggregates.  Whatever is not in an aggregate
 * has no reference to the command, as the parser has checked.
 */
static Node *
returning_aggregates_mutator(Node *node, List **columns)
{
	if (node == NULL)
		return NULL;
	if (IsA(node, Aggref))
	{
		Aggref	   *agg = (Aggref *) copyObject(node);

		Assert(agg->agglevelsup == 0);
		foreach_node(TargetEntry, arg, agg->args)
			arg->expr = returning_column(arg->expr, columns);
		if (agg->aggfilter)
			agg->aggfilter = returning_column(agg->aggfilter, columns);
		return (Node *) agg;
	}
	return expression_tree_mutator(node, returning_aggregates_mutator, columns);
}

/*
 * preprocess_returning_aggregates
 *		Make a SELECT with the command in its WITH clause.
 */
Query *
preprocess_returning_aggregates(Query *parse)
{
	Query	   *result = makeNode(Query);
	CommonTableExpr *cte = makeNode(CommonTableExpr);
	RangeTblEntry *rte = makeNode(RangeTblEntry);
	RangeTblRef *rtr = makeNode(RangeTblRef);
	List	   *columns = NIL;

	Assert(parse->hasAggs && parse->commandType != CMD_SELECT);

	result->commandType = CMD_SELECT;
	result->querySource = parse->querySource;
	result->queryId = parse->queryId;
	result->canSetTag = parse->canSetTag;
	result->hasAggs = true;
	result->hasModifyingCTE = true;
	result->withFuncDefs = parse->withFuncDefs;
	result->stmt_location = parse->stmt_location;
	result->stmt_len = parse->stmt_len;
	result->targetList = (List *)
		returning_aggregates_mutator((Node *) parse->returningList, &columns);
	result->hasSubLinks = parse->hasSubLinks &&
		checkExprHasSubLink((Node *) result->targetList);

	/* COUNT(*) needs rows, but no column */
	if (columns == NIL)
		(void) returning_column((Expr *) makeBoolConst(true, false), &columns);

	/* canSetTag remains, so that the number of changed rows is counted */
	parse->returningList = columns;
	parse->hasAggs = false;
	parse->withFuncDefs = NIL;

	cte->ctename = "changes";
	cte->ctematerialized = CTEMaterializeDefault;
	cte->ctequery = (Node *) parse;
	cte->location = -1;
	cte->cterefcount = 1;
	foreach_node(TargetEntry, tle, columns)
	{
		Node	   *expr = (Node *) tle->expr;

		cte->ctecolnames = lappend(cte->ctecolnames, makeString(tle->resname));
		cte->ctecoltypes = lappend_oid(cte->ctecoltypes, exprType(expr));
		cte->ctecoltypmods = lappend_int(cte->ctecoltypmods, exprTypmod(expr));
		cte->ctecolcollations = lappend_oid(cte->ctecolcollations,
											exprCollation(expr));
	}
	result->cteList = list_make1(cte);

	rte->rtekind = RTE_CTE;
	rte->ctename = cte->ctename;
	rte->ctelevelsup = 0;
	rte->self_reference = false;
	rte->coltypes = cte->ctecoltypes;
	rte->coltypmods = cte->ctecoltypmods;
	rte->colcollations = cte->ctecolcollations;
	rte->eref = makeAlias(cte->ctename, copyObject(cte->ctecolnames));
	rte->inFromCl = true;
	result->rtable = list_make1(rte);

	rtr->rtindex = 1;
	result->jointree = makeFromExpr(list_make1(rtr), NULL);

	return result;
}
