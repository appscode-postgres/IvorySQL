/*-------------------------------------------------------------------------
 *
 * binary_math_functions.c
 *	  Mathematical functions and aggregates of BINARY_FLOAT and BINARY_DOUBLE
 *
 * The functions of real and double precision would do, but these two types are
 * IEEE 754 numbers in Oracle: there are no errors for an overflow or for an
 * argument outside the domain of a function, the result is Inf or Nan.  As the
 * operators do, never return a negative zero.
 *
 * Some functions keep BINARY_FLOAT: ABS, CEIL, FLOOR, ROUND and TRUNC without
 * a number of digits, SQRT, MOD, REMAINDER and the aggregates.  The others
 * always return a BINARY_DOUBLE.
 *
 * Portions Copyright (c) 2023-2026, IvorySQL Global Development Team
 *
 * IDENTIFICATION
 *	  contrib/ivorysql_ora/src/builtin_functions/binary_math_functions.c
 *
 *-------------------------------------------------------------------------
 */
#include "postgres.h"

#include <math.h>

#include "catalog/pg_type.h"
#include "fmgr.h"
#include "utils/array.h"
#include "utils/float.h"
#include "utils/fmgrprotos.h"
#include "utils/numeric.h"

/* x + 0.0 turns a negative zero into a positive one */
#define RETURN_FLOAT(x)		PG_RETURN_FLOAT4((float4) (x) + 0.0f)
#define RETURN_DOUBLE(x)	PG_RETURN_FLOAT8((float8) (x) + 0.0)

