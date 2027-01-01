/*-------------------------------------------------------------------------
 *
 * ora_number.c
 *	  Strings made of numbers as Oracle does it.
 *
 * Without a format, Oracle writes no zero before the decimal point, and uses
 * an exponent for numbers that don't fit.  In SQL, a string can have 40
 * characters with the sign and the decimal point, in PL/SQL it is longer.  The
 * format TM9 has another limit, and as few digits as possible.
 *
 * The output functions of the types are not affected, since clients and COPY
 * use them.  Therefore the parser puts one of the functions here into the
 * expression where a number is converted to a string, explicitly or not, but
 * only in Oracle mode.  An expression that is stored, for example of an index,
 * means the same in both modes then.
 *
 * Portions Copyright (c) 2026-2027, IvorySQL Global Development Team
 *
 * IDENTIFICATION
 *	  src/backend/utils/adt/ora_number.c
 *
 *-------------------------------------------------------------------------
 */
#include "postgres.h"

#include "access/htup_details.h"
#include "catalog/pg_namespace.h"
#include "catalog/pg_proc.h"
#include "catalog/pg_type.h"
#include "fmgr.h"
#include "nodes/makefuncs.h"
#include "nodes/nodeFuncs.h"
#include "parser/parse_coerce.h"
#include "parser/parse_node.h"
#include "utils/builtins.h"
#include "utils/fmgroids.h"
#include "utils/guc.h"
#include "utils/lsyscache.h"
#include "utils/numeric.h"
#include "utils/ora_compatible.h"
#include "utils/ora_nls.h"
#include "utils/ora_number.h"
#include "utils/syscache.h"

#define SQL_LENGTH		40
#define PLSQL_LENGTH	100
#define TM_LENGTH		64

/* A number is 0.DIGITS * 10 ^ point; zero has no digits */
typedef struct Decimal
{
	bool		negative;
	char	   *digits;			/* without zeros at the ends */
	int			ndigits;
	int			point;
} Decimal;

/* Shorten to this number of digits, and remove zeros at the end */
static void
round_digits(Decimal *dec, int ndigits)
{
	if (ndigits < dec->ndigits)
	{
		bool		up = ndigits >= 0 && dec->digits[ndigits] >= '5';

		dec->ndigits = Max(ndigits, 0);
		for (int i = ndigits - 1; up && i >= 0; i--)
		{
			if (dec->digits[i] < '9')
			{
				dec->digits[i]++;
				up = false;
			}
			else
				dec->ndigits = i;
		}
		if (up)
		{
			/* only nines */
			dec->digits[0] = '1';
			dec->ndigits = 1;
			dec->point++;
		}
	}
	while (dec->ndigits > 0 && dec->digits[dec->ndigits - 1] == '0')
		dec->ndigits--;
}

static void
get_decimal(const char *str, Decimal *dec)
{
	const char *p = str;
	bool		after_point = false;

	dec->negative = (*p == '-');
	if (dec->negative)
		p++;
	dec->digits = palloc(strlen(p) + 1);
	dec->ndigits = 0;
	dec->point = 0;
	for (; *p; p++)
	{
		if (*p == '.')
			after_point = true;
		else if (*p == '0' && dec->ndigits == 0)
		{
			if (after_point)
				dec->point--;
		}
		else
		{
			dec->digits[dec->ndigits++] = *p;
			if (!after_point)
				dec->point++;
		}
	}

	/*
	 * NUMBER has 20 digits to the base 100, of which the first one can be less
	 * than 10.
	 */
	round_digits(dec, dec->point % 2 == 0 ? 40 : 39);
}

/* Write without an exponent */
static char *
write_fixed(const Decimal *dec)
{
	StringInfoData buf;

	initStringInfo(&buf);
	if (dec->negative)
		appendStringInfoChar(&buf, '-');
	if (dec->ndigits == 0)
		appendStringInfoChar(&buf, '0');
	else
	{
		for (int i = 0; i < dec->point; i++)
			appendStringInfoChar(&buf, i < dec->ndigits ? dec->digits[i] : '0');
		if (dec->ndigits > dec->point)
			appendStringInfoChar(&buf, ora_nls->decimal);
		for (int i = dec->point; i < dec->ndigits; i++)
			appendStringInfoChar(&buf, i >= 0 ? dec->digits[i] : '0');
	}
	return buf.data;
}

