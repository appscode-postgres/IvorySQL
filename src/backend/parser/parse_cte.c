/*-------------------------------------------------------------------------
 *
 * parse_cte.c
 *	  handle CTEs (common table expressions) in parser
 *
 * Portions Copyright (c) 1996-2026, PostgreSQL Global Development Group
 * Portions Copyright (c) 1994, Regents of the University of California
 *
 *
 * IDENTIFICATION
 *	  src/backend/parser/parse_cte.c
 *
 *-------------------------------------------------------------------------
 */
#include "postgres.h"

#include "catalog/pg_collation.h"
#include "catalog/pg_type.h"
#include "nodes/makefuncs.h"
#include "nodes/nodeFuncs.h"
#include "optimizer/optimizer.h"
#include "oracle_parser/ora_with_function.h"
#include "parser/analyze.h"
#include "parser/parse_coerce.h"
#include "parser/parse_collate.h"
#include "parser/parse_cte.h"
#include "parser/parse_expr.h"
#include "parser/parse_oper.h"
#include "parser/parsetree.h"
#include "utils/builtins.h"
#include "utils/guc.h"
#include "utils/lsyscache.h"
#include "utils/ora_compatible.h"
#include "utils/ora_errnum.h"
#include "utils/typcache.h"


/* Enumeration of contexts in which a self-reference is disallowed */
typedef enum
{
	RECURSION_OK,
	RECURSION_NONRECURSIVETERM, /* inside the left-hand term */
	RECURSION_SUBLINK,			/* inside a sublink */
	RECURSION_OUTERJOIN,		/* inside nullable side of an outer join */
	RECURSION_INTERSECT,		/* underneath INTERSECT (ALL) */
	RECURSION_EXCEPT,			/* underneath EXCEPT (ALL) */
} RecursionContext;

/* Associated error messages --- each must have one %s for CTE name */
static const char *const recursion_errormsgs[] = {
	/* RECURSION_OK */
	NULL,
	/* RECURSION_NONRECURSIVETERM */
	gettext_noop("recursive reference to query \"%s\" must not appear within its non-recursive term"),
	/* RECURSION_SUBLINK */
	gettext_noop("recursive reference to query \"%s\" must not appear within a subquery"),
	/* RECURSION_OUTERJOIN */
	gettext_noop("recursive reference to query \"%s\" must not appear within an outer join"),
	/* RECURSION_INTERSECT */
	gettext_noop("recursive reference to query \"%s\" must not appear within INTERSECT"),
	/* RECURSION_EXCEPT */
	gettext_noop("recursive reference to query \"%s\" must not appear within EXCEPT")
};

/*
 * For WITH RECURSIVE, we have to find an ordering of the clause members
 * with no forward references, and determine which members are recursive
 * (i.e., self-referential).  It is convenient to do this with an array
 * of CteItems instead of a list of CommonTableExprs.
 */
typedef struct CteItem
{
	CommonTableExpr *cte;		/* One CTE to examine */
	int			id;				/* Its ID number for dependencies */
	Bitmapset  *depends_on;		/* CTEs depended on (not including self) */
} CteItem;

/* CteState is what we need to pass around in the tree walkers */
typedef struct CteState
{
	/* global state: */
	ParseState *pstate;			/* global parse state */
	CteItem    *items;			/* array of CTEs and extra data */
	int			numitems;		/* number of CTEs */
	/* working state during a tree walk: */
	int			curitem;		/* index of item currently being examined */
	List	   *innerwiths;		/* list of lists of CommonTableExpr */
	/* working state for checkWellFormedRecursion walk only: */
	int			selfrefcount;	/* number of self-references detected; also
								 * counted by makeDependencyGraphWalker */
	RecursionContext context;	/* context to allow or disallow self-ref */
} CteState;


static void analyzeCTE(ParseState *pstate, CommonTableExpr *cte);

/* Dependency processing functions */
static void makeDependencyGraph(CteState *cstate);
static bool makeDependencyGraphWalker(Node *node, CteState *cstate);
static void WalkInnerWith(Node *stmt, WithClause *withClause, CteState *cstate);
static void TopologicalSort(ParseState *pstate, CteItem *items, int numitems);

/* Recursion validity checker functions */
static void checkWellFormedRecursion(CteState *cstate);
static bool checkWellFormedRecursionWalker(Node *node, CteState *cstate);
static void checkWellFormedSelectStmt(SelectStmt *stmt, CteState *cstate);

/* Recursive queries of Oracle, without the word RECURSIVE */
static void checkOraRecursion(ParseState *pstate, List *ctes, int curitem);
static int	countOraSelfReferences(Node *node, CteState *cstate);
static int	countOraDirectReferences(Node *node, const char *name);
static void finishOraRecursion(ParseState *pstate, CommonTableExpr *cte);
static bool findOraCycleColumns(Node *node, void *context);
static Node *transformOraCycleMark(ParseState *pstate, Node *mark,
								   int location);


/*
 * transformWithClause -
 *	  Transform the list of WITH clause "common table expressions" into
 *	  Query nodes.
 *
 * The result is the list of transformed CTEs to be put into the output
 * Query.  (This is in fact the same as the ending value of p_ctenamespace,
 * but it seems cleaner to not expose that in the function's API.)
 */
List *
transformWithClause(ParseState *pstate, WithClause *withClause)
{
	ListCell   *lc;

	/* Only one WITH clause per query level */
	Assert(pstate->p_ctenamespace == NIL);
	Assert(pstate->p_future_ctes == NIL);

	/*
	 * Oracle extension: process inline FUNCTION/PROCEDURE declarations that
	 * precede the CTE list.  This registers their signatures in ParseState
	 * so that subsequent expression analysis can resolve calls to them.
	 */
	if (withClause->plsql_defs != NIL)
	{
		if (compatible_db != ORA_PARSER)
			ereport(ERROR,
					(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
					 errmsg("WITH FUNCTION/PROCEDURE is only supported in Oracle compatibility mode"),
					 errhint("Set ivorysql.compatible_mode = oracle to enable this feature.")));
		transformWithFuncDefs(pstate, withClause->plsql_defs);
	}

	/*
	 * For either type of WITH, there must not be duplicate CTE names in the
	 * list.  Check this right away so we needn't worry later.
	 *
	 * Also, tentatively mark each CTE as non-recursive, and initialize its
	 * reference count to zero, and set pstate->p_hasModifyingCTE if needed.
	 */
	foreach(lc, withClause->ctes)
	{
		CommonTableExpr *cte = (CommonTableExpr *) lfirst(lc);
		ListCell   *rest;

		for_each_cell(rest, withClause->ctes, lnext(withClause->ctes, lc))
		{
			CommonTableExpr *cte2 = (CommonTableExpr *) lfirst(rest);

			if (strcmp(cte->ctename, cte2->ctename) == 0)
				ereport(ERROR,
						(errcode(ERRCODE_DUPLICATE_ALIAS),
						 errmsg("WITH query name \"%s\" specified more than once",
								cte2->ctename),
						 parser_errposition(pstate, cte2->location)));
		}

		cte->cterecursive = false;
		cte->cterefcount = 0;

		if (!IsA(cte->ctequery, SelectStmt))
		{
			/* must be a data-modifying statement */
			Assert(IsA(cte->ctequery, InsertStmt) ||
				   IsA(cte->ctequery, UpdateStmt) ||
				   IsA(cte->ctequery, DeleteStmt) ||
				   IsA(cte->ctequery, MergeStmt));

			pstate->p_hasModifyingCTE = true;
		}
	}

	if (withClause->recursive)
	{
		/*
		 * For WITH RECURSIVE, we rearrange the list elements if needed to
		 * eliminate forward references.  First, build a work array and set up
		 * the data structure needed by the tree walkers.
		 */
		CteState	cstate;
		int			i;

		cstate.pstate = pstate;
		cstate.numitems = list_length(withClause->ctes);
		cstate.items = (CteItem *) palloc0(cstate.numitems * sizeof(CteItem));
		i = 0;
		foreach(lc, withClause->ctes)
		{
			cstate.items[i].cte = (CommonTableExpr *) lfirst(lc);
			cstate.items[i].id = i;
			i++;
		}

		/*
		 * Find all the dependencies and sort the CteItems into a safe
		 * processing order.  Also, mark CTEs that contain self-references.
		 */
		makeDependencyGraph(&cstate);

		/*
		 * Check that recursive queries are well-formed.
		 */
		checkWellFormedRecursion(&cstate);

		/*
		 * Set up the ctenamespace for parse analysis.  Per spec, all the WITH
		 * items are visible to all others, so stuff them all in before parse
		 * analysis.  We build the list in safe processing order so that the
		 * planner can process the queries in sequence.
		 */
		for (i = 0; i < cstate.numitems; i++)
		{
			CommonTableExpr *cte = cstate.items[i].cte;

			pstate->p_ctenamespace = lappend(pstate->p_ctenamespace, cte);
		}

		/*
		 * Do parse analysis in the order determined by the topological sort.
		 */
		for (i = 0; i < cstate.numitems; i++)
		{
			CommonTableExpr *cte = cstate.items[i].cte;

			analyzeCTE(pstate, cte);
		}
	}
	else
	{
		/*
		 * For non-recursive WITH, just analyze each CTE in sequence and then
		 * add it to the ctenamespace.  This corresponds to the spec's
		 * definition of the scope of each WITH name.  However, to allow error
		 * reports to be aware of the possibility of an erroneous reference,
		 * we maintain a list in p_future_ctes of the not-yet-visible CTEs.
		 */
		pstate->p_future_ctes = list_copy(withClause->ctes);

		foreach(lc, withClause->ctes)
		{
			CommonTableExpr *cte = (CommonTableExpr *) lfirst(lc);

			/* In Oracle, a query that refers to itself is recursive. */
			if (withClause->ora_scope)
				checkOraRecursion(pstate, withClause->ctes,
								  foreach_current_index(lc));
			if (cte->cterecursive)
			{
				pstate->p_ctenamespace = lappend(pstate->p_ctenamespace, cte);
				pstate->p_future_ctes = list_delete_first(pstate->p_future_ctes);
				analyzeCTE(pstate, cte);
				continue;
			}

			analyzeCTE(pstate, cte);
			pstate->p_ctenamespace = lappend(pstate->p_ctenamespace, cte);
			pstate->p_future_ctes = list_delete_first(pstate->p_future_ctes);
		}
	}

	return pstate->p_ctenamespace;
}


