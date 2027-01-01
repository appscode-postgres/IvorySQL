/*-------------------------------------------------------------------------
 *
 * aggregate_functions.c
 *
 * Oracle's aggregate and analytic functions that PostgreSQL doesn't have
 *
 * Portions Copyright (c) 2023-2026, IvorySQL Global Development Team
 *
 * IDENTIFICATION
 *		contrib/ivorysql_ora/src/builtin_functions/aggregate_functions.c
 *
 *-------------------------------------------------------------------------
 */
#include "postgres.h"

#include <math.h>

#include "common/int.h"
#include "fmgr.h"
#include "lib/hyperloglog.h"
#include "lib/stringinfo.h"
#include "utils/builtins.h"
#include "utils/memutils.h"
#include "utils/numeric.h"
#include "utils/timestamp.h"
#include "utils/typcache.h"
#include "varatt.h"
#include "windowapi.h"

PG_FUNCTION_INFO_V1(ora_listagg_transfn);
PG_FUNCTION_INFO_V1(ora_listagg_finalfn);
PG_FUNCTION_INFO_V1(ora_bit_and_transfn);
PG_FUNCTION_INFO_V1(ora_bit_or_transfn);
PG_FUNCTION_INFO_V1(ora_bit_xor_transfn);
PG_FUNCTION_INFO_V1(ora_bit_finalfn);
PG_FUNCTION_INFO_V1(ora_approx_count_transfn);
PG_FUNCTION_INFO_V1(ora_approx_count_finalfn);
PG_FUNCTION_INFO_V1(ora_ratio_to_report_number);
PG_FUNCTION_INFO_V1(ora_ratio_to_report_float8);
PG_FUNCTION_INFO_V1(ora_nth_value_from_last);
PG_FUNCTION_INFO_V1(ora_datetime_percentile_cont);
PG_FUNCTION_INFO_V1(ora_in_range_date_number);
PG_FUNCTION_INFO_V1(ora_in_range_datetime_interval);

extern Datum ora_number_div(PG_FUNCTION_ARGS);

/* ----------
 * LISTAGG
 * ----------
 */

/* The length of a VARCHAR2 */
#define LISTAGG_MAX_BYTES	4000
/* What Oracle keeps free for the number of omitted values */
#define LISTAGG_COUNT_BYTES	24

typedef struct ListaggState
{
	StringInfoData buf;			/* the list */
	StringInfoData delimiter;	/* the last delimiter */
	int			nvalues;		/* number of values in the list */
	int		   *ends;			/* where they end, if we may truncate */
	int			maxends;
	bool		truncated;
	int64		omitted;		/* number of values that did not fit */
	char	   *indicator;		/* what shows the truncation */
	int			indicator_len;
	bool		with_count;
} ListaggState;

static MemoryContext
aggregate_context(FunctionCallInfo fcinfo)
{
	MemoryContext aggcontext;

	if (!AggCheckCallContext(fcinfo, &aggcontext))
		elog(ERROR, "aggregate function called in non-aggregate context");
	return aggcontext;
}

/*
 * The list got too long.  Remove values until there is space for a delimiter,
 * the indicator and the count.
 */
static void
truncate_list(ListaggState *state)
{
	int			space = LISTAGG_MAX_BYTES - state->delimiter.len - state->indicator_len;
	int			keep = state->nvalues;

	if (state->with_count)
		space -= LISTAGG_COUNT_BYTES;

	while (keep > 0 && state->ends[keep - 1] > space)
		keep--;
	state->omitted = state->nvalues - keep;
	state->nvalues = keep;
	state->buf.len = keep > 0 ? state->ends[keep - 1] : 0;
	state->buf.data[state->buf.len] = '\0';
	state->truncated = true;
}

