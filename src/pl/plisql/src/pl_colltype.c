/*-------------------------------------------------------------------------
 *
 * pl_colltype.c
 *		Checks that a value of one collection type is not used as another
 *
 * In Oracle every declaration of a collection type makes a type of its own,
 * and a value of one isn't accepted for another, even if the elements are the
 * same (PLS-00382).  The SQL parser does this for the types made by CREATE
 * TYPE, which are types in the catalog; see different_collection_types() in
 * parse_coerce.c.  But it can't do it for the types that are declared in
 * PL/iSQL, because all it sees of these is the array type of the elements.
 * Therefore look at the analyzed query of an expression or statement before
 * it is used for the first time, and find out which declarations the values
 * come from.
 *
 * That is known for variables, elements, fields of records, constructors and
 * the results of functions.  Any other expression, such as the result of a
 * PostgreSQL function for arrays or a column of a subquery, is an array of
 * unknown origin and accepted, like other arrays.
 *
 * Portions Copyright (c) 2026, IvorySQL Global Development Team
 *
 * IDENTIFICATION
 *	  src/pl/plisql/src/pl_colltype.c
 *
 *-------------------------------------------------------------------------
 */

#include "postgres.h"

#include "access/htup_details.h"
#include "catalog/pg_proc.h"
#include "funcapi.h"
#include "nodes/nodeFuncs.h"
#include "parser/parse_package.h"
#include "utils/builtins.h"
#include "utils/fmgroids.h"
#include "utils/lsyscache.h"
#include "utils/plancache.h"
#include "utils/syscache.h"

#include "plisql.h"
#include "pl_package.h"
#include "pl_subproc_function.h"

/*
 * A call of a constructor in the expression that is being analyzed, or an
 * element of a collection or a field of an element that is a collection
 */
typedef struct CollConstructor
{
	int			location;
	const PLiSQL_tbl_type *tbltype;
	bool		is_element;
}			CollConstructor;

typedef struct CollTypeContext
{
	PLiSQL_execstate *estate;
	PLiSQL_expr *expr;
}			CollTypeContext;

static const PLiSQL_tbl_type *node_collection_type(Node *node,
												   CollTypeContext * context);
static bool check_walker(Node *node, CollTypeContext * context);

/*
 * Do both stand for the same declaration?
 */
bool
plisql_same_collection_type(const PLiSQL_tbl_type * a, const PLiSQL_tbl_type * b)
{
	if (a == b)
		return true;
	if (OidIsValid(a->schematypoid) || OidIsValid(b->schematypoid))
		return a->schematypoid == b->schematypoid;

	/* A package can have been compiled again since a was looked up. */
	return OidIsValid(a->row.pkgoid) && a->row.pkgoid == b->row.pkgoid &&
		strcmp(a->row.refname, b->row.refname) == 0;
}

static char *
collection_type_name(const PLiSQL_tbl_type * tbltype)
{
	if (OidIsValid(tbltype->schematypoid))
		return format_type_be(tbltype->schematypoid);
	return tbltype->row.refname;
}

/*
 * Complain unless a value of the one type can be used for the other.  Each can
 * be NULL if it is not known.
 */
void
plisql_check_collection_type(const PLiSQL_tbl_type * source,
							 const PLiSQL_tbl_type * target)
{
	if (source == NULL || target == NULL ||
		plisql_same_collection_type(source, target))
		return;

	ereport(ERROR,
			(errcode(ERRCODE_DATATYPE_MISMATCH),
			 errmsg("a value of collection type %s cannot be used as type %s",
					collection_type_name(source),
					collection_type_name(target)),
			 errdetail("Collection types are different even if their elements have the same type.")));
}

/*
 * The collection type of a variable or of a field of a record, or NULL.
 * datums is the array that the numbers in datum refer to.
 */