/* Write with an exponent and "ndigits" digits, or as many as needed if it is 0 */
static char *
write_scientific(const Decimal *dec, int ndigits)
{
	StringInfoData buf;

	initStringInfo(&buf);
	if (dec->negative)
		appendStringInfoChar(&buf, '-');
	for (int i = 0; i < Max(ndigits, dec->ndigits); i++)
	{
		if (i == 1)
			appendStringInfoChar(&buf, ora_nls->decimal);
		appendStringInfoChar(&buf, i < dec->ndigits ? dec->digits[i] : '0');
	}
	if (dec->ndigits == 0)
		appendStringInfoString(&buf, "0E+00");
	else
		appendStringInfo(&buf, "E%c%02d", dec->point > 0 ? '+' : '-', abs(dec->point - 1));
	return buf.data;
}

/* Digits for which there is room beside sign, point and exponent */
static int
scientific_digits(const Decimal *dec, int length)
{
	return length - (dec->negative ? 1 : 0) - 1 - (abs(dec->point - 1) >= 100 ? 5 : 4);
}

/* Write with at most "length" characters */
static char *
write_default(Decimal *dec, int length)
{
	int			room;			/* digits with an exponent */
	char	   *result;

	result = write_fixed(dec);
	if (strlen(result) <= length)
		return result;

	room = scientific_digits(dec, length);
	if (dec->point > 0)
	{
		int			fixed = length - (dec->negative ? 1 : 0);

		if (dec->point <= fixed && dec->ndigits > dec->point)
		{
			round_digits(dec, Max(fixed - 1, dec->point));
			result = write_fixed(dec);
			if (strlen(result) <= length)
				return result;
		}
	}
	else
	{
		int			fixed = length - (dec->negative ? 1 : 0) - 1 + dec->point;

		if (fixed >= room)
		{
			round_digits(dec, fixed);
			return write_fixed(dec);
		}
	}
	round_digits(dec, room);
	/* 9.99E+99 can have become 1E+100 */
	room = scientific_digits(dec, length);
	return write_scientific(dec, room);
}

/* The usual case: nothing to round, only a 0 before the point or at the end */
static char *
write_short(const char *str)
{
	size_t		length = strlen(str);
	const char *point;
	char	   *result;
	char	   *out;

	if (length >= 39 || strchr(str, 'e') != NULL)
		return NULL;
	if (strcmp(str, "-0") == 0)
		str++;					/* only the binary types have it */
	point = strchr(str, '.');
	if (point == NULL)
		return pstrdup(str);

	while (str[length - 1] == '0')
		length--;
	if (str[length - 1] == '.')
		return pnstrdup(str, length - 1);
	result = out = palloc(length + 1);
	if (*str == '-')
		*out++ = *str++, length--;
	if (str[0] == '0' && str[1] == '.')
		str++, length--;
	memcpy(out, str, length);
	out[point - str] = ora_nls->decimal;
	out[length] = '\0';
	return result;
}

static Datum
number_to_text(const char *str, int32 typmod, bool plsql)
{
	char	   *result;
	Decimal		dec;

	/* NaN and infinity */
	if (strpbrk(str, "aI") != NULL)
		PG_RETURN_TEXT_P(cstring_to_text(str));

	result = write_short(str);
	if (result == NULL)
	{
		get_decimal(str, &dec);
		result = write_default(&dec, plsql ? PLSQL_LENGTH : SQL_LENGTH);
	}
	if (typmod >= VARHDRSZ && strlen(result) > typmod - VARHDRSZ)
		ereport(ERROR,
				(errcode(ERRCODE_STRING_DATA_RIGHT_TRUNCATION),
				 errmsg("ORA-25137: Data value out of range")));
	PG_RETURN_TEXT_P(cstring_to_text(result));
}