/*
 * Perform the actual parse analysis transformation of one CTE.  All
 * CTEs it depends on have already been loaded into pstate->p_ctenamespace,
 * and have been marked with the correct output column names/types.
 */
static void
analyzeCTE(ParseState *pstate, CommonTableExpr *cte)
{
	Query	   *query;
	CTESearchClause *search_clause = cte->search_clause;
	CTECycleClause *cycle_clause = cte->cycle_clause;

	/* Analysis not done already */
	Assert(!IsA(cte->ctequery, Query));

	if (!cte->ora_recursive &&
		((search_clause && search_clause->search_dirs != NIL) ||
		 (cycle_clause && cycle_clause->cycle_path_column == NULL)))
		ereport(ERROR,
				(errcode(ERRCODE_SYNTAX_ERROR),
				 cte->cterecursive ?
				 errmsg("Oracle's syntax of SEARCH and CYCLE can't be used in WITH RECURSIVE") :
				 errmsg("WITH query is not recursive"),
				 cte->cterecursive ?
				 errhint("Leave out the word RECURSIVE.") : 0,
				 parser_errposition(pstate, cte->location)));

	/*
	 * Before analyzing the CTE's query, we'd better identify the data type of
	 * the cycle mark column if any, since the query could refer to that.
	 * Other validity checks on the cycle clause will be done afterwards.
	 */
	if (cycle_clause && !cte->ora_recursive)
	{
		TypeCacheEntry *typentry;
		Oid			op;

		cycle_clause->cycle_mark_value =
			transformExpr(pstate, cycle_clause->cycle_mark_value,
						  EXPR_KIND_CYCLE_MARK);
		cycle_clause->cycle_mark_default =
			transformExpr(pstate, cycle_clause->cycle_mark_default,
						  EXPR_KIND_CYCLE_MARK);

		cycle_clause->cycle_mark_type =
			select_common_type(pstate,
							   list_make2(cycle_clause->cycle_mark_value,
										  cycle_clause->cycle_mark_default),
							   "CYCLE", NULL);
		cycle_clause->cycle_mark_value =
			coerce_to_common_type(pstate,
								  cycle_clause->cycle_mark_value,
								  cycle_clause->cycle_mark_type,
								  "CYCLE/SET/TO");
		cycle_clause->cycle_mark_default =
			coerce_to_common_type(pstate,
								  cycle_clause->cycle_mark_default,
								  cycle_clause->cycle_mark_type,
								  "CYCLE/SET/DEFAULT");

		cycle_clause->cycle_mark_typmod =
			select_common_typmod(pstate,
								 list_make2(cycle_clause->cycle_mark_value,
											cycle_clause->cycle_mark_default),
								 cycle_clause->cycle_mark_type);

		cycle_clause->cycle_mark_collation =
			select_common_collation(pstate,
									list_make2(cycle_clause->cycle_mark_value,
											   cycle_clause->cycle_mark_default),
									true);

		/* Might as well look up the relevant <> operator while we are at it */
		typentry = lookup_type_cache(cycle_clause->cycle_mark_type,
									 TYPECACHE_EQ_OPR);
		if (!OidIsValid(typentry->eq_opr))
			ereport(ERROR,
					errcode(ERRCODE_UNDEFINED_FUNCTION),
					errmsg("could not identify an equality operator for type %s",
						   format_type_be(cycle_clause->cycle_mark_type)));
		op = get_negator(typentry->eq_opr);
		if (!OidIsValid(op))
			ereport(ERROR,
					errcode(ERRCODE_UNDEFINED_FUNCTION),
					errmsg("could not identify an inequality operator for type %s",
						   format_type_be(cycle_clause->cycle_mark_type)));

		cycle_clause->cycle_mark_neop = op;
	}

	/* Now we can get on with analyzing the CTE's query */
	query = parse_sub_analyze(cte->ctequery, pstate, cte, false, true);
	cte->ctequery = (Node *) query;

	/*
	 * Check that we got something reasonable.  These first two cases should
	 * be prevented by the grammar.
	 */
	if (!IsA(query, Query))
		elog(ERROR, "unexpected non-Query statement in WITH");
	if (query->utilityStmt != NULL)
		elog(ERROR, "unexpected utility statement in WITH");

	/*
	 * We disallow data-modifying WITH except at the top level of a query,
	 * because it's not clear when such a modification should be executed.
	 */
	if (query->commandType != CMD_SELECT &&
		pstate->parentParseState != NULL)
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("WITH clause containing a data-modifying statement must be at the top level"),
				 parser_errposition(pstate, cte->location)));

	/*
	 * CTE queries are always marked not canSetTag.  (Currently this only
	 * matters for data-modifying statements, for which the flag will be
	 * propagated to the ModifyTable plan node.)
	 */
	query->canSetTag = false;

	if (!cte->cterecursive)
	{
		/* Compute the output column names/types if not done yet */
		analyzeCTETargetList(pstate, cte, GetCTETargetList(cte));
	}
	else
	{
		/*
		 * Verify that the previously determined output column types and
		 * collations match what the query really produced.  We have to check
		 * this because the recursive term could have overridden the
		 * non-recursive term, and we don't have any easy way to fix that.
		 */
		ListCell   *lctlist,
				   *lctyp,
				   *lctypmod,
				   *lccoll;
		int			varattno;

		lctyp = list_head(cte->ctecoltypes);
		lctypmod = list_head(cte->ctecoltypmods);
		lccoll = list_head(cte->ctecolcollations);
		varattno = 0;
		foreach(lctlist, GetCTETargetList(cte))
		{
			TargetEntry *te = (TargetEntry *) lfirst(lctlist);
			Node	   *texpr;

			if (te->resjunk)
				continue;
			varattno++;
			Assert(varattno == te->resno);
			if (lctyp == NULL || lctypmod == NULL || lccoll == NULL)	/* shouldn't happen */
				elog(ERROR, "wrong number of output columns in WITH");
			texpr = (Node *) te->expr;
			/* -1 is right for all rows, see transformOraRecursiveTerm() */
			if (exprType(texpr) != lfirst_oid(lctyp) ||
				(exprTypmod(texpr) != lfirst_int(lctypmod) &&
				 !(compatible_db == ORA_PARSER && lfirst_int(lctypmod) == -1)))
				ereport(ERROR,
						(errcode(ERRCODE_DATATYPE_MISMATCH),
						 errmsg("recursive query \"%s\" column %d has type %s in non-recursive term but type %s overall",
								cte->ctename, varattno,
								format_type_with_typemod(lfirst_oid(lctyp),
														 lfirst_int(lctypmod)),
								format_type_with_typemod(exprType(texpr),
														 exprTypmod(texpr))),
						 errhint("Cast the output of the non-recursive term to the correct type."),
						 parser_errposition(pstate, exprLocation(texpr))));
			if (exprCollation(texpr) != lfirst_oid(lccoll))
				ereport(ERROR,
						(errcode(ERRCODE_COLLATION_MISMATCH),
						 errmsg("recursive query \"%s\" column %d has collation \"%s\" in non-recursive term but collation \"%s\" overall",
								cte->ctename, varattno,
								get_collation_name(lfirst_oid(lccoll)),
								get_collation_name(exprCollation(texpr))),
						 errhint("Use the COLLATE clause to set the collation of the non-recursive term."),
						 parser_errposition(pstate, exprLocation(texpr))));
			lctyp = lnext(cte->ctecoltypes, lctyp);
			lctypmod = lnext(cte->ctecoltypmods, lctypmod);
			lccoll = lnext(cte->ctecolcollations, lccoll);
		}
		if (lctyp != NULL || lctypmod != NULL || lccoll != NULL)	/* shouldn't happen */
			elog(ERROR, "wrong number of output columns in WITH");
	}

	if (cte->ora_recursive)
	{
		finishOraRecursion(pstate, cte);
		return;
	}

	/*
	 * Now make validity checks on the SEARCH and CYCLE clauses, if present.
	 */
	if (search_clause || cycle_clause)
	{
		Query	   *ctequery;
		SetOperationStmt *sos;

		if (!cte->cterecursive)
			ereport(ERROR,
					(errcode(ERRCODE_SYNTAX_ERROR),
					 errmsg("WITH query is not recursive"),
					 parser_errposition(pstate, cte->location)));

		/*
		 * SQL requires a WITH list element (CTE) to be "expandable" in order
		 * to allow a search or cycle clause.  That is a stronger requirement
		 * than just being recursive.  It basically means the query expression
		 * looks like
		 *
		 * non-recursive query UNION [ALL] recursive query
		 *
		 * and that the recursive query is not itself a set operation.
		 *
		 * As of this writing, most of these criteria are already satisfied by
		 * all recursive CTEs allowed by PostgreSQL.  In the future, if
		 * further variants recursive CTEs are accepted, there might be
		 * further checks required here to determine what is "expandable".
		 */

		ctequery = castNode(Query, cte->ctequery);
		Assert(ctequery->setOperations);
		sos = castNode(SetOperationStmt, ctequery->setOperations);

		/*
		 * This left side check is not required for expandability, but
		 * rewriteSearchAndCycle() doesn't currently have support for it, so
		 * we catch it here.
		 */
		if (!IsA(sos->larg, RangeTblRef))
			ereport(ERROR,
					(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
					 errmsg("with a SEARCH or CYCLE clause, the left side of the UNION must be a SELECT")));

		if (!IsA(sos->rarg, RangeTblRef))
			ereport(ERROR,
					(errcode(ERRCODE_SYNTAX_ERROR),
					 errmsg("with a SEARCH or CYCLE clause, the right side of the UNION must be a SELECT")));
	}

	if (search_clause)
	{
		ListCell   *lc;
		List	   *seen = NIL;

		foreach(lc, search_clause->search_col_list)
		{
			String	   *colname = lfirst_node(String, lc);

			if (!list_member(cte->ctecolnames, colname))
				ereport(ERROR,
						(errcode(ERRCODE_SYNTAX_ERROR),
						 errmsg("search column \"%s\" not in WITH query column list",
								strVal(colname)),
						 parser_errposition(pstate, search_clause->location)));

			if (list_member(seen, colname))
				ereport(ERROR,
						(errcode(ERRCODE_DUPLICATE_COLUMN),
						 errmsg("search column \"%s\" specified more than once",
								strVal(colname)),
						 parser_errposition(pstate, search_clause->location)));
			seen = lappend(seen, colname);
		}

		if (list_member(cte->ctecolnames, makeString(search_clause->search_seq_column)))
			ereport(ERROR,
					errcode(ERRCODE_SYNTAX_ERROR),
					errmsg("search sequence column name \"%s\" already used in WITH query column list",
						   search_clause->search_seq_column),
					parser_errposition(pstate, search_clause->location));
	}

	if (cycle_clause)
	{
		ListCell   *lc;
		List	   *seen = NIL;

		foreach(lc, cycle_clause->cycle_col_list)
		{
			String	   *colname = lfirst_node(String, lc);

			if (!list_member(cte->ctecolnames, colname))
				ereport(ERROR,
						(errcode(ERRCODE_SYNTAX_ERROR),
						 errmsg("cycle column \"%s\" not in WITH query column list",
								strVal(colname)),
						 parser_errposition(pstate, cycle_clause->location)));

			if (list_member(seen, colname))
				ereport(ERROR,
						(errcode(ERRCODE_DUPLICATE_COLUMN),
						 errmsg("cycle column \"%s\" specified more than once",
								strVal(colname)),
						 parser_errposition(pstate, cycle_clause->location)));
			seen = lappend(seen, colname);
		}

		if (list_member(cte->ctecolnames, makeString(cycle_clause->cycle_mark_column)))
			ereport(ERROR,
					errcode(ERRCODE_SYNTAX_ERROR),
					errmsg("cycle mark column name \"%s\" already used in WITH query column list",
						   cycle_clause->cycle_mark_column),
					parser_errposition(pstate, cycle_clause->location));

		if (list_member(cte->ctecolnames, makeString(cycle_clause->cycle_path_column)))
			ereport(ERROR,
					errcode(ERRCODE_SYNTAX_ERROR),
					errmsg("cycle path column name \"%s\" already used in WITH query column list",
						   cycle_clause->cycle_path_column),
					parser_errposition(pstate, cycle_clause->location));

		if (strcmp(cycle_clause->cycle_mark_column,
				   cycle_clause->cycle_path_column) == 0)
			ereport(ERROR,
					errcode(ERRCODE_SYNTAX_ERROR),
					errmsg("cycle mark column name and cycle path column name are the same"),
					parser_errposition(pstate, cycle_clause->location));
	}

	if (search_clause && cycle_clause)
	{
		if (strcmp(search_clause->search_seq_column,
				   cycle_clause->cycle_mark_column) == 0)
			ereport(ERROR,
					errcode(ERRCODE_SYNTAX_ERROR),
					errmsg("search sequence column name and cycle mark column name are the same"),
					parser_errposition(pstate, search_clause->location));

		if (strcmp(search_clause->search_seq_column,
				   cycle_clause->cycle_path_column) == 0)
			ereport(ERROR,
					errcode(ERRCODE_SYNTAX_ERROR),
					errmsg("search sequence column name and cycle path column name are the same"),
					parser_errposition(pstate, search_clause->location));
	}
}

