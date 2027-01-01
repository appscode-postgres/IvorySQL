/*-------------------------------------------------------------------------
 *
 * connectby.c
 *	  Planning for Oracle hierarchical queries (START WITH ... CONNECT BY)
 *
 * Oracle evaluates a hierarchical query in this order:
 *
 *	1. joins, whether written in FROM or as join conditions in WHERE;
 *	2. START WITH, CONNECT BY and ORDER SIBLINGS BY, which build the hierarchy;
 *	3. the rest of WHERE, which removes single rows but not their descendants;
 *	4. GROUP BY, HAVING, window functions, DISTINCT, ORDER BY, FETCH FIRST.
 *
 * Parse analysis keeps the query as it was written, so that views can be
 * deparsed.  At the start of planning, expand_connect_by() splits it into
 * three nested queries that match these steps:
 *
 *	outer	SELECT <target list> FROM core WHERE <other conditions> GROUP BY ...
 *	core	SELECT <columns and pseudocolumns> FROM source CONNECT BY ...
 *	source	SELECT <columns> FROM <original FROM> WHERE <join conditions>
 *
 * The outer query sees nothing but plain columns of a subquery, so all the
 * usual planning applies to it, and likewise to the source query.  Only the
 * core query is special: plan_connect_by() makes a ConnectBy node for it,
 * which reads the source rows once and walks the hierarchy depth-first.
 *
 *
 * Portions Copyright (c) 2023-2026, IvorySQL Global Development Team
 *
 * IDENTIFICATION
 *	  src/backend/optimizer/plan/connectby.c
 *
 *-------------------------------------------------------------------------
 */
#include "postgres.h"

#include "access/htup_details.h"
#include "catalog/pg_type.h"
#include "miscadmin.h"
#include "nodes/makefuncs.h"
#include "nodes/nodeFuncs.h"
#include "optimizer/clauses.h"
#include "optimizer/cost.h"
#include "optimizer/optimizer.h"
#include "optimizer/pathnode.h"
#include "optimizer/planmain.h"
#include "optimizer/planner.h"
#include "optimizer/tlist.h"
#include "parser/analyze.h"
#include "parser/parse_expr.h"
#include "parser/parse_relation.h"
#include "parser/parsetree.h"
#include "rewrite/rewriteManip.h"
#include "utils/builtins.h"
#include "utils/lsyscache.h"

/* The only range table entry of the core query, and the first of the outer */
#define SOURCE_RTI	1
#define CORE_RTI	1

/* Where RTE_GROUP goes in the outer query's range table, if there is one */
#define OUTER_GROUP_RTI 2

typedef struct
{
	Query	   *query;			/* the query being split */
	List	   *source_tlist;	/* target list of the source query */
	List	   *core_tlist;		/* target list of the core query */
	int			group_rti;		/* index of query's RTE_GROUP, or 0 */
	int			sublevels_up;
	bool		to_core;		/* moving to the core or to the outer query? */
	bool		in_condition;	/* moving the CONNECT BY condition? */
} expand_context;

typedef struct
{
	Bitmapset  *varnos;
	bool		hierarchical;	/* found something not known before step 2 */
} join_condition_context;

typedef struct
{
	List	   *exprs;			/* distinct ConnectByExprs found so far */
} collect_context;

static Node *expand_mutator(Node *node, expand_context *context);
static Node *move_to_core(expand_context *context, Node *node);
static int	source_column(expand_context *context, const Var *var);
static int	core_column(expand_context *context, Expr *expr, const char *name);
static bool bump_cte_levels_walker(Node *node, int *sublevels_up_and_delta);
static void bump_cte_levels(Node *node, int delta);
static void split_where(expand_context *context, Node *qual,
						List **join_quals, List **other_quals);
static bool join_condition_walker(Node *node, join_condition_context *context);
static double estimate_hierarchy_rows(ConnectByClause *cb, double input_rows);
static bool collect_connect_by_exprs(Node *node, collect_context *context);
static bool contain_internal_param(Node *node, void *context);
static bool contain_row_vars(Node *node, void *context);
static RangeTblEntry *make_subquery_rte(Query *subquery, const char *name);
static void match_hash_clause(Node *clause, ConnectBy *plan);


/*
 * expand_connect_by
 *		Split a hierarchical query as described at the top of this file.
 *
 * "parse" becomes the outer query; the other two are nested in its FROM.
 */