/* arguments: state, value, delimiter [, indicator, with count] */
Datum
ora_listagg_transfn(PG_FUNCTION_ARGS)
{
	MemoryContext aggcontext = aggregate_context(fcinfo);
	MemoryContext oldcontext;
	ListaggState *state = PG_ARGISNULL(0) ? NULL :
		(ListaggState *) PG_GETARG_POINTER(0);
	bool		may_truncate = PG_NARGS() > 3;
	text	   *value;

	/* nulls are ignored */
	if (PG_ARGISNULL(1))
	{
		if (state == NULL)
			PG_RETURN_NULL();
		PG_RETURN_POINTER(state);
	}

	oldcontext = MemoryContextSwitchTo(aggcontext);
	if (state == NULL)
	{
		state = palloc0_object(ListaggState);
		initStringInfo(&state->buf);
		initStringInfo(&state->delimiter);
		if (may_truncate)
		{
			text	   *indicator = PG_ARGISNULL(3) ? NULL : PG_GETARG_TEXT_PP(3);

			state->maxends = 64;
			state->ends = palloc_array(int, state->maxends);
			state->indicator = indicator ? text_to_cstring(indicator) : pstrdup("");
			state->indicator_len = strlen(state->indicator);
			state->with_count = !PG_ARGISNULL(4) && PG_GETARG_BOOL(4);
		}
	}

	if (state->truncated)
	{
		state->omitted++;
		MemoryContextSwitchTo(oldcontext);
		PG_RETURN_POINTER(state);
	}

	resetStringInfo(&state->delimiter);
	if (!PG_ARGISNULL(2))
	{
		text	   *delimiter = PG_GETARG_TEXT_PP(2);

		appendBinaryStringInfo(&state->delimiter, VARDATA_ANY(delimiter),
							   VARSIZE_ANY_EXHDR(delimiter));
	}
	if (state->nvalues > 0)
		appendBinaryStringInfo(&state->buf, state->delimiter.data,
							   state->delimiter.len);
	value = PG_GETARG_TEXT_PP(1);
	appendBinaryStringInfo(&state->buf, VARDATA_ANY(value),
						   VARSIZE_ANY_EXHDR(value));
	state->nvalues++;

	if (may_truncate)
	{
		if (state->nvalues > state->maxends)
		{
			state->maxends *= 2;
			state->ends = repalloc_array(state->ends, int, state->maxends);
		}
		state->ends[state->nvalues - 1] = state->buf.len;
	}

	if (state->buf.len > LISTAGG_MAX_BYTES)
	{
		if (!may_truncate)
			ereport(ERROR,
					(errcode(ERRCODE_PROGRAM_LIMIT_EXCEEDED),
					 errmsg("ORA-01489: result of string concatenation is too long"),
					 errdetail("The result of LISTAGG can have %d bytes.",
							   LISTAGG_MAX_BYTES),
					 errhint("Use ON OVERFLOW TRUNCATE to get a shorter list.")));
		truncate_list(state);
	}

	MemoryContextSwitchTo(oldcontext);
	PG_RETURN_POINTER(state);
}

Datum
ora_listagg_finalfn(PG_FUNCTION_ARGS)
{
	ListaggState *state;
	StringInfoData result;

	(void) aggregate_context(fcinfo);
	if (PG_ARGISNULL(0))
		PG_RETURN_NULL();
	state = (ListaggState *) PG_GETARG_POINTER(0);

	if (!state->truncated)
		PG_RETURN_TEXT_P(cstring_to_text_with_len(state->buf.data,
												  state->buf.len));

	initStringInfo(&result);
	appendBinaryStringInfo(&result, state->buf.data, state->buf.len);
	if (state->nvalues > 0)
		appendBinaryStringInfo(&result, state->delimiter.data,
							   state->delimiter.len);
	appendBinaryStringInfo(&result, state->indicator, state->indicator_len);
	if (state->with_count)
		appendStringInfo(&result, "(" INT64_FORMAT ")", state->omitted);

	/* an empty string is null */
	if (result.len == 0)
		PG_RETURN_NULL();
	PG_RETURN_TEXT_P(cstring_to_text_with_len(result.data, result.len));
}

/* ----------
 * BIT_AND_AGG, BIT_OR_AGG and BIT_XOR_AGG
 *
 * The values are integers of 128 bits, as in Oracle.  Fractions are ignored.
 * ----------
 */
typedef struct BitAggState
{
	int64		high;
	uint64		low;
} BitAggState;

static Numeric
numeric_call(PGFunction func, Numeric a, Numeric b)
{
	return DatumGetNumeric(DirectFunctionCall2(func, NumericGetDatum(a),
											   NumericGetDatum(b)));
}