/*
 * Compute derived fields of a CTE, given the transformed output targetlist
 *
 * For a nonrecursive CTE, this is called after transforming the CTE's query.
 * For a recursive CTE, we call it after transforming the non-recursive term,
 * and pass the targetlist emitted by the non-recursive term only.
 *
 * Note: in the recursive case, the passed pstate is actually the one being
 * used to analyze the CTE's query, so it is one level lower down than in
 * the nonrecursive case.  This doesn't matter since we only use it for
 * error message context anyway.
 */
void
analyzeCTETargetList(ParseState *pstate, CommonTableExpr *cte, List *tlist)
{
	int			numaliases;
	int			varattno;
	ListCell   *tlistitem;

	/* Not done already ... */
	Assert(cte->ctecolnames == NIL);

	/*
	 * We need to determine column names, types, and collations.  The alias
	 * column names override anything coming from the query itself.  (Note:
	 * the SQL spec says that the alias list must be empty or exactly as long
	 * as the output column set; but we allow it to be shorter for consistency
	 * with Alias handling.)
	 */
	cte->ctecolnames = copyObject(cte->aliascolnames);
	cte->ctecoltypes = cte->ctecoltypmods = cte->ctecolcollations = NIL;
	numaliases = list_length(cte->aliascolnames);
	varattno = 0;
	foreach(tlistitem, tlist)
	{
		TargetEntry *te = (TargetEntry *) lfirst(tlistitem);
		Oid			coltype;
		int32		coltypmod;
		Oid			colcoll;

		if (te->resjunk)
			continue;
		varattno++;
		Assert(varattno == te->resno);
		if (varattno > numaliases)
		{
			char	   *attrname;

			attrname = pstrdup(te->resname);
			cte->ctecolnames = lappend(cte->ctecolnames, makeString(attrname));
		}
		coltype = exprType((Node *) te->expr);
		coltypmod = exprTypmod((Node *) te->expr);
		colcoll = exprCollation((Node *) te->expr);

		/*
		 * If the CTE is recursive, force the exposed column type of any
		 * "unknown" column to "text".  We must deal with this here because
		 * we're called on the non-recursive term before there's been any
		 * attempt to force unknown output columns to some other type.  We
		 * have to resolve unknowns before looking at the recursive term.
		 *
		 * The column might contain 'foo' COLLATE "bar", so don't override
		 * collation if it's already set.
		 */
		if (cte->cterecursive && coltype == UNKNOWNOID)
		{
			coltype = TEXTOID;
			coltypmod = -1;		/* should be -1 already, but be sure */
			if (!OidIsValid(colcoll))
				colcoll = DEFAULT_COLLATION_OID;
		}
		cte->ctecoltypes = lappend_oid(cte->ctecoltypes, coltype);
		cte->ctecoltypmods = lappend_int(cte->ctecoltypmods, coltypmod);
		cte->ctecolcollations = lappend_oid(cte->ctecolcollations, colcoll);
	}
	if (varattno < numaliases)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_COLUMN_REFERENCE),
				 errmsg("WITH query \"%s\" has %d columns available but %d columns specified",
						cte->ctename, varattno, numaliases),
				 parser_errposition(pstate, cte->location)));
}


