/*-------------------------------------------------------------------------
 *
 * oraJoinView.c
 *	  INSERT, UPDATE and DELETE on views with a join in Oracle mode
 *
 * In Oracle a view with a join can be changed if the command affects only one
 * of its tables, and this table is key-preserved: a row of it can't appear in
 * the view more than once.  UPDATE (SELECT a.x, b.y FROM a JOIN b ON ...)
 * SET x = y is the usual way there to write UPDATE a SET x = b.y FROM b, and
 * that is what we make of it.  The difference is that Oracle guarantees that
 * there is only one y for each x.
 *
 * Whether a table is key-preserved is decided by the unique indexes of the
 * other tables, never by the data.  As this is done each time when a command
 * is analyzed or rewritten, and a cached plan is discarded if one of its tables
 * has changed, an index that has been dropped can't be relied on.
 *
 * Portions Copyright (c) 2023-2026, IvorySQL Global Development Team
 *
 *
 * IDENTIFICATION
 *	  src/backend/rewrite/oraJoinView.c
 *
 *-------------------------------------------------------------------------
 */
#include "postgres.h"

#include "access/genam.h"
#include "access/htup_details.h"
#include "access/relation.h"
#include "access/stratnum.h"
#include "catalog/pg_am.h"
#include "catalog/pg_index.h"
#include "catalog/pg_inherits.h"
#include "catalog/pg_type.h"
#include "miscadmin.h"
#include "nodes/makefuncs.h"
#include "nodes/nodeFuncs.h"
#include "optimizer/clauses.h"
#include "optimizer/optimizer.h"
#include "optimizer/pathnode.h"
#include "optimizer/planmain.h"
#include "parser/parsetree.h"
#include "rewrite/oraJoinView.h"
#include "rewrite/rewriteHandler.h"
#include "rewrite/rewriteManip.h"
#include "utils/lsyscache.h"
#include "utils/rel.h"
#include "utils/typcache.h"

/* An expression in a subquery that is compared with a known value */
typedef struct KnownValue
{
	Node	   *expr;
	Oid			opno;			/* the equality operator */
	Oid			collid;			/* and its collation */
} KnownValue;

/*
 * Looking at a join, we start with one row of some relations, and add those
 * that have at most one matching row for it.
 */
typedef struct JoinContext
{
	Query	   *query;
	Bitmapset  *fixed;			/* range table indexes of these relations */
	List	   *known;			/* of KnownValue, for a subquery */
} JoinContext;

static bool jointree_is_fixed(JoinContext *context, Node *jtnode, List *quals);

/* Does the view have more than one relation in FROM? */
bool
OraIsJoinView(Query *viewquery)
{
	List	   *fromlist = viewquery->jointree->fromlist;

	return list_length(fromlist) > 1 ||
		(list_length(fromlist) == 1 && !IsA(linitial(fromlist), RangeTblRef));
}

/*
 * OraFlattenJoinAliases
 *		Replace columns of joins by those of the tables.
 *
 * All other functions here expect that this has been done.
 */
void
OraFlattenJoinAliases(Query *viewquery)
{
	viewquery->targetList = (List *)
		flatten_join_alias_for_parser(viewquery,
									  (Node *) viewquery->targetList, 0);
	viewquery->jointree = (FromExpr *)
		flatten_join_alias_for_parser(viewquery,
									  (Node *) viewquery->jointree, 0);
}

/*
 * Look through conversions that keep different values different.  If there was
 * one between integers and numbers, *inttype is the type of the integer.
 */
static Node *
strip_safe_casts(Node *node, Oid *inttype)
{
	*inttype = InvalidOid;
	for (;;)
	{
		if (node && IsA(node, RelabelType))
			node = (Node *) ((RelabelType *) node)->arg;
		else if (node && IsA(node, FuncExpr) &&
				 (((FuncExpr *) node)->funcformat == COERCE_IMPLICIT_CAST ||
				  ((FuncExpr *) node)->funcformat == COERCE_EXPLICIT_CAST) &&
				 list_length(((FuncExpr *) node)->args) == 1)
		{
			Oid			totype = ((FuncExpr *) node)->funcresulttype;
			Node	   *arg = linitial(((FuncExpr *) node)->args);
			Oid			fromtype = getBaseType(exprType(arg));

			if (fromtype != INT2OID && fromtype != INT4OID && fromtype != INT8OID)
				return node;
			if (totype != INT4OID && totype != INT8OID &&
				totype != NUMERICOID && totype != NUMBEROID)
				return node;
			/* to a smaller type it is an error, if the value is different */
			*inttype = fromtype;
			node = arg;
		}
		else
			return node;
	}
}