void
expand_connect_by(Query *parse)
{
	ConnectByClause *cb = parse->connectBy;
	expand_context context = {0};
	Query	   *source;
	Query	   *core;
	RangeTblEntry *group_rte = NULL;
	List	   *join_quals = NIL;
	List	   *other_quals = NIL;
	ConnectByClause *core_cb;

	if (cb == NULL || cb->core)
		return;

	Assert(parse->commandType == CMD_SELECT);

	/*
	 * Parse analysis rejects FOR UPDATE here, but the rewriter pushes the one
	 * of an outer query into views without a check.  preprocess_rowmarks()
	 * would be too late, as the row marks refer to the original range table.
	 */
	if (parse->rowMarks != NIL)
		CheckSelectLocking(parse,
						   linitial_node(RowMarkClause, parse->rowMarks)->strength);

	context.query = parse;

	/* The GROUP BY step stays in the outer query, so take its RTE along. */
	if (parse->hasGroupRTE)
	{
		foreach_node(RangeTblEntry, rte, parse->rtable)
		{
			if (rte->rtekind == RTE_GROUP)
			{
				context.group_rti = foreach_current_index(rte) + 1;
				group_rte = copyObject(rte);
				/* leave an unused entry, to keep the other indexes valid */
				rte->rtekind = RTE_RESULT;
				rte->groupexprs = NIL;
				break;
			}
		}
	}

	split_where(&context, parse->jointree->quals, &join_quals, &other_quals);

	/* Expressions that are evaluated while the hierarchy is built */
	core_cb = makeNode(ConnectByClause);
	core_cb->core = true;
	core_cb->nocycle = cb->nocycle;
	core_cb->location = cb->location;
	core_cb->startWith = move_to_core(&context, cb->startWith);
	context.in_condition = true;
	core_cb->condition = move_to_core(&context, cb->condition);
	context.in_condition = false;
	core_cb->siblingTlist = (List *)
		move_to_core(&context, (Node *) cb->siblingTlist);
	core_cb->siblingClause = cb->siblingClause;

	/* Expressions of the later steps; this collects the core target list */
	parse->targetList = (List *)
		expand_mutator((Node *) parse->targetList, &context);
	parse->havingQual = expand_mutator(parse->havingQual, &context);
	other_quals = (List *) expand_mutator((Node *) other_quals, &context);
	foreach_node(WindowClause, wc, parse->windowClause)
	{
		wc->startOffset = expand_mutator(wc->startOffset, &context);
		wc->endOffset = expand_mutator(wc->endOffset, &context);
	}
	parse->limitOffset = expand_mutator(parse->limitOffset, &context);
	parse->limitCount = expand_mutator(parse->limitCount, &context);
	if (group_rte != NULL)
		group_rte->groupexprs = (List *)
			expand_mutator((Node *) group_rte->groupexprs, &context);

	/*
	 * The source query takes over the FROM clause.  It is two levels further
	 * down than before, but the WITH list stays with the outer query.
	 */
	source = makeNode(Query);
	source->commandType = CMD_SELECT;
	source->querySource = parse->querySource;
	source->canSetTag = parse->canSetTag;
	source->hasSubLinks = parse->hasSubLinks;
	source->hasRowSecurity = parse->hasRowSecurity;
	source->rtable = parse->rtable;
	source->rteperminfos = parse->rteperminfos;
	source->jointree = makeFromExpr(parse->jointree->fromlist, NULL);
	if (join_quals != NIL)
		source->jointree->quals = (Node *) make_ands_explicit(join_quals);
	source->targetList = context.source_tlist;
	IncrementVarSublevelsUp((Node *) source, 2, 1);
	bump_cte_levels((Node *) source, 2);

	core = makeNode(Query);
	core->commandType = CMD_SELECT;
	core->querySource = parse->querySource;
	core->canSetTag = parse->canSetTag;
	core->hasSubLinks = parse->hasSubLinks;
	core->hasRowSecurity = parse->hasRowSecurity;
	core->rtable = list_make1(make_subquery_rte(source, "connect_by_source"));
	core->jointree = makeFromExpr(list_make1(makeNode(RangeTblRef)), NULL);
	linitial_node(RangeTblRef, core->jointree->fromlist)->rtindex = SOURCE_RTI;
	core->targetList = context.core_tlist;
	core->connectBy = core_cb;

	parse->rtable = list_make1(make_subquery_rte(core, "connect_by"));
	if (group_rte != NULL)
		parse->rtable = lappend(parse->rtable, group_rte);
	parse->rteperminfos = NIL;
	parse->jointree = makeFromExpr(list_make1(makeNode(RangeTblRef)), NULL);
	linitial_node(RangeTblRef, parse->jointree->fromlist)->rtindex = CORE_RTI;
	if (other_quals != NIL)
		parse->jointree->quals = (Node *) make_ands_explicit(other_quals);
	parse->connectBy = NULL;
}