/*
 * Identify the cross-references of a list of WITH RECURSIVE items,
 * and sort into an order that has no forward references.
 */
static void
makeDependencyGraph(CteState *cstate)
{
	int			i;

	for (i = 0; i < cstate->numitems; i++)
	{
		CommonTableExpr *cte = cstate->items[i].cte;

		cstate->curitem = i;
		cstate->innerwiths = NIL;
		makeDependencyGraphWalker((Node *) cte->ctequery, cstate);
		Assert(cstate->innerwiths == NIL);
	}

	TopologicalSort(cstate->pstate, cstate->items, cstate->numitems);
}

/*
 * Tree walker function to detect cross-references and self-references of the
 * CTEs in a WITH RECURSIVE list.
 */
static bool
makeDependencyGraphWalker(Node *node, CteState *cstate)
{
	if (node == NULL)
		return false;
	if (IsA(node, RangeVar))
	{
		RangeVar   *rv = (RangeVar *) node;

		if (rv->orainlineview)
			return makeDependencyGraphWalker(rv->orainlineview, cstate);

		/* If unqualified name, might be a CTE reference */
		if (!rv->schemaname)
		{
			ListCell   *lc;
			int			i;

			/* ... but first see if it's captured by an inner WITH */
			foreach(lc, cstate->innerwiths)
			{
				List	   *withlist = (List *) lfirst(lc);
				ListCell   *lc2;

				foreach(lc2, withlist)
				{
					CommonTableExpr *cte = (CommonTableExpr *) lfirst(lc2);

					if (strcmp(rv->relname, cte->ctename) == 0)
						return false;	/* yes, so bail out */
				}
			}

			/* No, could be a reference to the query level we are working on */
			for (i = 0; i < cstate->numitems; i++)
			{
				CommonTableExpr *cte = cstate->items[i].cte;

				if (strcmp(rv->relname, cte->ctename) == 0)
				{
					int			myindex = cstate->curitem;

					if (i != myindex)
					{
						/* Add cross-item dependency */
						cstate->items[myindex].depends_on =
							bms_add_member(cstate->items[myindex].depends_on,
										   cstate->items[i].id);
					}
					else
					{
						/* Found out this one is self-referential */
						cte->cterecursive = true;
						cstate->selfrefcount++;
					}
					break;
				}
			}
		}
		return false;
	}
	if (IsA(node, SelectStmt))
	{
		SelectStmt *stmt = (SelectStmt *) node;

		if (stmt->withClause)
		{
			/* Examine the WITH clause and the SelectStmt */
			WalkInnerWith(node, stmt->withClause, cstate);
			/* We're done examining the SelectStmt */
			return false;
		}
		/* if no WITH clause, just fall through for normal processing */
	}
	else if (IsA(node, InsertStmt))
	{
		InsertStmt *stmt = (InsertStmt *) node;

		if (stmt->withClause)
		{
			/* Examine the WITH clause and the InsertStmt */
			WalkInnerWith(node, stmt->withClause, cstate);
			/* We're done examining the InsertStmt */
			return false;
		}
		/* if no WITH clause, just fall through for normal processing */
	}
	else if (IsA(node, DeleteStmt))
	{
		DeleteStmt *stmt = (DeleteStmt *) node;

		if (stmt->withClause)
		{
			/* Examine the WITH clause and the DeleteStmt */
			WalkInnerWith(node, stmt->withClause, cstate);
			/* We're done examining the DeleteStmt */
			return false;
		}
		/* if no WITH clause, just fall through for normal processing */
	}
	else if (IsA(node, UpdateStmt))
	{
		UpdateStmt *stmt = (UpdateStmt *) node;

		if (stmt->withClause)
		{
			/* Examine the WITH clause and the UpdateStmt */
			WalkInnerWith(node, stmt->withClause, cstate);
			/* We're done examining the UpdateStmt */
			return false;
		}
		/* if no WITH clause, just fall through for normal processing */
	}
	else if (IsA(node, MergeStmt))
	{
		MergeStmt  *stmt = (MergeStmt *) node;

		if (stmt->withClause)
		{
			/* Examine the WITH clause and the MergeStmt */
			WalkInnerWith(node, stmt->withClause, cstate);
			/* We're done examining the MergeStmt */
			return false;
		}
		/* if no WITH clause, just fall through for normal processing */
	}
	else if (IsA(node, WithClause))
	{
		/*
		 * Prevent raw_expression_tree_walker from recursing directly into a
		 * WITH clause.  We need that to happen only under the control of the
		 * code above.
		 */
		return false;
	}
	return raw_expression_tree_walker(node,
									  makeDependencyGraphWalker,
									  cstate);
}