/* Is this a value that depends only on the row of the fixed relations? */
static bool
is_fixed_value(JoinContext *context, Node *node)
{
	return !contain_subplans(node) &&
		!contain_volatile_functions(node) &&
		bms_is_subset(pull_varnos(NULL, node), context->fixed);
}

/* Add a column of the relation to the list, if that's what the expression is. */
static List *
add_known_column(List *result, Node *expr, int rtindex, Oid opno, Oid collid)
{
	Oid			inttype;
	Var		   *var = (Var *) strip_safe_casts(expr, &inttype);
	DistinctColInfo *col;

	if (!var || !IsA(var, Var) || var->varno != rtindex ||
		var->varlevelsup != 0 || var->varattno <= 0)
		return result;

	col = palloc_object(DistinctColInfo);
	col->colno = var->varattno;
	col->opid = opno;
	col->collid = collid;
	if (OidIsValid(inttype))
	{
		/* If the numbers are equal, then the integers are, too. */
		col->opid = lookup_type_cache(inttype, TYPECACHE_EQ_OPR)->eq_opr;
		col->collid = InvalidOid;
	}
	return lappend(result, col);
}

/*
 * The columns of a relation that are equal to something known, as a list of
 * DistinctColInfo
 */
static List *
known_columns(JoinContext *context, int rtindex, List *quals)
{
	List	   *result = NIL;

	foreach_ptr(Node, qual, quals)
	{
		OpExpr	   *op = (OpExpr *) qual;
		Node	   *left;
		Node	   *right;

		if (!IsA(qual, OpExpr) || list_length(op->args) != 2)
			continue;
		left = linitial(op->args);
		right = lsecond(op->args);
		if (!op_mergejoinable(op->opno, exprType(left)) || !op_strict(op->opno))
			continue;
		if (is_fixed_value(context, right))
			result = add_known_column(result, left, rtindex,
									  op->opno, op->inputcollid);
		if (is_fixed_value(context, left))
			result = add_known_column(result, right, rtindex,
									  op->opno, op->inputcollid);
	}

	foreach_ptr(KnownValue, value, context->known)
		result = add_known_column(result, value->expr, rtindex,
								  value->opno, value->collid);

	return result;
}

/* Is there a valid unique index that has only known columns? */
static bool
table_has_unique_key(Relation rel, bool inh, List *columns)
{
	bool		found = false;

	/* An index of a table is not about the tables that inherit from it. */
	if (rel->rd_rel->relkind == RELKIND_RELATION && inh &&
		rel->rd_rel->relhassubclass &&
		find_inheritance_children(RelationGetRelid(rel), NoLock) != NIL)
		return false;

	foreach_oid(indexoid, RelationGetIndexList(rel))
	{
		Relation	index = index_open(indexoid, AccessShareLock);
		Form_pg_index form = index->rd_index;

		if (index->rd_rel->relam == BTREE_AM_OID &&
			form->indisunique && form->indisvalid && form->indimmediate &&
			form->indnkeyatts > 0 &&
			heap_attisnull(index->rd_indextuple, Anum_pg_index_indpred, NULL))
		{
			found = true;
			for (int i = 0; i < form->indnkeyatts && found; i++)
			{
				found = false;
				foreach_ptr(DistinctColInfo, col, columns)
				{
					if (form->indkey.values[i] == col->colno &&
						get_op_opfamily_strategy(col->opid, index->rd_opfamily[i]) == BTEqualStrategyNumber &&
						collations_agree_on_equality(index->rd_indcollation[i],
													 col->collid))
					{
						found = true;
						break;
					}
				}
			}
		}
		index_close(index, NoLock);
		if (found)
			break;
	}
	return found;
}

