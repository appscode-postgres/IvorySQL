/*-------------------------------------------------------------------------
 *
 * parse_ora_view.c
 *	  INSERT, UPDATE and DELETE on an inline view
 *
 * In Oracle the target of these commands can be a subquery:
 *
 *		UPDATE (SELECT id, sal s FROM emp WHERE dept = 10) SET s = s + 1
 *
 * The rules are those of an automatically updatable view, and the result is
 * the same as that of rewriteTargetView().  But there is no relation here that
 * the rewriter could look at, and nobody but the user of the command whose
 * rights could count.  So it is done in parse analysis: the clauses of the
 * command are transformed with the columns of the subquery in the namespace,
 * while the table or view in the subquery is the target.  At the end the
 * references to the subquery are replaced by the expressions behind them, and
 * the condition of the subquery is added to that of the command.  What is left
 * is a command on the table, and everything after parse analysis, including
 * ruleutils.c, sees just that.
 *
 * Portions Copyright (c) 2023-2026, IvorySQL Global Development Team
 *
 *
 * IDENTIFICATION
 *	  src/backend/parser/parse_ora_view.c
 *
 *-------------------------------------------------------------------------
 */
#include "postgres.h"

#include "access/sysattr.h"
#include "access/table.h"
#include "catalog/pg_type.h"
#include "miscadmin.h"
#include "commands/ora_partition.h"
#include "nodes/makefuncs.h"
#include "nodes/nodeFuncs.h"
#include "optimizer/optimizer.h"
#include "parser/analyze.h"
#include "parser/parse_ora_view.h"
#include "parser/parse_relation.h"
#include "parser/parsetree.h"
#include "rewrite/oraJoinView.h"
#include "rewrite/rewriteHandler.h"
#include "rewrite/rewriteManip.h"
#include "utils/lsyscache.h"
#include "utils/ora_rowid.h"
#include "utils/rel.h"

/*
 * Look for an inline view in the join tree of an inline view that can be
 * replaced by the tables in it.  *link is where it is referenced.  The side of
 * an outer join that can be null is left alone, as it can't be changed.
 *
 * If there is none, *detail is the reason why one couldn't be replaced.
 */
static RangeTblRef *
find_nested_inline_view(Query *viewquery, Node **link, Node ***found,
						const char **detail)
{
	Node	   *jtnode = *link;

	if (IsA(jtnode, RangeTblRef))
	{
		RangeTblRef *rtr = (RangeTblRef *) jtnode;
		RangeTblEntry *rte = rt_fetch(rtr->rtindex, viewquery->rtable);
		const char *reason;

		if (rte->rtekind != RTE_SUBQUERY)
			return NULL;
		reason = view_query_has_updatable_rows(rte->subquery);
		if (reason == NULL && rte->subquery->rowMarks != NIL)
			reason = gettext_noop("Views containing FOR UPDATE are not updatable here.");
		if (reason == NULL && rte->subquery->jointree->fromlist == NIL)
			reason = gettext_noop("Views that do not select from a single table or view are not automatically updatable.");
		if (reason != NULL)
		{
			*detail = reason;
			return NULL;
		}
		*found = link;
		return rtr;
	}
	else if (IsA(jtnode, FromExpr))
	{
		ListCell   *lc;

		foreach(lc, ((FromExpr *) jtnode)->fromlist)
		{
			RangeTblRef *result;

			result = find_nested_inline_view(viewquery, (Node **) &lfirst(lc),
											 found, detail);
			if (result)
				return result;
		}
	}
	else if (IsA(jtnode, JoinExpr))
	{
		JoinExpr   *join = (JoinExpr *) jtnode;
		RangeTblRef *result = NULL;

		if (join->jointype == JOIN_INNER || join->jointype == JOIN_LEFT)
			result = find_nested_inline_view(viewquery, &join->larg, found,
											 detail);
		if (result == NULL &&
			(join->jointype == JOIN_INNER || join->jointype == JOIN_RIGHT))
			result = find_nested_inline_view(viewquery, &join->rarg, found,
											 detail);
		return result;
	}
	return NULL;
}

