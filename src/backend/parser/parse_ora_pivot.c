/*-------------------------------------------------------------------------
 *
 * parse_ora_pivot.c
 *	  PIVOT and UNPIVOT of Oracle
 *
 * The grammar turns "source PIVOT (...)" into a subquery with the source as its
 * only FROM item and an OraPivot node instead of a target list.  Here it becomes
 * an ordinary query, so nothing else has to know about it, and the definition of
 * a view can be dumped as that:
 *
 *		emp PIVOT (SUM(sal) FOR job IN ('CLERK' AS c, 'BOSS' AS b))
 *
 * is
 *
 *		SELECT <other columns of emp>, SUM(sal) FILTER (WHERE job = 'CLERK') AS c,
 *			SUM(sal) FILTER (WHERE job = 'BOSS') AS b
 *		FROM emp GROUP BY <other columns of emp>
 *
 * and
 *
 *		t UNPIVOT (v FOR n IN (x, y))
 *
 * is
 *
 *		SELECT <other columns of t>, n, v
 *		FROM t, LATERAL (VALUES ('X', x), ('Y', y)) unpivot (n, v)
 *		WHERE v IS NOT NULL
 *
 * Portions Copyright (c) 2023-2026, IvorySQL Global Development Team
 *
 *
 * IDENTIFICATION
 *	  src/backend/parser/parse_ora_pivot.c
 *
 *-------------------------------------------------------------------------
 */
#include "postgres.h"

#include "access/sysattr.h"
#include "nodes/makefuncs.h"
#include "nodes/nodeFuncs.h"
#include "optimizer/clauses.h"
#include "optimizer/optimizer.h"
#include "parser/parse_clause.h"
#include "parser/parse_collate.h"
#include "parser/parse_expr.h"
#include "parser/parse_ora_pivot.h"
#include "parser/parse_relation.h"
#include "parser/parse_target.h"
#include "parser/scansup.h"
#include "rewrite/rewriteManip.h"
#include "utils/builtins.h"
#include "utils/guc.h"
#include "utils/ora_compatible.h"

/* A name as Oracle would show it: our lower case is its upper case. */
static char *
oracle_form(const char *name)
{
	int			len = strlen(name);

	if (enable_case_switch && identifier_case_switch == INTERCHANGE)
		return identifier_case_transform(name, len);
	if (identifier_is_lower(name, len))
		return upcase_identifier(name, len, false, false);
	return pstrdup(name);
}

/*
 * The reverse, as ora_scan.l does for a quoted identifier.  Without a case
 * switch the query has to spell a name with quotes as it is, but needs no quotes
 * for a name that consists of aliases.
 */
static char *
internal_form(const char *name, bool needs_quotes)
{
	int			len = strlen(name);
	char	   *result;

	if (enable_case_switch && identifier_case_switch == INTERCHANGE)
		result = identifier_case_transform(name, len);
	else if (identifier_is_upper(name, len) &&
			 (!needs_quotes ||
			  (enable_case_switch && identifier_case_switch == LOWERCASE)))
		result = downcase_identifier(name, len, true, true);
	else
		result = pstrdup(name);
	truncate_identifier(result, strlen(result), true);
	return result;
}

/* Oracle shows a negative number in parentheses. */
static void
finish_value_text(StringInfo buf, int start)
{
	const char *text = buf->data + start;

	if (text[0] == '-' && text[1] != '\0' &&
		strspn(text + 1, "0123456789.") == strlen(text + 1))
	{
		char	   *number = pstrdup(text);

		buf->len = start;
		appendStringInfo(buf, "(%s)", number);
		pfree(number);
	}
}

/*
 * The name of a column for a value without an alias is the text of the value,
 * in upper case and without spaces, except for what is in quotes.
 */
