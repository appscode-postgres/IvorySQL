/*-------------------------------------------------------------------------
 *
 * number.c
 *    Output, type modifiers and comparisons of Oracle's NUMBER data type.
 *
 * Copyright (c) 2026, IvorySQL Global Development Team
 *
 * IDENTIFICATION
 *    contrib/ivorysql_ora/src/datatype/number.c
 *
 *-------------------------------------------------------------------------
 */

#include "postgres.h"

#include "access/htup_details.h"
#include "catalog/pg_cast.h"
#include "catalog/pg_opfamily.h"
#include "catalog/pg_type.h"
#include "fmgr.h"
#include "miscadmin.h"
#include "nodes/makefuncs.h"
#include "nodes/miscnodes.h"
#include "nodes/nodeFuncs.h"
#include "nodes/supportnodes.h"
#include "optimizer/clauses.h"
#include "optimizer/optimizer.h"
#include "parser/parse_func.h"
#include "utils/array.h"
#include "utils/fmgrprotos.h"
#include "utils/lsyscache.h"
#include "utils/numeric.h"
#include "utils/syscache.h"

/* the lowest scale of a NUMBER that is not a FLOAT */
#define NUMBER_MIN_SCALE		(-84)

PG_FUNCTION_INFO_V1(ora_number_out);
PG_FUNCTION_INFO_V1(ora_number_typmod_in);

/*
 * NUMBER's scale constrains input rounding, but should not force trailing
 * fractional zeros in its default text representation.  Normalize a copy for
 * output so the stored value, typmod and PostgreSQL numeric output are intact.
 * numeric_trim_scale also preserves the existing handling of special values.
 */
Datum
ora_number_out(PG_FUNCTION_ARGS)
{
	Datum		normalized;
	char	   *result;

	normalized = DirectFunctionCall1(numeric_trim_scale, PG_GETARG_DATUM(0));
	result = DatumGetCString(DirectFunctionCall1(numeric_out, normalized));
	pfree(DatumGetPointer(normalized));

	PG_RETURN_CSTRING(result);
}

/*
 * The type modifier of NUMBER(p), NUMBER(p,s) or NUMBER(p,-127).  The last one
 * is FLOAT(p), with a precision in bits.  Oracle describes the type like this,
 * too, and both parsers can read it.
 */
Datum
ora_number_typmod_in(PG_FUNCTION_ARGS)
{
	ArrayType  *ta = PG_GETARG_ARRAYTYPE_P(0);
	int32	   *typmods;
	int			n;

	typmods = ArrayGetIntegerTypmods(ta, &n);

	if (n == 2 && typmods[1] == NUMBER_FLOAT_SCALE)
	{
		if (typmods[0] < 1 || typmods[0] > NUMBER_FLOAT_MAX_PRECISION)
			ereport(ERROR,
					(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
					 errmsg("ORA-01724: floating point precision is out of range (1 to 126)")));
		PG_RETURN_INT32(make_number_float_typmod(typmods[0]));
	}

	/* older versions accepted any scale of PostgreSQL's numeric */
	if (n == 2 && typmods[1] < NUMBER_MIN_SCALE && !IsBinaryUpgrade)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("ORA-01728: numeric scale specifier is out of range (-84 to 127)")));

	return numerictypmodin(fcinfo);
}

/*
 * How a NUMBER is compared with a column of an integer type without converting
 * the column, so that an index of it can be used.
 *
 * number_int8_floor() and number_int8_ceil() return the next bigint that isn't
 * greater or less, or the one at the end of the range.  number_int8_exact()
 * returns the smallest bigint if the number isn't an integer, or if it is out
 * of range.  No smallint or integer has such a value, hence the results of
 *
 *		i < x		i < number_int8_ceil(x)
 *		i <= x		i <= number_int8_floor(x)
 *		i = x		i = number_int8_exact(x)
 *
 * and of the opposite comparisons are always the same.
 */
