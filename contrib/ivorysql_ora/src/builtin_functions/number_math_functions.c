/*-------------------------------------------------------------------------
 *
 * number_math_functions.c
 *	  Mathematical functions and aggregates of Oracle's NUMBER data type
 *
 * A NUMBER is a numeric.  Where a result is inexact, the functions of numeric
 * may deliver no more than 16 significant digits, as many as double precision
 * has.  In Oracle, a NUMBER holds 20 base-100 digits, which are 39 or 40
 * decimal ones, and the results of SQRT, EXP, LN, LOG and POWER have that many.
 * So get at least as many digits here, still from the functions of numeric.
 *
 * Portions Copyright (c) 2023-2026, IvorySQL Global Development Team
 *
 * IDENTIFICATION
 *	  contrib/ivorysql_ora/src/builtin_functions/number_math_functions.c
 *
 *-------------------------------------------------------------------------
 */
#include "postgres.h"

#include <math.h>

#include "catalog/pg_type.h"
#include "common/shortest_dec.h"
#include "fmgr.h"
#include "nodes/miscnodes.h"
#include "utils/array.h"
#include "utils/fmgrprotos.h"
#include "utils/numeric.h"
#include "utils/ora_compatible.h"

/* decimal places of a NUMBER that is at least 1 and less than 100 */
#define NUMBER_UNIT_SCALE	38

PG_FUNCTION_INFO_V1(ora_number_round);
PG_FUNCTION_INFO_V1(ora_number_trunc);
PG_FUNCTION_INFO_V1(ora_number_mod);
PG_FUNCTION_INFO_V1(ora_int2_mod);
PG_FUNCTION_INFO_V1(ora_int4_mod);
PG_FUNCTION_INFO_V1(ora_int8_mod);
PG_FUNCTION_INFO_V1(ora_number_remainder);
PG_FUNCTION_INFO_V1(ora_double_remainder);
PG_FUNCTION_INFO_V1(ora_number_sqrt);
PG_FUNCTION_INFO_V1(ora_number_exp);
PG_FUNCTION_INFO_V1(ora_number_ln);
PG_FUNCTION_INFO_V1(ora_number_log);
PG_FUNCTION_INFO_V1(ora_number_power);
PG_FUNCTION_INFO_V1(ora_number_sin);
PG_FUNCTION_INFO_V1(ora_number_cos);
PG_FUNCTION_INFO_V1(ora_number_tan);
PG_FUNCTION_INFO_V1(ora_number_asin);
PG_FUNCTION_INFO_V1(ora_number_acos);
PG_FUNCTION_INFO_V1(ora_number_atan);
PG_FUNCTION_INFO_V1(ora_number_atan2);
PG_FUNCTION_INFO_V1(ora_number_sinh);
PG_FUNCTION_INFO_V1(ora_number_cosh);
PG_FUNCTION_INFO_V1(ora_number_tanh);
PG_FUNCTION_INFO_V1(ora_number_div);
PG_FUNCTION_INFO_V1(ora_int2_int2_div);
PG_FUNCTION_INFO_V1(ora_int2_int4_div);
PG_FUNCTION_INFO_V1(ora_int2_int8_div);
PG_FUNCTION_INFO_V1(ora_int4_int2_div);
PG_FUNCTION_INFO_V1(ora_int4_int4_div);
PG_FUNCTION_INFO_V1(ora_int4_int8_div);
PG_FUNCTION_INFO_V1(ora_int8_int2_div);
PG_FUNCTION_INFO_V1(ora_int8_int4_div);
PG_FUNCTION_INFO_V1(ora_int8_int8_div);
PG_FUNCTION_INFO_V1(ora_number_avg);
PG_FUNCTION_INFO_V1(ora_int_avg);
PG_FUNCTION_INFO_V1(ora_int8_avg);
PG_FUNCTION_INFO_V1(ora_number_var_pop);
PG_FUNCTION_INFO_V1(ora_number_var_samp);
PG_FUNCTION_INFO_V1(ora_number_variance);
PG_FUNCTION_INFO_V1(ora_number_stddev_pop);
PG_FUNCTION_INFO_V1(ora_number_stddev_samp);
PG_FUNCTION_INFO_V1(ora_number_stddev);
PG_FUNCTION_INFO_V1(ora_poly_var_pop);
PG_FUNCTION_INFO_V1(ora_poly_var_samp);
PG_FUNCTION_INFO_V1(ora_poly_variance);
PG_FUNCTION_INFO_V1(ora_poly_stddev_pop);
PG_FUNCTION_INFO_V1(ora_poly_stddev_samp);
PG_FUNCTION_INFO_V1(ora_poly_stddev);
PG_FUNCTION_INFO_V1(ora_float8_variance);
PG_FUNCTION_INFO_V1(ora_float8_stddev);
PG_FUNCTION_INFO_V1(ora_number_percentile_cont);
PG_FUNCTION_INFO_V1(ora_number_percentile_disc);
PG_FUNCTION_INFO_V1(ora_number_regr_accum);
PG_FUNCTION_INFO_V1(ora_number_covar_pop);
PG_FUNCTION_INFO_V1(ora_number_covar_samp);
PG_FUNCTION_INFO_V1(ora_number_corr);
PG_FUNCTION_INFO_V1(ora_number_regr_avgx);
PG_FUNCTION_INFO_V1(ora_number_regr_avgy);
PG_FUNCTION_INFO_V1(ora_number_regr_sxx);
PG_FUNCTION_INFO_V1(ora_number_regr_syy);
PG_FUNCTION_INFO_V1(ora_number_regr_sxy);
PG_FUNCTION_INFO_V1(ora_number_regr_slope);
PG_FUNCTION_INFO_V1(ora_number_regr_intercept);
PG_FUNCTION_INFO_V1(ora_number_regr_r2);