static PLiSQL_tbl_type *
datum_collection_type(PLiSQL_datum * datum, PLiSQL_datum * *datums)
{
	PLiSQL_type *type = plisql_datum_type(datum, datums);

	return type != NULL ? type->tbltype : NULL;
}

/*
 * Remember what the results of expr are assigned to: a single variable or
 * record field, or a list of them or a record for the columns of a query.
 */
void
plisql_set_collection_target(PLiSQL_expr * expr, PLiSQL_datum * target,
							 PLiSQL_datum * *datums)
{
	List	   *types = NIL;
	bool		found = false;

	if (target->dtype == PLISQL_DTYPE_ROW)
	{
		PLiSQL_row *row = (PLiSQL_row *) target;

		for (int i = 0; i < row->nfields; i++)
			types = lappend(types, datum_collection_type(datums[row->varnos[i]],
														 datums));
	}
	else if (target->dtype == PLISQL_DTYPE_REC)
	{
		PLiSQL_rec *rec = (PLiSQL_rec *) target;

		if (rec->datatype != NULL && rec->datatype->rectype != NULL)
		{
			PLiSQL_row *rectype = rec->datatype->rectype;

			for (int i = 0; i < rectype->nfields; i++)
				types = lappend(types, rectype->fieldtypes[i]->tbltype);
		}
	}
	else
		types = list_make1(datum_collection_type(target, datums));

	foreach_ptr(PLiSQL_tbl_type, type, types)
		found |= (type != NULL);
	expr->target_tbltypes = found ? types : NIL;
}

static void
note_collection_type(ParseState *pstate, const PLiSQL_tbl_type * tbltype,
					 int location, bool is_element)
{
	PLiSQL_expr *expr = (PLiSQL_expr *) pstate->p_ref_hook_state;
	CollConstructor *new;
	MemoryContext oldcontext;

	/* When a plan is made again there is no need for another check. */
	if (expr->plan != NULL || location < 0)
		return;

	/* the list is freed along with the plan that isn't saved yet */
	oldcontext = MemoryContextSwitchTo(expr->constructor_cxt);
	new = palloc_object(CollConstructor);
	new->location = location;

	/* the description of a schema type was only made for this analysis */
	new->tbltype = OidIsValid(tbltype->schematypoid) ?
		plisql_schema_collection_type(tbltype->schematypoid) : tbltype;
	new->is_element = is_element;
	expr->constructors = lappend(expr->constructors, new);
	MemoryContextSwitchTo(oldcontext);
}

/*
 * Remember the type of a constructor call.  The function that replaces the
 * constructor only returns an array.
 */
void
plisql_note_collection_constructor(ParseState *pstate,
								   const PLiSQL_tbl_type * tbltype)
{
	note_collection_type(pstate, tbltype, pstate->p_subprocfunc_location, false);
}

/*
 * The same for an element or field.  Its value has to be a function call or a
 * RelabelType with this location.
 */
void
plisql_note_collection_element(ParseState *pstate,
							   const PLiSQL_tbl_type * tbltype, int location)
{
	note_collection_type(pstate, tbltype, location, true);
}

static const CollConstructor *
find_collection_note(CollTypeContext * context, int location)
{
	if (location >= 0)
	{
		foreach_ptr(CollConstructor, constructor, context->expr->constructors)
		{
			if (constructor->location == location)
				return constructor;
		}
	}
	return NULL;
}

/*
 * The declaration of the parameter argno (from 0) of a function, or of its
 * result if argno is -1; NULL if that isn't a collection type
 */