/* Does a query return at most one row, if these columns have known values? */
static bool
subquery_is_fixed(Query *query, List *columns)
{
	JoinContext context = {0};

	check_stack_depth();

	if (query->commandType != CMD_SELECT)
		return false;
	if (query_is_distinct_for(query, columns))
		return true;
	if (query->hasTargetSRFs || query->setOperations != NULL ||
		query->groupClause != NIL || query->groupingSets != NIL ||
		query->connectBy != NULL)
		return false;

	query = copyObject(query);
	OraFlattenJoinAliases(query);
	context.query = query;
	foreach_ptr(DistinctColInfo, col, columns)
	{
		TargetEntry *tle = get_tle_by_resno(query->targetList, col->colno);
		KnownValue *value;

		if (tle == NULL || tle->resjunk)
			continue;
		value = palloc_object(KnownValue);
		value->expr = (Node *) tle->expr;
		value->opno = col->opid;
		value->collid = col->collid;
		context.known = lappend(context.known, value);
	}
	return jointree_is_fixed(&context, (Node *) query->jointree, NIL);
}

/* Does a relation have at most one row for a row of the fixed ones? */
static bool
relation_is_fixed(JoinContext *context, int rtindex, List *quals)
{
	RangeTblEntry *rte = rt_fetch(rtindex, context->query->rtable);
	List	   *columns = known_columns(context, rtindex, quals);
	Relation	rel;
	bool		result = false;

	if (rte->rtekind == RTE_RESULT)
		return true;
	if (rte->rtekind == RTE_SUBQUERY)
		return subquery_is_fixed(rte->subquery, columns);
	if (rte->rtekind != RTE_RELATION)
		return false;

	/* Keep the lock, so that nobody can drop the index before we are done. */
	rel = relation_open(rte->relid, AccessShareLock);
	if (rel->rd_rel->relkind == RELKIND_VIEW)
		result = subquery_is_fixed(get_view_query(rel), columns);
	else if (rel->rd_rel->relkind == RELKIND_RELATION ||
			 rel->rd_rel->relkind == RELKIND_PARTITIONED_TABLE ||
			 rel->rd_rel->relkind == RELKIND_MATVIEW)
		result = table_has_unique_key(rel, rte->inh, columns);
	relation_close(rel, NoLock);
	return result;
}

/*
 * Do all relations in a part of the join tree have at most one row for a row of
 * the fixed ones?  Those that do are added to the fixed ones in any case.
 *
 * quals are conditions that are true for all rows of the result.  In an outer
 * join, a row either meets the condition of the join, or it is the only one for
 * its row on the other side.  So we can use this condition for the side that
 * can be null, but not for the other one.
 */
static bool
jointree_is_fixed(JoinContext *context, Node *jtnode, List *quals)
{
	check_stack_depth();

	if (IsA(jtnode, RangeTblRef))
	{
		int			rtindex = ((RangeTblRef *) jtnode)->rtindex;

		if (bms_is_member(rtindex, context->fixed))
			return true;
		if (!relation_is_fixed(context, rtindex, quals))
			return false;
		context->fixed = bms_add_member(context->fixed, rtindex);
		return true;
	}
	else if (IsA(jtnode, FromExpr) ||
			 (IsA(jtnode, JoinExpr) &&
			  ((JoinExpr *) jtnode)->jointype == JOIN_INNER))
	{
		List	   *items;
		Node	   *ownquals;
		bool		complete;
		int			nfixed;

		if (IsA(jtnode, FromExpr))
		{
			items = ((FromExpr *) jtnode)->fromlist;
			ownquals = ((FromExpr *) jtnode)->quals;
		}
		else
		{
			items = list_make2(((JoinExpr *) jtnode)->larg,
							   ((JoinExpr *) jtnode)->rarg);
			ownquals = ((JoinExpr *) jtnode)->quals;
		}
		quals = list_concat_copy(quals,
								 make_ands_implicit((Expr *) canonicalize_qual((Expr *) ownquals, false)));

		/* A relation can depend on one that comes later. */
		do
		{
			nfixed = bms_num_members(context->fixed);
			complete = true;
			foreach_ptr(Node, item, items)
			{
				if (!jointree_is_fixed(context, item, quals))
					complete = false;
			}
		} while (!complete && bms_num_members(context->fixed) > nfixed);
		return complete;
	}
	else if (IsA(jtnode, JoinExpr))
	{
		JoinExpr   *join = (JoinExpr *) jtnode;
		Node	   *outer;
		Node	   *inner;

		if (join->jointype == JOIN_LEFT)
		{
			outer = join->larg;
			inner = join->rarg;
		}
		else if (join->jointype == JOIN_RIGHT)
		{
			outer = join->rarg;
			inner = join->larg;
		}
		else
			return false;
		if (!jointree_is_fixed(context, outer, quals))
			return false;
		quals = list_concat_copy(quals,
								 make_ands_implicit((Expr *) canonicalize_qual((Expr *) join->quals, false)));
		if (!jointree_is_fixed(context, inner, quals))
			return false;
		/* references to the inner side mention the join, too */
		context->fixed = bms_add_member(context->fixed, join->rtindex);
		return true;
	}

	elog(ERROR, "unrecognized node type: %d", (int) nodeTag(jtnode));
	return false;
}