static bool
numeric_less(Numeric a, Numeric b)
{
	return DatumGetInt32(DirectFunctionCall2(numeric_cmp, NumericGetDatum(a),
											 NumericGetDatum(b))) < 0;
}

static int64
numeric_to_int64(Numeric num)
{
	return DatumGetInt64(DirectFunctionCall1(numeric_int8, NumericGetDatum(num)));
}

static void
number_to_bits(Numeric num, BitAggState *bits)
{
	Numeric		two32 = int64_to_numeric(INT64CONST(1) << 32);
	Numeric		two64 = numeric_call(numeric_mul, two32, two32);
	Numeric		zero = int64_to_numeric(0);
	Numeric		high;
	Numeric		low;
	Numeric		middle;

	if (numeric_is_nan(num) || numeric_is_inf(num))
		ereport(ERROR,
				(errcode(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE),
				 errmsg("ORA-01426: numeric overflow")));

	num = DatumGetNumeric(DirectFunctionCall2(numeric_trunc,
											  NumericGetDatum(num),
											  Int32GetDatum(0)));
	high = numeric_call(numeric_div_trunc, num, two64);
	low = numeric_call(numeric_sub, num, numeric_call(numeric_mul, high, two64));
	if (numeric_less(low, zero))
	{
		high = numeric_call(numeric_sub, high, int64_to_numeric(1));
		low = numeric_call(numeric_add, low, two64);
	}
	if (numeric_less(high, int64_to_numeric(PG_INT64_MIN)) ||
		numeric_less(int64_to_numeric(PG_INT64_MAX), high))
		ereport(ERROR,
				(errcode(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE),
				 errmsg("ORA-01426: numeric overflow"),
				 errdetail("The bits of a number are those of an integer of 128 bits.")));

	middle = numeric_call(numeric_div_trunc, low, two32);
	low = numeric_call(numeric_sub, low, numeric_call(numeric_mul, middle, two32));
	bits->high = numeric_to_int64(high);
	bits->low = ((uint64) numeric_to_int64(middle) << 32) |
		(uint64) numeric_to_int64(low);
}

typedef enum
{
	BIT_AND,
	BIT_OR,
	BIT_XOR
} BitOperation;

static Datum
bit_transition(FunctionCallInfo fcinfo, BitOperation op)
{
	MemoryContext aggcontext = aggregate_context(fcinfo);
	BitAggState *state = PG_ARGISNULL(0) ? NULL :
		(BitAggState *) PG_GETARG_POINTER(0);
	BitAggState bits;

	if (PG_ARGISNULL(1))
	{
		if (state == NULL)
			PG_RETURN_NULL();
		PG_RETURN_POINTER(state);
	}

	number_to_bits(PG_GETARG_NUMERIC(1), &bits);
	if (state == NULL)
	{
		state = MemoryContextAlloc(aggcontext, sizeof(BitAggState));
		*state = bits;
		PG_RETURN_POINTER(state);
	}

	switch (op)
	{
		case BIT_AND:
			state->high &= bits.high;
			state->low &= bits.low;
			break;
		case BIT_OR:
			state->high |= bits.high;
			state->low |= bits.low;
			break;
		case BIT_XOR:
			state->high ^= bits.high;
			state->low ^= bits.low;
			break;
	}
	PG_RETURN_POINTER(state);
}

Datum
ora_bit_and_transfn(PG_FUNCTION_ARGS)
{
	return bit_transition(fcinfo, BIT_AND);
}

Datum
ora_bit_or_transfn(PG_FUNCTION_ARGS)
{
	return bit_transition(fcinfo, BIT_OR);
}

Datum
ora_bit_xor_transfn(PG_FUNCTION_ARGS)
{
	return bit_transition(fcinfo, BIT_XOR);
}

