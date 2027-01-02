/*-------------------------------------------------------------------------
 *
 * ora_sort.c
 *	  Sort strings in the order of NLS_SORT
 *
 * NLS_SORT = GERMAN or FRENCH changes the order of ORDER BY, also in window
 * functions and aggregates, but not what < and > say, or which strings are equal,
 * except in PARTITION BY and DISTINCT of window functions; see ora_compare.c for
 * the rest.  So the collation of the database stays, and before a query is planned,
 * its sort expressions are replaced by keys, the results of a function that
 * NLSSORT uses, too.  An index on NLSSORT(column, 'NLS_SORT=GERMAN') has the
 * same keys.
 *
 * This changes a copy of the query for the planner.  Nothing of it gets into
 * the catalogs, and plans are thrown away when the setting changes; see
 * ora_nls.c.
 *
 * Copyright (c) 2026, PostgreSQL Global Development Group
 *
 * IDENTIFICATION
 *	  src/backend/utils/adt/ora_sort.c
 *
 *-------------------------------------------------------------------------
 */
#include "postgres.h"

#include "access/htup_details.h"
#include "access/table.h"
#include "access/transam.h"
#include "access/xact.h"
#include "catalog/indexing.h"
#include "catalog/namespace.h"
#include "catalog/pg_aggregate.h"
#include "catalog/pg_collation.h"
#include "catalog/pg_index.h"
#include "catalog/pg_namespace.h"
#include "catalog/pg_type.h"
#include "mb/pg_wchar.h"
#include "miscadmin.h"
#include "nodes/makefuncs.h"
#include "nodes/nodeFuncs.h"
#include "nodes/supportnodes.h"
#include "optimizer/optimizer.h"
#include "optimizer/tlist.h"
#include "parser/parse_clause.h"
#include "parser/parse_coerce.h"
#include "parser/parse_func.h"
#include "parser/parse_oper.h"
#include "parser/parsetree.h"
#include "rewrite/rewriteManip.h"
#include "utils/builtins.h"
#include "utils/lsyscache.h"
#include "utils/ora_errnum.h"
#include "utils/ora_nls.h"
#include "utils/rel.h"
#include "utils/syscache.h"

#define SORT(name, number) \
	{name, number}, \
	{name "_CI", (number) | ORA_SORT_CI}, \
	{name "_AI", (number) | ORA_SORT_AI}

/* The numbers are those of nls_sort_rules.txt in contrib/ivorysql_ora */
static const struct
{
	const char *name;
	OraSort		sort;
}			sorts[] = {
	SORT("BINARY", ORA_SORT_BINARY),
	SORT("GERMAN", 1),
	SORT("FRENCH", 2),
	SORT("WEST_EUROPEAN", 3),
	SORT("XWEST_EUROPEAN", 57),
	SORT("XGERMAN", 58),
	SORT("XGERMAN_S", 59),
	SORT("GERMAN_DIN", 7),
	SORT("XGERMAN_DIN", 60),
	SORT("XGERMAN_DIN_S", 61),
	SORT("SWISS", 10),
	SORT("XSWISS", 62),
	SORT("XFRENCH", 12),
	SORT("ITALIAN", 13),
	SORT("SPANISH", 14),
	SORT("XSPANISH", 15),
	SORT("CATALAN", 16),
	SORT("XCATALAN", 63),
	SORT("DANISH", 18),
	SORT("XDANISH", 64),
	SORT("NORWEGIAN", 20),
	SORT("SWEDISH", 21),
	SORT("FINNISH", 22),
	SORT("ICELANDIC", 23),
	SORT("DUTCH", 24),
	SORT("XDUTCH", 25),
	SORT("POLISH", 26),
	SORT("CZECH", 27),
	SORT("XCZECH", 65),
	SORT("SLOVAK", 29),
	SORT("XSLOVAK", 66),
	SORT("SLOVENIAN", 31),
	SORT("XSLOVENIAN", 67),
	SORT("CROATIAN", 33),
	SORT("XCROATIAN", 68),
	SORT("HUNGARIAN", 35),
	SORT("XHUNGARIAN", 69),
	SORT("ROMANIAN", 37),
	SORT("ESTONIAN", 38),
	SORT("LATVIAN", 39),
	SORT("LITHUANIAN", 40),
	SORT("TURKISH", 41),
	SORT("XTURKISH", 70),
	SORT("AZERBAIJANI", 43),
	SORT("XAZERBAIJANI", 44),
	SORT("RUSSIAN", 45),
	SORT("UKRAINIAN", 46),
	SORT("BULGARIAN", 47),
	SORT("GREEK", 48),
	SORT("HEBREW", 49),
	SORT("VIETNAMESE", 50),
	SORT("INDONESIAN", 51),
	SORT("MALAY", 52),
	SORT("LATIN", 53),
	SORT("ARABIC", 54),
	SORT("BENGALI", 55),
	SORT("THAI_DICTIONARY", 56),

	/* those of nls_uca_rules.txt */
	SORT("GENERIC_M", 100),
	SORT("FRENCH_M", 101),
	SORT("CANADIAN_M", 102),
	SORT("DANISH_M", 103),
	SORT("SPANISH_M", 104),
	SORT("THAI_M", 105),
	SORT("JAPANESE_M", 120),
	SORT("KOREAN_M", 121),
	SORT("SCHINESE_PINYIN_M", 122),
	SORT("SCHINESE_RADICAL_M", 123),
	SORT("SCHINESE_STROKE_M", 124),
	SORT("TCHINESE_RADICAL_M", 125),
	SORT("TCHINESE_STROKE_M", 126),
	/* its accents count from the end, too */
	SORT("CANADIAN FRENCH", 102),
	SORT("UCA1210_DUCET", 110),
	SORT("UCA1210_ORADUCET", 110),
	SORT("UCA1210_CFRENCH", 111),
	SORT("UCA1210_DANISH", 112),
	SORT("UCA1210_SPANISH", 113),
	SORT("UCA1210_TSPANISH", 114),
	SORT("UCA1210_THAI", 115),
	SORT("UCA0700_DUCET", 110),
	SORT("UCA0700_ORADUCET", 110),
	SORT("UCA0700_CFRENCH", 111),
	SORT("UCA0700_DANISH", 112),
	SORT("UCA0700_SPANISH", 113),
	SORT("UCA0700_TSPANISH", 114),
	SORT("UCA0700_THAI", 115),
	SORT("UCA0620_DUCET", 110),
	SORT("UCA0620_CFRENCH", 111),
	SORT("UCA0620_DANISH", 112),
	SORT("UCA0620_SPANISH", 113),
	SORT("UCA0620_TSPANISH", 114),
	SORT("UCA0620_THAI", 115),
	SORT("UCA1210_JAPANESE", 130),
	SORT("UCA1210_KOREAN", 131),
	SORT("UCA1210_SCHINESE", 132),
	SORT("UCA1210_SCHINESE1", 133),
	SORT("UCA1210_SCHINESE2", 134),
	SORT("UCA1210_TCHINESE", 135),
	SORT("UCA1210_TCHINESE1", 136),
	SORT("UCA0700_JAPANESE", 130),
	SORT("UCA0700_KOREAN", 131),
	SORT("UCA0700_SCHINESE", 132),
	SORT("UCA0700_SCHINESE1", 133),
	SORT("UCA0700_SCHINESE2", 134),
	SORT("UCA0700_TCHINESE", 135),
	SORT("UCA0700_TCHINESE1", 136),
	SORT("UCA0620_JAPANESE", 130),
	SORT("UCA0620_KOREAN", 131),
	SORT("UCA0620_SCHINESE", 132),
	SORT("UCA0620_SCHINESE1", 133),
	SORT("UCA0620_SCHINESE2", 134),
	SORT("UCA0620_TCHINESE", 135),
	SORT("UCA0620_TCHINESE1", 136),
};

