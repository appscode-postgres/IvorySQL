/*-------------------------------------------------------------------------
 *
 * ora_compare.c
 *	  Compare strings by NLS_SORT, if NLS_COMP is LINGUISTIC
 *
 * As in ora_sort.c, the collation of the database stays, and comparisons in a
 * copy of the query for the planner are replaced by those of keys: a = b
 * becomes _ora_sort_key(a, sort) = _ora_sort_key(b, sort).
 *
 * Only the statements of the user change.  The server's own queries, such as
 * the checks of foreign keys, have CURSOR_OPT_ORA_BINARY, and indexes,
 * constraints and partitions never get here.
 *
 * The keys that indexes have are cut at 2000 bytes, so two long strings can have
 * the same one.  Comparisons must not find them equal, so they use whole keys.
 * If there is an index that can help to find equal strings, they compare the keys
 * that it has, and then the whole ones if the strings can be that long.
 *
 * Copyright (c) 2026, PostgreSQL Global Development Group
 *
 * IDENTIFICATION
 *	  src/backend/utils/adt/ora_compare.c
 *
 *-------------------------------------------------------------------------
 */
#include "postgres.h"

#include "access/genam.h"
#include "access/relation.h"
#include "catalog/pg_aggregate.h"
#include "catalog/pg_collation.h"
#include "catalog/pg_namespace.h"
#include "catalog/pg_type.h"
#include "nodes/makefuncs.h"
#include "nodes/nodeFuncs.h"
#include "optimizer/clauses.h"
#include "optimizer/optimizer.h"
#include "optimizer/tlist.h"
#include "parser/parse_coerce.h"
#include "parser/parse_func.h"
#include "parser/parse_oper.h"
#include "parser/parsetree.h"
#include "utils/builtins.h"
#include "utils/fmgroids.h"
#include "utils/fmgrprotos.h"
#include "utils/formatting.h"
#include "utils/lsyscache.h"
#include "utils/ora_nls.h"
#include "utils/rel.h"
#include "utils/relcache.h"
#include "utils/typcache.h"
#include "varatt.h"

/* The functions of ivorysql_ora that compute keys */
#define INDEX_KEY	"_ora_sort_key"
#define WHOLE_KEY	"_ora_whole_key"
#define SAME_STRING	"_ora_same_string"

/*
 * Strings with up to this number of bytes have a whole key in an index, whatever
 * characters they have
 */
#define MAX_SHORT_STRING	80

static bool is_like(Oid opno, bool *negated);
static Node *string_to_text(Node *arg);
static Oid	key_type(Oid type);
static Node *relabel(Node *expr, Oid type, int32 typmod, Oid collation);
static Node *sort_const(OraSort sort);

pg_noreturn static void
not_supported(const char *what)
{
	ereport(ERROR,
			(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
			 errmsg("%s is not supported with NLS_COMP = LINGUISTIC and this NLS_SORT", what),
			 errhint("Use ALTER SESSION SET NLS_COMP = BINARY, or the function NLSSORT.")));
}

/*
 * Are different strings never equal in this sort?  In those of
 * nls_sort_rules.txt each letter has an accent and case of its own.  BENGALI has
 * two ways to write some of them, and some sorts treat ß as ss.
 */
bool
ora_sort_is_exact(OraSort sort)
{
	return sort > ORA_SORT_BINARY && sort < ORA_SORT_FIRST_UCA &&
		sort != ORA_SORT_BENGALI &&
		!(sort >= ORA_SORT_FIRST_SHARP_S && sort <= ORA_SORT_LAST_SHARP_S);
}

/* Do NLS_UPPER, NLS_LOWER and NLS_INITCAP have rules of their own in this sort? */
bool
ora_sort_has_case_rules(OraSort sort)
{
	sort = ORA_SORT_NUMBER(sort);
	return sort == ORA_SORT_XDUTCH || sort == ORA_SORT_XAZERBAIJANI ||
		(sort >= ORA_SORT_FIRST_SHARP_S && sort <= ORA_SORT_LAST_SHARP_S);
}