/*
 * makeDependencyGraphWalker's recursion into a statement having a WITH clause.
 *
 * This subroutine is concerned with updating the innerwiths list correctly
 * based on the visibility rules for CTE names.
 */
static void
WalkInnerWith(Node *stmt, WithClause *withClause, CteState *cstate)
{
	ListCell   *lc;

	if (withClause->recursive || withClause->ora_scope)
	{
		/*
		 * In the RECURSIVE case, all query names of the WITH are visible to
		 * all WITH items as well as the main query.  So push them all on,
		 * process, pop them all off.
		 */
		cstate->innerwiths = lcons(withClause->ctes, cstate->innerwiths);
		foreach(lc, withClause->ctes)
		{
			CommonTableExpr *cte = (CommonTableExpr *) lfirst(lc);

			(void) makeDependencyGraphWalker(cte->ctequery, cstate);
		}
		(void) raw_expression_tree_walker(stmt,
										  makeDependencyGraphWalker,
										  cstate);
		cstate->innerwiths = list_delete_first(cstate->innerwiths);
	}
	else
	{
		/*
		 * In the non-RECURSIVE case, query names are visible to the WITH
		 * items after them and to the main query.
		 */
		cstate->innerwiths = lcons(NIL, cstate->innerwiths);
		foreach(lc, withClause->ctes)
		{
			CommonTableExpr *cte = (CommonTableExpr *) lfirst(lc);
			ListCell   *cell1;

			(void) makeDependencyGraphWalker(cte->ctequery, cstate);
			/* note that recursion could mutate innerwiths list */
			cell1 = list_head(cstate->innerwiths);
			lfirst(cell1) = lappend((List *) lfirst(cell1), cte);
		}
		(void) raw_expression_tree_walker(stmt,
										  makeDependencyGraphWalker,
										  cstate);
		cstate->innerwiths = list_delete_first(cstate->innerwiths);
	}
}

/*
 * Sort by dependencies, using a standard topological sort operation
 */
static void
TopologicalSort(ParseState *pstate, CteItem *items, int numitems)
{
	int			i,
				j;

	/* for each position in sequence ... */
	for (i = 0; i < numitems; i++)
	{
		/* ... scan the remaining items to find one that has no dependencies */
		for (j = i; j < numitems; j++)
		{
			if (bms_is_empty(items[j].depends_on))
				break;
		}

		/* if we didn't find one, the dependency graph has a cycle */
		if (j >= numitems)
			ereport(ERROR,
					(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
					 errmsg("mutual recursion between WITH items is not implemented"),
					 parser_errposition(pstate, items[i].cte->location)));

		/*
		 * Found one.  Move it to front and remove it from every other item's
		 * dependencies.
		 */
		if (i != j)
		{
			CteItem		tmp;

			tmp = items[i];
			items[i] = items[j];
			items[j] = tmp;
		}

		/*
		 * Items up through i are known to have no dependencies left, so we
		 * can skip them in this loop.
		 */
		for (j = i + 1; j < numitems; j++)
		{
			items[j].depends_on = bms_del_member(items[j].depends_on,
												 items[i].id);
		}
	}
}


/*
 * Check that recursive queries are well-formed.
 */
static void
checkWellFormedRecursion(CteState *cstate)
{
	int			i;

	for (i = 0; i < cstate->numitems; i++)
	{
		CommonTableExpr *cte = cstate->items[i].cte;
		SelectStmt *stmt = (SelectStmt *) cte->ctequery;

		Assert(!IsA(stmt, Query));	/* not analyzed yet */

		/* Ignore items that weren't found to be recursive */
		if (!cte->cterecursive)
			continue;

		/* Must be a SELECT statement */
		if (!IsA(stmt, SelectStmt))
			ereport(ERROR,
					(errcode(ERRCODE_INVALID_RECURSION),
					 errmsg("recursive query \"%s\" must not contain data-modifying statements",
							cte->ctename),
					 parser_errposition(cstate->pstate, cte->location)));

		/* Must have top-level UNION */
		if (stmt->op != SETOP_UNION)
			ereport(ERROR,
					(errcode(ERRCODE_INVALID_RECURSION),
					 errmsg("recursive query \"%s\" does not have the form non-recursive-term UNION [ALL] recursive-term",
							cte->ctename),
					 parser_errposition(cstate->pstate, cte->location)));

		/*
		 * Really, we should insist that there not be a top-level WITH, since
		 * syntactically that would enclose the UNION.  However, we've not
		 * done so in the past and it's probably too late to change.  Settle
		 * for insisting that WITH not contain a self-reference.  Test this
		 * before examining the UNION arms, to avoid issuing confusing errors
		 * in such cases.
		 */
		if (stmt->withClause)
		{
			cstate->curitem = i;
			cstate->innerwiths = NIL;
			cstate->selfrefcount = 0;
			cstate->context = RECURSION_SUBLINK;
			checkWellFormedRecursionWalker((Node *) stmt->withClause->ctes,
										   cstate);
			Assert(cstate->innerwiths == NIL);
		}

		/*
		 * Disallow ORDER BY and similar decoration atop the UNION. These
		 * don't make sense because it's impossible to figure out what they
		 * mean when we have only part of the recursive query's results. (If
		 * we did allow them, we'd have to check for recursive references
		 * inside these subtrees.  As for WITH, we have to do this before
		 * examining the UNION arms, to avoid issuing confusing errors if
		 * there is a recursive reference here.)
		 */
		if (stmt->sortClause)
			ereport(ERROR,
					(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
					 errmsg("ORDER BY in a recursive query is not implemented"),
					 parser_errposition(cstate->pstate,
										exprLocation((Node *) stmt->sortClause))));
		if (stmt->limitOffset)
			ereport(ERROR,
					(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
					 errmsg("OFFSET in a recursive query is not implemented"),
					 parser_errposition(cstate->pstate,
										exprLocation(stmt->limitOffset))));
		if (stmt->limitCount)
			ereport(ERROR,
					(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
					 errmsg("LIMIT in a recursive query is not implemented"),
					 parser_errposition(cstate->pstate,
										exprLocation(stmt->limitCount))));
		if (stmt->lockingClause)
			ereport(ERROR,
					(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
					 errmsg("FOR UPDATE/SHARE in a recursive query is not implemented"),
					 parser_errposition(cstate->pstate,
										exprLocation((Node *) stmt->lockingClause))));

		/*
		 * Now we can get on with checking the UNION operands themselves.
		 *
		 * The left-hand operand mustn't contain a self-reference at all.
		 */
		cstate->curitem = i;
		cstate->innerwiths = NIL;
		cstate->selfrefcount = 0;
		cstate->context = RECURSION_NONRECURSIVETERM;
		checkWellFormedRecursionWalker((Node *) stmt->larg, cstate);
		Assert(cstate->innerwiths == NIL);

		/* Right-hand operand should contain one reference in a valid place */
		cstate->curitem = i;
		cstate->innerwiths = NIL;
		cstate->selfrefcount = 0;
		cstate->context = RECURSION_OK;
		checkWellFormedRecursionWalker((Node *) stmt->rarg, cstate);
		Assert(cstate->innerwiths == NIL);
		if (cstate->selfrefcount != 1)	/* shouldn't happen */
			elog(ERROR, "missing recursive reference");
	}
}

/*
 * Tree walker function to detect invalid self-references in a recursive query.
 */