/*
 * Sorts whose table has changed, with their former number.  The key functions
 * don't know that number any more.  An index that has it gets the new number
 * when it is built again, see ora_renew_index_sorts().  The number 99 was never in
 * use and is only here for the tests.
 */
static const struct
{
	int			former;
	int			number;
}			renewed_sorts[] = {

	/* ß is the same as ss */
	{4, 57},
	{5, 58},
	{6, 59},
	{8, 60},
	{9, 61},
	{11, 62},
	{17, 63},
	{19, 64},
	{28, 65},
	{30, 66},
	{32, 67},
	{34, 68},
	{36, 69},
	{42, 70},
	{99, 100},
};

/*
 * A sort of the Unicode Collation Algorithm with all its options, such as
 * UCA1210_DUCET_S4_VS_BN_NY_EN_FN_HN_DN_MN.  The strength S and the kind V of
 * variable weights can be chosen; the other options must be those that the sort
 * has.
 */
static const char *
find_uca_sort(const char *name, OraSort *sort)
{
	static const char pattern[] = "_S?_V?_B?_NY_EN_F?_H?_DN_MN";
	char	   *upper = pstrdup(name);
	char	   *options;
	OraSort		found = ORA_SORT_BINARY;

	for (char *p = upper; *p; p++)
		*p = pg_ascii_toupper((unsigned char) *p);
	if (strncmp(upper, "UCA", 3) != 0 || strlen(upper) <= strlen(pattern))
		return NULL;
	options = upper + strlen(upper) - strlen(pattern);
	for (int i = 0; pattern[i]; i++)
	{
		if (pattern[i] != '?' && pattern[i] != options[i])
			return NULL;
	}

	for (int i = 0; i < lengthof(sorts); i++)
	{
		if (strlen(sorts[i].name) == options - upper &&
			strncmp(sorts[i].name, upper, options - upper) == 0)
			found = sorts[i].sort;
	}
	if (found == ORA_SORT_BINARY || found != ORA_SORT_NUMBER(found) ||
		options[8] != (found == 111 ? 'Y' : 'N') ||
		options[17] != (found == 112 ? 'U' : 'N') ||
		options[20] != (found == 130 ? 'Y' : 'N'))
		return NULL;

	switch (options[2])
	{
		case '1':
			found |= ORA_SORT_AI;
			break;
		case '2':
			found |= ORA_SORT_CI;
			break;
		case '3':
			found |= ORA_SORT_STRENGTH_3;
			break;
		case '4':
			break;
		default:
			return NULL;
	}
	switch (options[5])
	{
		case 'S':
			break;
		case 'B':
			found |= ORA_SORT_BLANKED;
			break;
		case 'N':
			found |= ORA_SORT_NON_IGNORABLE;
			break;
		default:
			return NULL;
	}
	if (sort)
		*sort = found;
	return upper;
}

/* Returns the name as it is written in the table, or NULL */
const char *
ora_find_sort(const char *name, OraSort *sort)
{
	for (int i = 0; i < lengthof(sorts); i++)
	{
		if (pg_strcasecmp(name, sorts[i].name) == 0)
		{
			if (sort)
				*sort = sorts[i].sort;
			return sorts[i].name;
		}
	}
	return find_uca_sort(name, sort);
}

/* The names one after the other, BINARY at first, and then NULL */
const char *
ora_get_sort(int index)
{
	return index < lengthof(sorts) ? sorts[index].name : NULL;
}

/*
 * Can this database have other sorts than the binary one?  Without an encoding
 * nobody knows which characters the strings have.
 */
bool
ora_sort_supported(void)
{
	return GetDatabaseEncoding() != PG_SQL_ASCII;
}

/*
 * The names of the collations in the schema sys that only stand for a sort, for
 * sort_in_place(), have its number
 */
#define SORT_COLLATION "_ora_sort_"