/*
 * ora_number_to_text(number, typmod, plsql)
 *
 * The second argument is that of an explicit cast to a string with a length,
 * or -1.
 */
Datum
ora_number_to_text(PG_FUNCTION_ARGS)
{
	return number_to_text(DatumGetCString(DirectFunctionCall1(numeric_out, PG_GETARG_DATUM(0))),
						  PG_GETARG_INT32(1), PG_GETARG_BOOL(2));
}

/* FLOAT is a NUMBER in Oracle */
static char *
float_digits(Datum value, PGFunction output)
{
	char	   *str = DatumGetCString(DirectFunctionCall1(output, value));

	if (strchr(str, 'e') == NULL)
		return str;
	/* without the exponent */
	return DatumGetCString(DirectFunctionCall1(numeric_out,
											   DirectFunctionCall3(numeric_in,
																   CStringGetDatum(str),
																   ObjectIdGetDatum(InvalidOid),
																   Int32GetDatum(-1))));
}

Datum
ora_float4_to_text(PG_FUNCTION_ARGS)
{
	return number_to_text(float_digits(PG_GETARG_DATUM(0), float4out),
						  PG_GETARG_INT32(1), PG_GETARG_BOOL(2));
}

Datum
ora_float8_to_text(PG_FUNCTION_ARGS)
{
	return number_to_text(float_digits(PG_GETARG_DATUM(0), float8out),
						  PG_GETARG_INT32(1), PG_GETARG_BOOL(2));
}

/* The formats TM and TM9, or TME */
char *
ora_number_tm(Numeric num, bool scientific)
{
	char	   *str = DatumGetCString(DirectFunctionCall1(numeric_out, NumericGetDatum(num)));
	char	   *result;
	Decimal		dec;

	if (strpbrk(str, "aI") != NULL)
		return str;
	get_decimal(str, &dec);
	if (!scientific)
	{
		result = write_fixed(&dec);
		if (strlen(result) <= TM_LENGTH)
			return result;
	}
	return write_scientific(&dec, 0);
}

/*
 * A format with EEEE, such as FMS9.99EEEE.  Returns NULL if it is another one.
 */