/*
 * Replace the inline views in an inline view by the tables in them, as far as
 * possible.  Returns the new query; *detail is the reason if one is left.
 */
static Query *
flatten_inline_view(Query *viewquery, const char **detail)
{
	RangeTblRef *rtr;
	Node	   *jointree = (Node *) viewquery->jointree;
	Node	  **link;

	if (viewquery->setOperations != NULL)
		return viewquery;
	OraFlattenJoinAliases(viewquery);
	jointree = (Node *) viewquery->jointree;

	while ((rtr = find_nested_inline_view(viewquery, &jointree, &link,
										  detail)) != NULL)
	{
		int			rtindex = rtr->rtindex;
		RangeTblEntry *rte = rt_fetch(rtindex, viewquery->rtable);
		RangeTblEntry *old_rte = copyObject(rte);
		Query	   *subquery = rte->subquery;
		FromExpr   *from = subquery->jointree;

		CHECK_FOR_INTERRUPTS();

		OraFlattenJoinAliases(subquery);
		from = subquery->jointree;
		IncrementVarSublevelsUp((Node *) subquery, -1, 1);
		OraAppendJoinView(viewquery, subquery);

		/* Put the tables into the place of the subquery. */
		if (list_length(from->fromlist) == 1 && from->quals == NULL)
			*link = linitial(from->fromlist);
		else
			*link = (Node *) makeFromExpr(from->fromlist, from->quals);

		/* The entry in the range table stays, but it isn't used anymore. */
		rte->rtekind = RTE_RESULT;
		rte->subquery = NULL;
		rte->lateral = false;
		rte->inFromCl = false;

		viewquery = (Query *)
			ReplaceVarsFromTargetList((Node *) viewquery, rtindex, 0, old_rte,
									  subquery->targetList, 0,
									  REPLACEVARS_REPORT_ERROR, 0, NULL);
		jointree = (Node *) viewquery->jointree;

		/* Have only one list of tables and conditions if possible. */
		for (;;)
		{
			FromExpr   *top = viewquery->jointree;
			List	   *fromlist = NIL;
			List	   *quals = NIL;

			foreach_ptr(Node, item, top->fromlist)
			{
				if (IsA(item, FromExpr))
				{
					fromlist = list_concat(fromlist,
										   ((FromExpr *) item)->fromlist);
					if (((FromExpr *) item)->quals)
						quals = lappend(quals, ((FromExpr *) item)->quals);
				}
				else
					fromlist = lappend(fromlist, item);
			}
			if (list_length(fromlist) == list_length(top->fromlist) &&
				quals == NIL &&
				!(list_length(fromlist) == 1 && IsA(linitial(top->fromlist), FromExpr)))
				break;
			top->fromlist = fromlist;
			foreach_ptr(Node, qual, quals)
				AddQual(viewquery, qual);
		}
	}
	return viewquery;
}

/* Find the column of an inline view that a target of SET or INSERT refers to. */
static TargetEntry *
find_target_column(ParseState *pstate, Query *viewquery, int ncolumns,
				   const char *viewname, ResTarget *column)
{
	char	   *origname = column->name;
	TargetEntry *found = NULL;

	for (;;)
	{
		foreach_node(TargetEntry, tle, viewquery->targetList)
		{
			if (foreach_current_index(tle) >= ncolumns)
				break;
			if (tle->resjunk || strcmp(tle->resname, column->name) != 0)
				continue;
			if (found)
				ereport(ERROR,
						(errcode(ERRCODE_AMBIGUOUS_COLUMN),
						 errmsg("column reference \"%s\" is ambiguous",
								column->name),
						 parser_errposition(pstate, column->location)));
			found = tle;
		}

		/* it can also be the name of the view, followed by the column */
		if (found == NULL && column->name == origname &&
			strcmp(column->name, viewname) == 0 &&
			column->indirection != NIL &&
			IsA(linitial(column->indirection), String))
		{
			column->name = strVal(linitial(column->indirection));
			column->indirection = list_copy_tail(column->indirection, 1);
			continue;
		}
		break;
	}
	if (found == NULL)
		ereport(ERROR,
				(errcode(ERRCODE_UNDEFINED_COLUMN),
				 errmsg("column \"%s\" of the inline view does not exist",
						column->name),
				 parser_errposition(pstate, column->location)));
	return found;
}