/* The sort that a collation stands for, or ORA_SORT_BINARY if none */
OraSort
ora_collation_sort(Oid collation)
{
	OraSort		result = ORA_SORT_BINARY;
	HeapTuple	tup = SearchSysCache1(COLLOID, ObjectIdGetDatum(collation));

	if (HeapTupleIsValid(tup))
	{
		Form_pg_collation form = (Form_pg_collation) GETSTRUCT(tup);

		if (form->collnamespace == PG_SYS_NAMESPACE &&
			strncmp(NameStr(form->collname), SORT_COLLATION, strlen(SORT_COLLATION)) == 0)
			result = (OraSort) atoi(NameStr(form->collname) + strlen(SORT_COLLATION));
		ReleaseSysCache(tup);
	}
	return result;
}

/*
 * Do we sort this expression by keys?  Not LOBs, and not what has a collation
 * of its own.
 */
static bool
has_sort_key(Node *expr)
{
	Oid			type = exprType(expr);

	return type != CLOBOID && type != NCLOBOID && type != LONGOID &&
		TypeCategory(type) == TYPCATEGORY_STRING &&
		exprCollation(expr) == DEFAULT_COLLATION_OID &&
		!IsA(expr, CollateExpr);
}

/*
 * LOBs have no keys, so equal ones can't be found by NLS_SORT.  Oracle doesn't
 * support them in these clauses at all.
 */
static void
check_not_lob(Node *expr)
{
	Oid			type = exprType(expr);

	if (type == CLOBOID || type == NCLOBOID || type == LONGOID)
		ereport(ERROR,
				(ora_errcode(22848),
				 errmsg("ORA-22848: GROUP BY, DISTINCT, PARTITION BY and set operations are not supported for type %s with this NLS_SORT",
						format_type_be(type)),
				 errhint("Use the function TO_CHAR.")));
}

/*
 * Make the call that computes the key of a string, or return NULL if the
 * extension doesn't have the function yet.  All users of this must get the same
 * expression, because it's compared with that of an index.
 *
 * Blanks at the end of CHAR don't count, so these types have functions of their
 * own.
 */
Node *
ora_sort_key_expr(Node *arg, OraSort sort)
{
	return ora_string_function_expr("_ora_sort_key", arg, sort);
}

/* The same for other functions with these arguments */
Node *
ora_string_function_expr(const char *name, Node *arg, OraSort sort)
{
	Oid			argtypes[2] = {InvalidOid, INT4OID};
	Oid			funcid;
	Oid			collation = exprCollation(arg);
	Node	   *str;

	/* The argument of _nlssort_char() is a CHAR that is labeled as BPCHAR */
	if (IsA(arg, RelabelType) && exprType(arg) == BPCHAROID)
	{
		Node	   *original = (Node *) ((RelabelType *) arg)->arg;
		Oid			type = getBaseType(exprType(original));

		if (type == ORACHARCHAROID || type == ORACHARBYTEOID)
			arg = original;
	}
	argtypes[0] = getBaseType(exprType(arg));
	if (argtypes[0] != ORACHARCHAROID && argtypes[0] != ORACHARBYTEOID &&
		argtypes[0] != BPCHAROID)
		argtypes[0] = TEXTOID;
	funcid = LookupFuncName(list_make2(makeString("sys"), makeString(pstrdup(name))),
							2, argtypes, true);
	if (!OidIsValid(funcid))
		return NULL;

	str = coerce_type(NULL, arg, exprType(arg), argtypes[0], -1,
					  COERCION_IMPLICIT, COERCE_IMPLICIT_CAST, -1);
	if (str != arg)
	{
		/* as the parser does it */
		if (IsA(str, FuncExpr))
			((FuncExpr *) str)->inputcollid = collation;
		exprSetCollation(str, collation);
	}

	return (Node *) makeFuncExpr(funcid, get_func_rettype(funcid),
								 list_make2(str,
											makeConst(INT4OID, -1, InvalidOid,
													  sizeof(int32),
													  Int32GetDatum((int32) sort),
													  false, true)),
								 InvalidOid, collation, COERCE_EXPLICIT_CALL);
}

/* Does a function make a key of its first argument? */
bool
ora_is_sort_key_function(Oid funcid)
{
	char	   *name;

	/* The functions of the extension have no fixed numbers */
	if (funcid < FirstUnpinnedObjectId)
		return false;
	name = get_func_name(funcid);
	return name != NULL &&
		(strcmp(name, "_ora_sort_key") == 0 || strcmp(name, "_ora_whole_key") == 0) &&
		get_func_namespace(funcid) == get_namespace_oid("sys", true);
}

/* If the table of a sort has changed, return the present number, otherwise -1 */
OraSort
ora_renewed_sort(OraSort sort)
{
	for (int i = 0; i < lengthof(renewed_sorts); i++)
	{
		if (ORA_SORT_NUMBER(sort) == renewed_sorts[i].former)
			return (sort & ~0x0FFF) | renewed_sorts[i].number;
	}
	return -1;
}

static Node *
renew_sorts_mutator(Node *node, void *context)
{
	if (node == NULL)
		return NULL;
	if (IsA(node, FuncExpr) &&
		ora_is_sort_key_function(((FuncExpr *) node)->funcid) &&
		list_length(((FuncExpr *) node)->args) == 2)
	{
		Const	   *sort = lsecond(((FuncExpr *) node)->args);

		if (IsA(sort, Const) && !sort->constisnull &&
			ora_renewed_sort(DatumGetInt32(sort->constvalue)) >= 0)
		{
			FuncExpr   *expr = copyObject((FuncExpr *) node);

			sort = lsecond(expr->args);
			sort->constvalue = Int32GetDatum(ora_renewed_sort(DatumGetInt32(sort->constvalue)));
			linitial(expr->args) = renew_sorts_mutator(linitial(expr->args), context);
			*(bool *) context = true;
			return (Node *) expr;
		}
	}
	return expression_tree_mutator(node, renew_sorts_mutator, context);
}

/*
 * Replace former numbers of sorts by the present ones in the expressions of an
 * index that is made or built again.  Returns the same node, if it has none.
 */