static const PLiSQL_tbl_type *
function_collection_type(FuncExpr *func, int argno)
{
	HeapTuple	tup;
	char	  **argtypenames = NULL;
	char	   *rettypename = NULL;
	char	   *name;
	Oid			typid;
	const PLiSQL_tbl_type *result = NULL;

	if (!FUNC_EXPR_FROM_PG_PROC(func->function_from))
	{
		PLiSQL_function *parent = (PLiSQL_function *) func->parent_func;
		PLiSQL_subproc_function *subproc;
		PLiSQL_type *type;

		if (func->function_from == FUNC_FROM_WITH_CLAUSE || parent == NULL ||
			func->funcid >= parent->nsubprocfuncs)
			return NULL;
		subproc = parent->subprocfuncs[func->funcid];
		if (argno < 0)
			type = subproc->noutargs == 0 ? subproc->rettype : NULL;
		else if (argno < list_length(subproc->arg))
			type = ((PLiSQL_function_argitem *) list_nth(subproc->arg, argno))->type;
		else
			type = NULL;
		return type != NULL ? type->tbltype : NULL;
	}

	tup = SearchSysCache1(PROCOID, ObjectIdGetDatum(func->funcid));
	if (!HeapTupleIsValid(tup))
		elog(ERROR, "cache lookup failed for function %u", func->funcid);

	get_func_typename_info(tup, &argtypenames, &rettypename);
	if (argno < 0)
	{
		typid = func->funcresulttype;
		name = rettypename;
	}
	else if (argno < ((Form_pg_proc) GETSTRUCT(tup))->pronargs)
	{
		typid = ((Form_pg_proc) GETSTRUCT(tup))->proargtypes.values[argno];
		name = argtypenames != NULL ? argtypenames[argno] : NULL;
	}
	else
	{
		typid = InvalidOid;
		name = NULL;
	}

	if (name != NULL && name[0] != '\0')
	{
		TypeName   *tname = (TypeName *) stringToNode(name);

		/* the type of a variable isn't worth the effort */
		if (!tname->pct_type && !tname->row_type)
		{
			PkgType    *pkgtype = LookupPkgTypeByTypename(tname, true);

			if (pkgtype != NULL && pkgtype->value != NULL)
				result = ((PLiSQL_type *) pkgtype->value)->tbltype;
		}
	}
	else if (OidIsValid(typid))
		result = plisql_schema_collection_type(typid);

	ReleaseSysCache(tup);
	return result;
}

/*
 * The declaration that is common to some expressions, or NULL if none of them
 * has a known one.  Two different ones are an error.
 */
static const PLiSQL_tbl_type *
common_collection_type(List *nodes, CollTypeContext * context)
{
	const PLiSQL_tbl_type *result = NULL;

	foreach_ptr(Node, node, nodes)
	{
		const PLiSQL_tbl_type *type;

		if (node == NULL || !type_is_array_domain(exprType(node)))
			continue;
		type = node_collection_type(node, context);
		if (result == NULL)
			result = type;
		else
			plisql_check_collection_type(type, result);
	}
	return result;
}

/*
 * The declaration that the value of an expression comes from, or NULL
 */
static const PLiSQL_tbl_type *
node_collection_type(Node *node, CollTypeContext * context)
{
	PLiSQL_expr *expr = context->expr;

	node = strip_implicit_coercions(node);

	if (node != NULL && IsA(node, NamedArgExpr))
		node = strip_implicit_coercions((Node *) ((NamedArgExpr *) node)->arg);
	if (node == NULL)
		return NULL;

	if (IsA(node, Param) && ((Param *) node)->paramkind == PARAM_EXTERN)
	{
		int			dno = ((Param *) node)->paramid - 1;

		if (expr->coll_param_base > 0 && dno >= expr->coll_param_base)
			dno -= expr->coll_param_base;
		if (dno < 0 || dno >= context->estate->ndatums)
			return NULL;
		return datum_collection_type(context->estate->datums[dno],
									 context->estate->datums);
	}

	if (IsA(node, CoalesceExpr))
		return common_collection_type(((CoalesceExpr *) node)->args, context);

	if (IsA(node, CaseExpr))
	{
		List	   *results = list_make1(((CaseExpr *) node)->defresult);

		foreach_node(CaseWhen, when, ((CaseExpr *) node)->args)
			results = lappend(results, when->result);
		return common_collection_type(results, context);
	}

	if (IsA(node, RelabelType))
	{
		const CollConstructor *note;

		note = find_collection_note(context, ((RelabelType *) node)->location);
		if (note != NULL && note->is_element)
			return note->tbltype;
	}

	if (IsA(node, FuncExpr))
	{
		FuncExpr   *func = (FuncExpr *) node;
		const CollConstructor *note = find_collection_note(context, func->location);

		if (note != NULL)
			return note->tbltype;

		/* check_arguments() makes sure that both operands have the same */
		if (func->funcid == F_ORA_MULTISET_OP &&
			FUNC_EXPR_FROM_PG_PROC(func->function_from) &&
			get_typcollkind(func->funcresulttype) == TYPCOLL_NONE)
			return common_collection_type(list_copy_head(func->args, 2), context);

		return function_collection_type(func, -1);
	}

	return plisql_schema_collection_type(exprType(node));
}