/*
 * Find the table of a join that the command changes.
 */
static int
inline_join_target(ParseState *pstate, OraInlineView *inlineview,
				   RangeVar *relation, Query *viewquery, CmdType command,
				   List *columns)
{
	Bitmapset  *colnos = NULL;

	if (inlineview->option != NO_CHECK_OPTION && command != CMD_DELETE)
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("WITH CHECK OPTION is not supported for INSERT and UPDATE on an inline view with a join"),
				 parser_errposition(pstate, inlineview->location)));

	foreach_node(ResTarget, orig, columns)
	{
		ResTarget  *column = makeNode(ResTarget);

		*column = *orig;
		colnos = bms_add_member(colnos,
								find_target_column(pstate, viewquery,
												   list_length(viewquery->targetList),
												   relation->alias ? relation->alias->aliasname : "",
												   column)->resno);
	}
	if (columns == NIL && command == CMD_INSERT)
	{
		foreach_node(TargetEntry, tle, viewquery->targetList)
		{
			if (!tle->resjunk)
				colnos = bms_add_member(colnos, tle->resno);
		}
	}
	return OraJoinViewTarget(pstate, viewquery, command, colnos,
							 inlineview->location);
}

/*
 * OraSetInlineViewTarget
 *		Make the table or view in an inline view the target of a command.
 *
 * This is used instead of setTargetTable().  pstate->p_target_nsitem is that of
 * the real target, and target->view_nsitem that of the subquery, which is the
 * one that is in the namespace for UPDATE and DELETE.  columns are the targets
 * of SET, or the columns of INSERT if there is a list of them; in a join, they
 * tell which table it is.
 */