Node *
ora_renew_sorts(Node *node)
{
	bool		changed = false;
	Node	   *result = renew_sorts_mutator(node, &changed);

	return changed ? result : node;
}

/*
 * The same for the definition of an index in the catalog.  The caller has a lock
 * on it that keeps others from changing it, and builds the index again.
 */
void
ora_renew_index_sorts(Oid indexid)
{
	static const int columns[] = {Anum_pg_index_indexprs, Anum_pg_index_indpred};
	HeapTuple	tuple;
	Datum		values[Natts_pg_index] = {0};
	bool		nulls[Natts_pg_index] = {0};
	bool		replaces[Natts_pg_index] = {0};
	bool		changed = false;

	/* Nothing to do for the catalogs */
	if (indexid < FirstNormalObjectId)
		return;
	tuple = SearchSysCacheCopy1(INDEXRELID, ObjectIdGetDatum(indexid));
	if (!HeapTupleIsValid(tuple))
		elog(ERROR, "cache lookup failed for index %u", indexid);
	for (int i = 0; i < lengthof(columns); i++)
	{
		bool		isnull;
		Datum		datum = SysCacheGetAttr(INDEXRELID, tuple, columns[i], &isnull);
		Node	   *node;
		Node	   *renewed;

		if (isnull)
			continue;
		node = stringToNode(TextDatumGetCString(datum));
		renewed = ora_renew_sorts(node);
		if (renewed == node)
			continue;
		values[columns[i] - 1] = CStringGetTextDatum(nodeToString(renewed));
		replaces[columns[i] - 1] = true;
		changed = true;
	}
	if (changed)
	{
		Relation	pg_index = table_open(IndexRelationId, RowExclusiveLock);
		HeapTuple	renewed = heap_modify_tuple(tuple, RelationGetDescr(pg_index),
												values, nulls, replaces);

		CatalogTupleUpdate(pg_index, &renewed->t_self, renewed);
		heap_freetuple(renewed);
		table_close(pg_index, RowExclusiveLock);
		CommandCounterIncrement();
	}
	heap_freetuple(tuple);
}

/*
 * In the definition of an index, replace NLSSORT with the name of a sort by the
 * function with its number.  If the sort gets another table, and so another
 * number, the index still has the order that it was built with.
 */
static Node *
ora_sort_index_expr_mutator(Node *node, void *context)
{
	if (node == NULL)
		return NULL;
	if (IsA(node, FuncExpr) &&
		get_func_namespace(func_expr_proc_oid((FuncExpr *) node)) == PG_SYS_NAMESPACE)
	{
		FuncExpr   *expr = (FuncExpr *) node;
		char	   *name = get_func_name(expr->funcid);
		Oid			support = get_func_support(expr->funcid);

		if ((strcmp(name, "nlssort") == 0 || strcmp(name, "_nlssort_char") == 0) &&
			OidIsValid(support) &&
			list_length(expr->args) == 2)
		{
			SupportRequestSimplify req;
			Node	   *result;

			expr = copyObject(expr);
			lsecond(expr->args) = eval_const_expressions(NULL, lsecond(expr->args));

			req.type = T_SupportRequestSimplify;
			req.root = NULL;
			req.fcall = expr;
			result = (Node *) DatumGetPointer(OidFunctionCall1(support, PointerGetDatum(&req)));
			if (result != NULL)
				return result;
		}
	}
	return expression_tree_mutator(node, ora_sort_index_expr_mutator, context);
}

Node *
ora_sort_index_expr(Node *node)
{
	node = ora_sort_index_expr_mutator(node, NULL);

	/* pg_upgrade keeps the files of an index, which have the former keys */
	return IsBinaryUpgrade ? node : ora_renew_sorts(node);
}

/*
 * Does this sort by the usual order of a string type?  If so, return the sort
 * clause for the key of the same expression; the caller sets the reference.
 */
static SortGroupClause *
key_clause(SortGroupClause *clause, Node *expr)
{
	SortGroupClause *result;
	Oid			ltop;
	Oid			eqop;
	Oid			gtop;
	bool		hashable;

	if (!has_sort_key(expr))
		return NULL;
	get_sort_group_operators(exprType(expr), false, false, false,
							 &ltop, &eqop, &gtop, NULL);
	if (!OidIsValid(clause->sortop) ||
		(clause->sortop != ltop && clause->sortop != gtop))
		return NULL;

	result = copyObject(clause);
	get_sort_group_operators(RAWOID, true, true, true,
							 &ltop, &eqop, &gtop, &hashable);
	result->eqop = eqop;
	result->sortop = clause->reverse_sort ? gtop : ltop;
	result->hashable = hashable;
	return result;
}

/*
 * Must this be computed only once?  A volatile function can return something else
 * the next time, two set-returning functions of a query don't return the same row
 * in all cases, and a subquery can take long.
 */
static bool
is_computed_once(Node *expr)
{
	return contain_volatile_functions(expr) || expression_returns_set(expr) ||
		checkExprHasSubLink(expr);
}

/* An expression without the collation that sort_in_place() gave it */
static Node *
without_sort_collation(Node *expr)
{
	if (IsA(expr, CollateExpr) &&
		ora_collation_sort(((CollateExpr *) expr)->collOid) != ORA_SORT_BINARY)
		return (Node *) ((CollateExpr *) expr)->arg;
	return expr;
}

/* The collation that tells a function the sort, or InvalidOid */
Oid
ora_sort_collation(OraSort sort)
{
	return get_collation_oid(list_make2(makeString("sys"),
										makeString(psprintf(SORT_COLLATION "%d",
															(int) sort))),
							 true);
}

/*
 * Find the operators that compare the keys of two strings of a type, and the
 * collation that tells them the sort.  Returns false if the extension doesn't
 * have them yet.
 */