static bool
number_to_int8(Numeric num, int64 *result)
{
	ErrorSaveContext escontext = {T_ErrorSaveContext};

	if (!numeric_is_nan(num) && !numeric_is_inf(num))
	{
		*result = numeric_int8_safe(num, (Node *) &escontext);
		if (!escontext.error_occurred)
			return true;
	}
	*result = DatumGetBool(DirectFunctionCall2(numeric_lt,
											   NumericGetDatum(num),
											   NumericGetDatum(int64_to_numeric(0)))) ?
		PG_INT64_MIN : PG_INT64_MAX;
	return false;
}

PG_FUNCTION_INFO_V1(number_int8_floor);

Datum
number_int8_floor(PG_FUNCTION_ARGS)
{
	Datum		num = DirectFunctionCall1(numeric_floor, PG_GETARG_DATUM(0));
	int64		result;

	(void) number_to_int8(DatumGetNumeric(num), &result);
	PG_RETURN_INT64(result);
}

PG_FUNCTION_INFO_V1(number_int8_ceil);

Datum
number_int8_ceil(PG_FUNCTION_ARGS)
{
	Datum		num = DirectFunctionCall1(numeric_ceil, PG_GETARG_DATUM(0));
	int64		result;

	(void) number_to_int8(DatumGetNumeric(num), &result);
	PG_RETURN_INT64(result);
}

PG_FUNCTION_INFO_V1(number_int8_exact);

Datum
number_int8_exact(PG_FUNCTION_ARGS)
{
	Datum		num = DirectFunctionCall1(numeric_floor, PG_GETARG_DATUM(0));
	int64		result;

	if (!number_to_int8(DatumGetNumeric(num), &result) ||
		!DatumGetBool(DirectFunctionCall2(numeric_eq, num, PG_GETARG_DATUM(0))))
		result = PG_INT64_MIN;
	PG_RETURN_INT64(result);
}

/*
 * If this is an integer that was converted to NUMBER, return it.
 * ROWNUM, which is always positive, is as good.
 */
static Node *
get_converted_integer(Node *node)
{
	FuncExpr   *func = (FuncExpr *) node;
	Node	   *arg;
	Oid			type;
	HeapTuple	tup;
	Oid			castfunc;

	if (!IsA(node, FuncExpr) || list_length(func->args) != 1 ||
		func->funcresulttype != NUMBEROID)
		return NULL;
	arg = linitial(func->args);
	type = exprType(arg);
	if (type != INT2OID && type != INT4OID && type != INT8OID &&
		!IsA(arg, RownumExpr))
		return NULL;

	tup = SearchSysCache2(CASTSOURCETARGET, ObjectIdGetDatum(type),
						  ObjectIdGetDatum(NUMBEROID));
	if (!HeapTupleIsValid(tup))
		return NULL;
	castfunc = ((Form_pg_cast) GETSTRUCT(tup))->castfunc;
	ReleaseSysCache(tup);
	return castfunc == func->funcid ? arg : NULL;
}

/*
 * Does this have the output of a subquery, as in "x NOT IN (SELECT ...)"?  Its
 * values are as good as a column.
 */
static bool
contain_sublink_param(Node *node, void *context)
{
	if (node == NULL)
		return false;
	if (IsA(node, Param))
		return ((Param *) node)->paramkind == PARAM_SUBLINK;
	return expression_tree_walker(node, contain_sublink_param, context);
}

/*
 * Support function of the comparisons of NUMBER: replace the comparison of an
 * integer column with a value that has no columns, see above.
 */
PG_FUNCTION_INFO_V1(number_compare_support);