static void
append_value_text(StringInfo buf, ParseState *pstate, OraPivotItem *item)
{
	const char *p;
	const char *end;
	char		quote = '\0';
	int			start;
	int			depth = 0;

	if (pstate->p_sourcetext == NULL || item->location < 0 ||
		item->end > strlen(pstate->p_sourcetext))
		ereport(ERROR,
				(errcode(ERRCODE_SYNTAX_ERROR),
				 errmsg("a value of PIVOT needs an alias here"),
				 parser_errposition(pstate, item->location)));

	p = pstate->p_sourcetext + item->location;
	end = pstate->p_sourcetext + item->end;
	if (item->isrow)
	{
		/* (1, 'x') is 1_'x' */
		p++;
		while (end > p && end[-1] != ')')
			end--;
		end--;
	}
	start = buf->len;
	while (p < end)
	{
		if (quote)
		{
			if (*p == quote)
				quote = '\0';
			appendStringInfoChar(buf, *p++);
		}
		else if (*p == '\'' || *p == '"')
		{
			quote = *p;
			appendStringInfoChar(buf, *p++);
		}
		else if (scanner_isspace(*p))
			p++;
		else if (p[0] == '-' && p[1] == '-')
		{
			while (p < end && *p != '\n')
				p++;
		}
		else if (p[0] == '/' && p[1] == '*')
		{
			p += 2;
			while (p < end && !(p[0] == '*' && p[1] == '/'))
				p++;
			p += 2;
		}
		else if (*p == ',' && item->isrow && depth == 0)
		{
			finish_value_text(buf, start);
			appendStringInfoChar(buf, '_');
			start = buf->len;
			p++;
		}
		else
		{
			if (*p == '(')
				depth++;
			else if (*p == ')')
				depth--;
			appendStringInfoChar(buf, pg_toupper((unsigned char) *p++));
		}
	}
	finish_value_text(buf, start);
}

/* Name of the column for a value and an aggregate */
static char *
pivot_column_name(ParseState *pstate, OraPivotItem *item, ResTarget *agg)
{
	StringInfoData buf;

	if (item->name != NULL && agg->name == NULL)
		return item->name;

	initStringInfo(&buf);
	if (item->name != NULL)
		appendStringInfoString(&buf, oracle_form(item->name));
	else
		append_value_text(&buf, pstate, item);
	if (agg->name != NULL)
		appendStringInfo(&buf, "_%s", oracle_form(agg->name));
	return internal_form(buf.data, item->name == NULL);
}

/* Make sure that an expression before FOR is an aggregate of the source. */
static void
check_aggregate(ParseState *pstate, Node *node)
{
	Node	   *expr;

	if (IsA(node, JsonObjectAgg) || IsA(node, JsonArrayAgg))
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("JSON_OBJECTAGG and JSON_ARRAYAGG are not supported in PIVOT"),
				 parser_errposition(pstate, exprLocation(node))));
	expr = transformExpr(pstate, copyObject(node), EXPR_KIND_SELECT_TARGET);
	if (!IsA(node, FuncCall) || !IsA(expr, Aggref) ||
		((Aggref *) expr)->agglevelsup != 0)
		ereport(ERROR,
				(errcode(ERRCODE_SYNTAX_ERROR),
				 errmsg("ORA-56902: non-aggregate expressions inside the PIVOT clause"),
				 parser_errposition(pstate, exprLocation(node))));
}

/* Does an expression have a bind variable, or a variable of PL/iSQL? */
static bool
contain_param_walker(Node *node, void *context)
{
	if (node == NULL)
		return false;
	if (IsA(node, Param))
		return true;
	return expression_tree_walker(node, contain_param_walker, context);
}

/* A string literal as VARCHAR2, other values as they are */
static Node *
string_as_varchar2(Node *value)
{
	TypeCast   *cast;

	if (!IsA(value, A_Const) || ((A_Const *) value)->isnull ||
		!IsA(&((A_Const *) value)->val, String))
		return value;

	cast = makeNode(TypeCast);
	cast->arg = value;
	cast->typeName = makeTypeNameFromNameList(list_make2(makeString("sys"),
														 makeString("oravarcharchar")));
	cast->location = -1;
	return (Node *) cast;
}