/*
 * The type of a value, as far as it is known, or NULL if it is neither a
 * collection nor a record.
 */
PLiSQL_type *
plisql_value_type(ParseState *pstate, Node *node)
{
	PLiSQL_expr *expr = (PLiSQL_expr *) pstate->p_ref_hook_state;
	Oid			typid = exprType(node);
	CollTypeContext context;
	const PLiSQL_tbl_type *tbltype = NULL;

	context.estate = expr->func->cur_estate;
	context.expr = expr;
	if (type_is_array_domain(typid))
		tbltype = node_collection_type(node, &context);
	if (tbltype != NULL)
		return plisql_build_tbl_datatype(unconstify(PLiSQL_tbl_type *, tbltype));
	if (OidIsValid(get_element_type(typid)) || type_is_rowtype(typid))
		return plisql_build_datatype(typid, exprTypmod(node),
									 exprCollation(node), NULL);
	return NULL;
}

/*
 * Parser hook for a value that is compared
 */
bool
plisql_is_nested_table(ParseState *pstate, Node *node)
{
	PLiSQL_expr *expr = (PLiSQL_expr *) pstate->p_ref_hook_state;
	CollTypeContext context;
	const PLiSQL_tbl_type *tbltype;

	context.estate = expr->func->cur_estate;
	context.expr = expr;
	tbltype = node_collection_type(node, &context);
	if (tbltype == NULL)
		return false;
	if (PLISQL_TBL_IS_ASSOC(tbltype->tbl_kind))
		ereport(ERROR,
				(errcode(ERRCODE_UNDEFINED_FUNCTION),
				 errmsg("associative arrays cannot be compared"),
				 parser_errposition(pstate, exprLocation(node))));
	return tbltype->tbl_kind == PLISQL_TBL_NESTED_TABLE;
}

static bool
parameter_is_polymorphic(Oid funcid, int paramno)
{
	Oid		   *argtypes;
	int			nargs;
	bool		result;

	(void) get_func_signature(funcid, &argtypes, &nargs);
	result = paramno < nargs && IsPolymorphicType(argtypes[paramno]);
	pfree(argtypes);

	return result;
}

/*
 * Check the arguments in the call of a function.
 */