static bool
get_key_operators(Oid type, bool reverse, OraSort sort,
				  Oid *sortop, Oid *eqop, Oid *collation)
{
	type = getBaseType(type);
	if (type != ORACHARCHAROID && type != ORACHARBYTEOID && type != BPCHAROID)
		type = TEXTOID;
	*collation = ora_sort_collation(sort);
	*sortop = OpernameGetOprid(list_make2(makeString("sys"),
										  makeString(reverse ? "|>|" : "|<|")),
							   type, type);
	*eqop = OpernameGetOprid(list_make2(makeString("sys"), makeString("|=|")), type, type);
	return OidIsValid(*collation) && OidIsValid(*sortop) && OidIsValid(*eqop);
}

/*
 * Get the clause that sorts by the string itself, with an operator that compares
 * the keys.  This is slower than a column with the key, as each comparison
 * computes two of them, if the first bytes aren't enough.  The operator takes the
 * sort from the collation of the expression, which changes for that.  Other
 * clauses can have the same expression, and then find it changed.
 *
 * Returns NULL if the extension doesn't have the operator yet.
 */
static SortGroupClause *
sort_in_place(SortGroupClause *clause, TargetEntry *tle, OraSort sort)
{
	SortGroupClause *result;
	Oid			collation;
	Oid			sortop;
	Oid			eqop;
	CollateExpr *expr;

	if (!get_key_operators(exprType((Node *) tle->expr), clause->reverse_sort,
						   sort, &sortop, &eqop, &collation))
		return NULL;

	if (without_sort_collation((Node *) tle->expr) == (Node *) tle->expr)
	{
		expr = makeNode(CollateExpr);
		expr->arg = tle->expr;
		expr->collOid = collation;
		expr->location = -1;
		tle->expr = (Expr *) expr;
	}

	result = copyObject(clause);
	result->sortop = sortop;
	result->eqop = eqop;
	result->hashable = op_hashjoinable(eqop, exprType((Node *) tle->expr));
	return result;
}

/* Does an operator compare the keys of strings? */
bool
ora_is_key_equality(Oid opno)
{
	char	   *name;

	if (opno < FirstUnpinnedObjectId)
		return false;
	name = get_opname(opno);
	return name != NULL && strcmp(name, "|=|") == 0 &&
		get_func_namespace(get_opcode(opno)) == get_namespace_oid("sys", true);
}

static bool
is_referenced(Index ref, List *clauses)
{
	foreach_node(SortGroupClause, clause, clauses)
	{
		if (clause->tleSortGroupRef == ref)
			return true;
	}
	return false;
}

/*
 * Target entries that are sorted by, and what has become of them
 */
typedef struct SortKeys
{
	OraSort		sort;
	List	  **tlist;			/* the target list, which gets the keys */
	bool		only_sorted;	/* are its entries only there for sorting? */
	List	   *orders;			/* lists of clauses that get the keys */
	List	   *others;			/* lists of clauses that stay as they are */
	bool		in_place;		/* can't the target list get keys? */
	bool		equality;		/* find equal strings, or only sort them? */
	List	   *refs;			/* references of entries that have a key now */
	List	   *exprs;			/* their expressions */
	List	   *key_refs;		/* references of the keys */
} SortKeys;

/*
 * Is the value of this entry only used for sorting by its key?  Then the key can
 * take its place.
 */
static bool
can_be_replaced(TargetEntry *tle, SortKeys *keys)
{
	Index		ref = tle->ressortgroupref;

	if (!tle->resjunk && !keys->only_sorted)
		return false;
	foreach_ptr(List, clauses, keys->others)
	{
		if (is_referenced(ref, clauses))
			return false;
	}
	foreach_ptr(List, clauses, keys->orders)
	{
		foreach_node(SortGroupClause, clause, clauses)
		{
			if (clause->tleSortGroupRef == ref &&
				key_clause(clause, (Node *) tle->expr) == NULL)
				return false;
		}
	}
	return true;
}

/*
 * Get the clause that sorts by a key instead of the string, and add the key to
 * the target list.  Returns the same clause if that isn't needed.
 */
static SortGroupClause *
use_sort_key(SortGroupClause *clause, SortKeys *keys)
{
	int			ref = (int) clause->tleSortGroupRef;
	int			pos = list_member_int(keys->refs, ref) ? 0 : -1;
	TargetEntry *tle = NULL;
	Node	   *expr;
	Node	   *key;
	SortGroupClause *result;

	if (pos == 0)
	{
		while (list_nth_int(keys->refs, pos) != ref)
			pos++;
		expr = (Node *) list_nth(keys->exprs, pos);
	}
	else
	{
		tle = get_sortgroupref_tle(clause->tleSortGroupRef, *keys->tlist);
		expr = without_sort_collation((Node *) tle->expr);
	}

	if (keys->equality)
		check_not_lob(expr);
	result = key_clause(clause, expr);
	if (result == NULL)
		return clause;
	if (pos < 0 &&
		(expr != (Node *) tle->expr ||
		 ((keys->in_place || is_computed_once(expr)) && !can_be_replaced(tle, keys))))
	{
		result = sort_in_place(clause, tle, keys->sort);
		if (result == NULL && keys->equality)
			ora_old_extension();
		return result ? result : clause;
	}
	if (pos < 0)
	{
		/* Strings are only equal if their whole keys are */
		if (keys->equality)
			key = ora_string_function_expr("_ora_whole_key", copyObject(expr), keys->sort);
		else
			key = ora_sort_key_expr(copyObject(expr), keys->sort);
		if (key == NULL && keys->equality)
			ora_old_extension();
		if (key == NULL)
			return clause;
		pos = list_length(keys->refs);
		keys->refs = lappend_int(keys->refs, ref);
		keys->exprs = lappend(keys->exprs, expr);
		if (can_be_replaced(tle, keys))
			tle->expr = (Expr *) key;
		else
		{
			tle = makeTargetEntry((Expr *) key, list_length(*keys->tlist) + 1,
								  NULL, true);
			*keys->tlist = lappend(*keys->tlist, tle);
			assignSortGroupRef(tle, *keys->tlist);
		}
		keys->key_refs = lappend_int(keys->key_refs, (int) tle->ressortgroupref);
	}
	result->tleSortGroupRef = (Index) list_nth_int(keys->key_refs, pos);
	return result;
}