/*
 * Make a range table entry for one of the nested queries.
 */
static RangeTblEntry *
make_subquery_rte(Query *subquery, const char *name)
{
	RangeTblEntry *rte = makeNode(RangeTblEntry);

	rte->rtekind = RTE_SUBQUERY;
	rte->subquery = subquery;
	rte->eref = makeAlias(name, NIL);
	foreach_node(TargetEntry, tle, subquery->targetList)
		rte->eref->colnames = lappend(rte->eref->colnames,
									  makeString(pstrdup(tle->resname)));
	rte->inFromCl = true;
	return rte;
}

/*
 * Replace references to the FROM items of the query being split.
 *
 * In expressions that stay in the outer query, they and the ConnectByExprs of
 * this level become columns of the core query.  In expressions that move to
 * the core query, they become columns of the source query, and ConnectByExprs
 * stay for plan_connect_by() to deal with.
 */
static Node *
expand_mutator(Node *node, expand_context *context)
{
	if (node == NULL)
		return NULL;

	if (IsA(node, Var))
	{
		Var		   *var = (Var *) node;
		Var		   *newvar;
		Var			bare;
		bool		grouped = false;

		if (var->varlevelsup != context->sublevels_up)
			return (Node *) copyObject(var);

		if (var->varno == context->group_rti)
		{
			newvar = copyObject(var);
			newvar->varno = OUTER_GROUP_RTI;
			newvar->varnosyn = 0;
			newvar->varattnosyn = 0;
			if (newvar->varnullingrels != NULL)
				newvar->varnullingrels = bms_make_singleton(OUTER_GROUP_RTI);
			return (Node *) newvar;
		}

		/* The source query yields the column as it is above its joins. */
		bare = *var;
		bare.varlevelsup = 0;
		if (context->group_rti != 0 &&
			bms_is_member(context->group_rti, var->varnullingrels))
		{
			grouped = true;
			bare.varnullingrels = bms_difference(var->varnullingrels,
												 bms_make_singleton(context->group_rti));
		}

		newvar = makeVar(SOURCE_RTI, source_column(context, &bare),
						 var->vartype, var->vartypmod, var->varcollid, 0);
		if (!context->to_core)
		{
			TargetEntry *tle = list_nth_node(TargetEntry, context->source_tlist,
											 newvar->varattno - 1);

			newvar->varattno = newvar->varattnosyn =
				core_column(context, (Expr *) newvar, tle->resname);
			newvar->varno = newvar->varnosyn = CORE_RTI;
			if (grouped)
				newvar->varnullingrels = bms_make_singleton(OUTER_GROUP_RTI);
		}
		newvar->varlevelsup = context->sublevels_up;
		newvar->location = var->location;
		return (Node *) newvar;
	}

	if (IsA(node, ConnectByExpr) && context->sublevels_up == 0 &&
		!context->to_core)
	{
		ConnectByExpr *cbexpr = (ConnectByExpr *) node;
		Node	   *moved = move_to_core(context, node);
		AttrNumber	attno = core_column(context, (Expr *) moved,
										ConnectByOpName(cbexpr->op));
		Var		   *newvar;

		newvar = makeVar(CORE_RTI, attno, cbexpr->resulttype,
						 cbexpr->resulttypmod, cbexpr->resultcollid, 0);
		newvar->location = cbexpr->location;
		return (Node *) newvar;
	}

	if (IsA(node, RownumExpr) && context->sublevels_up == 0 &&
		context->in_condition)
	{
		ConnectByExpr *result = makeNode(ConnectByExpr);

		result->op = CBOP_ROWNUM;
		result->resulttype = exprType(node);
		result->resulttypmod = -1;
		result->location = ((RownumExpr *) node)->location;
		return (Node *) result;
	}

	if (IsA(node, Query))
	{
		Query	   *newquery;

		context->sublevels_up++;
		newquery = query_tree_mutator((Query *) node, expand_mutator, context, 0);
		context->sublevels_up--;
		return (Node *) newquery;
	}

	return expression_tree_mutator(node, expand_mutator, context);
}

