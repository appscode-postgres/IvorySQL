/*-------------------------------------------------------------------------
 *
 * parse_ora_rowid.c
 *	  Comparisons with Oracle's pseudocolumn ROWID
 *
 * A program reads the ROWID of a row, and later uses it to find the row again.
 * In most tables, UPDATE changes the ROWID, so in
 *
 *		UPDATE t SET ... WHERE rowid = :1
 *
 * the value can be the one that the row had before another UPDATE.  A plain
 * comparison would find no row then, and the update would be lost without an
 * error.  Therefore the value gets replaced by the ROWID that the row has now:
 *
 *		UPDATE t SET ... WHERE rowid = sys.rowid_current(:1, 't')
 *
 * The function raises an error if the value is from another table, or if the
 * row can't be found any more.  The call looks like an implicit type cast.
 * When a view is dumped, it is left out, and added again on restore.  This
 * does not depend on the parser, since dumps are also restored with the one of
 * PostgreSQL.
 *
 * This is done for = and <>, and so also for IN, NOT IN, and joins.  The other
 * comparison operators compare the values as they are.
 *
 * Portions Copyright (c) 2023-2026, IvorySQL Global Development Team
 *
 *
 * IDENTIFICATION
 *	  src/backend/parser/parse_ora_rowid.c
 *
 *-------------------------------------------------------------------------
 */
#include "postgres.h"

#include "access/relation.h"
#include "access/sysattr.h"
#include "access/table.h"
#include "catalog/pg_class.h"
#include "catalog/pg_operator.h"
#include "catalog/pg_type.h"
#include "miscadmin.h"
#include "nodes/makefuncs.h"
#include "nodes/nodeFuncs.h"
#include "parser/parse_coerce.h"
#include "parser/parse_ora_rowid.h"
#include "parser/parse_relation.h"
#include "parser/parsetree.h"
#include "rewrite/rewriteHandler.h"
#include "utils/fmgroids.h"
#include "utils/guc.h"
#include "utils/lsyscache.h"
#include "utils/ora_compatible.h"
#include "utils/ora_rowid.h"
#include "utils/rel.h"
#include "utils/syscache.h"


static bool
is_rowid_type(Oid typid)
{
	return typid == ROWIDOID || typid == UROWIDOID;
}

static bool
is_string_type(Oid typid)
{
	return typid != UNKNOWNOID && TypeCategory(typid) == TYPCATEGORY_STRING;
}

/*
 * ConvertRowIdOperands
 *		In a comparison of a ROWID and a character string, convert the string
 *
 * JDBC programs bind a ROWID as a string.  In PostgreSQL mode, this is also
 * done.  Otherwise the strings would be compared there, and a ROWID from before
 * an update would silently find nothing, see above.
 */
void
ConvertRowIdOperands(ParseState *pstate, List *opname,
						Node **ltree, Node **rtree)
{
	const char *name = strVal(llast(opname));
	Oid			ltype = exprType(*ltree);
	Oid			rtype = exprType(*rtree);
	Node	  **string;
	Node	   *result;

	if (is_rowid_type(ltype) && is_string_type(rtype))
		string = rtree;
	else if (is_rowid_type(rtype) && is_string_type(ltype))
		string = ltree;
	else
		return;

	if (strcmp(name, "=") != 0 && strcmp(name, "<>") != 0 &&
		strcmp(name, "<") != 0 && strcmp(name, "<=") != 0 &&
		strcmp(name, ">") != 0 && strcmp(name, ">=") != 0)
		return;

	result = coerce_to_target_type(pstate, *string, exprType(*string),
								   ROWIDOID, -1,
								   COERCION_EXPLICIT, COERCE_EXPLICIT_CAST,
								   -1);
	if (result != NULL)
		*string = result;
}

/* The same for the array of an IN list */
Node *
ConvertRowIdArray(ParseState *pstate, Oid scalartype, Node *array)
{
	Oid			arraytype = exprType(array);
	Oid			elemtype;
	Node	   *result;

	if (!is_rowid_type(scalartype) || arraytype == UNKNOWNOID)
		return array;
	elemtype = get_base_element_type(arraytype);
	if (!OidIsValid(elemtype) || !is_string_type(elemtype))
		return array;

	result = coerce_to_target_type(pstate, array, arraytype,
								   get_array_type(ROWIDOID), -1,
								   COERCION_EXPLICIT, COERCE_EXPLICIT_CAST,
								   -1);
	return result ? result : array;
}

