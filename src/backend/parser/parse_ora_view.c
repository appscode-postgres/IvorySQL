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
#include "parser/analyze.h"
#include "parser/parse_ora_view.h"
#include "parser/parse_relation.h"
#include "parser/parsetree.h"
#include "rewrite/rewriteHandler.h"
#include "rewrite/rewriteManip.h"
#include "utils/lsyscache.h"
#include "utils/rel.h"

/*
 * Report that an inline view can't be changed.  Oracle has an error of its own
 * if the reason is a join.
 */
static void
inline_view_not_updatable(ParseState *pstate, Query *viewquery, CmdType command,
						  const char *detail, int location)
{
	List	   *fromlist = viewquery->jointree->fromlist;
	bool		is_join = list_length(fromlist) > 1 ||
		(list_length(fromlist) == 1 && IsA(linitial(fromlist), JoinExpr));

	if (is_join && viewquery->setOperations == NULL &&
		viewquery->groupClause == NIL && viewquery->distinctClause == NIL &&
		!viewquery->hasAggs)
		ereport(ERROR,
				(errcode(ERRCODE_OBJECT_NOT_IN_PREREQUISITE_STATE),
				 command == CMD_DELETE ?
				 errmsg("ORA-01752: cannot delete from view without exactly one key-preserved table") :
				 errmsg("ORA-01779: cannot modify a column which maps to a non key-preserved table"),
				 errdetail("An inline view with a join cannot be modified, even if it has a key-preserved table."),
				 command == CMD_INSERT ? 0 :
				 errhint("Use MERGE, or a condition with a subquery."),
				 parser_errposition(pstate, location)));

	ereport(ERROR,
			(errcode(ERRCODE_OBJECT_NOT_IN_PREREQUISITE_STATE),
			 errmsg("ORA-01732: data manipulation operation not legal on this view"),
			 errdetail_internal("%s", _(detail)),
			 parser_errposition(pstate, location)));
}

/*
 * Replace an inline view in an inline view by the table in it, if possible.
 * Returns NULL, or the reason why it isn't updatable.
 */
static const char *
flatten_inline_view(Query *viewquery)
{
	RangeTblRef *rtr;
	RangeTblEntry *rte;
	Query	   *subquery;
	const char *detail;
	RangeTblEntry *base_rte;
	RTEPermissionInfo *base_perminfo;
	int			base_index;
	int			new_index;

	check_stack_depth();

	if (viewquery->setOperations != NULL ||
		list_length(viewquery->jointree->fromlist) != 1 ||
		!IsA(linitial(viewquery->jointree->fromlist), RangeTblRef))
		return NULL;			/* the caller finds the reason */
	rtr = linitial_node(RangeTblRef, viewquery->jointree->fromlist);
	rte = rt_fetch(rtr->rtindex, viewquery->rtable);
	if (rte->rtekind != RTE_SUBQUERY)
		return NULL;

	subquery = rte->subquery;
	detail = flatten_inline_view(subquery);
	if (detail == NULL)
		detail = view_query_is_auto_updatable(subquery, false);
	if (detail)
		return detail;
	if (subquery->rowMarks != NIL)
		return gettext_noop("Views containing FOR UPDATE are not updatable here.");

	base_index = linitial_node(RangeTblRef, subquery->jointree->fromlist)->rtindex;
	base_rte = rt_fetch(base_index, subquery->rtable);
	base_perminfo = getRTEPermissionInfo(subquery->rteperminfos, base_rte);

	viewquery->rtable = lappend(viewquery->rtable, base_rte);
	new_index = list_length(viewquery->rtable);
	viewquery->rteperminfos = lappend(viewquery->rteperminfos, base_perminfo);
	base_rte->perminfoindex = list_length(viewquery->rteperminfos);

	IncrementVarSublevelsUp((Node *) subquery->targetList, -1, 1);
	IncrementVarSublevelsUp(subquery->jointree->quals, -1, 1);
	ChangeVarNodes((Node *) subquery->targetList, base_index, new_index, 0);
	ChangeVarNodes(subquery->jointree->quals, base_index, new_index, 0);

	viewquery->targetList = (List *)
		ReplaceVarsFromTargetList((Node *) viewquery->targetList,
								  rtr->rtindex, 0, rte, subquery->targetList,
								  0, REPLACEVARS_REPORT_ERROR, 0,
								  &viewquery->hasSubLinks);
	viewquery->jointree->quals =
		ReplaceVarsFromTargetList(viewquery->jointree->quals,
								  rtr->rtindex, 0, rte, subquery->targetList,
								  0, REPLACEVARS_REPORT_ERROR, 0,
								  &viewquery->hasSubLinks);
	AddQual(viewquery, subquery->jointree->quals);
	rtr->rtindex = new_index;
	return NULL;
}

/*
 * OraSetInlineViewTarget
 *		Make the table or view in an inline view the target of a command.
 *
 * This is used instead of setTargetTable().  pstate->p_target_nsitem is that of
 * the real target, and target->view_nsitem that of the subquery, which is the
 * one that is in the namespace for UPDATE and DELETE.
 */
OraInlineTarget *
OraSetInlineViewTarget(ParseState *pstate, RangeVar *relation, CmdType command)
{
	OraInlineView *inlineview = castNode(OraInlineView, relation->orainlineview);
	OraInlineTarget *target = palloc0_object(OraInlineTarget);
	AclMode		requiredPerms;
	Query	   *viewquery;
	List	   *tlist = NIL;
	bool		has_rowid = false;
	const char *detail;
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

	detail = flatten_inline_view(viewquery);
	if (detail == NULL)
		detail = view_query_is_auto_updatable(viewquery, command != CMD_DELETE);
	if (detail)
		inline_view_not_updatable(pstate, viewquery, command, detail,
								  inlineview->location);

	view_index = linitial_node(RangeTblRef, viewquery->jointree->fromlist)->rtindex;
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
	if (!has_rowid && pstate->p_target_relation->rd_rel->relhasrowid)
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
		TargetEntry *found = NULL;

		*column = *orig;
		for (;;)
		{
			foreach_node(TargetEntry, tle, target->query->targetList)
			{
				if (foreach_current_index(tle) >= target->ncolumns)
					break;
				if (strcmp(tle->resname, column->name) != 0)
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
			if (found == NULL && column->name == orig->name &&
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
	IncrementVarSublevelsUp((Node *) viewquery->targetList, -1, 1);
	IncrementVarSublevelsUp(viewqual, -1, 1);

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

/* Does a query have WITH CHECK OPTION of an inline view? */
static bool
inline_check_option_walker(Node *node, void *context)
{
	if (node == NULL)
		return false;
	if (IsA(node, Query))
	{
		if (((Query *) node)->withCheckOptions != NIL)
			return true;
		return query_tree_walker((Query *) node, inline_check_option_walker,
								 context, 0);
	}
	return expression_tree_walker(node, inline_check_option_walker, context);
}

/*
 * OraRejectInlineCheckOption
 *		Complain about the option in a query that is stored in a catalog.
 *
 * It is the query on the table that is stored, and ruleutils.c has no way to
 * write the option for it.
 */
void
OraRejectInlineCheckOption(Node *query)
{
	if (inline_check_option_walker(query, NULL))
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("an inline view WITH CHECK OPTION cannot be used in a rule or in the body of a SQL function"),
				 errhint("Create a view and use it instead.")));
}