OraInlineTarget *
OraSetInlineViewTarget(ParseState *pstate, RangeVar *relation, CmdType command,
					   List *columns)
{
	OraInlineView *inlineview = castNode(OraInlineView, relation->orainlineview);
	OraInlineTarget *target = palloc0_object(OraInlineTarget);
	AclMode		requiredPerms;
	Query	   *viewquery;
	List	   *tlist = NIL;
	bool		has_rowid = false;
	const char *detail = NULL;
	int			view_index;
	RangeTblEntry *base_rte;
	RTEPermissionInfo *base_perminfo;
	ParseNamespaceItem *nsitem;

	if (inlineview->option == READ_ONLY_OPTION)
		ereport(ERROR,
				(errcode(ERRCODE_WRONG_OBJECT_TYPE),
				 errmsg("ORA-42399: cannot perform a DML operation on a read-only view"),
				 parser_errposition(pstate, inlineview->location)));

	/* as in transformRangeSubselect */
	Assert(pstate->p_expr_kind == EXPR_KIND_NONE);
	pstate->p_expr_kind = EXPR_KIND_FROM_SUBSELECT;
	viewquery = parse_sub_analyze(inlineview->query, pstate, NULL, false, true);
	pstate->p_expr_kind = EXPR_KIND_NONE;
	if (!IsA(viewquery, Query) || viewquery->commandType != CMD_SELECT)
		elog(ERROR, "unexpected non-SELECT command in an inline view");

	if (viewquery->rowMarks != NIL)
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("FOR UPDATE is not allowed in an inline view that is modified"),
				 parser_errposition(pstate, inlineview->location)));

	viewquery = flatten_inline_view(viewquery, &detail);
	if (OraIsJoinView(viewquery) &&
		view_query_has_updatable_rows(viewquery) == NULL)
	{
		view_index = inline_join_target(pstate, inlineview, relation,
										viewquery, command, columns);
		target->is_join = true;
	}
	else
	{
		const char *reason;

		reason = view_query_is_auto_updatable(viewquery, command != CMD_DELETE);
		if (reason)
			ereport(ERROR,
					(errcode(ERRCODE_OBJECT_NOT_IN_PREREQUISITE_STATE),
					 errmsg("ORA-01732: data manipulation operation not legal on this view"),
					 errdetail_internal("%s", _(detail ? detail : reason)),
					 parser_errposition(pstate, inlineview->location)));
		view_index = linitial_node(RangeTblRef, viewquery->jointree->fromlist)->rtindex;
	}

	base_rte = rt_fetch(view_index, viewquery->rtable);
	base_perminfo = getRTEPermissionInfo(viewquery->rteperminfos, base_rte);

	/* The order doesn't matter, and nobody needs the columns for it. */
	viewquery->sortClause = NIL;
	foreach_node(TargetEntry, tle, viewquery->targetList)
	{
		if (tle->resjunk)
			continue;
		tle->ressortgroupref = 0;
		tlist = lappend(tlist, tle);
		if (tle->resname != NULL && strcmp(tle->resname, "rowid") == 0)
			has_rowid = true;
	}
	viewquery->targetList = tlist;
	target->ncolumns = list_length(tlist);

	/* Close old target; this could only happen for multi-action rules */
	if (pstate->p_target_relation != NULL)
		table_close(pstate->p_target_relation, NoLock);

	/* The same as in setTargetTable(), but we know the relation already. */
	pstate->p_target_relation = table_open(base_rte->relid, RowExclusiveLock);
	nsitem = addRangeTableEntryForRelation(pstate, pstate->p_target_relation,
										   RowExclusiveLock,
										   copyObject(base_rte->alias),
										   command != CMD_INSERT && base_rte->inh,
										   false);
	pstate->p_target_nsitem = nsitem;
	target->base_nsitem = nsitem;

	/* The user needs the right to read the columns in the subquery, too. */
	requiredPerms = ACL_SELECT;
	if (command == CMD_INSERT)
		requiredPerms |= ACL_INSERT;
	else if (command == CMD_UPDATE)
		requiredPerms |= ACL_UPDATE;
	else
		requiredPerms |= ACL_DELETE;
	nsitem->p_perminfo->requiredPerms = requiredPerms;
	nsitem->p_perminfo->selectedCols = bms_copy(base_perminfo->selectedCols);
	nsitem->p_perminfo->oratable = base_perminfo->oratable;
	if (OidIsValid(base_perminfo->oratable))
		OraCheckPartitionTarget(base_perminfo->oratable, requiredPerms);

	/*
	 * As in Oracle, the rows have the ROWID of the table, also if the subquery
	 * doesn't select it.  Drivers use this to change a row of a result.
	 */
	if (!has_rowid && !target->is_join &&
		(pstate->p_target_relation->rd_rel->relhasrowid ||
		 relation_has_physical_rowid(RelationGetRelid(pstate->p_target_relation))))
	{
		Var		   *var = makeVar(view_index, RowIdAttributeNumber, ROWIDOID,
								  -1, InvalidOid, 0);

		viewquery->targetList = lappend(viewquery->targetList,
										makeTargetEntry((Expr *) var,
														target->ncolumns + 1,
														pstrdup("rowid"),
														false));
		target->has_hidden_rowid = true;
	}

	target->view_nsitem = addRangeTableEntryForSubquery(pstate, viewquery,
														relation->alias,
														false, true);
	if (target->has_hidden_rowid)
		target->view_nsitem->p_nscolumns[target->ncolumns].p_dontexpand = true;

	if (command != CMD_INSERT)
	{
		/* the table is what is scanned, but the subquery is what is seen */
		addNSItemToQuery(pstate, nsitem, true, false, false);
		addNSItemToQuery(pstate, target->view_nsitem, false, true, true);
	}

	target->query = viewquery;
	target->base_index = view_index;
	target->command = command;
	target->check_option = inlineview->option != NO_CHECK_OPTION;
	target->location = inlineview->location;

	if (target->check_option &&
		pstate->p_target_relation->rd_rel->relkind == RELKIND_VIEW &&
		view_has_instead_trigger(pstate->p_target_relation, command, NIL))
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("WITH CHECK OPTION is not supported for a view with INSTEAD OF triggers"),
				 parser_errposition(pstate, inlineview->location)));

	return target;
}