Datum
ora_bit_finalfn(PG_FUNCTION_ARGS)
{
	BitAggState *state;
	Numeric		two32 = int64_to_numeric(INT64CONST(1) << 32);
	Numeric		result;

	if (PG_ARGISNULL(0))
		PG_RETURN_NULL();
	state = (BitAggState *) PG_GETARG_POINTER(0);

	/* ((high * 2^32) + middle) * 2^32 + low */
	result = numeric_call(numeric_mul, int64_to_numeric(state->high), two32);
	result = numeric_call(numeric_add, result,
						  int64_to_numeric((int64) (state->low >> 32)));
	result = numeric_call(numeric_mul, result, two32);
	result = numeric_call(numeric_add, result,
						  int64_to_numeric((int64) (state->low & 0xFFFFFFFF)));
	PG_RETURN_NUMERIC(result);
}

/* ----------
 * APPROX_COUNT_DISTINCT
 * ----------
 */

/* 2^12 registers of a byte give a standard error of 1.6 % */
#define APPROX_COUNT_WIDTH	12

typedef struct ApproxCountState
{
	hyperLogLogState hll;
	TypeCacheEntry *typentry;
} ApproxCountState;

Datum
ora_approx_count_transfn(PG_FUNCTION_ARGS)
{
	MemoryContext aggcontext = aggregate_context(fcinfo);
	ApproxCountState *state;
	uint32		hash;

	if (PG_ARGISNULL(0))
	{
		MemoryContext oldcontext = MemoryContextSwitchTo(aggcontext);
		Oid			type = get_fn_expr_argtype(fcinfo->flinfo, 1);

		state = palloc0_object(ApproxCountState);
		initHyperLogLog(&state->hll, APPROX_COUNT_WIDTH);
		state->typentry = lookup_type_cache(type, TYPECACHE_HASH_PROC_FINFO);
		if (!OidIsValid(state->typentry->hash_proc_finfo.fn_oid))
			ereport(ERROR,
					(errcode(ERRCODE_UNDEFINED_FUNCTION),
					 errmsg("could not identify a hash function for type %s",
							format_type_be(type))));
		MemoryContextSwitchTo(oldcontext);
	}
	else
		state = (ApproxCountState *) PG_GETARG_POINTER(0);

	if (!PG_ARGISNULL(1))
	{
		Oid			collation = PG_GET_COLLATION();

		if (!OidIsValid(collation))
			collation = state->typentry->typcollation;
		hash = DatumGetUInt32(FunctionCall1Coll(&state->typentry->hash_proc_finfo,
												collation,
												PG_GETARG_DATUM(1)));
		/* the hash of an integer may not have random bits everywhere */
		addHyperLogLog(&state->hll, hash);
	}

	PG_RETURN_POINTER(state);
}

Datum
ora_approx_count_finalfn(PG_FUNCTION_ARGS)
{
	ApproxCountState *state;

	if (PG_ARGISNULL(0))
		PG_RETURN_NUMERIC(int64_to_numeric(0));
	state = (ApproxCountState *) PG_GETARG_POINTER(0);
	PG_RETURN_NUMERIC(int64_to_numeric((int64) rint(estimateHyperLogLog(&state->hll))));
}

/* ----------
 * RATIO_TO_REPORT
 * ----------
 */
typedef struct RatioState
{
	bool		valid;			/* is the sum there? */
	bool		isnull;
	Numeric		sum;
	float8		fsum;
} RatioState;

static RatioState *
ratio_sum(FunctionCallInfo fcinfo, bool is_float)
{
	WindowObject winobj = PG_WINDOW_OBJECT();
	RatioState *state;

	WinCheckAndInitializeNullTreatment(winobj, false, fcinfo);
	state = (RatioState *) WinGetPartitionLocalMemory(winobj, sizeof(RatioState));
	if (!state->valid)
	{
		int64		rows = WinGetPartitionRowCount(winobj);
		MemoryContext memory = GetMemoryChunkContext(state);

		state->isnull = true;
		for (int64 i = 0; i < rows; i++)
		{
			bool		isnull;
			bool		isout;
			Datum		value = WinGetFuncArgInPartition(winobj, 0, i,
														 WINDOW_SEEK_HEAD, false,
														 &isnull, &isout);

			if (isnull)
				continue;
			if (is_float)
				state->fsum += DatumGetFloat8(value);
			else
			{
				MemoryContext oldcontext = MemoryContextSwitchTo(memory);
				Numeric		old = state->sum;
				Numeric		num = DatumGetNumeric(value);

				if (old == NULL)
					state->sum = DatumGetNumericCopy(NumericGetDatum(num));
				else
				{
					state->sum = numeric_call(numeric_add, old, num);
					pfree(old);
				}
				MemoryContextSwitchTo(oldcontext);
			}
			state->isnull = false;
		}
		state->valid = true;
	}
	return state;
}