/* A function of one argument that keeps the type */
#define UNARY_FUNCTION(name, expr) \
PG_FUNCTION_INFO_V1(ora_binary_float_##name); \
Datum \
ora_binary_float_##name(PG_FUNCTION_ARGS) \
{ \
	float8		x = PG_GETARG_FLOAT4(0); \
	RETURN_FLOAT(expr); \
} \
PG_FUNCTION_INFO_V1(ora_binary_double_##name); \
Datum \
ora_binary_double_##name(PG_FUNCTION_ARGS) \
{ \
	float8		x = PG_GETARG_FLOAT8(0); \
	RETURN_DOUBLE(expr); \
} \
extern Datum ora_binary_float_##name(PG_FUNCTION_ARGS)

/* A function of one argument that always returns a BINARY_DOUBLE */
#define DOUBLE_FUNCTION(name, func) \
PG_FUNCTION_INFO_V1(ora_binary_double_##name); \
Datum \
ora_binary_double_##name(PG_FUNCTION_ARGS) \
{ \
	RETURN_DOUBLE(func(PG_GETARG_FLOAT8(0))); \
} \
extern Datum ora_binary_double_##name(PG_FUNCTION_ARGS)

UNARY_FUNCTION(uminus, -x);
UNARY_FUNCTION(uplus, x);
UNARY_FUNCTION(abs, fabs(x));
UNARY_FUNCTION(ceil, ceil(x));
UNARY_FUNCTION(floor, floor(x));
UNARY_FUNCTION(round, rint(x));
UNARY_FUNCTION(trunc, trunc(x));
UNARY_FUNCTION(sqrt, sqrt(x));

DOUBLE_FUNCTION(exp, exp);
DOUBLE_FUNCTION(ln, log);
DOUBLE_FUNCTION(sin, sin);
DOUBLE_FUNCTION(cos, cos);
DOUBLE_FUNCTION(tan, tan);
DOUBLE_FUNCTION(asin, asin);
DOUBLE_FUNCTION(acos, acos);
DOUBLE_FUNCTION(atan, atan);
DOUBLE_FUNCTION(sinh, sinh);
DOUBLE_FUNCTION(cosh, cosh);
DOUBLE_FUNCTION(tanh, tanh);

PG_FUNCTION_INFO_V1(ora_binary_double_power);
PG_FUNCTION_INFO_V1(ora_binary_double_log);
PG_FUNCTION_INFO_V1(ora_binary_double_atan2);
PG_FUNCTION_INFO_V1(ora_binary_float_mod);
PG_FUNCTION_INFO_V1(ora_binary_double_mod);
PG_FUNCTION_INFO_V1(ora_binary_float_remainder);
PG_FUNCTION_INFO_V1(ora_binary_float_round_digits);
PG_FUNCTION_INFO_V1(ora_binary_double_round_digits);
PG_FUNCTION_INFO_V1(ora_binary_double_sign);
PG_FUNCTION_INFO_V1(ora_binary_double_to_float);

Datum
ora_binary_double_power(PG_FUNCTION_ARGS)
{
	RETURN_DOUBLE(pow(PG_GETARG_FLOAT8(0), PG_GETARG_FLOAT8(1)));
}

/*
 * LOG(base, x).  The functions of the C library for the usual bases give the
 * exact result for a power of the base.
 */
Datum
ora_binary_double_log(PG_FUNCTION_ARGS)
{
	float8		base = PG_GETARG_FLOAT8(0);
	float8		x = PG_GETARG_FLOAT8(1);

	if (base == 10.0)
		RETURN_DOUBLE(log10(x));
	if (base == 2.0)
		RETURN_DOUBLE(log2(x));
	RETURN_DOUBLE(log(x) / log(base));
}

Datum
ora_binary_double_atan2(PG_FUNCTION_ARGS)
{
	RETURN_DOUBLE(atan2(PG_GETARG_FLOAT8(0), PG_GETARG_FLOAT8(1)));
}

/* MOD(x, 0) is x */
static float8
binary_mod(float8 x, float8 y)
{
	return y == 0.0 ? x : fmod(x, y);
}

Datum
ora_binary_float_mod(PG_FUNCTION_ARGS)
{
	RETURN_FLOAT(binary_mod(PG_GETARG_FLOAT4(0), PG_GETARG_FLOAT4(1)));
}

Datum
ora_binary_double_mod(PG_FUNCTION_ARGS)
{
	RETURN_DOUBLE(binary_mod(PG_GETARG_FLOAT8(0), PG_GETARG_FLOAT8(1)));
}

Datum
ora_binary_float_remainder(PG_FUNCTION_ARGS)
{
	RETURN_FLOAT(remainder(PG_GETARG_FLOAT4(0), PG_GETARG_FLOAT4(1)));
}

/* ROUND with a number of digits converts to NUMBER */
Datum
ora_binary_float_round_digits(PG_FUNCTION_ARGS)
{
	return DirectFunctionCall2(numeric_round,
							   DirectFunctionCall1(float4_numeric,
												   PG_GETARG_DATUM(0)),
							   PG_GETARG_DATUM(1));
}

Datum
ora_binary_double_round_digits(PG_FUNCTION_ARGS)
{
	return DirectFunctionCall2(numeric_round,
							   DirectFunctionCall1(float8_numeric,
												   PG_GETARG_DATUM(0)),
							   PG_GETARG_DATUM(1));
}

/* SIGN returns a NUMBER, which is 1 for zero and Nan */
Datum
ora_binary_double_sign(PG_FUNCTION_ARGS)
{
	PG_RETURN_NUMERIC(int64_to_numeric(PG_GETARG_FLOAT8(0) < 0 ? -1 : 1));
}

Datum
ora_binary_double_to_float(PG_FUNCTION_ARGS)
{
	RETURN_FLOAT(PG_GETARG_FLOAT8(0));
}

/* ----------
 * Aggregates
 *
 * SUM and AVG of BINARY_FLOAT add in single precision.  As the operators, the
 * aggregates of one argument raise no error for an overflow: SUM and AVG are
 * Inf then, and the variance is Nan.
 *
 * The state is the same as that of float8_accum(), so that its final functions
 * can be used: the number of values, their sum, and the sum of the squares of
 * the differences from the average.
 * ----------
 */
PG_FUNCTION_INFO_V1(ora_binary_float_accum);
PG_FUNCTION_INFO_V1(ora_binary_float_avg_accum);
PG_FUNCTION_INFO_V1(ora_binary_double_accum);
PG_FUNCTION_INFO_V1(ora_binary_combine);
PG_FUNCTION_INFO_V1(ora_binary_float_avg_combine);
PG_FUNCTION_INFO_V1(ora_binary_float_regr_accum);

static float8 *
get_state(FunctionCallInfo fcinfo, int arg, ArrayType **array)
{
	*array = PG_GETARG_ARRAYTYPE_P(arg);
	if (ARR_NDIM(*array) != 1 || ARR_DIMS(*array)[0] != 3 ||
		ARR_HASNULL(*array) || ARR_ELEMTYPE(*array) != FLOAT8OID)
		elog(ERROR, "expected 3-element float8 array");
	return (float8 *) ARR_DATA_PTR(*array);
}

/* Only an aggregate may change its first argument */
static Datum
return_state(FunctionCallInfo fcinfo, ArrayType *array,
			 float8 n, float8 sum, float8 sum_squares)
{
	float8	   *values;

	if (!AggCheckCallContext(fcinfo, NULL))
		array = DatumGetArrayTypePCopy(PointerGetDatum(array));
	values = (float8 *) ARR_DATA_PTR(array);
	values[0] = n;
	values[1] = sum;
	values[2] = sum_squares;
	PG_RETURN_ARRAYTYPE_P(array);
}

/* The method of Youngs and Cramer, see float8_accum() */
static Datum
accumulate(FunctionCallInfo fcinfo, float8 value)
{
	ArrayType  *array;
	float8	   *state = get_state(fcinfo, 0, &array);
	float8		n = state[0] + 1.0;
	float8		sum = state[1] + value;
	float8		sum_squares = state[2];

	if (state[0] > 0.0)
	{
		float8		diff = value * n - sum;

		sum_squares += diff * diff / (n * state[0]);
	}
	else if (isinf(value))
		sum_squares = get_float8_nan();
	if (isinf(sum) || isinf(sum_squares))
		sum_squares = get_float8_nan();

	return return_state(fcinfo, array, n, sum, sum_squares);
}

Datum
ora_binary_float_accum(PG_FUNCTION_ARGS)
{
	return accumulate(fcinfo, PG_GETARG_FLOAT4(1));
}

Datum
ora_binary_double_accum(PG_FUNCTION_ARGS)
{
	return accumulate(fcinfo, PG_GETARG_FLOAT8(1));
}

Datum
ora_binary_float_avg_accum(PG_FUNCTION_ARGS)
{
	ArrayType  *array;
	float8	   *state = get_state(fcinfo, 0, &array);
	float4		sum = (float4) state[1] + PG_GETARG_FLOAT4(1);

	return return_state(fcinfo, array, state[0] + 1.0, sum, 0.0);
}

Datum
ora_binary_combine(PG_FUNCTION_ARGS)
{
	ArrayType  *array1;
	ArrayType  *array2;
	float8	   *state1 = get_state(fcinfo, 0, &array1);
	float8	   *state2 = get_state(fcinfo, 1, &array2);
	float8		n = state1[0] + state2[0];
	float8		sum = state1[1] + state2[1];
	float8		sum_squares = state1[2] + state2[2];

	if (state1[0] > 0.0 && state2[0] > 0.0)
	{
		float8		diff = state1[1] / state1[0] - state2[1] / state2[0];

		sum_squares += state1[0] * state2[0] * diff * diff / n;
	}
	if (isinf(sum) || isinf(sum_squares))
		sum_squares = get_float8_nan();

	return return_state(fcinfo, array1, n, sum, sum_squares);
}

Datum
ora_binary_float_avg_combine(PG_FUNCTION_ARGS)
{
	ArrayType  *array1;
	ArrayType  *array2;
	float8	   *state1 = get_state(fcinfo, 0, &array1);
	float8	   *state2 = get_state(fcinfo, 1, &array2);
	float4		sum = (float4) state1[1] + (float4) state2[1];

	return return_state(fcinfo, array1, state1[0] + state2[0], sum, 0.0);
}

Datum
ora_binary_float_regr_accum(PG_FUNCTION_ARGS)
{
	LOCAL_FCINFO(newinfo, 3);
	Datum		result;

	/* float8_regr_accum() changes the state in place in an aggregate */
	InitFunctionCallInfoData(*newinfo, fcinfo->flinfo, 3, InvalidOid,
							 fcinfo->context, NULL);
	newinfo->args[0] = fcinfo->args[0];
	newinfo->args[1].value = Float8GetDatum(PG_GETARG_FLOAT4(1));
	newinfo->args[1].isnull = false;
	newinfo->args[2].value = Float8GetDatum(PG_GETARG_FLOAT4(2));
	newinfo->args[2].isnull = false;
	result = float8_regr_accum(newinfo);
	Assert(!newinfo->isnull);
	PG_RETURN_DATUM(result);
}

/* Final functions that return a BINARY_FLOAT */
#define FLOAT_FINAL_FUNCTION(name, func) \
PG_FUNCTION_INFO_V1(ora_binary_float_##name); \
Datum \
ora_binary_float_##name(PG_FUNCTION_ARGS) \
{ \
	Datum		result = func(fcinfo); \
	if (fcinfo->isnull) \
		return (Datum) 0; \
	RETURN_FLOAT(DatumGetFloat8(result)); \
} \
extern Datum ora_binary_float_##name(PG_FUNCTION_ARGS)

extern Datum ora_float8_variance(PG_FUNCTION_ARGS);
extern Datum ora_float8_stddev(PG_FUNCTION_ARGS);

FLOAT_FINAL_FUNCTION(avg, float8_avg);
FLOAT_FINAL_FUNCTION(var_pop, float8_var_pop);
FLOAT_FINAL_FUNCTION(var_samp, float8_var_samp);
FLOAT_FINAL_FUNCTION(variance, ora_float8_variance);
FLOAT_FINAL_FUNCTION(stddev_pop, float8_stddev_pop);
FLOAT_FINAL_FUNCTION(stddev_samp, float8_stddev_samp);
FLOAT_FINAL_FUNCTION(stddev, ora_float8_stddev);
FLOAT_FINAL_FUNCTION(covar_pop, float8_covar_pop);
FLOAT_FINAL_FUNCTION(covar_samp, float8_covar_samp);
FLOAT_FINAL_FUNCTION(corr, float8_corr);
FLOAT_FINAL_FUNCTION(regr_avgx, float8_regr_avgx);
FLOAT_FINAL_FUNCTION(regr_avgy, float8_regr_avgy);
FLOAT_FINAL_FUNCTION(regr_sxx, float8_regr_sxx);
FLOAT_FINAL_FUNCTION(regr_syy, float8_regr_syy);
FLOAT_FINAL_FUNCTION(regr_sxy, float8_regr_sxy);
FLOAT_FINAL_FUNCTION(regr_slope, float8_regr_slope);
FLOAT_FINAL_FUNCTION(regr_intercept, float8_regr_intercept);
FLOAT_FINAL_FUNCTION(regr_r2, float8_regr_r2);

/* As for NUMBER, the functions are in the server */
PG_FUNCTION_INFO_V1(ora_binary_float_percentile_cont);
PG_FUNCTION_INFO_V1(ora_binary_double_percentile_cont);

Datum
ora_binary_float_percentile_cont(PG_FUNCTION_ARGS)
{
	return percentile_cont_binary_float_final(fcinfo);
}

Datum
ora_binary_double_percentile_cont(PG_FUNCTION_ARGS)
{
	return percentile_cont_binary_double_final(fcinfo);
}