/* Strings, also LOBs, unless they have another collation */
static bool
is_string(Node *expr)
{
	return TypeCategory(exprType(expr)) == TYPCATEGORY_STRING &&
		exprCollation(expr) == DEFAULT_COLLATION_OID &&
		!IsA(expr, CollateExpr);
}

pg_noreturn void
ora_old_extension(void)
{
	ereport(ERROR,
			(errcode(ERRCODE_OBJECT_NOT_IN_PREREQUISITE_STATE),
			 errmsg("this NLS_SORT or NLS_COMP needs a newer version of the extension \"%s\"",
					"ivorysql_ora"),
			 errhint("Use ALTER EXTENSION ivorysql_ora UPDATE.")));
}

static Node *
string_key(const char *function, Node *arg, OraSort sort)
{
	Node	   *result = ora_string_function_expr(function, arg, sort);

	if (result == NULL)
		ora_old_extension();
	return result;
}

static bool
has_key_function(Node *node, void *context)
{
	if (node == NULL)
		return false;
	if (IsA(node, FuncExpr))
	{
		Oid			funcid = ((FuncExpr *) node)->funcid;

		/* There is one for each type of CHAR, too */
		if (ora_is_sort_key_function(funcid) &&
			strcmp(get_func_name(funcid), INDEX_KEY) == 0)
			return true;
	}
	return expression_tree_walker(node, has_key_function, context);
}

/* Does a table have an index on keys? */
static bool
table_has_key_index(Oid relid)
{
	Relation	rel = relation_open(relid, AccessShareLock);
	bool		result = false;

	if (rel->rd_rel->relhasindex)
	{
		foreach_oid(indexoid, RelationGetIndexList(rel))
		{
			Relation	index = index_open(indexoid, AccessShareLock);

			result = has_key_function((Node *) RelationGetIndexExpressions(index), NULL);
			index_close(index, AccessShareLock);
			if (result)
				break;
		}
	}
	relation_close(rel, AccessShareLock);
	return result;
}

/* The columns of an expression, also those of outer queries */
static bool
find_vars(Node *node, List **vars)
{
	if (node == NULL)
		return false;
	if (IsA(node, Var))
		*vars = lappend(*vars, node);
	return expression_tree_walker(node, find_vars, vars);
}

/*
 * Can an index on keys help to find this expression?  It is enough that one of
 * its tables has any.  "queries" are those that it is in, the innermost first.
 */
static bool
has_key_index(Node *expr, List *queries)
{
	List	   *vars = NIL;

	(void) find_vars(expr, &vars);
	foreach_node(Var, var, vars)
	{
		Query	   *query;
		RangeTblEntry *rte;
		List	   *outer;
		Node	   *source = NULL;

		if (var->varlevelsup >= list_length(queries) || var->varattno <= 0)
			continue;
		query = list_nth_node(Query, queries, var->varlevelsup);
		if (IS_SPECIAL_VARNO(var->varno) || var->varno > list_length(query->rtable))
			continue;
		rte = rt_fetch(var->varno, query->rtable);
		outer = list_copy_tail(queries, var->varlevelsup);

		switch (rte->rtekind)
		{
			case RTE_RELATION:
				if (table_has_key_index(rte->relid))
					return true;
				break;
			case RTE_SUBQUERY:
				if (rte->subquery != NULL)
				{
					TargetEntry *tle = get_tle_by_resno(rte->subquery->targetList,
														var->varattno);

					if (tle != NULL &&
						has_key_index((Node *) tle->expr, lcons(rte->subquery, outer)))
						return true;
				}
				break;
			case RTE_JOIN:
				if (var->varattno <= list_length(rte->joinaliasvars))
					source = list_nth(rte->joinaliasvars, var->varattno - 1);
				break;
			case RTE_GROUP:
				if (var->varattno <= list_length(rte->groupexprs))
					source = list_nth(rte->groupexprs, var->varattno - 1);
				break;
			default:
				break;
		}
		if (source != NULL && has_key_index(source, outer))
			return true;
	}
	return false;
}