Datum
ora_ratio_to_report_number(PG_FUNCTION_ARGS)
{
	RatioState *state = ratio_sum(fcinfo, false);
	bool		isnull;
	Datum		value = WinGetFuncArgCurrent(PG_WINDOW_OBJECT(), 0, &isnull);

	/* there is no ratio to a sum of zero */
	if (isnull || state->isnull || numeric_is_nan(state->sum) ||
		DatumGetBool(DirectFunctionCall2(numeric_eq, NumericGetDatum(state->sum),
										 NumericGetDatum(int64_to_numeric(0)))))
		PG_RETURN_NULL();
	PG_RETURN_DATUM(DirectFunctionCall2(ora_number_div, value,
										NumericGetDatum(state->sum)));
}

Datum
ora_ratio_to_report_float8(PG_FUNCTION_ARGS)
{
	RatioState *state = ratio_sum(fcinfo, true);
	bool		isnull;
	Datum		value = WinGetFuncArgCurrent(PG_WINDOW_OBJECT(), 0, &isnull);

	if (isnull || state->isnull || state->fsum == 0)
		PG_RETURN_NULL();
	PG_RETURN_FLOAT8(DatumGetFloat8(value) / state->fsum);
}

/* ----------
 * NTH_VALUE(value, n) FROM LAST
 * ----------
 */
Datum
ora_nth_value_from_last(PG_FUNCTION_ARGS)
{
	WindowObject winobj = PG_WINDOW_OBJECT();
	Datum		result;
	bool		isnull;
	int32		nth;

	WinCheckAndInitializeNullTreatment(winobj, true, fcinfo);
	nth = DatumGetInt32(WinGetFuncArgCurrent(winobj, 1, &isnull));
	if (isnull)
		PG_RETURN_NULL();
	if (nth <= 0)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_ARGUMENT_FOR_NTH_VALUE),
				 errmsg("argument of nth_value must be greater than zero")));

	result = WinGetFuncArgInFrame(winobj, 0, -(nth - 1), WINDOW_SEEK_TAIL,
								  false, &isnull, NULL);
	if (isnull)
		PG_RETURN_NULL();
	PG_RETURN_DATUM(result);
}

/* ----------
 * PERCENTILE_CONT of DATE and TIMESTAMP types
 * ----------
 */
Datum
ora_datetime_percentile_cont(PG_FUNCTION_ARGS)
{
	return percentile_cont_datetime_final(fcinfo);
}

/* ----------
 * RANGE windows over dates and timestamps
 *
 * These are the in_range support functions of btree: is val <= (less) or >=
 * base - offset (sub) or base + offset?
 * ----------
 */
static bool
in_range_result(Timestamp val, Timestamp base, int64 offset, bool sub, bool less)
{
	Timestamp	bound;
	bool		overflow;

	/* infinite values are equal to themselves only */
	if (TIMESTAMP_NOT_FINITE(base))
		bound = base;
	else
	{
		overflow = sub ? pg_sub_s64_overflow(base, offset, &bound) :
			pg_add_s64_overflow(base, offset, &bound);
		/* the bound is before or after all values */
		if (overflow)
			return sub ? !less : less;
	}
	return less ? val <= bound : val >= bound;
}

static void
invalid_offset(void)
{
	ereport(ERROR,
			(errcode(ERRCODE_INVALID_PRECEDING_OR_FOLLOWING_SIZE),
			 errmsg("invalid preceding or following size in window function")));
}