/* Is it a table, or a view that stands for rows of tables? */
static bool
is_updatable_relation(RangeTblEntry *rte)
{
	bool		result;
	Relation	rel;

	if (rte->rtekind != RTE_RELATION || rte->tablesample != NULL)
		return false;
	if (rte->relkind != RELKIND_VIEW)
		return rte->relkind == RELKIND_RELATION ||
			rte->relkind == RELKIND_FOREIGN_TABLE ||
			rte->relkind == RELKIND_PARTITIONED_TABLE;

	rel = relation_open(rte->relid, AccessShareLock);
	result = rel->rd_rel->relkind != RELKIND_VIEW ||
		view_query_has_updatable_rows(get_view_query(rel)) == NULL ||
		view_has_instead_trigger(rel, CMD_UPDATE, NIL) ||
		view_has_instead_trigger(rel, CMD_DELETE, NIL);
	relation_close(rel, NoLock);
	return result;
}

/* The tables in FROM that aren't on the side of an outer join that can be null */
static List *
candidate_tables(Query *viewquery, Node *jtnode)
{
	List	   *result = NIL;

	if (IsA(jtnode, RangeTblRef))
	{
		int			rtindex = ((RangeTblRef *) jtnode)->rtindex;

		if (is_updatable_relation(rt_fetch(rtindex, viewquery->rtable)))
			result = list_make1_int(rtindex);
	}
	else if (IsA(jtnode, FromExpr))
	{
		foreach_ptr(Node, item, ((FromExpr *) jtnode)->fromlist)
			result = list_concat(result, candidate_tables(viewquery, item));
	}
	else if (IsA(jtnode, JoinExpr))
	{
		JoinExpr   *join = (JoinExpr *) jtnode;

		if (join->jointype == JOIN_INNER || join->jointype == JOIN_LEFT)
			result = candidate_tables(viewquery, join->larg);
		if (join->jointype == JOIN_INNER || join->jointype == JOIN_RIGHT)
			result = list_concat(result,
								 candidate_tables(viewquery, join->rarg));
	}
	return result;
}

/* Can a row of this table appear only once in the result of the query? */
bool
OraIsKeyPreserved(Query *viewquery, int rtindex)
{
	JoinContext context = {0};

	if (!list_member_int(candidate_tables(viewquery, (Node *) viewquery->jointree),
						 rtindex))
		return false;
	context.query = viewquery;
	context.fixed = bms_make_singleton(rtindex);
	return jointree_is_fixed(&context, (Node *) viewquery->jointree, NIL);
}

/* The range table indexes of all key-preserved tables of a view */
List *
OraKeyPreservedTables(Query *viewquery)
{
	List	   *result = NIL;

	foreach_int(rtindex, candidate_tables(viewquery,
										  (Node *) viewquery->jointree))
	{
		if (OraIsKeyPreserved(viewquery, rtindex))
			result = lappend_int(result, rtindex);
	}
	return result;
}

/*
 * OraJoinViewTarget
 *		Find the table that a command on a view with a join changes.
 *
 * columns are the numbers of the columns of the view that get a value.  Returns
 * the range table index of the table, or raises the error of Oracle.
 */