/*
 * What does an operator say about the order of two strings?  COMPARE_INVALID if
 * it does something else, or compares them by another collation.
 */
static CompareType
string_comparison(Oid opno, Oid collation, Node *left, Node *right)
{
	Oid			lefttype;
	Oid			righttype;
	TypeCacheEntry *typcache;

	if (collation != DEFAULT_COLLATION_OID || !is_string(left) ||
		(right != NULL && !is_string(right)))
		return COMPARE_INVALID;
	op_input_types(opno, &lefttype, &righttype);
	typcache = lookup_type_cache(lefttype, TYPECACHE_BTREE_OPFAMILY);
	foreach_ptr(OpIndexInterpretation, meaning, get_op_index_interpretation(opno))
	{
		if (meaning->opfamily_id == typcache->btree_opf)
			return meaning->cmptype;
	}
	return COMPARE_INVALID;
}

/* The same operator for keys */
static Oid
key_operator(CompareType cmptype, Oid *opfamily)
{
	TypeCacheEntry *typcache = lookup_type_cache(RAWOID, TYPECACHE_BTREE_OPFAMILY);
	Oid			type = typcache->btree_opintype;
	Oid			result;

	result = get_opfamily_member_for_cmptype(typcache->btree_opf, type, type,
											 cmptype == COMPARE_NE ? COMPARE_EQ : cmptype);
	if (cmptype == COMPARE_NE)
		result = get_negator(result);
	if (!OidIsValid(result))
		elog(ERROR, "missing operator %d for keys of strings", (int) cmptype);
	if (opfamily != NULL)
		*opfamily = typcache->btree_opf;
	return result;
}

/* Is BINARY_CI or BINARY_AI the sort?  Their keys are always whole. */
static bool
is_binary_sort(OraSort sort)
{
	return ORA_SORT_NUMBER(sort) == ORA_SORT_BINARY;
}

/* Can't this string be longer than MAX_SHORT_STRING bytes? */
static bool
is_short(Node *expr)
{
	int32		typmod;
	int64		max;

	if (IsA(expr, Const) && !((Const *) expr)->constisnull)
		return VARSIZE_ANY_EXHDR(DatumGetPointer(((Const *) expr)->constvalue)) <= MAX_SHORT_STRING;

	/* The parser labels the operands with the type of the operator */
	while (IsA(expr, RelabelType))
		expr = (Node *) ((RelabelType *) expr)->arg;

	typmod = exprTypmod(expr);
	if (typmod < VARHDRSZ)
		return false;
	max = typmod - VARHDRSZ;
	switch (getBaseType(exprType(expr)))
	{
		case ORACHARBYTEOID:
		case ORAVARCHARBYTEOID:
			break;
		case ORACHARCHAROID:
		case ORAVARCHARCHAROID:
		case BPCHAROID:
		case VARCHAROID:
			max *= pg_encoding_max_length(GetDatabaseEncoding());
			break;
		default:
			return false;
	}
	return max <= MAX_SHORT_STRING;
}

/*
 * The string of which string_key() makes the key, as TEXT: without the blanks at
 * the end if it is a CHAR, and with them if it is another type.
 */
static Node *
string_of_key(Node *arg, OraSort sort)
{
	FuncExpr   *key = castNode(FuncExpr, string_key(WHOLE_KEY, arg, sort));
	Node	   *string = copyObject(linitial(key->args));

	if (key_type(exprType(string)) == TEXTOID)
		return string_to_text(string);
	return (Node *) makeFuncExpr(F_TEXT_BPCHAR, TEXTOID,
								 list_make1(relabel(string, BPCHAROID, -1,
													exprCollation(string))),
								 exprCollation(string), exprCollation(string),
								 COERCE_IMPLICIT_CAST);
}