static List *
use_sort_keys(List *clauses, SortKeys *keys)
{
	List	   *result = NIL;

	foreach_node(SortGroupClause, clause, clauses)
		result = lappend(result, use_sort_key(clause, keys));
	return result;
}

/*
 * ORDER BY and DISTINCT of an aggregate.  Both start with the same expressions,
 * and the rows are only equal if the strings are, not just their keys: so the
 * list of DISTINCT gets the keys, and the strings after them.
 */
static void
sort_aggregate(List **tlist, List **order, List **distinct, OraSort sort)
{
	SortKeys	keys = {.sort = sort, .tlist = tlist};
	List	   *new_order;

	keys.orders = list_make1(*order);
	if (*distinct != NIL)
		keys.others = list_make1(*distinct);
	new_order = use_sort_keys(*order, &keys);
	if (keys.refs == NIL)
		return;

	*order = new_order;
	if (*distinct != NIL)
	{
		List	   *result = list_copy(new_order);

		foreach_node(SortGroupClause, clause, *distinct)
		{
			if (!list_member(result, clause))
				result = lappend(result, clause);
		}
		*distinct = result;
	}
}

/*
 * DISTINCT of an aggregate if strings with the same key are equal.  The key takes
 * the place of the string in ORDER BY, too, as both start with the same clauses.
 */
static void
distinct_aggregate(List **tlist, List **order, List **distinct, OraSort sort)
{
	SortKeys	keys = {.sort = sort, .tlist = tlist, .equality = true};
	List	   *new_order = NIL;

	if (ora_sort_is_exact(sort))
		return;
	keys.orders = list_make1(*distinct);
	*distinct = use_sort_keys(*distinct, &keys);
	foreach_node(SortGroupClause, clause, *order)
	{
		if (list_member_int(keys.refs, (int) clause->tleSortGroupRef))
			clause = use_sort_key(clause, &keys);
		new_order = lappend(new_order, clause);
	}
	*order = new_order;
}

void
ora_distinct_aggref(Aggref *agg, OraSort sort)
{
	if (agg->aggdistinct != NIL)
		distinct_aggregate(&agg->args, &agg->aggorder, &agg->aggdistinct, sort);
}

/*
 * Change an aggregate, which must be a copy.  Those with a sort of their own,
 * such as PERCENTILE_DISC, return one of the strings or compare them, and stay
 * as they are.
 */
void
ora_sort_aggref(Aggref *agg, OraSort sort)
{
	if (agg->aggkind == AGGKIND_NORMAL && agg->aggorder != NIL)
		sort_aggregate(&agg->args, &agg->aggorder, &agg->aggdistinct, sort);
}

/*
 * The same for one with OVER, where references are positions of arguments.  Here
 * NLS_SORT also decides which strings are equal for DISTINCT, unless "fixed" is
 * true.
 */
void
ora_sort_windowfunc(WindowFunc *wfunc, OraSort sort, bool fixed)
{
	List	   *tlist = NIL;

	if ((wfunc->winorder == NIL && wfunc->windistinct == NIL) ||
		AGGKIND_IS_ORDERED_SET(wfunc->winaggkind))
		return;

	foreach_ptr(Expr, arg, wfunc->args)
	{
		int			argno = list_length(tlist) + 1;
		TargetEntry *tle = makeTargetEntry(arg, argno, NULL,
										   argno > wfunc->winnargs);

		tle->ressortgroupref = argno;
		tlist = lappend(tlist, tle);
	}
	if (wfunc->windistinct != NIL && !fixed)
		distinct_aggregate(&tlist, &wfunc->winorder, &wfunc->windistinct, sort);
	if (wfunc->winorder != NIL)
		sort_aggregate(&tlist, &wfunc->winorder, &wfunc->windistinct, sort);
	wfunc->args = NIL;
	foreach_node(TargetEntry, tle, tlist)
	{
		Assert(tle->resno == tle->ressortgroupref);
		wfunc->args = lappend(wfunc->args, tle->expr);
	}
}

/*
 * The WITH clause of a query has moved to the one around it.  Change what refers
 * to it; depth is the number of queries between them.
 */
static bool
move_cte_references(Node *node, void *context)
{
	int		   *depth = (int *) context;

	if (node == NULL)
		return false;
	if (IsA(node, RangeTblEntry))
	{
		RangeTblEntry *rte = (RangeTblEntry *) node;

		if (rte->rtekind == RTE_CTE && (int) rte->ctelevelsup == *depth)
			rte->ctelevelsup++;
		return false;			/* query_tree_walker() goes on */
	}
	if (IsA(node, Query))
	{
		bool		result;

		(*depth)++;
		result = query_tree_walker((Query *) node, move_cte_references, context,
								   QTW_EXAMINE_RTES_BEFORE);
		(*depth)--;
		return result;
	}
	return expression_tree_walker(node, move_cte_references, context);
}

/*
 * Make a query that sorts the result of this one: the rows of a set operation
 * or of DISTINCT can't get another column.  The clauses after ORDER BY go along
 * with it, and WITH, which they can use.
 */