/* The sums that the regression functions need.  They are exact. */
typedef struct NumberRegrState
{
	int64		count;
	Numeric		sumx;
	Numeric		sumy;
	Numeric		sumxx;
	Numeric		sumyy;
	Numeric		sumxy;
} NumberRegrState;


/*
 * Call a function of numeric that takes one or two arguments
 */
static Numeric
call_numeric(PGFunction func, Numeric arg1, Numeric arg2)
{
	Datum		result;

	if (arg2 == NULL)
		result = DirectFunctionCall1(func, NumericGetDatum(arg1));
	else
		result = DirectFunctionCall2(func, NumericGetDatum(arg1),
									 NumericGetDatum(arg2));
	return DatumGetNumeric(result);
}

static Numeric
round_numeric(Numeric num, int scale)
{
	return DatumGetNumeric(DirectFunctionCall2(numeric_round,
											   NumericGetDatum(num),
											   Int32GetDatum(scale)));
}

static bool
is_finite(Numeric num)
{
	return !numeric_is_nan(num) && !numeric_is_inf(num);
}

/*
 * Number of decimal places, including trailing zeros
 */
static int
numeric_dscale(Numeric num)
{
	if (!is_finite(num))
		return 0;
	return DatumGetInt32(DirectFunctionCall1(numeric_scale,
											 NumericGetDatum(num)));
}

/*
 * Number of decimal places that a NUMBER of this magnitude can have in Oracle
 *
 * Returns -1 if it has no digits at all, as zero, infinity and NaN.
 */
static int
number_scale(Numeric num)
{
	char	   *str;
	char	   *p;
	char	   *point;
	int			exponent;

	if (!is_finite(num))
		return -1;

	/* find the first significant digit */
	str = DatumGetCString(DirectFunctionCall1(numeric_out,
											  NumericGetDatum(num)));
	p = str + strspn(str, "-0.");
	if (*p == '\0')
	{
		pfree(str);
		return -1;
	}

	point = strchr(str, '.');
	if (point == NULL)
		exponent = strlen(p) - 1;
	else if (p < point)
		exponent = point - p - 1;
	else
		exponent = point - p;
	pfree(str);

	/* base-100 digits are aligned to the decimal point; round down */
	exponent -= exponent & 1;

	return Max(NUMBER_UNIT_SCALE - exponent, 0);
}

static Numeric
trim_numeric(Numeric num)
{
	return DatumGetNumeric(DirectFunctionCall1(numeric_trim_scale,
											   NumericGetDatum(num)));
}

/*
 * Evaluate a function of numeric to the precision of a NUMBER.
 *
 * The functions choose the scale of the result themselves, but it is never
 * less than the one of their arguments.  So the other digits can be had by
 * padding an argument with zeros.  As the number of decimal places that we
 * want depends on the magnitude of the result, look at a first one.
 *
 * guess is the scale to begin with.  It saves the second evaluation if it is
 * sufficient, but a large one is a waste for a large result.
 */