static bool
checkWellFormedRecursionWalker(Node *node, CteState *cstate)
{
	RecursionContext save_context = cstate->context;

	if (node == NULL)
		return false;
	if (IsA(node, RangeVar))
	{
		RangeVar   *rv = (RangeVar *) node;

		if (rv->orainlineview)
			return checkWellFormedRecursionWalker(rv->orainlineview, cstate);

		/* If unqualified name, might be a CTE reference */
		if (!rv->schemaname)
		{
			ListCell   *lc;
			CommonTableExpr *mycte;

			/* ... but first see if it's captured by an inner WITH */
			foreach(lc, cstate->innerwiths)
			{
				List	   *withlist = (List *) lfirst(lc);
				ListCell   *lc2;

				foreach(lc2, withlist)
				{
					CommonTableExpr *cte = (CommonTableExpr *) lfirst(lc2);

					if (strcmp(rv->relname, cte->ctename) == 0)
						return false;	/* yes, so bail out */
				}
			}

			/* No, could be a reference to the query level we are working on */
			mycte = cstate->items[cstate->curitem].cte;
			if (strcmp(rv->relname, mycte->ctename) == 0)
			{
				/* Found a recursive reference to the active query */
				if (cstate->context != RECURSION_OK)
					ereport(ERROR,
							(errcode(ERRCODE_INVALID_RECURSION),
							 errmsg(recursion_errormsgs[cstate->context],
									mycte->ctename),
							 parser_errposition(cstate->pstate,
												rv->location)));
				/* Count references */
				if (++(cstate->selfrefcount) > 1)
					ereport(ERROR,
							(errcode(ERRCODE_INVALID_RECURSION),
							 errmsg("recursive reference to query \"%s\" must not appear more than once",
									mycte->ctename),
							 parser_errposition(cstate->pstate,
												rv->location)));
			}
		}
		return false;
	}
	if (IsA(node, SelectStmt))
	{
		SelectStmt *stmt = (SelectStmt *) node;
		ListCell   *lc;

		if (stmt->withClause)
		{
			if (stmt->withClause->recursive || stmt->withClause->ora_scope)
			{
				/*
				 * In the RECURSIVE case, all query names of the WITH are
				 * visible to all WITH items as well as the main query. So
				 * push them all on, process, pop them all off.  The same
				 * is true for Oracle, where a reference to a later query is
				 * an error.
				 */
				cstate->innerwiths = lcons(stmt->withClause->ctes,
										   cstate->innerwiths);
				foreach(lc, stmt->withClause->ctes)
				{
					CommonTableExpr *cte = (CommonTableExpr *) lfirst(lc);

					(void) checkWellFormedRecursionWalker(cte->ctequery, cstate);
				}
				checkWellFormedSelectStmt(stmt, cstate);
				cstate->innerwiths = list_delete_first(cstate->innerwiths);
			}
			else
			{
				/*
				 * In the non-RECURSIVE case, query names are visible to the
				 * WITH items after them and to the main query.
				 */
				cstate->innerwiths = lcons(NIL, cstate->innerwiths);
				foreach(lc, stmt->withClause->ctes)
				{
					CommonTableExpr *cte = (CommonTableExpr *) lfirst(lc);
					ListCell   *cell1;

					(void) checkWellFormedRecursionWalker(cte->ctequery, cstate);
					/* note that recursion could mutate innerwiths list */
					cell1 = list_head(cstate->innerwiths);
					lfirst(cell1) = lappend((List *) lfirst(cell1), cte);
				}
				checkWellFormedSelectStmt(stmt, cstate);
				cstate->innerwiths = list_delete_first(cstate->innerwiths);
			}
		}
		else
			checkWellFormedSelectStmt(stmt, cstate);
		/* We're done examining the SelectStmt */
		return false;
	}
	if (IsA(node, WithClause))
	{
		/*
		 * Prevent raw_expression_tree_walker from recursing directly into a
		 * WITH clause.  We need that to happen only under the control of the
		 * code above.
		 */
		return false;
	}
	if (IsA(node, JoinExpr))
	{
		JoinExpr   *j = (JoinExpr *) node;

		switch (j->jointype)
		{
			case JOIN_INNER:
				checkWellFormedRecursionWalker(j->larg, cstate);
				checkWellFormedRecursionWalker(j->rarg, cstate);
				checkWellFormedRecursionWalker(j->quals, cstate);
				break;
			case JOIN_LEFT:
				checkWellFormedRecursionWalker(j->larg, cstate);
				if (save_context == RECURSION_OK)
					cstate->context = RECURSION_OUTERJOIN;
				checkWellFormedRecursionWalker(j->rarg, cstate);
				cstate->context = save_context;
				checkWellFormedRecursionWalker(j->quals, cstate);
				break;
			case JOIN_FULL:
				if (save_context == RECURSION_OK)
					cstate->context = RECURSION_OUTERJOIN;
				checkWellFormedRecursionWalker(j->larg, cstate);
				checkWellFormedRecursionWalker(j->rarg, cstate);
				cstate->context = save_context;
				checkWellFormedRecursionWalker(j->quals, cstate);
				break;
			case JOIN_RIGHT:
				if (save_context == RECURSION_OK)
					cstate->context = RECURSION_OUTERJOIN;
				checkWellFormedRecursionWalker(j->larg, cstate);
				cstate->context = save_context;
				checkWellFormedRecursionWalker(j->rarg, cstate);
				checkWellFormedRecursionWalker(j->quals, cstate);
				break;
			default:
				elog(ERROR, "unrecognized join type: %d",
					 (int) j->jointype);
		}
		return false;
	}
	if (IsA(node, SubLink))
	{
		SubLink    *sl = (SubLink *) node;

		/*
		 * we intentionally override outer context, since subquery is
		 * independent
		 */
		cstate->context = RECURSION_SUBLINK;
		checkWellFormedRecursionWalker(sl->subselect, cstate);
		cstate->context = save_context;
		checkWellFormedRecursionWalker(sl->testexpr, cstate);
		return false;
	}
	return raw_expression_tree_walker(node,
									  checkWellFormedRecursionWalker,
									  cstate);
}

/*
 * subroutine for checkWellFormedRecursionWalker: process a SelectStmt
 * without worrying about its WITH clause
 */
static void
checkWellFormedSelectStmt(SelectStmt *stmt, CteState *cstate)
{
	RecursionContext save_context = cstate->context;

	if (save_context != RECURSION_OK)
	{
		/* just recurse without changing state */
		raw_expression_tree_walker((Node *) stmt,
								   checkWellFormedRecursionWalker,
								   cstate);
	}
	else
	{
		switch (stmt->op)
		{
			case SETOP_NONE:
			case SETOP_UNION:
				raw_expression_tree_walker((Node *) stmt,
										   checkWellFormedRecursionWalker,
										   cstate);
				break;
			case SETOP_INTERSECT:
				if (stmt->all)
					cstate->context = RECURSION_INTERSECT;
				checkWellFormedRecursionWalker((Node *) stmt->larg,
											   cstate);
				checkWellFormedRecursionWalker((Node *) stmt->rarg,
											   cstate);
				cstate->context = save_context;
				checkWellFormedRecursionWalker((Node *) stmt->sortClause,
											   cstate);
				checkWellFormedRecursionWalker((Node *) stmt->limitOffset,
											   cstate);
				checkWellFormedRecursionWalker((Node *) stmt->limitCount,
											   cstate);
				checkWellFormedRecursionWalker((Node *) stmt->lockingClause,
											   cstate);
				/* stmt->withClause is intentionally ignored here */
				break;
			case SETOP_EXCEPT:
				if (stmt->all)
					cstate->context = RECURSION_EXCEPT;
				checkWellFormedRecursionWalker((Node *) stmt->larg,
											   cstate);
				cstate->context = RECURSION_EXCEPT;
				checkWellFormedRecursionWalker((Node *) stmt->rarg,
											   cstate);
				cstate->context = save_context;
				checkWellFormedRecursionWalker((Node *) stmt->sortClause,
											   cstate);
				checkWellFormedRecursionWalker((Node *) stmt->limitOffset,
											   cstate);
				checkWellFormedRecursionWalker((Node *) stmt->limitCount,
											   cstate);
				checkWellFormedRecursionWalker((Node *) stmt->lockingClause,
											   cstate);
				/* stmt->withClause is intentionally ignored here */
				break;
			default:
				elog(ERROR, "unrecognized set op: %d",
					 (int) stmt->op);
		}
	}
}