/*
 * Copy an expression of the query being split for use in the core query,
 * which is one level further down.
 */
static Node *
move_to_core(expand_context *context, Node *node)
{
	bool		save_to_core = context->to_core;
	Node	   *result;

	if (node == NULL)
		return NULL;

	Assert(context->sublevels_up == 0);
	context->to_core = true;
	result = expand_mutator(node, context);
	context->to_core = save_to_core;

	IncrementVarSublevelsUp(result, 1, 1);
	bump_cte_levels(result, 1);
	return result;
}

/*
 * Find or add a column in the source query's target list.
 */
static int
source_column(expand_context *context, const Var *var)
{
	TargetEntry *tle;
	RangeTblEntry *rte;
	char	   *name;

	foreach_node(TargetEntry, old, context->source_tlist)
	{
		if (equal(old->expr, var))
			return old->resno;
	}

	rte = rt_fetch(var->varno, context->query->rtable);
	if (var->varattno == InvalidAttrNumber)
		name = rte->eref->aliasname;
	else
		name = get_rte_attribute_name(rte, var->varattno);

	tle = makeTargetEntry((Expr *) copyObject(var),
						  list_length(context->source_tlist) + 1,
						  pstrdup(name), false);
	context->source_tlist = lappend(context->source_tlist, tle);
	return tle->resno;
}

/*
 * Find or add a column in the core query's target list.
 */
static int
core_column(expand_context *context, Expr *expr, const char *name)
{
	TargetEntry *tle;

	foreach_node(TargetEntry, old, context->core_tlist)
	{
		if (equal(old->expr, expr))
			return old->resno;
	}

	tle = makeTargetEntry(copyObject(expr),
						  list_length(context->core_tlist) + 1,
						  pstrdup(name), false);
	context->core_tlist = lappend(context->core_tlist, tle);
	return tle->resno;
}

/*
 * Adjust references to the WITH list of the query being split.
 *
 * IncrementVarSublevelsUp() takes care of the WITH lists of queries around it,
 * but it cannot tell the ones of our own level from Vars that stay as they are.
 */
static void
bump_cte_levels(Node *node, int delta)
{
	int			sublevels_up_and_delta[2] = {0, delta};

	/* If we start with a Query, that counts as level zero */
	if (node && IsA(node, Query))
		(void) query_tree_walker((Query *) node, bump_cte_levels_walker,
								 sublevels_up_and_delta,
								 QTW_EXAMINE_RTES_BEFORE);
	else
		(void) bump_cte_levels_walker(node, sublevels_up_and_delta);
}

static bool
bump_cte_levels_walker(Node *node, int *sublevels_up_and_delta)
{
	if (node == NULL)
		return false;
	if (IsA(node, RangeTblEntry))
	{
		RangeTblEntry *rte = (RangeTblEntry *) node;

		if (rte->rtekind == RTE_CTE &&
			rte->ctelevelsup == sublevels_up_and_delta[0])
			rte->ctelevelsup += sublevels_up_and_delta[1];
		return false;			/* allow range_table_walker to continue */
	}
	if (IsA(node, Query))
	{
		bool		result;

		sublevels_up_and_delta[0]++;
		result = query_tree_walker((Query *) node, bump_cte_levels_walker,
								   sublevels_up_and_delta,
								   QTW_EXAMINE_RTES_BEFORE);
		sublevels_up_and_delta[0]--;
		return result;
	}
	return expression_tree_walker(node, bump_cte_levels_walker,
								  sublevels_up_and_delta);
}

/*
 * Divide the WHERE clause into join conditions, which are evaluated before the
 * hierarchy is built, and the other conditions, which filter its rows.
 *
 * A join condition is an AND-ed term that refers to columns of at least two
 * FROM items of this query.  Terms with subqueries and those that use the
 * hierarchy or ROWNUM are never join conditions.
 */
static void
split_where(expand_context *context, Node *qual,
			List **join_quals, List **other_quals)
{
	join_condition_context jcontext = {0};
	Node	   *flat;

	if (qual == NULL)
		return;

	if (is_andclause(qual))
	{
		foreach_ptr(Node, arg, ((BoolExpr *) qual)->args)
			split_where(context, arg, join_quals, other_quals);
		return;
	}

	/* Look through the columns of joins, so that A.x = B.y counts as a join */
	flat = flatten_join_alias_vars(NULL, context->query, copyObject(qual));
	(void) join_condition_walker(flat, &jcontext);

	if (!jcontext.hierarchical &&
		bms_membership(jcontext.varnos) == BMS_MULTIPLE)
		*join_quals = lappend(*join_quals, qual);
	else
		*other_quals = lappend(*other_quals, qual);
}