static Node *
make_key_comparison(Node *node, const char *key, Node *left, Node *right,
					CompareType cmptype, OraSort sort)
{
	OpExpr	   *result = makeNode(OpExpr);

	*result = *(OpExpr *) node;
	result->opno = key_operator(cmptype, NULL);
	result->opfuncid = get_opcode(result->opno);
	result->inputcollid = InvalidOid;
	result->args = list_make2(string_key(key, left, sort), string_key(key, right, sort));
	return (Node *) result;
}

/* =, <, IS DISTINCT FROM and the like */
static Node *
compare_by_keys(Node *node, CompareType cmptype, OraCompareContext *context)
{
	OpExpr	   *op = (OpExpr *) node;
	Node	   *left = linitial(op->args);
	Node	   *right = lsecond(op->args);
	Node	   *result;

	if (is_binary_sort(context->sort))
		return make_key_comparison(node, INDEX_KEY, left, right, cmptype, context->sort);
	if (cmptype != COMPARE_EQ || !IsA(node, OpExpr) ||
		contain_volatile_functions(left) || contain_volatile_functions(right) ||
		!(has_key_index(left, context->queries) || has_key_index(right, context->queries)))
		return make_key_comparison(node, WHOLE_KEY, left, right, cmptype, context->sort);

	result = make_key_comparison(node, INDEX_KEY, left, right, cmptype, context->sort);
	if (!is_short(left) && !is_short(right))
	{
		Oid			argtypes[3] = {TEXTOID, TEXTOID, INT4OID};
		Oid			funcid = LookupFuncName(list_make2(makeString("sys"),
													   makeString(SAME_STRING)),
											3, argtypes, false);

		result = make_and_qual(result,
							   (Node *) makeFuncExpr(funcid, BOOLOID,
													 list_make3(string_of_key(left, context->sort),
																string_of_key(right, context->sort),
																sort_const(context->sort)),
													 InvalidOid, InvalidOid,
													 COERCE_EXPLICIT_CALL));
	}
	return result;
}

/* NULLIF returns its first argument, not the key of it */
static Node *
nullif_by_keys(NullIfExpr *expr, CompareType cmptype, OraCompareContext *context)
{
	OpExpr	   *op = makeNode(OpExpr);
	CaseExpr   *result = makeNode(CaseExpr);
	CaseWhen   *when = makeNode(CaseWhen);
	Node	   *arg = linitial(expr->args);

	/* It's computed twice */
	if (contain_volatile_functions(arg))
		not_supported("NULLIF of a volatile expression");

	*op = *(OpExpr *) expr;
	NodeSetTag(op, T_OpExpr);
	op->opresulttype = BOOLOID;
	op->opcollid = InvalidOid;
	when->expr = (Expr *) make_key_comparison((Node *) op, WHOLE_KEY, arg, lsecond(expr->args),
											  cmptype, context->sort);
	when->result = (Expr *) makeNullConst(expr->opresulttype, -1, expr->opcollid);
	when->location = expr->location;
	result->casetype = expr->opresulttype;
	result->casecollid = expr->opcollid;
	result->args = list_make1(when);
	result->defresult = (Expr *) copyObject(arg);
	result->location = expr->location;
	if (exprType((Node *) result->defresult) != result->casetype)
		result->defresult = (Expr *) makeRelabelType(result->defresult, result->casetype, -1,
													 result->casecollid,
													 COERCE_IMPLICIT_CAST);
	return (Node *) result;
}

/* The keys of all strings in an array */
static Node *
array_keys(Node *list, Oid type, const char *key, OraSort sort)
{
	ArrayCoerceExpr *result;
	CaseTestExpr *element;

	if (IsA(list, ArrayExpr) && !((ArrayExpr *) list)->multidims)
	{
		ArrayExpr  *array = makeNode(ArrayExpr);

		*array = *(ArrayExpr *) list;
		array->array_typeid = get_array_type(RAWOID);
		array->array_collid = InvalidOid;
		array->element_typeid = RAWOID;
		array->elements = NIL;
		foreach_ptr(Node, string, ((ArrayExpr *) list)->elements)
			array->elements = lappend(array->elements, string_key(key, string, sort));
		return (Node *) array;
	}

	result = makeNode(ArrayCoerceExpr);
	element = makeNode(CaseTestExpr);
	element->typeId = type;
	element->typeMod = -1;
	element->collation = DEFAULT_COLLATION_OID;
	result->arg = (Expr *) list;
	result->elemexpr = (Expr *) string_key(key, (Node *) element, sort);
	result->resulttype = get_array_type(RAWOID);
	result->resulttypmod = -1;
	result->coerceformat = COERCE_IMPLICIT_CAST;
	result->location = -1;
	return (Node *) result;
}