/* Name of the column of the table for a column of the inline view */
static char *
base_column_name(ParseState *pstate, OraInlineTarget *target,
				 TargetEntry *tle, int location)
{
	Var		   *var = (Var *) tle->expr;

	if (!IsA(var, Var) || var->varno != target->base_index ||
		var->varlevelsup != 0 || var->varattno <= 0)
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("ORA-01733: virtual column not allowed here"),
				 errdetail("The column \"%s\" of the inline view is not a column of the table.",
						   tle->resname),
				 parser_errposition(pstate, location)));

	return get_attname(RelationGetRelid(pstate->p_target_relation),
					   var->varattno, false);
}

/*
 * OraInlineViewTargetColumns
 *		Let the targets of SET, or the columns of INSERT, refer to the table.
 *
 * INSERT without a list of columns has all columns of the inline view.
 */
List *
OraInlineViewTargetColumns(ParseState *pstate, OraInlineTarget *target,
						   List *columns)
{
	const char *viewname = target->view_nsitem->p_names->aliasname;
	List	   *result = NIL;

	if (columns == NIL)
	{
		foreach_node(TargetEntry, tle, target->query->targetList)
		{
			ResTarget  *column = makeNode(ResTarget);

			if (foreach_current_index(tle) >= target->ncolumns)
				break;
			column->name = base_column_name(pstate, target, tle,
											target->location);
			column->location = -1;
			result = lappend(result, column);
		}
		return result;
	}

	foreach_node(ResTarget, orig, columns)
	{
		ResTarget  *column = makeNode(ResTarget);
		TargetEntry *found;

		*column = *orig;
		found = find_target_column(pstate, target->query, target->ncolumns,
								   viewname, column);
		column->name = base_column_name(pstate, target, found, column->location);
		result = lappend(result, column);
	}

	return result;
}

/* Is there a reference to the ROWID that the user didn't select? */
typedef struct
{
	Index		varno;
	AttrNumber	varattno;
	int			sublevels_up;
} column_used_context;

static bool
column_used_walker(Node *node, column_used_context *context)
{
	if (node == NULL)
		return false;
	if (IsA(node, Var))
	{
		Var		   *var = (Var *) node;

		return var->varno == context->varno &&
			var->varlevelsup == context->sublevels_up &&
			(var->varattno == context->varattno || var->varattno == 0);
	}
	if (IsA(node, Query))
	{
		bool		result;

		context->sublevels_up++;
		result = query_tree_walker((Query *) node, column_used_walker,
								   context, 0);
		context->sublevels_up--;
		return result;
	}
	return expression_tree_walker(node, column_used_walker, context);
}

/* A new row in a join has nothing of the other tables. */
static void
check_insert_returning(Query *qry, OraInlineTarget *target)
{
	Bitmapset  *used = NULL;

	pull_varattnos((Node *) qry->returningList,
				   target->view_nsitem->p_rtindex, &used);
	foreach_node(TargetEntry, tle, target->query->targetList)
	{
		if ((bms_is_member(tle->resno - FirstLowInvalidHeapAttributeNumber, used) ||
			 bms_is_member(0 - FirstLowInvalidHeapAttributeNumber, used)) &&
			!bms_is_subset(pull_varnos(NULL, (Node *) tle->expr),
						   bms_make_singleton(target->base_index)))
			ereport(ERROR,
					(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
					 errmsg("RETURNING of an INSERT cannot have the column \"%s\" of the inline view",
							tle->resname),
					 errdetail("The column does not belong to the table that gets the row.")));
	}
}

/*
 * OraFinishInlineView
 *		Turn the finished query into one on the table.
 *
 * This is what rewriteTargetView() does for a view.
 */