static bool
join_condition_walker(Node *node, join_condition_context *context)
{
	if (node == NULL)
		return false;
	if (IsA(node, SubLink) || IsA(node, ConnectByExpr) ||
		IsA(node, RownumExpr))
	{
		context->hierarchical = true;
		return true;
	}
	if (IsA(node, Var))
	{
		Var		   *var = (Var *) node;

		if (var->varlevelsup == 0)
			context->varnos = bms_add_member(context->varnos, var->varno);
		return false;
	}
	return expression_tree_walker(node, join_condition_walker, context);
}

/*
 * plan_connect_by
 *		Make the paths for a core query.
 *
 * Like plan_set_operations(), this returns an upper relation whose cheapest
 * path yields root->processed_tlist.
 */
RelOptInfo *
plan_connect_by(PlannerInfo *root)
{
	Query	   *parse = root->parse;
	ConnectByClause *cb = parse->connectBy;
	RangeTblEntry *rte;
	RelOptInfo *rel;
	RelOptInfo *result_rel;
	RelOptInfo *sub_final_rel;
	Path	   *subpath;
	ConnectByPath *path;
	List	   *vars;
	QualCost	qual_cost;
	double		pairs;
	char	   *plan_name;

	Assert(cb->core);

	/* There are no equivalences between the columns, see grouping_planner */
	root->ec_merging_done = true;

	setup_simple_rel_arrays(root);
	rte = root->simple_rte_array[SOURCE_RTI];
	rel = build_simple_rel(root, SOURCE_RTI, NULL);

	/* All rows of the source are needed, whatever the outer query wants. */
	Assert(root->plan_params == NIL);
	plan_name = choose_plan_name(root->glob, rte->eref->aliasname, false);
	rel->subroot = subquery_planner(root->glob, copyObject(rte->subquery),
									plan_name, root, NULL, false, 0.0, NULL);
	if (root->plan_params)
		elog(ERROR, "unexpected outer reference in source of hierarchical query");

	/* The scan of the source provides the columns that we refer to. */
	vars = pull_var_clause((Node *) list_make4(parse->targetList,
											   cb->startWith,
											   cb->condition,
											   cb->siblingTlist), 0);
	rel->reltarget = create_empty_pathtarget();
	add_new_columns_to_pathtarget(rel->reltarget, vars);
	set_subquery_size_estimates(root, rel);

	sub_final_rel = fetch_upper_rel(rel->subroot, UPPERREL_FINAL, NULL);
	subpath = (Path *)
		create_subqueryscan_path(root, rel, sub_final_rel->cheapest_total_path,
								 false, NIL, NULL);

	root->processed_tlist = parse->targetList;

	/*
	 * This takes the place of a set operation as the lowest step of the query
	 * level, so borrow its upper relation.
	 */
	result_rel = fetch_upper_rel(root, UPPERREL_SETOP, NULL);

	path = makeNode(ConnectByPath);
	path->path.pathtype = T_ConnectBy;
	path->path.parent = result_rel;
	path->path.pathtarget = create_pathtarget(root, root->processed_tlist);
	path->path.param_info = NULL;
	path->path.parallel_aware = false;
	path->path.parallel_safe = false;	/* the hierarchy needs all rows */
	path->path.parallel_workers = 0;
	path->path.pathkeys = NIL;
	path->subpath = subpath;

	/*
	 * Usually every row has one parent, so each row shows up once and only a
	 * few candidates are looked at to find its children.
	 */
	path->path.rows = estimate_hierarchy_rows(cb, subpath->rows);
	pairs = Max(path->path.rows, subpath->rows);
	path->path.disabled_nodes = subpath->disabled_nodes;
	path->path.startup_cost = subpath->total_cost +
		cpu_operator_cost * 2 * subpath->rows;
	path->path.total_cost = path->path.startup_cost +
		cpu_tuple_cost * path->path.rows;
	cost_qual_eval(&qual_cost, list_concat_copy((List *) cb->startWith,
												(List *) cb->condition), root);
	path->path.startup_cost += qual_cost.startup;
	path->path.total_cost += qual_cost.startup + qual_cost.per_tuple * pairs;
	path->path.startup_cost += path->path.pathtarget->cost.startup;
	path->path.total_cost += path->path.pathtarget->cost.startup +
		path->path.pathtarget->cost.per_tuple * path->path.rows;

	add_path(result_rel, (Path *) path);
	set_cheapest(result_rel);

	return result_rel;
}