static Query *
sort_outside(Query *query, OraSort sort)
{
	Query	   *result = makeNode(Query);
	Query	   *subquery = copyObject(query);
	RangeTblEntry *rte = makeNode(RangeTblEntry);
	RangeTblRef *rtr = makeNode(RangeTblRef);
	List	   *names = NIL;
	SortKeys	keys = {.sort = sort, .tlist = &result->targetList};
	int			depth = 0;

	result->commandType = CMD_SELECT;
	result->querySource = query->querySource;
	result->queryId = query->queryId;
	result->canSetTag = query->canSetTag;
	result->hasSubLinks = checkExprHasSubLink(query->limitOffset) ||
		checkExprHasSubLink(query->limitCount);
	result->hasModifyingCTE = query->hasModifyingCTE;
	result->hasRecursive = query->hasRecursive;
	result->cteList = subquery->cteList;
	result->withFuncDefs = subquery->withFuncDefs;
	result->stmt_location = query->stmt_location;
	result->stmt_len = query->stmt_len;
	result->limitOffset = subquery->limitOffset;
	result->limitCount = subquery->limitCount;
	result->limitOption = subquery->limitOption;

	foreach_node(TargetEntry, tle, subquery->targetList)
	{
		Node	   *expr = (Node *) tle->expr;
		char	   *name = tle->resname ? tle->resname : "?column?";
		TargetEntry *column;

		column = makeTargetEntry((Expr *) makeVar(1, tle->resno, exprType(expr),
												  exprTypmod(expr),
												  exprCollation(without_sort_collation(expr)),
												  0),
								 tle->resno, tle->resname, tle->resjunk);
		if (is_referenced(tle->ressortgroupref, query->sortClause))
			column->ressortgroupref = tle->ressortgroupref;
		column->resorigtbl = tle->resorigtbl;
		column->resorigcol = tle->resorigcol;
		result->targetList = lappend(result->targetList, column);
		names = lappend(names, makeString(pstrdup(name)));
		tle->resname = pstrdup(name);
		tle->resjunk = false;
	}

	subquery->hasModifyingCTE = false;
	subquery->hasRecursive = false;
	subquery->cteList = NIL;
	subquery->withFuncDefs = NIL;
	subquery->sortClause = NIL;
	subquery->limitCount = NULL;
	subquery->limitOption = LIMIT_OPTION_COUNT;
	/* This keeps the planner from computing a subquery in the list twice */
	subquery->limitOffset = (Node *) makeConst(INT8OID, -1, InvalidOid,
											   sizeof(int64), Int64GetDatum(0),
											   false, true);
	IncrementVarSublevelsUp((Node *) subquery, 1, 1);
	(void) query_tree_walker(subquery, move_cte_references, &depth,
							 QTW_EXAMINE_RTES_BEFORE);

	rte->rtekind = RTE_SUBQUERY;
	rte->subquery = subquery;
	rte->eref = makeAlias("sorted", names);
	rte->inFromCl = true;
	rtr->rtindex = 1;
	result->rtable = list_make1(rte);
	result->jointree = makeFromExpr(list_make1(rtr), NULL);

	keys.orders = list_make1(query->sortClause);
	result->sortClause = use_sort_keys(query->sortClause, &keys);
	return result;
}

/*
 * The SEARCH clause of a recursive WITH query sorts its rows, too.
 */
static void
sort_recursion(SetOperationStmt *sos, OraSort sort)
{
	OraRecursion *recursion = copyObject(sos->oraRecursion);
	ListCell   *lcc,
			   *lco,
			   *lcl;

	forthree(lcc, recursion->searchCols, lco, recursion->searchOperators,
			 lcl, recursion->searchCollations)
	{
		Oid			type = list_nth_oid(sos->colTypes, lfirst_int(lcc) - 1);
		SortGroupClause *clause = makeNode(SortGroupClause);
		Var		   *var = makeVar(1, lfirst_int(lcc), type, -1, lfirst_oid(lcl), 0);
		Oid			gtop;
		Oid			sortop;
		Oid			eqop;
		Oid			collation;

		get_sort_group_operators(type, false, false, false, NULL, NULL, &gtop, NULL);
		clause->sortop = lfirst_oid(lco);
		clause->reverse_sort = clause->sortop == gtop;
		if (key_clause(clause, (Node *) var) != NULL &&
			get_key_operators(type, clause->reverse_sort, sort,
							  &sortop, &eqop, &collation))
		{
			lfirst_oid(lco) = sortop;
			lfirst_oid(lcl) = collation;
		}
	}
	sos->oraRecursion = recursion;
}

/*
 * The functions for regular expressions follow NLS_SORT with each value of
 * NLS_COMP.  They get the sort as their collation, see pg_set_regex_collation().
 */
void
ora_sort_regexp(FuncExpr *expr, OraSort sort)
{
	char	   *name;

	if (expr->inputcollid != DEFAULT_COLLATION_OID ||
		get_func_namespace(expr->funcid) != PG_SYS_NAMESPACE)
		return;
	name = get_func_name(expr->funcid);
	if (name == NULL || strncmp(name, "regexp_", 7) != 0)
		return;
	expr->inputcollid = ora_sort_collation(sort);
	if (!OidIsValid(expr->inputcollid))
		ora_old_extension();
}

/* Find equal strings by their keys, in place of the string itself */
static SortGroupClause *
group_in_place(SortGroupClause *clause, TargetEntry *tle, OraSort sort)
{
	SortGroupClause *result;

	check_not_lob((Node *) tle->expr);
	if (key_clause(clause, without_sort_collation((Node *) tle->expr)) == NULL)
		return clause;
	result = sort_in_place(clause, tle, sort);
	if (result == NULL)
		ora_old_extension();
	return result;
}

static void
group_set_operation(Node *node, OraSort sort)
{
	SetOperationStmt *stmt = (SetOperationStmt *) node;
	ListCell   *type,
			   *collation,
			   *group;
	List	   *collations = NIL;
	List	   *groups = NIL;

	if (!IsA(node, SetOperationStmt))
		return;
	group_set_operation(stmt->larg, sort);
	group_set_operation(stmt->rarg, sort);
	if (stmt->groupClauses == NIL)
		return;					/* UNION ALL */

	forthree(type, stmt->colTypes, collation, stmt->colCollations,
			 group, stmt->groupClauses)
	{
		Var		   *var = makeVar(1, 1, lfirst_oid(type), -1, lfirst_oid(collation), 0);
		TargetEntry *tle = makeTargetEntry((Expr *) var, 1, NULL, false);

		groups = lappend(groups, group_in_place(lfirst(group), tle, sort));
		collations = lappend_oid(collations, exprCollation((Node *) tle->expr));
	}
	stmt->colCollations = collations;
	stmt->groupClauses = groups;
}