/*
 * QueryRowIdVar
 *		Get the ROWID of the rows of a view or a subquery in FROM
 *
 * As in Oracle, a row of a view on a single table has the ROWID of the table's
 * row that it comes from.  Returns the Var for it in the query of the view, or
 * NULL if the query combines rows, or if the table has no ROWID.  Instead of a
 * table, it can be another view or subquery with a ROWID.
 */
Var *
QueryRowIdVar(Query *query)
{
	RangeTblRef *rtr;
	RangeTblEntry *rte;

	check_stack_depth();

	if (query->commandType != CMD_SELECT ||
		query->setOperations != NULL ||
		query->distinctClause != NIL ||
		query->groupClause != NIL ||
		query->groupingSets != NIL ||
		query->havingQual != NULL ||
		query->hasAggs || query->hasTargetSRFs ||
		list_length(query->jointree->fromlist) != 1)
		return NULL;

	rtr = linitial(query->jointree->fromlist);
	if (!IsA(rtr, RangeTblRef))
		return NULL;
	rte = rt_fetch(rtr->rtindex, query->rtable);

	if (rte->rtekind == RTE_SUBQUERY)
	{
		if (QueryRowIdVar(rte->subquery) == NULL)
			return NULL;
	}
	else if (rte->rtekind != RTE_RELATION ||
			 (!SearchSysCacheExists2(ATTNUM, ObjectIdGetDatum(rte->relid),
									 Int16GetDatum(RowIdAttributeNumber)) &&
			  !relation_has_physical_rowid(rte->relid)))
		return NULL;

	return makeVar(rtr->rtindex, RowIdAttributeNumber, ROWIDOID, -1, InvalidOid, 0);
}

/*
 * QueryRowIdTable
 *		Which table do these ROWIDs come from?  InvalidOid if there are none.
 */
static Oid
QueryRowIdTable(Query *query)
{
	Var		   *var = QueryRowIdVar(query);
	RangeTblEntry *rte;

	if (var == NULL)
		return InvalidOid;

	rte = rt_fetch(var->varno, query->rtable);
	if (rte->rtekind == RTE_SUBQUERY)
		return QueryRowIdTable(rte->subquery);
	if (rte->relkind == RELKIND_VIEW)
		return ViewRowIdTable(rte->relid);
	return rte->relid;
}

/* The same for a view */
Oid
ViewRowIdTable(Oid viewoid)
{
	Relation	view = relation_open(viewoid, AccessShareLock);
	Oid			result = InvalidOid;

	/* a view that is just being created has no query yet */
	if (view->rd_rel->relkind == RELKIND_VIEW &&
		view->rd_rules != NULL && view->rd_rules->numLocks > 0)
		result = QueryRowIdTable(get_view_query(view));
	relation_close(view, NoLock);

	return result;
}

/*
 * IsQueryRowIdEntry
 *		Is this the column that the rewriter adds to a view or a subquery if its
 *		ROWID is used?
 *
 * It is a junk column, so that it isn't a part of whole-row references.
 */
bool
IsQueryRowIdEntry(TargetEntry *tle)
{
	return tle->resjunk && tle->resname != NULL &&
		strcmp(tle->resname, "rowid") == 0 &&
		exprType((Node *) tle->expr) == ROWIDOID;
}

/*
 * If the expression is an output column of this query, and the query passes on
 * the pseudocolumn ROWID of a table there, return the OID of the table.
 */
static Oid rowid_source_table(ParseState *pstate, Node *node, int levelsup);

static Oid
rowid_source_of_column(ParseState *pstate, Query *query, AttrNumber attnum)
{
	ParseState	querypstate = {0};
	TargetEntry *tle;

	/*
	 * With a set operation, the rows come from more than one table.  A query
	 * that changes data can return rows that the rest of the statement doesn't
	 * see.
	 */
	if (query->commandType != CMD_SELECT || query->setOperations != NULL)
		return InvalidOid;

	tle = get_tle_by_resno(query->targetList, attnum);
	if (tle == NULL || tle->resjunk)
		return InvalidOid;

	querypstate.parentParseState = pstate;
	querypstate.p_rtable = query->rtable;
	return rowid_source_table(&querypstate, (Node *) tle->expr, 0);
}

/*
 * If the expression is the pseudocolumn ROWID of a table, maybe passed on by
 * subqueries, views and joins, return the OID of the table.
 */