char *
ora_number_eeee(Numeric num, const char *fmt, char decimal)
{
	char	   *str;
	char	   *result;
	StringInfoData buf;
	Decimal		dec;
	bool		fill = true;
	bool		dollar = false;
	bool		zero = false;
	char		point = '\0';
	char		sign = ' ';		/* S at the beginning, s at the end, M or P */
	int			digits = 0;
	int			decimals = 0;
	int			width;

	if (pg_strncasecmp(fmt, "FM", 2) == 0)
	{
		fill = false;
		fmt += 2;
	}
	if (*fmt == 'S' || *fmt == 's')
	{
		sign = 'S';
		fmt++;
	}
	for (;; fmt++)
	{
		if (*fmt == '$' && !dollar)
			dollar = true;
		else if (*fmt == '9' || *fmt == '0')
		{
			if (point)
				decimals++;
			else
			{
				digits++;
				zero |= (*fmt == '0');
			}
		}
		else if ((*fmt == '.' || *fmt == 'D' || *fmt == 'd') && !point)
			point = (*fmt == '.') ? '.' : decimal;
		else
			break;
	}
	if (pg_strncasecmp(fmt, "EEEE", 4) != 0 || digits + decimals == 0)
		return NULL;
	fmt += 4;
	if (*fmt != '\0' && sign == ' ')
	{
		if (pg_strcasecmp(fmt, "MI") == 0)
			sign = 'M';
		else if (pg_strcasecmp(fmt, "PR") == 0)
			sign = 'P';
		else if (pg_strcasecmp(fmt, "S") == 0)
			sign = 's';
		else
			return NULL;
	}
	else if (*fmt != '\0')
		return NULL;

	str = DatumGetCString(DirectFunctionCall1(numeric_out, NumericGetDatum(num)));
	if (strpbrk(str, "aI") != NULL)
		return NULL;
	get_decimal(str, &dec);
	round_digits(&dec, decimals + 1);

	initStringInfo(&buf);
	if (sign == 'S')
		appendStringInfoChar(&buf, dec.negative ? '-' : '+');
	else if (dec.negative && (sign == ' ' || sign == 'P'))
		appendStringInfoChar(&buf, sign == 'P' ? '<' : '-');
	if (dollar)
		appendStringInfoChar(&buf, '$');
	if (dec.ndigits > 0)
		appendStringInfoChar(&buf, dec.digits[0]);
	else if (zero || decimals == 0 || !fill)
		appendStringInfoChar(&buf, '0');
	if (point)
		appendStringInfoChar(&buf, point);
	for (int i = 1; i <= decimals && (fill || i < dec.ndigits); i++)
		appendStringInfoChar(&buf, i < dec.ndigits ? dec.digits[i] : '0');
	if (dec.ndigits == 0)
		dec.point = 1;
	appendStringInfo(&buf, "E%c%02d", dec.point > 0 ? '+' : '-', abs(dec.point - 1));

	/* there is room for three digits of the exponent, and the sign */
	width = 1 + (point ? 1 : 0) + decimals + 5 + (dollar ? 1 : 0) +
		(sign == 'M' || sign == 's' ? 0 : 1);
	if (fill && buf.len < width)
	{
		result = palloc(width + 2);
		memset(result, ' ', width);
		strcpy(result + width - buf.len, buf.data);
		resetStringInfo(&buf);
		appendStringInfoString(&buf, result);
	}

	if (sign == 's')
		appendStringInfoChar(&buf, dec.negative ? '-' : '+');
	else if (sign == 'M' && (dec.negative || fill))
		appendStringInfoChar(&buf, dec.negative ? '-' : ' ');
	else if (sign == 'P' && (dec.negative || fill))
		appendStringInfoChar(&buf, dec.negative ? '>' : ' ');
	return buf.data;
}

/* ----------
 * Use in expressions
 * ----------
 */

static Oid
number_function(Oid type)
{
	switch (type)
	{
		case NUMERICOID:
		case NUMBEROID:
			return F_ORA_NUMBER_TO_TEXT;
		case FLOAT4OID:
			return F_ORA_FLOAT4_TO_TEXT;
		case FLOAT8OID:
			return F_ORA_FLOAT8_TO_TEXT;
		default:
			return InvalidOid;
	}
}

static FuncExpr *
make_call(ParseState *pstate, Oid function, Node *number, int32 typmod,
		  CoercionForm format, int location)
{
	bool		plsql = pstate != NULL && pstate->p_plisql_expr;
	FuncExpr   *result;

	result = makeFuncExpr(function, TEXTOID,
						  list_make3(number,
									 makeConst(INT4OID, -1, InvalidOid, sizeof(int32),
											   Int32GetDatum(typmod), false, true),
									 makeConst(BOOLOID, -1, InvalidOid, sizeof(bool),
											   BoolGetDatum(plsql), false, true)),
						  InvalidOid, InvalidOid, format);
	result->location = location;
	return result;
}

/*
 * Convert an interval as TO_CHAR does it, which knows the precision of the
 * expression.  Returns NULL for other types.
 */
static Expr *
interval_as_to_char(Node *node, int location)
{
	Oid			type = getBaseType(exprType(node));
	Oid			function;
	FuncExpr   *result;

	if (type != DSINTERVALOID && type != YMINTERVALOID)
		return NULL;
	function = GetSysCacheOid3(PROCNAMEARGSNSP, Anum_pg_proc_oid,
							   CStringGetDatum("to_char"),
							   PointerGetDatum(buildoidvector(&type, 1)),
							   ObjectIdGetDatum(PG_SYS_NAMESPACE));
	if (!OidIsValid(function))
		return NULL;
	result = makeFuncExpr(function, get_func_rettype(function), list_make1(node),
						  InvalidOid, InvalidOid, COERCE_IMPLICIT_CAST);
	result->location = location;
	return (Expr *) result;
}