/* IN, ANY and ALL with a list */
static Node *
compare_list_by_keys(ScalarArrayOpExpr *op, OraCompareContext *context)
{
	Node	   *scalar = linitial(op->args);
	Node	   *list = lsecond(op->args);
	Oid			type = get_element_type(getBaseType(exprType(list)));
	const char *key = WHOLE_KEY;
	CompareType cmptype;
	bool		negated;
	ScalarArrayOpExpr *result;

	if (!OidIsValid(type) || TypeCategory(type) != TYPCATEGORY_STRING ||
		IsA(list, CollateExpr) || !is_string(scalar) ||
		op->inputcollid != DEFAULT_COLLATION_OID)
		return (Node *) op;
	if (IsA(list, ArrayExpr))
	{
		foreach_ptr(Node, string, ((ArrayExpr *) list)->elements)
		{
			if (IsA(string, CollateExpr))
				return (Node *) op;
		}
	}
	cmptype = string_comparison(op->opno, op->inputcollid, scalar, NULL);
	if (cmptype == COMPARE_INVALID)
	{
		if (is_like(op->opno, &negated))
			not_supported("LIKE with a list");
		return (Node *) op;
	}
	if (ora_sort_is_exact(context->sort) && (cmptype == COMPARE_EQ || cmptype == COMPARE_NE))
		return (Node *) op;

	if (is_binary_sort(context->sort) ||
		(is_short(scalar) && has_key_index(scalar, context->queries)))
		key = INDEX_KEY;
	result = makeNode(ScalarArrayOpExpr);
	*result = *op;
	result->opno = key_operator(cmptype, NULL);
	result->opfuncid = get_opcode(result->opno);
	result->hashfuncid = InvalidOid;
	result->negfuncid = InvalidOid;
	result->inputcollid = InvalidOid;
	result->args = list_make2(string_key(key, scalar, context->sort),
							  array_keys(list, type, key, context->sort));
	return (Node *) result;
}

/* (a, b) < (c, d) */
static Node *
compare_rows_by_keys(RowCompareExpr *rows, OraCompareContext *context)
{
	RowCompareExpr *result = copyObject(rows);

	for (int i = 0; i < list_length(rows->opnos); i++)
	{
		Node	   *left = list_nth(result->largs, i);
		Node	   *right = list_nth(result->rargs, i);
		Oid			opfamily;

		if (string_comparison(list_nth_oid(rows->opnos, i),
							  list_nth_oid(rows->inputcollids, i),
							  left, right) == COMPARE_INVALID)
			continue;
		lfirst(list_nth_cell(result->largs, i)) = string_key(WHOLE_KEY, left, context->sort);
		lfirst(list_nth_cell(result->rargs, i)) = string_key(WHOLE_KEY, right, context->sort);
		lfirst_oid(list_nth_cell(result->opnos, i)) = key_operator(rows->cmptype, &opfamily);
		lfirst_oid(list_nth_cell(result->opfamilies, i)) = opfamily;
		lfirst_oid(list_nth_cell(result->inputcollids, i)) = InvalidOid;
	}
	return (Node *) result;
}

/* Is this LIKE or NOT LIKE?  VARCHAR2 has operators of its own. */
static bool
is_like(Oid opno, bool *negated)
{
	char	   *name = get_opname(opno);
	Oid			lefttype;
	Oid			righttype;

	if (name == NULL || (strcmp(name, "~~") != 0 && strcmp(name, "!~~") != 0))
		return false;
	op_input_types(opno, &lefttype, &righttype);
	if (TypeCategory(lefttype) != TYPCATEGORY_STRING ||
		!ora_is_system_schema(get_func_namespace(get_opcode(opno))))
		return false;
	*negated = name[0] == '!';
	return true;
}