/* Make sure that a value in the IN list is a constant. */
static void
check_constant(ParseState *pstate, Node *value)
{
	bool		save_hassublinks = pstate->p_hasSubLinks;
	bool		save_hasaggs = pstate->p_hasAggs;
	Node	   *expr = transformExpr(pstate, copyObject(value),
									 EXPR_KIND_SELECT_TARGET);

	if (contain_param_walker(expr, NULL))
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("ORA-56900: The bind variable is not supported inside a pivot or unpivot operation."),
				 parser_errposition(pstate, exprLocation(value))));
	if (contain_var_clause(expr) || contain_subplans(expr) ||
		contain_vars_of_level(expr, 1) ||
		contain_aggs_of_level(expr, 0) || contain_windowfuncs(expr) ||
		expression_returns_set(expr) || contain_volatile_functions(expr))
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("ORA-56901: non-constant expression is not allowed for pivot|unpivot values"),
				 parser_errposition(pstate, exprLocation(value))));
	pstate->p_hasSubLinks = save_hassublinks;
	pstate->p_hasAggs = save_hasaggs;
}

/* A reference to a column of the source */
static Node *
make_column_ref(const char *name, int location)
{
	ColumnRef  *ref = makeNode(ColumnRef);

	ref->fields = list_make1(makeString(pstrdup(name)));
	ref->location = location;
	return (Node *) ref;
}

/* Add a column to the ones that don't get into the result as they are. */
static void
use_source_column(ParseState *pstate, ParseNamespaceItem *source,
				  const char *name, int location, Bitmapset **used)
{
	Node	   *var = scanNSItemForColumn(pstate, source, 0, name, location);

	/* don't take one of an outer query */
	if (var == NULL)
		errorMissingColumn(pstate, NULL, name, location);
	pull_varattnos(var, source->p_rtindex, used);
}

/*
 * The condition for a value of PIVOT.  NULL stands for the rows without a value
 * in the column, also if it is written as an empty string.
 */
static Node *
make_value_test(ParseState *pstate, const char *column, Node *value,
				int location)
{
	A_Expr	   *test = makeSimpleA_Expr(AEXPR_OP, "=",
										make_column_ref(column, location),
										copyObject(value),
										exprLocation(value));
	Node	   *expr = transformExpr(pstate, (Node *) copyObject(test),
									 EXPR_KIND_SELECT_TARGET);

	assign_expr_collations(pstate, expr);
	expr = eval_const_expressions(NULL, expr);
	if (IsA(expr, Const) && ((Const *) expr)->constisnull)
	{
		NullTest   *nulltest = makeNode(NullTest);

		nulltest->arg = (Expr *) make_column_ref(column, location);
		nulltest->nulltesttype = IS_NULL;
		nulltest->location = -1;
		return (Node *) nulltest;
	}
	/* We may not know the value yet. */
	if (contain_mutable_functions(expr))
		test->kind = AEXPR_NOT_DISTINCT;
	return (Node *) test;
}

/*
 * Raise an error if two columns of the result would have the same name.  The
 * columns from nvalues on are those for the values of PIVOT.
 */
static void
check_duplicate_names(ParseState *pstate, List *tlist, int nvalues, int location)
{
	foreach_node(TargetEntry, tle, tlist)
	{
		foreach_node(TargetEntry, other, tlist)
		{
			if (other == tle)
				break;
			if (strcmp(tle->resname, other->resname) != 0)
				continue;
			if (foreach_current_index(other) >= nvalues)
				ereport(ERROR,
						(errcode(ERRCODE_DUPLICATE_COLUMN),
						 errmsg("ORA-56907: %s: Duplicate column names are generated due to pivot values being too long or due to the absence of unique and short aliases for both pivot values and aggregates.",
								oracle_form(tle->resname)),
						 parser_errposition(pstate, location)));
			ereport(ERROR,
					(errcode(ERRCODE_DUPLICATE_COLUMN),
					 errmsg("ORA-00918: column ambiguously defined"),
					 errdetail("The name \"%s\" appears more than once in the result of PIVOT or UNPIVOT.",
							   tle->resname),
					 parser_errposition(pstate, location)));
		}
	}
}