/*
 * Estimate how many rows the hierarchy has.
 *
 * Other than for the usual tree, we only know something about row generators,
 * that is, SELECT ... FROM dual CONNECT BY LEVEL <= n.
 */
static double
estimate_hierarchy_rows(ConnectByClause *cb, double input_rows)
{
	if (input_rows > 1)
		return input_rows;

	foreach_ptr(Node, clause, (List *) cb->condition)
	{
		OpExpr	   *op = (OpExpr *) clause;
		Node	   *left;
		Const	   *right;
		char	   *opname;
		double		limit;

		if (!is_opclause(clause) || list_length(op->args) != 2)
			continue;
		left = strip_implicit_coercions(linitial(op->args));
		right = lsecond(op->args);
		if (!IsA(left, ConnectByExpr) || !IsA(right, Const) ||
			right->constisnull)
			continue;
		if (((ConnectByExpr *) left)->op != CBOP_LEVEL &&
			((ConnectByExpr *) left)->op != CBOP_ROWNUM)
			continue;
		opname = get_opname(op->opno);
		if (opname == NULL || opname[0] != '<' || opname[1] == '>')
			continue;

		switch (right->consttype)
		{
			case NUMBEROID:
			case NUMERICOID:
				limit = DatumGetFloat8(DirectFunctionCall1(numeric_float8_no_overflow,
														   right->constvalue));
				break;
			case INT4OID:
				limit = DatumGetInt32(right->constvalue);
				break;
			case INT8OID:
				limit = (double) DatumGetInt64(right->constvalue);
				break;
			default:
				continue;
		}
		return clamp_row_est(limit);
	}

	/* As good a guess as any */
	return 100;
}

/*
 * make_connect_by_plan
 *		Make the ConnectBy plan node for a core query.
 *
 * The caller has to fill in the cost fields.
 */
ConnectBy *
make_connect_by_plan(PlannerInfo *root, List *tlist, Plan *subplan)
{
	ConnectByClause *cb = root->parse->connectBy;
	ConnectBy  *node = makeNode(ConnectBy);
	collect_context context = {0};
	int			resno = 0;
	int			nsort = list_length(cb->siblingClause);
	int			i = 0;

	node->plan.targetlist = tlist;
	node->plan.qual = NIL;
	node->plan.lefttree = subplan;
	node->plan.righttree = NULL;
	node->startWith = (List *) cb->startWith;
	node->condition = (List *) cb->condition;
	node->nocycle = cb->nocycle;

	/*
	 * Each distinct pseudocolumn or operator becomes a column of a tuple that
	 * the executor maintains.  Start with the CONNECT BY condition, because
	 * the PRIOR expressions there are the ones that define a loop.
	 */
	(void) collect_connect_by_exprs((Node *) cb->condition, &context);
	foreach_node(ConnectByExpr, cbexpr, context.exprs)
	{
		if (cbexpr->op == CBOP_PRIOR)
			node->numLoopPriors++;
	}
	(void) collect_connect_by_exprs((Node *) cb->siblingTlist, &context);
	(void) collect_connect_by_exprs((Node *) tlist, &context);

	foreach_node(ConnectByExpr, cbexpr, context.exprs)
	{
		List	  **args = NULL;

		node->pseudoTlist = lappend(node->pseudoTlist,
									makeTargetEntry((Expr *) cbexpr, ++resno,
													NULL, false));
		if (cbexpr->op == CBOP_PRIOR)
			args = &node->priorExprs;
		else if (cbexpr->op == CBOP_ROOT)
			args = &node->rootExprs;
		else if (cbexpr->op == CBOP_PATH)
		{
			args = &node->pathExprs;
			node->pathSeparators = lappend(node->pathSeparators,
										   cbexpr->separator);
		}

		if (args != NULL)
			*args = lappend(*args, cbexpr->arg);
	}

	/* Look for conditions that allow to find the children by hashing. */
	foreach_ptr(Node, clause, node->condition)
		match_hash_clause(clause, node);

	node->numSiblingCols = nsort;
	node->siblingOperators = palloc_array(Oid, nsort);
	node->siblingCollations = palloc_array(Oid, nsort);
	node->siblingNullsFirst = palloc_array(bool, nsort);
	foreach_node(SortGroupClause, sgc, cb->siblingClause)
	{
		Node	   *expr = get_sortgroupclause_expr(sgc, cb->siblingTlist);

		node->siblingExprs = lappend(node->siblingExprs, expr);
		node->siblingOperators[i] = sgc->sortop;
		node->siblingCollations[i] = exprCollation(expr);
		node->siblingNullsFirst[i] = sgc->nulls_first;
		i++;
	}

	return node;
}