/*
 * Find out whether a query of a WITH clause in Oracle's syntax is recursive,
 * and check its form.
 *
 * Within its own WITH query, a name always means the query, even if there is a
 * table with the same name.  Errors are those of Oracle.
 */
static void
checkOraRecursion(ParseState *pstate, List *ctes, int curitem)
{
	CommonTableExpr *cte = list_nth_node(CommonTableExpr, ctes, curitem);
	SelectStmt *stmt = (SelectStmt *) cte->ctequery;
	SelectStmt *branch;
	CteState	cstate = {0};
	int			later;
	int			lrefs,
				rrefs;

	/* Data-modifying queries are an extension of PostgreSQL. */
	if (!IsA(stmt, SelectStmt))
		return;

	cstate.pstate = pstate;
	cstate.numitems = list_length(ctes);
	cstate.items = palloc0_array(CteItem, cstate.numitems);
	cstate.curitem = curitem;
	foreach_node(CommonTableExpr, item, ctes)
	{
		int			i = foreach_current_index(item);

		cstate.items[i].cte = item;
		cstate.items[i].id = i;
	}

	(void) countOraSelfReferences((Node *) stmt, &cstate);

	/* Oracle doesn't look for a table if a later query has the name. */
	later = bms_next_member(cstate.items[curitem].depends_on, curitem);
	if (later >= 0)
		ereport(ERROR,
				(ora_errcode(32031),
				 errmsg("ORA-32031: illegal reference of a query name in WITH clause"),
				 errdetail("WITH query \"%s\" refers to \"%s\", which is defined later.",
						   cte->ctename, cstate.items[later].cte->ctename),
				 parser_errposition(pstate, cte->location)));

	if (!cte->cterecursive)
		return;
	cte->ora_recursive = true;

	if (cte->aliascolnames == NIL)
		ereport(ERROR,
				(ora_errcode(32039),
				 errmsg("ORA-32039: missing column alias list in recursive WITH clause element \"%s\"",
						cte->ctename),
				 errhint("If a table with this name is meant, qualify it with its schema."),
				 parser_errposition(pstate, cte->location)));
	if (stmt->op != SETOP_UNION || !stmt->all)
		ereport(ERROR,
				(ora_errcode(32040),
				 errmsg("ORA-32040: missing UNION ALL in recursive WITH clause element \"%s\"",
						cte->ctename),
				 parser_errposition(pstate, cte->location)));
	if (stmt->larg->op != SETOP_NONE || stmt->rarg->op != SETOP_NONE)
		ereport(ERROR,
				(ora_errcode(32041),
				 errmsg("ORA-32041: UNION ALL operation in recursive WITH clause element \"%s\" must have only two branches",
						cte->ctename),
				 errhint("Put the other set operations into a subquery in FROM."),
				 parser_errposition(pstate, cte->location)));

	lrefs = countOraSelfReferences((Node *) stmt->larg, &cstate);
	rrefs = countOraSelfReferences((Node *) stmt->rarg, &cstate);
	if (lrefs > 0 && rrefs > 0)
		ereport(ERROR,
				(ora_errcode(32043),
				 errmsg("ORA-32043: missing initialization branch in recursive WITH clause element \"%s\"",
						cte->ctename),
				 parser_errposition(pstate, cte->location)));

	/* The recursive branch may come first.  We want it to be the second. */
	if (lrefs > 0)
	{
		branch = stmt->larg;
		stmt->larg = stmt->rarg;
		stmt->rarg = branch;
	}
	branch = stmt->rarg;

	if (lrefs + rrefs > 1)
		ereport(ERROR,
				(ora_errcode(32490),
				 errmsg("ORA-32490: recursive query name referenced more than once in recursive branch of recursive WITH clause element \"%s\"",
						cte->ctename),
				 parser_errposition(pstate, cte->location)));
	if (countOraDirectReferences((Node *) branch->fromClause, cte->ctename) != 1 ||
		branch->limitCount || branch->limitOffset)
		ereport(ERROR,
				(ora_errcode(32042),
				 errmsg("ORA-32042: recursive WITH clause element \"%s\" must reference itself directly in one of the UNION ALL branches",
						cte->ctename),
				 parser_errposition(pstate, cte->location)));

	/* parseCheckAggregates() looks for aggregates */
	if (branch->distinctClause || branch->groupClause || branch->havingClause ||
		branch->connectBy)
		ereport(ERROR,
				(ora_errcode(32486),
				 errmsg("ORA-32486: unsupported operation in recursive branch of recursive WITH clause"),
				 errdetail("DISTINCT, GROUP BY, aggregate functions and CONNECT BY can't be used there."),
				 parser_errposition(pstate, cte->location)));
}

/*
 * Count the references to the current query in a tree.
 */
static int
countOraSelfReferences(Node *node, CteState *cstate)
{
	cstate->selfrefcount = 0;
	cstate->innerwiths = NIL;
	(void) makeDependencyGraphWalker(node, cstate);
	return cstate->selfrefcount;
}

/*
 * Count the references to the current query that are tables of a FROM list, and
 * not in a subquery.
 */
static int
countOraDirectReferences(Node *node, const char *name)
{
	int			count = 0;

	if (node == NULL)
		return 0;

	if (IsA(node, List))
	{
		foreach_ptr(Node, item, (List *) node)
			count += countOraDirectReferences(item, name);
	}
	else if (IsA(node, JoinExpr))
	{
		count += countOraDirectReferences(((JoinExpr *) node)->larg, name);
		count += countOraDirectReferences(((JoinExpr *) node)->rarg, name);
	}
	else if (IsA(node, RangeVar))
	{
		RangeVar   *rv = (RangeVar *) node;

		if (rv->schemaname == NULL && rv->orainlineview == NULL &&
			strcmp(rv->relname, name) == 0)
			count++;
	}
	return count;
}

/*
 * Is a relation on the side of an outer join that can be filled with NULLs?
 *
 * Returns -1 if it is not in the tree at all.
 */
static int
relation_is_nullable(Node *jtnode, int rtindex, bool nullable)
{
	int			result = -1;

	if (jtnode == NULL)
		return -1;
	if (IsA(jtnode, RangeTblRef))
		return ((RangeTblRef *) jtnode)->rtindex == rtindex ? nullable : -1;
	if (IsA(jtnode, FromExpr))
	{
		foreach_ptr(Node, item, ((FromExpr *) jtnode)->fromlist)
			result = Max(result, relation_is_nullable(item, rtindex, nullable));
	}
	else if (IsA(jtnode, JoinExpr))
	{
		JoinExpr   *j = (JoinExpr *) jtnode;

		result = relation_is_nullable(j->larg, rtindex,
									  nullable || j->jointype == JOIN_RIGHT ||
									  j->jointype == JOIN_FULL);
		result = Max(result,
					 relation_is_nullable(j->rarg, rtindex,
										  nullable || j->jointype == JOIN_LEFT ||
										  j->jointype == JOIN_FULL));
	}
	return result;
}

/* Context of findOraCycleColumns */
typedef struct
{
	int			rtindex;		/* of the recursive reference */
	int			numcols;
	Bitmapset  *cols;
} OraCycleContext;

/*
 * Find the columns of the recursive query that a condition contains, without
 * those in its subqueries.
 */
static bool
findOraCycleColumns(Node *node, void *context)
{
	OraCycleContext *cxt = (OraCycleContext *) context;

	if (node == NULL || IsA(node, Query))
		return false;
	if (IsA(node, Var))
	{
		Var		   *var = (Var *) node;

		if (var->varlevelsup == 0 && var->varno == cxt->rtindex)
		{
			if (var->varattno > 0)
				cxt->cols = bms_add_member(cxt->cols, var->varattno);
			else
				cxt->cols = bms_add_range(cxt->cols, 1, cxt->numcols);
		}
		return false;
	}
	return expression_tree_walker(node, findOraCycleColumns, context);
}