static Numeric
calculate_number(PGFunction func, Numeric arg1, Numeric arg2, int guess)
{
	Numeric    *last = (arg2 == NULL) ? &arg1 : &arg2;
	int			arg_scale = Max(numeric_dscale(arg1), numeric_dscale(*last));
	Numeric		result;
	int			scale;

	if (guess > arg_scale)
		*last = round_numeric(*last, guess);
	result = call_numeric(func, arg1, arg2);

	scale = number_scale(result);
	if (scale >= 0)
	{
		scale = Max(scale, arg_scale);
		if (scale > numeric_dscale(result))
		{
			*last = round_numeric(*last, scale);
			result = call_numeric(func, arg1, arg2);
		}
		result = round_numeric(result, scale);
	}

	/* a NUMBER has no trailing zeros */
	return trim_numeric(result);
}

static bool
is_zero(Numeric num)
{
	return DatumGetBool(DirectFunctionCall2(numeric_eq, NumericGetDatum(num),
											NumericGetDatum(int64_to_numeric(0))));
}

/*
 * The operator / of NUMBER
 */
Datum
ora_number_div(PG_FUNCTION_ARGS)
{
	PG_RETURN_NUMERIC(numeric_div_number(PG_GETARG_NUMERIC(0),
										 PG_GETARG_NUMERIC(1)));
}

/*
 * The operator / of integers.  Oracle has no integers of their own in SQL, so
 * the quotient is a NUMBER that can have a fraction.
 */
static Numeric
divide_integers(int64 num1, int64 num2)
{
	/* this is fast, but PG_INT64_MIN / -1 would overflow */
	if (num2 != 0 && num2 != -1 && num1 % num2 == 0)
		return int64_to_numeric(num1 / num2);

	return numeric_div_number(int64_to_numeric(num1), int64_to_numeric(num2));
}