/*
 * With NLS_COMP = LINGUISTIC, find equal strings by NLS_SORT in GROUP BY, DISTINCT
 * and set operations.  Any one of them is in the result.  The query is a copy, but
 * the clauses in it are not.
 */
void
ora_group_query(Query *query, OraSort sort)
{
	List	   *clauses = NIL;

	if (ora_sort_is_exact(sort))
		return;

	foreach_node(SortGroupClause, clause, query->groupClause)
	{
		TargetEntry *tle = get_sortgroupclause_tle(clause, query->targetList);
		Var		   *var = (Var *) tle->expr;
		RangeTblEntry *rte;

		/* The expression can be in an RTE of its own */
		if (IsA(var, Var) && var->varlevelsup == 0 && var->varattno > 0 &&
			(rte = rt_fetch(var->varno, query->rtable))->rtekind == RTE_GROUP)
		{
			ListCell   *expr = list_nth_cell(rte->groupexprs, var->varattno - 1);

			tle = makeTargetEntry(lfirst(expr), 1, NULL, false);
			clause = group_in_place(clause, tle, sort);
			lfirst(expr) = tle->expr;
		}
		else
			clause = group_in_place(clause, tle, sort);
		clauses = lappend(clauses, clause);
	}
	query->groupClause = clauses;

	clauses = NIL;
	foreach_node(SortGroupClause, clause, query->distinctClause)
	{
		TargetEntry *tle = get_sortgroupclause_tle(clause, query->targetList);
		SortGroupClause *result = group_in_place(clause, tle, sort);

		if (result != clause && query->hasDistinctOn)
			ereport(ERROR,
					(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
					 errmsg("%s is not supported with NLS_COMP = LINGUISTIC and this NLS_SORT",
							"DISTINCT ON"),
					 errhint("Use ALTER SESSION SET NLS_COMP = BINARY, or the function NLSSORT.")));
		clauses = lappend(clauses, result);
	}
	query->distinctClause = clauses;

	if (query->setOperations != NULL)
		group_set_operation(query->setOperations, sort);
}

/*
 * PARTITION BY finds equal strings by NLS_SORT, whatever NLS_COMP is.  Here the
 * strings are still needed, so the keys are other columns.
 */
static void
partition_by_keys(Query *query, OraSort sort)
{
	SortKeys	keys = {.sort = sort, .tlist = &query->targetList, .equality = true};

	if (ora_sort_is_exact(sort))
		return;
	foreach_node(WindowClause, window, query->windowClause)
	{
		keys.orders = lappend(keys.orders, window->partitionClause);
		keys.others = lappend(keys.others, window->orderClause);
	}
	keys.others = lappend(keys.others, query->groupClause);
	keys.others = lappend(keys.others, query->distinctClause);
	keys.others = lappend(keys.others, query->sortClause);
	foreach_node(WindowClause, window, query->windowClause)
		window->partitionClause = use_sort_keys(window->partitionClause, &keys);
}

/*
 * Change what a query is sorted by.  The query is a copy, but the clauses in it
 * are not.  The strings in its select list stay, and so does what finds equal
 * strings, except PARTITION BY if "fixed" is false.
 */
Query *
ora_sort_query(Query *query, OraSort sort, bool fixed)
{
	SortKeys	keys = {.sort = sort, .tlist = &query->targetList};
	bool		has_keys = false;
	bool		outside = false;

	if (query->connectBy != NULL && query->connectBy->siblingClause != NIL)
	{
		ConnectByClause *cb = query->connectBy;
		SortKeys	siblings = {.sort = sort, .tlist = &cb->siblingTlist};

		siblings.only_sorted = true;
		siblings.orders = list_make1(cb->siblingClause);
		cb->siblingClause = use_sort_keys(cb->siblingClause, &siblings);
	}

	if (query->setOperations != NULL && IsA(query->setOperations, SetOperationStmt) &&
		((SetOperationStmt *) query->setOperations)->oraRecursion != NULL)
		sort_recursion((SetOperationStmt *) query->setOperations, sort);

	if (query->commandType != CMD_SELECT ||
		(query->sortClause == NIL && query->windowClause == NIL))
		return query;

	if (!fixed)
		partition_by_keys(query, sort);
	foreach_node(WindowClause, window, query->windowClause)
	{
		keys.orders = lappend(keys.orders, window->orderClause);
		keys.others = lappend(keys.others, window->partitionClause);
	}
	keys.others = lappend(keys.others, query->groupClause);
	keys.others = lappend(keys.others, query->distinctClause);

	/* What does ORDER BY need? */
	foreach_node(SortGroupClause, clause, query->sortClause)
	{
		TargetEntry *tle = get_sortgroupclause_tle(clause, query->targetList);
		Node	   *expr = without_sort_collation((Node *) tle->expr);

		if (key_clause(clause, expr) == NULL)
			continue;
		has_keys = true;
		if (query->setOperations != NULL || query->distinctClause != NIL)
			outside = true;
	}

	/*
	 * FOR UPDATE must lock the rows in the order of the result, and only
	 * those that LIMIT leaves.  WHERE CURRENT OF relies on that, too.
	 */
	if (outside && query->rowMarks != NIL)
	{
		outside = false;
		keys.in_place = true;
	}

	/* PostgreSQL's DISTINCT ON depends on ORDER BY */
	if (query->hasDistinctOn)
		has_keys = outside = false;

	if (has_keys && !outside)
		keys.orders = lappend(keys.orders, query->sortClause);
	else
		keys.others = lappend(keys.others, query->sortClause);

	foreach_node(WindowClause, window, query->windowClause)
		window->orderClause = use_sort_keys(window->orderClause, &keys);
	if (outside)
		return sort_outside(query, sort);
	if (has_keys)
		query->sortClause = use_sort_keys(query->sortClause, &keys);
	return query;
}