Query *
OraFinishInlineView(Query *qry, OraInlineTarget *target)
{
	Query	   *viewquery = target->query;
	Node	   *viewqual = viewquery->jointree->quals;
	int			view_index = target->view_nsitem->p_rtindex;
	const char *viewname;
	int			result_index = target->base_nsitem->p_rtindex;
	RangeTblEntry *view_rte = target->view_nsitem->p_rte;
	RangeTblEntry *old_rte = copyObject(view_rte);

	Assert(qry->resultRelation == result_index);

	/* The right to read ROWID is needed only if it is used. */
	if (target->has_hidden_rowid)
	{
		column_used_context context;

		context.varno = view_index;
		context.varattno = target->ncolumns + 1;
		context.sublevels_up = 0;
		if (query_tree_walker(qry, column_used_walker, &context,
							  QTW_IGNORE_RANGE_TABLE))
			target->base_nsitem->p_perminfo->selectedCols =
				bms_add_member(target->base_nsitem->p_perminfo->selectedCols,
							   RowIdAttributeNumber - FirstLowInvalidHeapAttributeNumber);
	}

	/* A subquery in the inline view can have a CTE of the command. */
	IncrementVarSublevelsUp((Node *) viewquery, -1, 1);

	/* Add the other tables of a join, and let them refer to the target. */
	if (target->is_join && target->command != CMD_INSERT)
	{
		target->base_index += OraAppendJoinView(qry, viewquery);
		OraInsertJoinTree(qry, viewquery->jointree);
		ChangeVarNodes((Node *) qry, target->base_index, result_index, 0);
		qry->hasOraJoinTarget = true;
	}
	else if (target->is_join)
		check_insert_returning(qry, target);

	ChangeVarNodes((Node *) viewquery->targetList, target->base_index,
				   result_index, 0);
	ChangeVarNodes(viewqual, target->base_index, result_index, 0);

	/* Don't let the replacement visit the subquery itself. */
	view_rte->rtekind = RTE_RESULT;
	view_rte->subquery = NULL;
	qry = (Query *)
		ReplaceVarsFromTargetList((Node *) qry, view_index, 0,
								  old_rte,
								  viewquery->targetList,
								  result_index,
								  REPLACEVARS_REPORT_ERROR, 0, NULL);

	/* The entry in the range table stays, but it has no columns anymore. */
	view_rte = rt_fetch(view_index, qry->rtable);
	view_rte->eref = makeAlias(view_rte->eref->aliasname, NIL);
	viewname = view_rte->alias ? view_rte->alias->aliasname : "inline view";
	view_rte->alias = NULL;
	view_rte->inFromCl = false;

	if (viewqual != NULL && target->command != CMD_INSERT)
		AddQual(qry, copyObject(viewqual));

	if (target->check_option && target->command != CMD_DELETE)
	{
		WithCheckOption *wco = makeNode(WithCheckOption);

		wco->kind = WCO_VIEW_CHECK;
		wco->relname = pstrdup(viewname);
		wco->polname = NULL;
		wco->qual = copyObject(viewqual);
		wco->cascaded = true;
		qry->withCheckOptions = lcons(wco, qry->withCheckOptions);
		if (!qry->hasSubLinks && viewqual != NULL)
			qry->hasSubLinks = checkExprHasSubLink(viewqual);
	}

	return qry;
}

/*
 * Does a query have an inline view WITH CHECK OPTION or with a join as its
 * target?
 */
static bool
stored_inline_view_walker(Node *node, void *context)
{
	if (node == NULL)
		return false;
	if (IsA(node, Query))
	{
		if (((Query *) node)->withCheckOptions != NIL ||
			((Query *) node)->hasOraJoinTarget)
			return true;
		return query_tree_walker((Query *) node, stored_inline_view_walker,
								 context, 0);
	}
	return expression_tree_walker(node, stored_inline_view_walker, context);
}

/*
 * OraRejectStoredInlineView
 *		Complain about these in a query that is stored in a catalog.
 *
 * It is the query on the table that is stored, and ruleutils.c has no way to
 * write the option for it.  For a join, we would also have to look again
 * whether the table is still key-preserved.
 */
void
OraRejectStoredInlineView(Node *query)
{
	if (stored_inline_view_walker(query, NULL))
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("an inline view with a join or WITH CHECK OPTION cannot be the target in a rule or in the body of a SQL function"),
				 errhint("Create a view and use it instead.")));
}