#define INTEGER_DIV_FUNCTION(name, type1, type2) \
Datum \
name(PG_FUNCTION_ARGS) \
{ \
	PG_RETURN_NUMERIC(divide_integers(PG_GETARG_##type1(0), \
									  PG_GETARG_##type2(1))); \
}

INTEGER_DIV_FUNCTION(ora_int2_int2_div, INT16, INT16)
INTEGER_DIV_FUNCTION(ora_int2_int4_div, INT16, INT32)
INTEGER_DIV_FUNCTION(ora_int2_int8_div, INT16, INT64)
INTEGER_DIV_FUNCTION(ora_int4_int2_div, INT32, INT16)
INTEGER_DIV_FUNCTION(ora_int4_int4_div, INT32, INT32)
INTEGER_DIV_FUNCTION(ora_int4_int8_div, INT32, INT64)
INTEGER_DIV_FUNCTION(ora_int8_int2_div, INT64, INT16)
INTEGER_DIV_FUNCTION(ora_int8_int4_div, INT64, INT32)
INTEGER_DIV_FUNCTION(ora_int8_int8_div, INT64, INT64)

/*
 * ROUND(n) and TRUNC(n), which have no C function for numeric
 */
Datum
ora_number_round(PG_FUNCTION_ARGS)
{
	return DirectFunctionCall2(numeric_round, PG_GETARG_DATUM(0),
							   Int32GetDatum(0));
}

Datum
ora_number_trunc(PG_FUNCTION_ARGS)
{
	return DirectFunctionCall2(numeric_trunc, PG_GETARG_DATUM(0),
							   Int32GetDatum(0));
}

/*
 * MOD(n2, n1): unlike numeric_mod(), returns n2 if n1 is zero
 */
Datum
ora_number_mod(PG_FUNCTION_ARGS)
{
	Numeric		num1 = PG_GETARG_NUMERIC(0);
	Numeric		num2 = PG_GETARG_NUMERIC(1);

	if (is_zero(num2))
		PG_RETURN_NUMERIC(num1);

	PG_RETURN_NUMERIC(call_numeric(numeric_mod, num1, num2));
}

/* the same for integers */
#define INTEGER_MOD_FUNCTION(name, type) \
Datum \
name(PG_FUNCTION_ARGS) \
{ \
	if (PG_GETARG_##type(1) == 0) \
		PG_RETURN_##type(PG_GETARG_##type(0)); \
	/* avoid the overflow of the smallest integer divided by -1 */ \
	if (PG_GETARG_##type(1) == -1) \
		PG_RETURN_##type(0); \
	PG_RETURN_##type(PG_GETARG_##type(0) % PG_GETARG_##type(1)); \
}

INTEGER_MOD_FUNCTION(ora_int2_mod, INT16)
INTEGER_MOD_FUNCTION(ora_int4_mod, INT32)
INTEGER_MOD_FUNCTION(ora_int8_mod, INT64)

/*
 * REMAINDER(n2, n1): n2 - n1 * N, where N is the integer that is nearest to
 * n2 / n1, and the even one if two are equally near
 */
Datum
ora_number_remainder(PG_FUNCTION_ARGS)
{
	Numeric		num1 = PG_GETARG_NUMERIC(0);
	Numeric		num2 = PG_GETARG_NUMERIC(1);
	Numeric		zero = int64_to_numeric(0);
	Numeric		rest = call_numeric(numeric_mod, num1, num2);
	Numeric		absrest = DatumGetNumeric(DirectFunctionCall1(numeric_abs, NumericGetDatum(rest)));
	Numeric		absnum2 = DatumGetNumeric(DirectFunctionCall1(numeric_abs, NumericGetDatum(num2)));
	int			cmp;

	if (numeric_is_nan(rest) || numeric_is_inf(num2))
		PG_RETURN_NUMERIC(rest);

	cmp = DatumGetInt32(DirectFunctionCall2(numeric_cmp,
											NumericGetDatum(call_numeric(numeric_add, absrest, absrest)),
											NumericGetDatum(absnum2)));
	if (cmp == 0)
	{
		Numeric		quotient = call_numeric(numeric_div_trunc, num1, num2);

		if (!is_zero(call_numeric(numeric_mod, quotient, int64_to_numeric(2))))
			cmp = 1;
	}
	if (cmp > 0)
	{
		if (DatumGetBool(DirectFunctionCall2(numeric_lt, NumericGetDatum(rest),
											 NumericGetDatum(zero))))
			rest = call_numeric(numeric_add, rest, absnum2);
		else
			rest = call_numeric(numeric_sub, rest, absnum2);
	}
	PG_RETURN_NUMERIC(trim_numeric(rest));
}

/* C has the same rule for floating-point numbers. */
Datum
ora_double_remainder(PG_FUNCTION_ARGS)
{
	PG_RETURN_FLOAT8(remainder(PG_GETARG_FLOAT8(0), PG_GETARG_FLOAT8(1)));
}

Datum
ora_number_sqrt(PG_FUNCTION_ARGS)
{
	PG_RETURN_NUMERIC(calculate_number(numeric_sqrt,
									   PG_GETARG_NUMERIC(0), NULL, 0));
}

Datum
ora_number_exp(PG_FUNCTION_ARGS)
{
	PG_RETURN_NUMERIC(calculate_number(numeric_exp,
									   PG_GETARG_NUMERIC(0), NULL, 0));
}

/*
 * A logarithm has few digits before the decimal point, if any.
 */
Datum
ora_number_ln(PG_FUNCTION_ARGS)
{
	PG_RETURN_NUMERIC(calculate_number(numeric_ln,
									   PG_GETARG_NUMERIC(0), NULL,
									   NUMBER_UNIT_SCALE));
}

/*
 * LOG(base, n), and the common logarithm if there is only one argument as in
 * PostgreSQL
 */
Datum
ora_number_log(PG_FUNCTION_ARGS)
{
	Numeric		num = PG_GETARG_NUMERIC(PG_NARGS() - 1);
	Numeric		base;

	base = (PG_NARGS() == 1) ? int64_to_numeric(10) : PG_GETARG_NUMERIC(0);

	PG_RETURN_NUMERIC(calculate_number(numeric_log, base, num,
									   NUMBER_UNIT_SCALE));
}

Datum
ora_number_power(PG_FUNCTION_ARGS)
{
	Numeric		base = PG_GETARG_NUMERIC(0);
	Numeric		exponent = PG_GETARG_NUMERIC(1);

	/*
	 * If the exponent is a small natural number, we know the scale of the
	 * exact result.
	 */
	if (is_finite(base) && is_finite(exponent) &&
		numeric_dscale(exponent) == 0)
	{
		ErrorSaveContext escontext = {T_ErrorSaveContext};
		int32		n = numeric_int4_safe(exponent, (Node *) &escontext);
		int64		scale = (int64) n * numeric_dscale(base);

		if (!escontext.error_occurred && n >= 0 && scale <= NUMBER_UNIT_SCALE)
		{
			if (scale > 0)
				exponent = round_numeric(exponent, (int) scale);
			PG_RETURN_NUMERIC(trim_numeric(call_numeric(numeric_power,
														base, exponent)));
		}
	}

	PG_RETURN_NUMERIC(calculate_number(numeric_power, base, exponent, 0));
}

/*
 * The trigonometric functions calculate in double precision.  The cast to
 * numeric would round the result to 15 digits; keep all that it has.  This
 * must not depend on extra_float_digits, as float8out() does.
 */
static Datum
float8_to_number(float8 value)
{
	char		buf[DOUBLE_SHORTEST_DECIMAL_LEN];

	if (isnan(value) || isinf(value))
		return DirectFunctionCall1(float8_numeric, Float8GetDatum(value));

	double_to_shortest_decimal_buf(value, buf);
	return DirectFunctionCall3(numeric_in, CStringGetDatum(buf),
							   ObjectIdGetDatum(InvalidOid),
							   Int32GetDatum(-1));
}

static Datum
calculate_in_float8(PGFunction func, Datum num)
{
	Datum		arg = DirectFunctionCall1(numeric_float8, num);

	return float8_to_number(DatumGetFloat8(DirectFunctionCall1(func, arg)));
}

Datum
ora_number_sin(PG_FUNCTION_ARGS)
{
	return calculate_in_float8(dsin, PG_GETARG_DATUM(0));
}

Datum
ora_number_cos(PG_FUNCTION_ARGS)
{
	return calculate_in_float8(dcos, PG_GETARG_DATUM(0));
}

Datum
ora_number_tan(PG_FUNCTION_ARGS)
{
	return calculate_in_float8(dtan, PG_GETARG_DATUM(0));
}

Datum
ora_number_asin(PG_FUNCTION_ARGS)
{
	return calculate_in_float8(dasin, PG_GETARG_DATUM(0));
}

Datum
ora_number_acos(PG_FUNCTION_ARGS)
{
	return calculate_in_float8(dacos, PG_GETARG_DATUM(0));
}

Datum
ora_number_atan(PG_FUNCTION_ARGS)
{
	return calculate_in_float8(datan, PG_GETARG_DATUM(0));
}

Datum
ora_number_sinh(PG_FUNCTION_ARGS)
{
	return calculate_in_float8(dsinh, PG_GETARG_DATUM(0));
}

Datum
ora_number_cosh(PG_FUNCTION_ARGS)
{
	return calculate_in_float8(dcosh, PG_GETARG_DATUM(0));
}

Datum
ora_number_tanh(PG_FUNCTION_ARGS)
{
	return calculate_in_float8(dtanh, PG_GETARG_DATUM(0));
}

Datum
ora_number_atan2(PG_FUNCTION_ARGS)
{
	Datum		arg1 = DirectFunctionCall1(numeric_float8, PG_GETARG_DATUM(0));
	Datum		arg2 = DirectFunctionCall1(numeric_float8, PG_GETARG_DATUM(1));

	return float8_to_number(DatumGetFloat8(DirectFunctionCall2(datan2,
															   arg1, arg2)));
}

/*
 * AVG, VARIANCE and STDDEV and their variants
 *
 * The transition functions are those of numeric and of the integer types, so
 * the calculation is in numeric.c, too.
 */
Datum
ora_number_avg(PG_FUNCTION_ARGS)
{
	Numeric		result = NULL;

	if (!PG_ARGISNULL(0))
		result = numeric_agg_avg_number(PG_GETARG_POINTER(0), false);

	/* let the function of numeric handle null, NaN and infinity */
	if (result == NULL)
		return numeric_avg(fcinfo);

	PG_RETURN_NUMERIC(result);
}

/* AVG(bigint) */
Datum
ora_int8_avg(PG_FUNCTION_ARGS)
{
	Numeric		result = NULL;

	if (!PG_ARGISNULL(0))
		result = numeric_agg_avg_number(PG_GETARG_POINTER(0), true);
	if (result == NULL)
		PG_RETURN_NULL();

	PG_RETURN_NUMERIC(result);
}

/* AVG(smallint) and AVG(integer), whose state is an array of count and sum */
Datum
ora_int_avg(PG_FUNCTION_ARGS)
{
	ArrayType  *transarray = PG_GETARG_ARRAYTYPE_P(0);
	int64	   *transvalues;

	if (ARR_HASNULL(transarray) || ARR_NDIM(transarray) != 1 ||
		ARR_DIMS(transarray)[0] != 2 || ARR_ELEMTYPE(transarray) != INT8OID)
		elog(ERROR, "expected 2-element int8 array");
	transvalues = (int64 *) ARR_DATA_PTR(transarray);

	if (transvalues[0] == 0)
		PG_RETURN_NULL();

	PG_RETURN_NUMERIC(divide_integers(transvalues[1], transvalues[0]));
}

/* What is calculated from the sums */
#define STATS_SAMPLE	0x01	/* the variance of a sample */
#define STATS_STDDEV	0x02	/* its square root */
#define STATS_ZERO		0x04	/* 0 rather than null for a single value */

/*
 * Variance or standard deviation of a sample or a population
 *
 * func is the function of numeric to use if an input was NaN or infinite.
 */
static Datum
number_variance(FunctionCallInfo fcinfo, bool poly, int flags, PGFunction func)
{
	Numeric		result;
	bool		single;

	if (PG_ARGISNULL(0))
		PG_RETURN_NULL();

	result = numeric_agg_variance_number(PG_GETARG_POINTER(0), poly,
										 (flags & STATS_SAMPLE) != 0, &single);
	if (result == NULL)
	{
		if (single && (flags & STATS_ZERO) != 0)
			PG_RETURN_NUMERIC(int64_to_numeric(0));
		return func(fcinfo);
	}

	if ((flags & STATS_STDDEV) != 0)
		result = calculate_number(numeric_sqrt, result, NULL, 0);

	/* the squares may have had more digits than a NUMBER */
	if (numeric_dscale(result) > NUMBER_UNIT_SCALE)
		result = trim_numeric(round_numeric(result, number_scale(result)));

	PG_RETURN_NUMERIC(result);
}

/* The function for the state of numeric, and the one for that of integers */
#define VARIANCE_FUNCTIONS(name, flags, type) \
Datum \
ora_number_##name(PG_FUNCTION_ARGS) \
{ \
	return number_variance(fcinfo, false, flags, numeric_##type); \
} \
 \
Datum \
ora_poly_##name(PG_FUNCTION_ARGS) \
{ \
	return number_variance(fcinfo, true, flags, numeric_poly_##type); \
}

/*
 * VARIANCE and STDDEV are 0 for a single value, where VAR_SAMP and STDDEV_SAMP
 * are null.
 */
VARIANCE_FUNCTIONS(var_pop, 0, var_pop)
VARIANCE_FUNCTIONS(var_samp, STATS_SAMPLE, var_samp)
VARIANCE_FUNCTIONS(variance, STATS_SAMPLE | STATS_ZERO, var_samp)
VARIANCE_FUNCTIONS(stddev_pop, STATS_STDDEV, stddev_pop)
VARIANCE_FUNCTIONS(stddev_samp, STATS_SAMPLE | STATS_STDDEV, stddev_samp)
VARIANCE_FUNCTIONS(stddev, STATS_SAMPLE | STATS_STDDEV | STATS_ZERO, stddev_samp)

/*
 * VARIANCE and STDDEV in double precision.  The state is an array of the
 * count, the sum and the sum of the squared differences from the average.
 */
static Datum
float8_sample_or_zero(FunctionCallInfo fcinfo, PGFunction func)
{
	ArrayType  *transarray = PG_GETARG_ARRAYTYPE_P(0);
	float8	   *transvalues = (float8 *) ARR_DATA_PTR(transarray);

	/* the function checks the array if it is not what we expect */
	if (!ARR_HASNULL(transarray) && ARR_NDIM(transarray) == 1 &&
		ARR_DIMS(transarray)[0] == 3 && ARR_ELEMTYPE(transarray) == FLOAT8OID &&
		transvalues[0] == 1.0)
		PG_RETURN_FLOAT8(transvalues[2]);

	return func(fcinfo);
}

Datum
ora_float8_variance(PG_FUNCTION_ARGS)
{
	return float8_sample_or_zero(fcinfo, float8_var_samp);
}

Datum
ora_float8_stddev(PG_FUNCTION_ARGS)
{
	return float8_sample_or_zero(fcinfo, float8_stddev_samp);
}

/*
 * PERCENTILE_CONT and PERCENTILE_DISC.  Only the server knows the transition
 * state of ordered-set aggregates, hence the functions are there.
 */
Datum
ora_number_percentile_cont(PG_FUNCTION_ARGS)
{
	return percentile_cont_number_final(fcinfo);
}

Datum
ora_number_percentile_disc(PG_FUNCTION_ARGS)
{
	return percentile_disc_number_final(fcinfo);
}

/*
 * Add a value to one of the sums, which are in the aggregate's context
 */
static void
add_to_sum(MemoryContext aggcontext, Numeric *sum, Numeric value)
{
	MemoryContext oldcontext = MemoryContextSwitchTo(aggcontext);
	Numeric		old = *sum;

	*sum = numeric_add_safe(old, value, NULL);
	pfree(old);
	MemoryContextSwitchTo(oldcontext);
}

/*
 * Transition function of COVAR_*, CORR and REGR_*.  As in the SQL standard,
 * the dependent variable y is the first argument and x the second one, and
 * only pairs without a null count.
 */
Datum
ora_number_regr_accum(PG_FUNCTION_ARGS)
{
	NumberRegrState *state;
	MemoryContext aggcontext;
	Numeric		x;
	Numeric		y;

	if (!AggCheckCallContext(fcinfo, &aggcontext))
		elog(ERROR, "aggregate function called in non-aggregate context");

	state = PG_ARGISNULL(0) ? NULL : (NumberRegrState *) PG_GETARG_POINTER(0);

	if (state == NULL)
	{
		MemoryContext oldcontext = MemoryContextSwitchTo(aggcontext);

		state = palloc_object(NumberRegrState);
		state->count = 0;
		state->sumx = int64_to_numeric(0);
		state->sumy = int64_to_numeric(0);
		state->sumxx = int64_to_numeric(0);
		state->sumyy = int64_to_numeric(0);
		state->sumxy = int64_to_numeric(0);
		MemoryContextSwitchTo(oldcontext);
	}

	if (!PG_ARGISNULL(1) && !PG_ARGISNULL(2))
	{
		y = PG_GETARG_NUMERIC(1);
		x = PG_GETARG_NUMERIC(2);

		state->count++;
		add_to_sum(aggcontext, &state->sumx, x);
		add_to_sum(aggcontext, &state->sumy, y);
		add_to_sum(aggcontext, &state->sumxx, numeric_mul_safe(x, x, NULL));
		add_to_sum(aggcontext, &state->sumyy, numeric_mul_safe(y, y, NULL));
		add_to_sum(aggcontext, &state->sumxy, numeric_mul_safe(x, y, NULL));
	}

	PG_RETURN_POINTER(state);
}

/*
 * n * sum(a * b) - sum(a) * sum(b), which is n * n times the covariance of a
 * and b.  There is no division yet, hence it is exact.
 */
static Numeric
scaled_covariance(const NumberRegrState *state, Numeric sumab,
				  Numeric suma, Numeric sumb)
{
	return numeric_sub_safe(numeric_mul_safe(int64_to_numeric(state->count),
											 sumab, NULL),
							numeric_mul_safe(suma, sumb, NULL),
							NULL);
}

#define SCALED_XX(state) \
	scaled_covariance(state, (state)->sumxx, (state)->sumx, (state)->sumx)
#define SCALED_YY(state) \
	scaled_covariance(state, (state)->sumyy, (state)->sumy, (state)->sumy)
#define SCALED_XY(state) \
	scaled_covariance(state, (state)->sumxy, (state)->sumx, (state)->sumy)

/* Get the state in a final function.  The result is null for too few pairs. */
#define GET_REGR_STATE(state, mincount) \
	do { \
		state = PG_ARGISNULL(0) ? NULL : \
			(NumberRegrState *) PG_GETARG_POINTER(0); \
		if (state == NULL || state->count < (mincount)) \
			PG_RETURN_NULL(); \
	} while (0)

Datum
ora_number_covar_pop(PG_FUNCTION_ARGS)
{
	NumberRegrState *state;
	Numeric		count;

	GET_REGR_STATE(state, 1);
	count = int64_to_numeric(state->count);

	PG_RETURN_NUMERIC(numeric_div_number(SCALED_XY(state),
										 numeric_mul_safe(count, count, NULL)));
}

Datum
ora_number_covar_samp(PG_FUNCTION_ARGS)
{
	NumberRegrState *state;

	GET_REGR_STATE(state, 2);

	PG_RETURN_NUMERIC(numeric_div_number(SCALED_XY(state),
										 numeric_mul_safe(int64_to_numeric(state->count),
														  int64_to_numeric(state->count - 1),
														  NULL)));
}

Datum
ora_number_corr(PG_FUNCTION_ARGS)
{
	NumberRegrState *state;
	Numeric		xx;
	Numeric		yy;

	GET_REGR_STATE(state, 1);
	xx = SCALED_XX(state);
	yy = SCALED_YY(state);

	/* undefined if x or y is constant */
	if (is_zero(xx) || is_zero(yy))
		PG_RETURN_NULL();

	PG_RETURN_NUMERIC(numeric_div_number(SCALED_XY(state),
										 calculate_number(numeric_sqrt,
														  numeric_mul_safe(xx, yy, NULL),
														  NULL, 0)));
}

Datum
ora_number_regr_avgx(PG_FUNCTION_ARGS)
{
	NumberRegrState *state;

	GET_REGR_STATE(state, 1);

	PG_RETURN_NUMERIC(numeric_div_number(state->sumx,
										 int64_to_numeric(state->count)));
}

Datum
ora_number_regr_avgy(PG_FUNCTION_ARGS)
{
	NumberRegrState *state;

	GET_REGR_STATE(state, 1);

	PG_RETURN_NUMERIC(numeric_div_number(state->sumy,
										 int64_to_numeric(state->count)));
}

Datum
ora_number_regr_sxx(PG_FUNCTION_ARGS)
{
	NumberRegrState *state;

	GET_REGR_STATE(state, 1);

	PG_RETURN_NUMERIC(numeric_div_number(SCALED_XX(state),
										 int64_to_numeric(state->count)));
}

Datum
ora_number_regr_syy(PG_FUNCTION_ARGS)
{
	NumberRegrState *state;

	GET_REGR_STATE(state, 1);

	PG_RETURN_NUMERIC(numeric_div_number(SCALED_YY(state),
										 int64_to_numeric(state->count)));
}

Datum
ora_number_regr_sxy(PG_FUNCTION_ARGS)
{
	NumberRegrState *state;

	GET_REGR_STATE(state, 1);

	PG_RETURN_NUMERIC(numeric_div_number(SCALED_XY(state),
										 int64_to_numeric(state->count)));
}

Datum
ora_number_regr_slope(PG_FUNCTION_ARGS)
{
	NumberRegrState *state;
	Numeric		xx;

	GET_REGR_STATE(state, 1);
	xx = SCALED_XX(state);

	/* a vertical line has no slope */
	if (is_zero(xx))
		PG_RETURN_NULL();

	PG_RETURN_NUMERIC(numeric_div_number(SCALED_XY(state), xx));
}

Datum
ora_number_regr_intercept(PG_FUNCTION_ARGS)
{
	NumberRegrState *state;
	Numeric		xx;
	Numeric		dividend;

	GET_REGR_STATE(state, 1);
	xx = SCALED_XX(state);
	if (is_zero(xx))
		PG_RETURN_NULL();

	dividend = numeric_sub_safe(numeric_mul_safe(state->sumy, state->sumxx, NULL),
								numeric_mul_safe(state->sumx, state->sumxy, NULL),
								NULL);

	PG_RETURN_NUMERIC(numeric_div_number(dividend, xx));
}

Datum
ora_number_regr_r2(PG_FUNCTION_ARGS)
{
	NumberRegrState *state;
	Numeric		xx;
	Numeric		yy;
	Numeric		xy;

	GET_REGR_STATE(state, 1);
	xx = SCALED_XX(state);
	yy = SCALED_YY(state);
	xy = SCALED_XY(state);

	if (is_zero(xx))
		PG_RETURN_NULL();
	/* a horizontal line fits perfectly */
	if (is_zero(yy))
		PG_RETURN_NUMERIC(int64_to_numeric(1));

	PG_RETURN_NUMERIC(numeric_div_number(numeric_mul_safe(xy, xy, NULL),
										 numeric_mul_safe(xx, yy, NULL)));
}