int
OraJoinViewTarget(ParseState *pstate, Query *viewquery, CmdType command,
				  Bitmapset *columns, int location)
{
	int			result = 0;
	int			colno = -1;

	if (command == CMD_DELETE)
	{
		List	   *tables = OraKeyPreservedTables(viewquery);

		if (list_length(tables) != 1)
			ereport(ERROR,
					(errcode(ERRCODE_OBJECT_NOT_IN_PREREQUISITE_STATE),
					 errmsg("ORA-01752: cannot delete from view without exactly one key-preserved table"),
					 tables == NIL ?
					 errdetail("No table of the join is key-preserved.") :
					 errdetail("Both \"%s\" and \"%s\" are key-preserved.",
							   rt_fetch(linitial_int(tables), viewquery->rtable)->eref->aliasname,
							   rt_fetch(lsecond_int(tables), viewquery->rtable)->eref->aliasname),
					 parser_errposition(pstate, location)));
		return linitial_int(tables);
	}

	while ((colno = bms_next_member(columns, colno)) >= 0)
	{
		TargetEntry *tle = get_tle_by_resno(viewquery->targetList, colno);
		Var		   *var = tle ? (Var *) tle->expr : NULL;

		if (!var || !IsA(var, Var) || var->varlevelsup != 0 ||
			var->varattno <= 0)
			ereport(ERROR,
					(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
					 errmsg("ORA-01733: virtual column not allowed here"),
					 errdetail("The column \"%s\" of the view is not a column of a table.",
							   tle ? tle->resname : "?"),
					 parser_errposition(pstate, location)));
		if (result == 0)
			result = var->varno;
		else if (result != var->varno)
			ereport(ERROR,
					(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
					 errmsg("ORA-01776: cannot modify more than one base table through a join view"),
					 parser_errposition(pstate, location)));
	}

	if (result == 0 || !OraIsKeyPreserved(viewquery, result))
		ereport(ERROR,
				(errcode(ERRCODE_OBJECT_NOT_IN_PREREQUISITE_STATE),
				 errmsg("ORA-01779: cannot modify a column which maps to a non key-preserved table"),
				 result == 0 ? 0 :
				 errdetail("A row of \"%s\" could appear more than once in the join, or not be there in an outer join.",
						   rt_fetch(result, viewquery->rtable)->eref->aliasname),
				 errhint("The other tables need a unique index on the columns of the join condition."),
				 parser_errposition(pstate, location)));
	return result;
}

/*
 * OraAppendJoinView
 *		Add the range table of a view with a join to that of a command.
 *
 * Returns the offset of the range table indexes.  The caller has to adjust what
 * it got from viewquery before.
 */
int
OraAppendJoinView(Query *parsetree, Query *viewquery)
{
	int			offset = list_length(parsetree->rtable);

	OffsetVarNodes((Node *) viewquery, offset, 0);
	CombineRangeTables(&parsetree->rtable, &parsetree->rteperminfos,
					   viewquery->rtable, viewquery->rteperminfos);
	if (viewquery->hasSubLinks)
		parsetree->hasSubLinks = true;
	return offset;
}

/* Replace a reference to a relation in a part of the join tree. */
static Node *
replace_in_jointree(Node *jtnode, int rtindex, FromExpr *jointree, bool *found)
{
	if (IsA(jtnode, RangeTblRef))
	{
		if (((RangeTblRef *) jtnode)->rtindex != rtindex)
			return jtnode;
		*found = true;
		if (list_length(jointree->fromlist) == 1)
			return linitial(jointree->fromlist);
		return (Node *) makeFromExpr(jointree->fromlist, NULL);
	}
	else if (IsA(jtnode, FromExpr))
	{
		ListCell   *lc;

		foreach(lc, ((FromExpr *) jtnode)->fromlist)
			lfirst(lc) = replace_in_jointree(lfirst(lc), rtindex, jointree, found);
	}
	else if (IsA(jtnode, JoinExpr))
	{
		JoinExpr   *join = (JoinExpr *) jtnode;

		join->larg = replace_in_jointree(join->larg, rtindex, jointree, found);
		join->rarg = replace_in_jointree(join->rarg, rtindex, jointree, found);
	}
	return jtnode;
}

/*
 * OraInsertJoinTree
 *		Replace the target of a command in its FROM list by a join that has it.
 *
 * The conditions in WHERE of the view aren't added.  They can be added to those
 * of the command, as the target is never on the side of an outer join that can
 * be null.
 */
void
OraInsertJoinTree(Query *parsetree, FromExpr *jointree)
{
	bool		found = false;

	replace_in_jointree((Node *) parsetree->jointree,
						parsetree->resultRelation, jointree, &found);
	if (!found)
		elog(ERROR, "could not find the target of the command in its FROM list");
}