/* A string as TEXT, which keeps the blanks of CHAR */
static Node *
string_to_text(Node *arg)
{
	if (exprType(arg) == TEXTOID)
		return arg;
	return (Node *) makeRelabelType((Expr *) arg, TEXTOID, -1, exprCollation(arg),
									COERCE_IMPLICIT_CAST);
}

static Node *
sort_const(OraSort sort)
{
	return (Node *) makeConst(INT4OID, -1, InvalidOid, sizeof(int32),
							  Int32GetDatum((int32) sort), false, true);
}

/* Call one of the functions that compare strings by letters */
static Node *
call_function(const char *name, List *args, Oid result_type, Oid collation)
{
	Oid			argtypes[6];
	Oid			funcid;
	FuncExpr   *result;

	foreach_ptr(Node, arg, args)
		argtypes[foreach_current_index(arg)] = exprType(arg);
	funcid = LookupFuncName(list_make2(makeString("sys"), makeString(pstrdup(name))),
							list_length(args), argtypes, true);
	if (!OidIsValid(funcid))
		ora_old_extension();
	result = makeFuncExpr(funcid, get_func_rettype(funcid), args,
						  OidIsValid(collation) ? DEFAULT_COLLATION_OID : InvalidOid,
						  DEFAULT_COLLATION_OID, COERCE_EXPLICIT_CALL);
	if (result->funcresulttype == result_type)
		return (Node *) result;
	return (Node *) makeRelabelType((Expr *) result, result_type, -1, collation,
									COERCE_IMPLICIT_CAST);
}

/* LIKE and NOT LIKE */
static Node *
compare_like(OpExpr *op, bool negated, OraCompareContext *context)
{
	Node	   *string = linitial(op->args);
	Node	   *pattern = lsecond(op->args);
	Node	   *result;

	if (op->inputcollid != DEFAULT_COLLATION_OID || !is_string(string) ||
		!is_string(pattern))
		return (Node *) op;

	result = call_function("_ora_like",
						   list_make3(string_to_text(string), string_to_text(pattern),
									  sort_const(context->sort)),
						   BOOLOID, InvalidOid);
	if (negated)
		return (Node *) makeBoolExpr(NOT_EXPR, list_make1(result), op->location);

	/*
	 * If different letters are never equal, this can only find less than the
	 * operator does, which can use an index.
	 */
	if (ora_sort_is_exact(context->sort) && !contain_volatile_functions((Node *) op))
		return make_and_qual((Node *) op, copyObject(result));
	return result;
}