/*
 * OraPivotFromClause
 *		The FROM clause for the query: UNPIVOT needs the list of values.
 */
List *
OraPivotFromClause(ParseState *pstate, OraPivot *pivot, List *fromClause)
{
	RangeSubselect *range;
	SelectStmt *values;

	if (!pivot->unpivot)
		return fromClause;

	values = makeNode(SelectStmt);
	foreach_node(OraPivotItem, item, pivot->items)
	{
		List	   *row = NIL;

		if (list_length(item->columns) != list_length(pivot->measures))
			ereport(ERROR,
					(errcode(ERRCODE_SYNTAX_ERROR),
					 errmsg(list_length(item->columns) < list_length(pivot->measures) ?
							"ORA-00947: not enough values" :
							"ORA-00913: too many values"),
					 errdetail("Each item in the IN list of UNPIVOT needs as many columns as there are names before FOR."),
					 parser_errposition(pstate, item->location)));

		if (item->val == NULL)
		{
			/* by default, it's the name of the column for all of them */
			StringInfoData buf;
			A_Const    *con;

			initStringInfo(&buf);
			foreach_node(String, column, item->columns)
			{
				const char *name = strVal(column);

				if (buf.len > 0)
					appendStringInfoChar(&buf, '_');
				appendStringInfoString(&buf, oracle_form(name));
			}
			con = makeNode(A_Const);
			con->val.sval.type = T_String;
			con->val.sval.sval = buf.data;
			con->location = -1;
			for (int i = 0; i < list_length(pivot->names); i++)
				row = lappend(row, string_as_varchar2((Node *) copyObject(con)));
		}
		else if (item->isrow)
		{
			foreach_ptr(Node, val, ((RowExpr *) item->val)->args)
				row = lappend(row, string_as_varchar2(val));
		}
		else
			row = list_make1(string_as_varchar2(item->val));
		if (list_length(row) != list_length(pivot->names))
			ereport(ERROR,
					(errcode(ERRCODE_SYNTAX_ERROR),
					 errmsg(list_length(row) < list_length(pivot->names) ?
							"ORA-00947: not enough values" :
							"ORA-00913: too many values"),
					 parser_errposition(pstate, item->location)));
		foreach_node(String, column, item->columns)
			row = lappend(row, make_column_ref(strVal(column), item->location));
		values->valuesLists = lappend(values->valuesLists, row);
	}

	range = makeNode(RangeSubselect);
	range->lateral = true;
	range->subquery = (Node *) values;
	range->alias = makeAlias("unpivot", list_concat_copy(pivot->names,
														 pivot->measures));
	return list_make2(linitial(fromClause), range);
}

/*
 * OraTransformPivot
 *		Make the target list, and the GROUP BY clause for PIVOT or the condition
 *		for UNPIVOT.
 *
 * This is called after the FROM clause has been transformed.
 */