/* Collect the conditions of a join tree. */
static List *
get_join_quals(Node *jtnode, List *quals)
{
	if (jtnode == NULL)
		return quals;
	if (IsA(jtnode, FromExpr))
	{
		foreach_ptr(Node, item, ((FromExpr *) jtnode)->fromlist)
			quals = get_join_quals(item, quals);
		quals = lappend(quals, ((FromExpr *) jtnode)->quals);
	}
	else if (IsA(jtnode, JoinExpr))
	{
		JoinExpr   *j = (JoinExpr *) jtnode;

		quals = get_join_quals(j->larg, quals);
		quals = get_join_quals(j->rarg, quals);
		quals = lappend(quals, j->quals);
	}
	return quals;
}

/*
 * Transform a mark of Oracle's CYCLE clause.
 *
 * This is a string with one byte, where a digit may be written as a number, or
 * a boolean.
 */
static Node *
transformOraCycleMark(ParseState *pstate, Node *mark, int location)
{
	if (IsA(mark, A_Const) && !((A_Const *) mark)->isnull)
	{
		A_Const    *con = (A_Const *) mark;
		char		digit[2] = {0};
		char	   *str = NULL;

		if (IsA(&con->val, Boolean))
			return transformExpr(pstate, mark, EXPR_KIND_CYCLE_MARK);
		if (IsA(&con->val, String))
			str = strVal(&con->val);
		else if (IsA(&con->val, Integer) &&
				 intVal(&con->val) >= 0 && intVal(&con->val) <= 9)
		{
			digit[0] = '0' + intVal(&con->val);
			str = digit;
		}
		if (str && strlen(str) == 1)
			return (Node *) makeConst(ORAVARCHARBYTEOID, VARHDRSZ + 1,
									  DEFAULT_COLLATION_OID, -1,
									  PointerGetDatum(cstring_to_text(str)),
									  false, false);
	}

	ereport(ERROR,
			(ora_errcode(32047),
			 errmsg("ORA-32047: cycle mark value and non-cycle mark value must be one byte character string values or boolean constants"),
			 parser_errposition(pstate, location)));
	return NULL;				/* keep compiler quiet */
}

/*
 * Check a recursive query of Oracle after its parse analysis, together with
 * its SEARCH and CYCLE clauses, and find the columns for the detection of
 * loops.
 */
static void
finishOraRecursion(ParseState *pstate, CommonTableExpr *cte)
{
	Query	   *query = castNode(Query, cte->ctequery);
	SetOperationStmt *sos = castNode(SetOperationStmt, query->setOperations);
	Query	   *branch;
	CTESearchClause *search = cte->search_clause;
	CTECycleClause *cycle = cte->cycle_clause;
	OraCycleContext cxt = {0};
	int			attno;

	branch = rt_fetch(castNode(RangeTblRef, sos->rarg)->rtindex,
					  query->rtable)->subquery;
	foreach_node(RangeTblEntry, rte, branch->rtable)
	{
		if (rte->rtekind == RTE_CTE && rte->self_reference &&
			rte->ctelevelsup == 2 && strcmp(rte->ctename, cte->ctename) == 0)
			cxt.rtindex = foreach_current_index(rte) + 1;
	}
	if (cxt.rtindex == 0)
		elog(ERROR, "missing recursive reference");

	if (relation_is_nullable((Node *) branch->jointree, cxt.rtindex, false) != 0)
		ereport(ERROR,
				(ora_errcode(32487),
				 errmsg("ORA-32487: unsupported join in recursive WITH query"),
				 errdetail("WITH query \"%s\" can't be on the side of an outer join whose rows can be missing.",
						   cte->ctename),
				 parser_errposition(pstate, cte->location)));

	/* Without CYCLE, the columns in the conditions of the branch count. */
	cxt.numcols = list_length(cte->ctecolnames);
	if (cycle == NULL)
	{
		List	   *quals = get_join_quals((Node *) branch->jointree, NIL);

		(void) findOraCycleColumns(flatten_join_alias_vars(NULL, branch,
														   (Node *) quals),
								   &cxt);
	}
	attno = -1;
	while ((attno = bms_next_member(cxt.cols, attno)) >= 0)
		cte->ora_cycle_cols = lappend_int(cte->ora_cycle_cols, attno);

	if (search)
	{
		foreach_node(String, colname, search->search_col_list)
		{
			Oid			coltype;
			int			i;

			for (i = 0; i < cxt.numcols; i++)
			{
				if (equal(colname, list_nth(cte->ctecolnames, i)))
					break;
			}
			if (i >= cxt.numcols)
				ereport(ERROR,
						(ora_errcode(32489),
						 errmsg("ORA-32489: element in sort specification list of SEARCH clause did not appear in the column alias list of the WITH clause element"),
						 errdetail("There is no column \"%s\".", strVal(colname)),
						 parser_errposition(pstate, search->location)));

			/* complain now if the type can't be sorted */
			coltype = list_nth_oid(cte->ctecoltypes, i);
			get_sort_group_operators(coltype, true, false, false,
									 &coltype, NULL, NULL, NULL);
		}
		if (list_member(cte->ctecolnames, makeString(search->search_seq_column)))
			ereport(ERROR,
					(ora_errcode(32046),
					 errmsg("ORA-32046: sequence column name for SEARCH clause must not be part of the column alias list"),
					 parser_errposition(pstate, search->location)));
	}

	if (cycle)
	{
		if (cycle->cycle_path_column)
			ereport(ERROR,
					(errcode(ERRCODE_SYNTAX_ERROR),
					 errmsg("USING in a CYCLE clause needs WITH RECURSIVE"),
					 parser_errposition(pstate, cycle->location)));
		foreach_node(String, colname, cycle->cycle_col_list)
		{
			if (!list_member(cte->ctecolnames, colname))
				ereport(ERROR,
						(ora_errcode(32485),
						 errmsg("ORA-32485: element in cycle column list of CYCLE clause must appear in the column alias list of the WITH clause element"),
						 errdetail("There is no column \"%s\".", strVal(colname)),
						 parser_errposition(pstate, cycle->location)));
		}
		if (list_member(cte->ctecolnames, makeString(cycle->cycle_mark_column)))
			ereport(ERROR,
					(ora_errcode(32048),
					 errmsg("ORA-32048: cycle mark column name for CYCLE clause must not be part of the column alias list"),
					 parser_errposition(pstate, cycle->location)));
		if (search &&
			strcmp(search->search_seq_column, cycle->cycle_mark_column) == 0)
			ereport(ERROR,
					(ora_errcode(32482),
					 errmsg("ORA-32482: sequence column for SEARCH clause must be different from the cycle mark column for CYCLE clause"),
					 parser_errposition(pstate, cycle->location)));

		cycle->cycle_mark_value =
			transformOraCycleMark(pstate, cycle->cycle_mark_value,
								  cycle->location);
		cycle->cycle_mark_default =
			transformOraCycleMark(pstate, cycle->cycle_mark_default,
								  cycle->location);
		cycle->cycle_mark_type = exprType(cycle->cycle_mark_value);
		cycle->cycle_mark_typmod = exprTypmod(cycle->cycle_mark_value);
		cycle->cycle_mark_collation = exprCollation(cycle->cycle_mark_value);
		if (exprType(cycle->cycle_mark_default) != cycle->cycle_mark_type)
			ereport(ERROR,
					(ora_errcode(32047),
					 errmsg("ORA-32047: cycle mark value and non-cycle mark value must be one byte character string values or boolean constants"),
					 errdetail("They must both be strings or both be booleans."),
					 parser_errposition(pstate, cycle->location)));
		if (equal(cycle->cycle_mark_value, cycle->cycle_mark_default))
			ereport(ERROR,
					(ora_errcode(32481),
					 errmsg("ORA-32481: cycle value for CYCLE clause must be different from the non-cycle value"),
					 parser_errposition(pstate, cycle->location)));
	}
}