/* INSTR, REPLACE, TRIM and TRANSLATE */
static Node *
compare_in_function(FuncExpr *expr, OraCompareContext *context)
{
	List	   *args = expr->args;
	int			nargs = list_length(args);
	Oid			funcid = func_expr_proc_oid(expr);
	bool		in_sys = get_func_namespace(funcid) == PG_SYS_NAMESPACE;
	char	   *name;
	List	   *strings = NIL;

	if (!in_sys && funcid != F_TRANSLATE)
		return (Node *) expr;
	name = get_func_name(funcid);
	if (strcmp(name, "instr") != 0 && strcmp(name, "instrb") != 0 &&
		strcmp(name, "replace") != 0 && strcmp(name, "translate") != 0 &&
		strcmp(name, "trim") != 0 && strcmp(name, "ltrim") != 0 &&
		strcmp(name, "rtrim") != 0)
		return (Node *) expr;
	if (nargs < 2 || expr->inputcollid != DEFAULT_COLLATION_OID)
		return (Node *) expr;

	foreach_ptr(Node, arg, args)
	{
		if (IsA(arg, CollateExpr))
			return (Node *) expr;
		if (is_string(arg))
			strings = lappend(strings, string_to_text(arg));
		else if (foreach_current_index(arg) < 2)
			return (Node *) expr;	/* TRIM of a RAW */
	}

	if (strncmp(name, "instr", 5) == 0)
	{
		Node	   *position = nargs > 2 ? lthird(args) : NULL;
		Node	   *occurrence = nargs > 3 ? lfourth(args) : NULL;
		bool		is_number = position != NULL && exprType(position) != INT4OID;

		if (position == NULL)
			position = sort_const(1);
		if (occurrence == NULL)
			occurrence = is_number ?
				(Node *) makeConst(NUMBEROID, -1, InvalidOid, -1,
								   DirectFunctionCall1(int4_numeric, Int32GetDatum(1)),
								   false, false) :
				sort_const(1);
		return call_function("_ora_instr",
							 lappend(list_make5(linitial(strings), lsecond(strings),
												position, occurrence,
												sort_const(context->sort)),
									 makeBoolConst(name[5] == 'b', false)),
							 expr->funcresulttype, expr->funccollid);
	}
	if (strcmp(name, "replace") == 0 || strcmp(name, "translate") == 0)
	{
		if (list_length(strings) == 2)
			strings = lappend(strings, makeNullConst(TEXTOID, -1, DEFAULT_COLLATION_OID));
		return call_function(name[0] == 'r' ? "_ora_replace" : "_ora_translate",
							 lappend(strings, sort_const(context->sort)),
							 expr->funcresulttype, expr->funccollid);
	}
	return call_function("_ora_trim",
						 list_make5(linitial(strings), lsecond(strings),
									makeBoolConst(name[0] != 'r', false),
									makeBoolConst(name[0] != 'l', false),
									sort_const(context->sort)),
						 expr->funcresulttype, expr->funccollid);
}

/* The type of a string that the functions for keys have: CHAR types or TEXT */
static Oid
key_type(Oid type)
{
	type = getBaseType(type);
	return type == ORACHARCHAROID || type == ORACHARBYTEOID || type == BPCHAROID ?
		type : TEXTOID;
}

static Node *
relabel(Node *expr, Oid type, int32 typmod, Oid collation)
{
	if (exprType(expr) == type && exprCollation(expr) == collation)
		return expr;
	return (Node *) makeRelabelType((Expr *) expr, type, typmod, collation,
									COERCE_IMPLICIT_CAST);
}

/*
 * Aggregates, also with OVER: DISTINCT, and MIN and MAX, where others that take
 * the sort from their collation take their place.
 */
static Node *
compare_in_aggregate(Node *node, OraCompareContext *context)
{
	Aggref	   *agg = (Aggref *) node;
	WindowFunc *wfunc = (WindowFunc *) node;
	bool		over = IsA(node, WindowFunc);
	Oid			funcid = over ? wfunc->winfnoid : agg->aggfnoid;
	char	   *name;
	Node	   *string;
	Oid			argtype;
	Oid			type;
	Oid			collation;

	/* ora_sort.c does this for OVER */
	if (!over)
		ora_distinct_aggref(agg, context->sort);

	if ((over ? wfunc->inputcollid : agg->inputcollid) != DEFAULT_COLLATION_OID ||
		(over ? !wfunc->winagg : agg->aggkind != AGGKIND_NORMAL))
		return node;
	name = get_func_name(funcid);
	if (name == NULL || (strcmp(name, "min") != 0 && strcmp(name, "max") != 0) ||
		get_func_nargs(funcid) != 1 || !ora_is_system_schema(get_func_namespace(funcid)))
		return node;
	string = over ? linitial(wfunc->args) :
		(Node *) linitial_node(TargetEntry, agg->args)->expr;
	if (!is_string(string))
		return node;

	type = exprType(node);
	argtype = key_type(exprType(string));
	string = relabel(string, argtype, -1, DEFAULT_COLLATION_OID);
	funcid = LookupFuncName(list_make2(makeString("sys"),
									   makeString(strcmp(name, "min") == 0 ?
												  "_ora_min" : "_ora_max")),
							1, &argtype, true);
	collation = ora_sort_collation(context->sort);
	if (!OidIsValid(funcid) || !OidIsValid(collation))
		ora_old_extension();
	if (over)
	{
		wfunc->winfnoid = funcid;
		wfunc->wintype = argtype;
		wfunc->inputcollid = collation;
		wfunc->args = lcons(string, list_copy_tail(wfunc->args, 1));
	}
	else
	{
		agg->aggfnoid = funcid;
		agg->aggtype = argtype;
		agg->inputcollid = collation;
		agg->aggargtypes = list_make1_oid(argtype);
		linitial_node(TargetEntry, agg->args)->expr = (Expr *) string;
	}
	return relabel(node, type, -1, DEFAULT_COLLATION_OID);
}