/*
 * Convert a number or an interval to a string, where the parser would use the
 * functions for input and output otherwise.  Returns NULL for other types, and
 * in PostgreSQL mode.
 */
Node *
OraCoerceNumberToString(ParseState *pstate, Node *node, Oid target, int32 typmod,
						CoercionContext ccontext, CoercionForm cformat, int location)
{
	Oid			function;
	Expr	   *call;
	CoerceViaIO *iocoerce;

	if (compatible_db != ORA_PARSER || TypeCategory(target) != TYPCATEGORY_STRING ||
		target == NAMEOID || target == CHAROID ||
		(pstate != NULL && pstate->p_pg_number_text))
		return NULL;

	function = number_function(getBaseType(exprType(node)));
	if (!OidIsValid(function))
	{
		call = interval_as_to_char(node, location);
		if (call == NULL)
			return NULL;
		return (Node *) makeRelabelType(call, target, -1, InvalidOid, cformat);
	}

	call = (Expr *) make_call(pstate, function, node,
							  ccontext == COERCION_EXPLICIT ? typmod : -1,
							  target == TEXTOID ? cformat : COERCE_IMPLICIT_CAST,
							  location);
	if (target == TEXTOID)
		return (Node *) call;

	if (IsBinaryCoercible(TEXTOID, target))
	{
		RelabelType *relabel = makeRelabelType(call, target, -1, InvalidOid, cformat);

		relabel->location = location;
		return (Node *) relabel;
	}

	iocoerce = makeNode(CoerceViaIO);
	iocoerce->arg = call;
	iocoerce->resulttype = target;
	iocoerce->coerceformat = cformat;
	iocoerce->location = location;
	return (Node *) iocoerce;
}

/*
 * In Oracle mode, is this a conversion that OraCoerceNumberToString would
 * replace?  If so, the expression was made in PostgreSQL mode.  It is displayed
 * with the type pg_catalog.text, or the operator pg_catalog.||, for which the
 * parser keeps PostgreSQL's conversion, so dumps don't change its meaning.
 */
bool
OraIsPostgresNumberText(Node *number, Oid target)
{
	Oid			type;

	if (compatible_db != ORA_PARSER || TypeCategory(target) != TYPCATEGORY_STRING ||
		target == NAMEOID || target == CHAROID)
		return false;
	type = getBaseType(exprType(number));
	return OidIsValid(number_function(type)) || type == DSINTERVALOID ||
		type == YMINTERVALOID;
}

/* TO_CHAR(number) in an expression of PL/iSQL, where the result can be longer */
Node *
OraPlsqlToChar(ParseState *pstate, Node *node)
{
	FuncExpr   *expr = (FuncExpr *) node;
	FuncExpr   *result;
	HeapTuple	tup;
	Form_pg_proc proc;
	bool		is_to_char;
	Oid			function;

	if (!IsA(node, FuncExpr) || !FUNC_EXPR_FROM_PG_PROC(expr->function_from) ||
		list_length(expr->args) != 1)
		return node;
	function = number_function(getBaseType(exprType(linitial(expr->args))));
	if (!OidIsValid(function))
		return node;
	tup = SearchSysCache1(PROCOID, ObjectIdGetDatum(expr->funcid));
	if (!HeapTupleIsValid(tup))
		elog(ERROR, "cache lookup failed for function %u", expr->funcid);
	proc = (Form_pg_proc) GETSTRUCT(tup);
	is_to_char = proc->pronamespace == PG_SYS_NAMESPACE &&
		strcmp(NameStr(proc->proname), "to_char") == 0;
	ReleaseSysCache(tup);
	if (!is_to_char)
		return node;

	result = make_call(pstate, function, linitial(expr->args), -1,
					   COERCE_EXPLICIT_CALL, expr->location);
	result->funcresulttype = expr->funcresulttype;
	return (Node *) result;
}