static void
check_arguments(FuncExpr *func, CollTypeContext * context)
{
	int			argno = 0;
	List	   *polymorphic = NIL;
	const CollConstructor *note = find_collection_note(context, func->location);

	/* a constructor whose elements are collections */
	if (note != NULL && !note->is_element && note->tbltype->elemtype != NULL &&
		note->tbltype->elemtype->tbltype != NULL)
	{
		List	   *args = func->args;

		if (list_length(args) == 1 && IsA(linitial(args), ArrayExpr))
			args = ((ArrayExpr *) linitial(args))->elements;
		foreach_ptr(Node, arg, args)
		{
			if (IsA(arg, FuncExpr) &&
				func_expr_proc_oid((FuncExpr *) arg) == F_PLISQL_COLL_FROM_ARRAY_INTERNAL)
				arg = linitial(((FuncExpr *) arg)->args);
			if (type_is_array_domain(exprType(arg)))
				plisql_check_collection_type(node_collection_type(arg, context),
											 note->tbltype->elemtype->tbltype);
		}
		return;
	}

	foreach_ptr(Node, arg, func->args)
	{
		const PLiSQL_tbl_type *source = NULL;
		int			paramno = IsA(arg, NamedArgExpr) ?
			((NamedArgExpr *) arg)->argnumber : argno;

		/* quickly skip arguments that aren't collections */
		if (type_is_array_domain(exprType(arg)))
			source = node_collection_type(arg, context);
		if (source != NULL)
		{
			plisql_check_collection_type(source,
										 function_collection_type(func, paramno));
			if (FUNC_EXPR_FROM_PG_PROC(func->function_from) &&
				parameter_is_polymorphic(func->funcid, paramno))
				polymorphic = lappend(polymorphic, arg);
		}
		argno++;
	}

	/* such as those of MULTISET UNION */
	(void) common_collection_type(polymorphic, context);
}

static bool
check_walker(Node *node, CollTypeContext * context)
{
	if (node == NULL)
		return false;

	if (IsA(node, Query))
	{
		Query	   *query = (Query *) node;

		if (query->commandType == CMD_UTILITY)
		{
			if (query->utilityStmt != NULL && IsA(query->utilityStmt, CallStmt))
			{
				CallStmt   *call = (CallStmt *) query->utilityStmt;

				if (check_walker((Node *) call->funcexpr, context))
					return true;
				return check_walker((Node *) call->outargs, context);
			}
			return false;
		}
		return query_tree_walker(query, check_walker, context, 0);
	}

	if (IsA(node, FuncExpr))
		check_arguments((FuncExpr *) node, context);
	else if (IsA(node, OpExpr))
		(void) common_collection_type(((OpExpr *) node)->args, context);
	else if (IsA(node, CaseExpr) || IsA(node, CoalesceExpr))
		(void) node_collection_type(node, context);
	else if (IsA(node, CoerceToDomain) &&
			 ((CoerceToDomain *) node)->coercionformat == COERCE_IMPLICIT_CAST)
	{
		CoerceToDomain *coerce = (CoerceToDomain *) node;

		/* a schema type: a column, an attribute or a parameter */
		if (get_typcollkind(coerce->resulttype) != TYPCOLL_NONE)
			plisql_check_collection_type(node_collection_type((Node *) coerce->arg,
															  context),
										 plisql_schema_collection_type(coerce->resulttype));
	}

	return expression_tree_walker(node, check_walker, context);
}

/*
 * Check the uses of collections in a query that has just been analyzed, and
 * its result if that is assigned to something.
 */
void
plisql_check_collection_types(PLiSQL_execstate * estate, PLiSQL_expr * expr,
							  SPIPlanPtr plan)
{
	CollTypeContext context;

	context.estate = estate;
	context.expr = expr;

	foreach_ptr(CachedPlanSource, source, SPI_plan_get_plan_sources(plan))
	{
		foreach_node(Query, query, source->query_list)
		{
			List	   *results;
			ListCell   *lt;
			ListCell   *lr;

			(void) check_walker((Node *) query, &context);

			results = query->commandType == CMD_SELECT ?
				query->targetList : query->returningList;
			forboth(lt, expr->target_tbltypes, lr, results)
			{
				PLiSQL_tbl_type *target = lfirst(lt);
				Node	   *value = (Node *) lfirst_node(TargetEntry, lr)->expr;

				if (target != NULL && type_is_array_domain(exprType(value)))
					plisql_check_collection_type(node_collection_type(value,
																	  &context),
												 target);
			}
		}
	}
}