/* DATE, with a number of days */
Datum
ora_in_range_date_number(PG_FUNCTION_ARGS)
{
	Timestamp	val = PG_GETARG_TIMESTAMP(0);
	Timestamp	base = PG_GETARG_TIMESTAMP(1);
	Numeric		days = PG_GETARG_NUMERIC(2);
	bool		sub = PG_GETARG_BOOL(3);
	bool		less = PG_GETARG_BOOL(4);
	Numeric		offset;
	int64		usecs;

	if (numeric_is_nan(days) || numeric_less(days, int64_to_numeric(0)))
		invalid_offset();
	if (numeric_is_inf(days))
		PG_RETURN_BOOL(sub ? !less : less);

	offset = numeric_call(numeric_mul, days, int64_to_numeric(USECS_PER_DAY));
	if (numeric_less(int64_to_numeric(PG_INT64_MAX), offset))
		PG_RETURN_BOOL(sub ? !less : less);
	usecs = numeric_to_int64(offset);
	/* a DATE has whole seconds */
	usecs = (usecs + USECS_PER_SEC / 2) / USECS_PER_SEC * USECS_PER_SEC;
	PG_RETURN_BOOL(in_range_result(val, base, usecs, sub, less));
}

/* DATE or TIMESTAMP, with either type of interval */
Datum
ora_in_range_datetime_interval(PG_FUNCTION_ARGS)
{
	Timestamp	val = PG_GETARG_TIMESTAMP(0);
	Timestamp	base = PG_GETARG_TIMESTAMP(1);
	Interval   *offset = PG_GETARG_INTERVAL_P(2);
	bool		sub = PG_GETARG_BOOL(3);
	bool		less = PG_GETARG_BOOL(4);
	Interval	zero = {0};
	Timestamp	bound;

	if (DatumGetInt32(DirectFunctionCall2(interval_cmp, IntervalPGetDatum(offset),
										  IntervalPGetDatum(&zero))) < 0)
		invalid_offset();

	if (TIMESTAMP_NOT_FINITE(base))
		bound = base;
	else
		bound = DatumGetTimestamp(DirectFunctionCall2(sub ? timestamp_mi_interval :
													  timestamp_pl_interval,
													  TimestampGetDatum(base),
													  IntervalPGetDatum(offset)));
	PG_RETURN_BOOL(less ? val <= bound : val >= bound);
}

/*
 * PERCENT_RANK and CUME_DIST as window functions: those of PostgreSQL return
 * BINARY_DOUBLE, and Oracle's a NUMBER.
 *
 * The state is the rank of the current row, or the number of rows up to its
 * last peer.
 */
static Datum
number_ratio(int64 value, int64 total)
{
	return DirectFunctionCall2(ora_number_div,
							   NumericGetDatum(int64_to_numeric(value)),
							   NumericGetDatum(int64_to_numeric(total)));
}

PG_FUNCTION_INFO_V1(ora_window_percent_rank);
Datum
ora_window_percent_rank(PG_FUNCTION_ARGS)
{
	WindowObject winobj = PG_WINDOW_OBJECT();
	int64		pos = WinGetCurrentPosition(winobj);
	int64		total = WinGetPartitionRowCount(winobj);
	int64	   *rank = WinGetPartitionLocalMemory(winobj, sizeof(int64));

	WinCheckAndInitializeNullTreatment(winobj, false, fcinfo);

	if (pos == 0 || !WinRowsArePeers(winobj, pos - 1, pos))
		*rank = pos + 1;
	WinSetMarkPosition(winobj, pos);

	if (total <= 1)
		PG_RETURN_NUMERIC(int64_to_numeric(0));
	PG_RETURN_DATUM(number_ratio(*rank - 1, total - 1));
}

PG_FUNCTION_INFO_V1(ora_window_cume_dist);
Datum
ora_window_cume_dist(PG_FUNCTION_ARGS)
{
	WindowObject winobj = PG_WINDOW_OBJECT();
	int64		pos = WinGetCurrentPosition(winobj);
	int64		total = WinGetPartitionRowCount(winobj);
	int64	   *count = WinGetPartitionLocalMemory(winobj, sizeof(int64));

	WinCheckAndInitializeNullTreatment(winobj, false, fcinfo);

	/* After the last peer that was counted, count those of this row */
	if (pos >= *count)
	{
		*count = pos + 1;
		while (*count < total && WinRowsArePeers(winobj, *count - 1, *count))
			(*count)++;
	}
	WinSetMarkPosition(winobj, pos);

	PG_RETURN_DATUM(number_ratio(*count, total));
}