Datum
number_compare_support(PG_FUNCTION_ARGS)
{
	Node	   *rawreq = (Node *) PG_GETARG_POINTER(0);
	SupportRequestSimplify *req = (SupportRequestSimplify *) rawreq;
	PGFunction	compare;
	PGFunction	convert;
	const char *convert_name;
	CompareType cmptype;
	bool		negate = false;
	bool		swapped = false;
	FmgrInfo	flinfo;
	Node	   *left;
	Node	   *right;
	Node	   *integer;
	Oid			type;
	Oid			opno;
	Oid			funcid;
	Oid			argtype = NUMBEROID;
	Expr	   *value;

	if (!IsA(rawreq, SupportRequestSimplify) ||
		list_length(req->fcall->args) != 2)
		PG_RETURN_POINTER(NULL);

	left = linitial(req->fcall->args);
	right = lsecond(req->fcall->args);
	integer = get_converted_integer(left);
	if (integer == NULL)
	{
		integer = get_converted_integer(right);
		right = left;
		swapped = true;
	}
	if (integer == NULL ||
		(!contain_var_clause(integer) && !IsA(integer, RownumExpr)) ||
		contain_var_clause(right) || contain_sublink_param(right, NULL) ||
		contain_volatile_functions(right) ||
		expression_returns_set(right))
		PG_RETURN_POINTER(NULL);

	fmgr_info(req->fcall->funcid, &flinfo);
	compare = flinfo.fn_addr;
	if (compare == numeric_eq)
		cmptype = COMPARE_EQ;
	else if (compare == numeric_ne)
	{
		cmptype = COMPARE_EQ;
		negate = true;
	}
	else if (compare == numeric_lt)
		cmptype = swapped ? COMPARE_GT : COMPARE_LT;
	else if (compare == numeric_le)
		cmptype = swapped ? COMPARE_GE : COMPARE_LE;
	else if (compare == numeric_gt)
		cmptype = swapped ? COMPARE_LT : COMPARE_GT;
	else if (compare == numeric_ge)
		cmptype = swapped ? COMPARE_LE : COMPARE_GE;
	else
		PG_RETURN_POINTER(NULL);

	if (cmptype == COMPARE_EQ)
	{
		convert = number_int8_exact;
		convert_name = "number_int8_exact";
	}
	else if (cmptype == COMPARE_LT || cmptype == COMPARE_GE)
	{
		convert = number_int8_ceil;
		convert_name = "number_int8_ceil";
	}
	else
	{
		convert = number_int8_floor;
		convert_name = "number_int8_floor";
	}

	type = exprType(integer);

	/*
	 * A bigint can have the values at the end of the range.  But a constant that
	 * is another one is as good.  Otherwise the index is found later, see
	 * match_number_opclause_to_indexcol().
	 */
	if (type == INT8OID && !IsA(integer, RownumExpr))
	{
		int64		value;

		if (!IsA(right, Const) || ((Const *) right)->constisnull)
			PG_RETURN_POINTER(NULL);
		value = DatumGetInt64(DirectFunctionCall1(number_int8_exact,
												  ((Const *) right)->constvalue));
		if (value == PG_INT64_MIN)
			PG_RETURN_POINTER(NULL);
	}

	opno = get_opfamily_member_for_cmptype(INTEGER_BTREE_FAM_OID, type, INT8OID,
										   cmptype);
	if (negate && OidIsValid(opno))
		opno = get_negator(opno);
	if (!OidIsValid(opno))
		PG_RETURN_POINTER(NULL);

	if (IsA(right, Const))
	{
		Const	   *con = (Const *) right;

		value = (Expr *) makeConst(INT8OID, -1, InvalidOid, sizeof(int64),
								   con->constisnull ? (Datum) 0 :
								   DirectFunctionCall1(convert, con->constvalue),
								   con->constisnull, true);
	}
	else
	{
		funcid = LookupFuncName(list_make2(makeString("sys"),
										   makeString(pstrdup(convert_name))),
								1, &argtype, true);
		if (!OidIsValid(funcid))
			PG_RETURN_POINTER(NULL);
		value = (Expr *) makeFuncExpr(funcid, INT8OID, list_make1(right),
									  InvalidOid, InvalidOid,
									  COERCE_EXPLICIT_CALL);
	}

	PG_RETURN_POINTER(make_opclause(opno, BOOLOID, false, (Expr *) integer,
									value, InvalidOid, InvalidOid));
}