List *
OraTransformPivot(ParseState *pstate, OraPivot *pivot, List **groupClause,
				  Node **qual)
{
	ParseNamespaceItem *source = linitial(pstate->p_namespace);
	List	   *result = NIL;
	List	   *columns = NIL;
	List	   *cells = NIL;
	Bitmapset  *used = NULL;

	if (pivot->unpivot)
	{
		ParseNamespaceItem *values = lsecond(pstate->p_namespace);
		List	   *nulltests = NIL;

		foreach_node(OraPivotItem, item, pivot->items)
		{
			if (item->val != NULL)
			{
				if (item->isrow)
				{
					foreach_ptr(Node, val, ((RowExpr *) item->val)->args)
						check_constant(pstate, val);
				}
				else
					check_constant(pstate, item->val);
			}
			foreach_node(String, column, item->columns)
				use_source_column(pstate, source, strVal(column),
								  item->location, &used);
		}

		cells = expandNSItemAttrs(pstate, values, 0, true, -1);
		if (!pivot->include_nulls)
		{
			foreach_node(TargetEntry, tle, cells)
			{
				NullTest   *test;

				if (foreach_current_index(tle) < list_length(pivot->names))
					continue;
				test = makeNode(NullTest);
				test->arg = copyObject(tle->expr);
				test->nulltesttype = IS_NOT_NULL;
				test->argisrow = false;
				test->location = -1;
				nulltests = lappend(nulltests, test);
			}
			*qual = (Node *) make_orclause(nulltests);
			if (list_length(nulltests) == 1)
				*qual = linitial(nulltests);
		}
	}
	else
	{
		foreach_node(String, name, pivot->names)
			use_source_column(pstate, source, strVal(name), pivot->location,
							  &used);
		foreach_node(ResTarget, agg, pivot->aggs)
			check_aggregate(pstate, agg->val);

		foreach_node(OraPivotItem, item, pivot->items)
		{
			if (item->isrow)
			{
				foreach_ptr(Node, val, ((RowExpr *) item->val)->args)
					check_constant(pstate, val);
			}
			else
				check_constant(pstate, item->val);
			if ((item->isrow ? list_length(((RowExpr *) item->val)->args) : 1) !=
				list_length(pivot->names))
				ereport(ERROR,
						(errcode(ERRCODE_SYNTAX_ERROR),
						 errmsg("the number of values does not match the number of columns of PIVOT"),
						 parser_errposition(pstate, item->location)));

			foreach_node(ResTarget, agg, pivot->aggs)
			{
				FuncCall   *func = (FuncCall *) copyObject(agg->val);
				List	   *tests = NIL;
				TargetEntry *tle;

				foreach_node(String, name, pivot->names)
				{
					Node	   *val = item->isrow ?
						list_nth(((RowExpr *) item->val)->args,
								 foreach_current_index(name)) : item->val;

					tests = lappend(tests,
									make_value_test(pstate, strVal(name), val,
													pivot->location));
				}
				if (func->agg_filter != NULL)
					tests = lappend(tests, func->agg_filter);
				func->agg_filter = list_length(tests) == 1 ? linitial(tests) :
					(Node *) makeBoolExpr(AND_EXPR, tests, -1);

				tle = transformTargetEntry(pstate, (Node *) func, NULL,
										   EXPR_KIND_SELECT_TARGET,
										   pivot_column_name(pstate, item, agg),
										   false);
				pull_varattnos((Node *) tle->expr, source->p_rtindex, &used);
				cells = lappend(cells, tle);
			}
		}
	}

	/* The other columns of the source come first. */
	foreach_node(TargetEntry, tle, expandNSItemAttrs(pstate, source, 0, true, -1))
	{
		Bitmapset  *attnos = NULL;

		pull_varattnos((Node *) tle->expr, source->p_rtindex, &attnos);
		if (!bms_overlap(attnos, used))
			columns = lappend(columns, tle);
	}
	result = list_concat_copy(columns, cells);
	pstate->p_next_resno = 1;
	foreach_node(TargetEntry, tle, result)
		tle->resno = pstate->p_next_resno++;
	check_duplicate_names(pstate, result,
						  list_length(pivot->unpivot ? result : columns),
						  pivot->location);

	if (!pivot->unpivot)
	{
		foreach_node(TargetEntry, tle, columns)
			*groupClause = addTargetToGroupList(pstate, tle, *groupClause,
												result, -1);
	}
	return result;
}