/*
 * Collect the distinct ConnectByExprs in an expression.
 *
 * SYS_CONNECT_BY_PATH may have LEVEL and PRIOR in its argument, which must
 * come first.  No other nesting is possible.
 */
static bool
collect_connect_by_exprs(Node *node, collect_context *context)
{
	if (node == NULL)
		return false;
	if (expression_tree_walker(node, collect_connect_by_exprs, context))
		return true;
	if (IsA(node, ConnectByExpr))
		context->exprs = list_append_unique(context->exprs, node);
	return false;
}

static bool
contain_internal_param(Node *node, void *context)
{
	if (node == NULL)
		return false;
	if (IsA(node, SubPlan) || IsA(node, AlternativeSubPlan))
		return true;
	if (IsA(node, Param))
		return ((Param *) node)->paramkind != PARAM_EXTERN;
	return expression_tree_walker(node, contain_internal_param, context);
}

/*
 * Does the expression use the candidate row, other than as an operand of a
 * ConnectByExpr?
 */
static bool
contain_row_vars(Node *node, void *context)
{
	if (node == NULL || IsA(node, ConnectByExpr))
		return false;
	if (IsA(node, Var))
		return true;
	return expression_tree_walker(node, contain_row_vars, context);
}

/*
 * If clause has the form "f(PRIOR ..., LEVEL) = g(row)", add its two sides to
 * the hash keys of the plan.
 *
 * The clause stays in the CONNECT BY condition, so hashing only has to rule
 * out rows that cannot match.
 */
static void
match_hash_clause(Node *clause, ConnectBy *plan)
{
	OpExpr	   *op = (OpExpr *) clause;
	Oid			opno;

	if (!is_opclause(clause) || list_length(op->args) != 2)
		return;
	opno = op->opno;

	for (int side = 0; side < 2; side++)
	{
		Node	   *build = list_nth(op->args, side);
		Node	   *probe = list_nth(op->args, 1 - side);
		collect_context build_exprs = {0};
		collect_context probe_exprs = {0};
		bool		usable = true;
		Oid			lefthash;
		Oid			righthash;

		(void) collect_connect_by_exprs(build, &build_exprs);
		(void) collect_connect_by_exprs(probe, &probe_exprs);

		/*
		 * The build side depends on nothing but the row, so that the hash
		 * table stays valid when the node is rescanned with other parameters.
		 */
		if (build_exprs.exprs != NIL || !contain_var_clause(build) ||
			contain_internal_param(build, NULL) || contain_volatile_functions(build))
			continue;

		/*
		 * The probe side must be known without looking at the row: remove the
		 * ConnectByExprs and see if any Var is left.
		 */
		foreach_node(ConnectByExpr, cbexpr, probe_exprs.exprs)
		{
			if (cbexpr->op == CBOP_ROWNUM)
				usable = false;
		}
		if (!usable || contain_row_vars(probe, NULL) ||
			contain_volatile_functions(probe) || contain_subplans(probe))
			continue;

		if (!op_hashjoinable(opno, exprType(linitial(op->args))) ||
			!op_strict(opno) ||
			!get_op_hash_functions(opno, &lefthash, &righthash))
			return;

		plan->buildKeys = lappend(plan->buildKeys, build);
		plan->probeKeys = lappend(plan->probeKeys, probe);
		plan->buildHashFuncs = lappend_oid(plan->buildHashFuncs,
										   side == 0 ? lefthash : righthash);
		plan->probeHashFuncs = lappend_oid(plan->probeHashFuncs,
										   side == 0 ? righthash : lefthash);
		plan->hashCollations = lappend_oid(plan->hashCollations,
										   op->inputcollid);
		return;
	}
}