/* GREATEST and LEAST */
static Node *
compare_greatest(MinMaxExpr *expr, OraCompareContext *context)
{
	ArrayExpr  *strings = makeNode(ArrayExpr);
	Oid			type = expr->minmaxtype;
	FuncExpr   *result;
	Node	   *call;

	if (expr->inputcollid != DEFAULT_COLLATION_OID ||
		TypeCategory(type) != TYPCATEGORY_STRING)
		return (Node *) expr;
	foreach_ptr(Node, arg, expr->args)
	{
		if (!is_string(arg))
			return (Node *) expr;
		strings->elements = lappend(strings->elements, string_to_text(arg));
	}
	strings->array_typeid = TEXTARRAYOID;
	strings->array_collid = DEFAULT_COLLATION_OID;
	strings->element_typeid = TEXTOID;
	strings->location = -1;
	call = call_function("_ora_greatest",
						 list_make4(strings,
									makeBoolConst(expr->op == IS_GREATEST ||
												  expr->op == IS_ORACLE_GREATEST, false),
									makeBoolConst(expr->op == IS_GREATEST ||
												  expr->op == IS_LEAST, false),
									makeBoolConst(key_type(type) != TEXTOID, false)),
						 TEXTOID, DEFAULT_COLLATION_OID);
	result = castNode(FuncExpr, call);
	result->inputcollid = ora_sort_collation(context->sort);
	if (!OidIsValid(result->inputcollid))
		ora_old_extension();
	return relabel(call, type, -1, DEFAULT_COLLATION_OID);
}

/*
 * Compare strings in an expression by NLS_SORT.  Its arguments are already
 * changed.  Returns the same node if it stays.
 */
Node *
ora_compare_expr(Node *node, OraCompareContext *context)
{
	switch (nodeTag(node))
	{
		case T_OpExpr:
		case T_DistinctExpr:
		case T_NullIfExpr:
			{
				OpExpr	   *op = (OpExpr *) node;
				CompareType cmptype;
				bool		negated;

				if (list_length(op->args) != 2)
					break;
				if (is_like(op->opno, &negated))
					return compare_like(op, negated, context);
				cmptype = string_comparison(op->opno, op->inputcollid,
											linitial(op->args), lsecond(op->args));
				if (cmptype == COMPARE_INVALID ||
					(ora_sort_is_exact(context->sort) &&
					 (cmptype == COMPARE_EQ || cmptype == COMPARE_NE)))
					break;
				if (IsA(node, NullIfExpr))
					return nullif_by_keys((NullIfExpr *) node, cmptype, context);
				return compare_by_keys(node, cmptype, context);
			}

		case T_ScalarArrayOpExpr:
			return compare_list_by_keys((ScalarArrayOpExpr *) node, context);

		case T_RowCompareExpr:
			return compare_rows_by_keys((RowCompareExpr *) node, context);

		case T_FuncExpr:
			return compare_in_function((FuncExpr *) node, context);

		case T_MinMaxExpr:
			return compare_greatest((MinMaxExpr *) node, context);

		case T_Aggref:
		case T_WindowFunc:
			return compare_in_aggregate(node, context);

		default:
			break;
	}
	return node;
}