static Oid
rowid_source_table(ParseState *pstate, Node *node, int levelsup)
{
	Var		   *var;
	RangeTblEntry *rte;
	int			netlevelsup;

	while (node != NULL && IsA(node, RelabelType))
		node = (Node *) ((RelabelType *) node)->arg;
	if (node == NULL || !IsA(node, Var) || !is_rowid_type(exprType(node)))
		return InvalidOid;

	var = (Var *) node;
	netlevelsup = var->varlevelsup + levelsup;
	for (int level = 0; level < netlevelsup; level++)
	{
		pstate = pstate->parentParseState;
		/* The outer levels are missing for the query of a view */
		if (pstate == NULL)
			return InvalidOid;
	}
	if (var->varno <= 0 || var->varno > list_length(pstate->p_rtable))
		return InvalidOid;
	rte = rt_fetch(var->varno, pstate->p_rtable);

	switch (rte->rtekind)
	{
		case RTE_RELATION:
			if (var->varattno == RowIdAttributeNumber)
				return rte->relkind == RELKIND_VIEW ?
					ViewRowIdTable(rte->relid) : rte->relid;
			if (rte->relkind == RELKIND_VIEW && var->varattno > 0)
			{
				Relation	view = table_open(rte->relid, AccessShareLock);
				Oid			result = InvalidOid;

				/* a view that is just being created has no query yet */
				if (view->rd_rules != NULL && view->rd_rules->numLocks > 0)
					result = rowid_source_of_column(NULL, get_view_query(view),
													var->varattno);
				table_close(view, NoLock);
				return result;
			}
			return InvalidOid;

		case RTE_SUBQUERY:
			if (var->varattno == RowIdAttributeNumber)
				return QueryRowIdTable(rte->subquery);
			if (var->varattno > 0)
				return rowid_source_of_column(pstate, rte->subquery,
											  var->varattno);
			return InvalidOid;

		case RTE_JOIN:
			if (var->varattno > 0 &&
				var->varattno <= list_length(rte->joinaliasvars))
				return rowid_source_table(pstate,
										  list_nth(rte->joinaliasvars,
												   var->varattno - 1),
										  0);
			return InvalidOid;

		case RTE_GROUP:
			if (var->varattno > 0 &&
				var->varattno <= list_length(rte->groupexprs))
				return rowid_source_table(pstate,
										  list_nth(rte->groupexprs,
												   var->varattno - 1),
										  0);
			return InvalidOid;

		case RTE_CTE:
			if (!rte->self_reference && var->varattno > 0)
			{
				for (Index level = 0; level < rte->ctelevelsup; level++)
				{
					pstate = pstate->parentParseState;
					if (pstate == NULL)
						return InvalidOid;
				}
				foreach_node(CommonTableExpr, cte, pstate->p_ctenamespace)
				{
					if (strcmp(cte->ctename, rte->ctename) == 0 &&
						!cte->cterecursive && IsA(cte->ctequery, Query))
						return rowid_source_of_column(pstate,
													  (Query *) cte->ctequery,
													  var->varattno);
				}
			}
			return InvalidOid;

		default:
			return InvalidOid;
	}
}

/*
 * UseCurrentRowIds
 *		Compare the ROWID of a table with the current ROWID of the other value
 *
 * args has the two operands of the operator after their type conversion.  The
 * second one is an array if isarray.
 */
void
UseCurrentRowIds(ParseState *pstate, Oid opno, List *args, bool isarray)
{
	Node	   *left = linitial(args);
	Node	   *right = lsecond(args);
	Oid			lefttable;
	Oid			righttable;
	Oid			table;
	ListCell   *value;
	FuncExpr   *call;

	if ((opno != RowIdEqualOperator && opno != RowIdNotEqualOperator) ||
		pstate == NULL)
		return;

	lefttable = rowid_source_table(pstate, left, 0);
	righttable = isarray ? InvalidOid : rowid_source_table(pstate, right, 0);

	/*
	 * If both come from tables, they are current, since the whole statement
	 * sees the same versions of the rows.
	 */
	if (OidIsValid(lefttable) == OidIsValid(righttable))
		return;

	if (OidIsValid(lefttable))
	{
		table = lefttable;
		value = list_nth_cell(args, 1);
	}
	else
	{
		table = righttable;
		value = list_nth_cell(args, 0);
	}

	call = makeFuncExpr(isarray ? F_ROWID_CURRENT_ARRAY : F_ROWID_CURRENT,
						isarray ? get_array_type(ROWIDOID) : ROWIDOID,
						list_make2(lfirst(value),
								   makeConst(REGCLASSOID, -1, InvalidOid,
											 sizeof(Oid),
											 ObjectIdGetDatum(table),
											 false, true)),
						InvalidOid, InvalidOid, COERCE_IMPLICIT_CAST);
	call->location = exprLocation(lfirst(value));
	lfirst(value) = call;
}
