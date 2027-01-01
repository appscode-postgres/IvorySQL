/*
 * contrib/ora_btree_gist/btree_dsinterval.c
 */
#include "postgres.h"

#include "btree_gist.h"
#include "btree_utils_num.h"
#include "utils/builtins.h"
#include "utils/fmgrprotos.h"
#include "utils/rel.h"
#include "utils/timestamp.h"


typedef struct
{
	Interval	lower,
				upper;
} intvKEY;


/*
** interval day to second ops
*/
PG_FUNCTION_INFO_V1(gbt_dsintv_compress);
PG_FUNCTION_INFO_V1(gbt_dsintv_fetch);
PG_FUNCTION_INFO_V1(gbt_dsintv_decompress);
PG_FUNCTION_INFO_V1(gbt_dsintv_union);
PG_FUNCTION_INFO_V1(gbt_dsintv_picksplit);
PG_FUNCTION_INFO_V1(gbt_dsintv_consistent);
PG_FUNCTION_INFO_V1(gbt_dsintv_distance);
PG_FUNCTION_INFO_V1(gbt_dsintv_penalty);
PG_FUNCTION_INFO_V1(gbt_dsintv_same);


/*
 * Compatible oracle:
 * For INTERVAL DAY TO SECOND type the field of "MONTH" is invalid.
 * Only calculate the value of "interval->day" and "interval->time".
 */
static inline TimeOffset
dsinterval_cmp_value(const Interval *interval)
{
	TimeOffset	span;

	span = interval->time;

#ifdef HAVE_INT64_TIMESTAMP
	span += interval->day * INT64CONST(24) * USECS_PER_HOUR;
#else
	span += interval->day * ((double) HOURS_PER_DAY * SECS_PER_HOUR);
#endif

	return span;
}

static int
dsinterval_cmp_internal(Interval *interval1, Interval *interval2)
{
	TimeOffset	span1 = dsinterval_cmp_value(interval1);
	TimeOffset	span2 = dsinterval_cmp_value(interval2);

	return ((span1 < span2) ? -1 : (span1 > span2) ? 1 : 0);
}

/*****************************************************************************
 *	 Operator Function														 *
 *****************************************************************************/
static Datum
dsinterval_gt(PG_FUNCTION_ARGS)
{
	Interval   *interval1 = PG_GETARG_INTERVAL_P(0);
	Interval   *interval2 = PG_GETARG_INTERVAL_P(1);

	PG_RETURN_BOOL(dsinterval_cmp_internal(interval1, interval2) > 0);
}

static Datum
dsinterval_ge(PG_FUNCTION_ARGS)
{
	Interval   *interval1 = PG_GETARG_INTERVAL_P(0);
	Interval   *interval2 = PG_GETARG_INTERVAL_P(1);

	PG_RETURN_BOOL(dsinterval_cmp_internal(interval1, interval2) >= 0);
}

static Datum
dsinterval_eq(PG_FUNCTION_ARGS)
{
	Interval   *interval1 = PG_GETARG_INTERVAL_P(0);
	Interval   *interval2 = PG_GETARG_INTERVAL_P(1);

	PG_RETURN_BOOL(dsinterval_cmp_internal(interval1, interval2) == 0);
}

static Datum
dsinterval_le(PG_FUNCTION_ARGS)
{
	Interval   *interval1 = PG_GETARG_INTERVAL_P(0);
	Interval   *interval2 = PG_GETARG_INTERVAL_P(1);

	PG_RETURN_BOOL(dsinterval_cmp_internal(interval1, interval2) <= 0);
}

static Datum
dsinterval_lt(PG_FUNCTION_ARGS)
{
	Interval   *interval1 = PG_GETARG_INTERVAL_P(0);
	Interval   *interval2 = PG_GETARG_INTERVAL_P(1);

	PG_RETURN_BOOL(dsinterval_cmp_internal(interval1, interval2) < 0);
}

static Datum
dsinterval_cmp(PG_FUNCTION_ARGS)
{
	Interval   *interval1 = PG_GETARG_INTERVAL_P(0);
	Interval   *interval2 = PG_GETARG_INTERVAL_P(1);

	PG_RETURN_INT32(dsinterval_cmp_internal(interval1, interval2));
}

static bool
gbt_dsintvgt(const void *a, const void *b, FmgrInfo *flinfo)
{
	(void) flinfo;		/* not used */
	return DatumGetBool(DirectFunctionCall2(dsinterval_gt, IntervalPGetDatum(a), IntervalPGetDatum(b)));
}

static bool
gbt_dsintvge(const void *a, const void *b, FmgrInfo *flinfo)
{
	(void) flinfo;		/* not used */
	return DatumGetBool(DirectFunctionCall2(dsinterval_ge, IntervalPGetDatum(a), IntervalPGetDatum(b)));
}

static bool
gbt_dsintveq(const void *a, const void *b, FmgrInfo *flinfo)
{
	(void) flinfo;		/* not used */
	return DatumGetBool(DirectFunctionCall2(dsinterval_eq, IntervalPGetDatum(a), IntervalPGetDatum(b)));
}

static bool
gbt_dsintvle(const void *a, const void *b, FmgrInfo *flinfo)
{
	(void) flinfo;		/* not used */
	return DatumGetBool(DirectFunctionCall2(dsinterval_le, IntervalPGetDatum(a), IntervalPGetDatum(b)));
}

static bool
gbt_dsintvlt(const void *a, const void *b, FmgrInfo *flinfo)
{
	(void) flinfo;		/* not used */
	return DatumGetBool(DirectFunctionCall2(dsinterval_lt, IntervalPGetDatum(a), IntervalPGetDatum(b)));
}

static int
gbt_dsintvkey_cmp(const void *a, const void *b, FmgrInfo *flinfo)
{
	intvKEY    *ia = (intvKEY *) (((const Nsrt *) a)->t);
	intvKEY    *ib = (intvKEY *) (((const Nsrt *) b)->t);
	int			res;

	(void) flinfo;		/* not used */
	res = DatumGetInt32(DirectFunctionCall2(dsinterval_cmp, IntervalPGetDatum(&ia->lower), IntervalPGetDatum(&ib->lower)));
	if (res == 0)
		return DatumGetInt32(DirectFunctionCall2(dsinterval_cmp, IntervalPGetDatum(&ia->upper), IntervalPGetDatum(&ib->upper)));

	return res;
}


static double
intr2num(const Interval *i)
{
	if (INTERVAL_IS_NOEND(i))
		return get_float8_infinity();
	else if (INTERVAL_IS_NOBEGIN(i))
		return -get_float8_infinity();
	else
		return INTERVAL_TO_SEC(i);
}

static float8
gbt_dsintv_dist(const void *a, const void *b, FmgrInfo *flinfo)
{
	double		da = intr2num((const Interval *) a);
	double		db = intr2num((const Interval *) b);

	/* Inf - Inf would yield NaN, but we want to return zero instead */
	if (da == db)
		return 0.0;
	else
		return fabs(da - db);
}

/*
 * INTERVALSIZE should be the actual size-on-disk of an Interval, as shown
 * in pg_type.  This might be less than sizeof(Interval) if the compiler
 * insists on adding alignment padding at the end of the struct.  (Note:
 * this concern is obsolete with the current definition of Interval, but
 * was real before a separate "day" field was added to it.)
 */
#define INTERVALSIZE 16

static const gbtree_ninfo tinfo =
{
	gbt_t_intv,
	sizeof(Interval),
	32,							/* sizeof(gbtreekey32) */
	gbt_dsintvgt,
	gbt_dsintvge,
	gbt_dsintveq,
	gbt_dsintvle,
	gbt_dsintvlt,
	gbt_dsintvkey_cmp,
	gbt_dsintv_dist
};


PG_FUNCTION_INFO_V1(dsinterval_dist);
Datum
dsinterval_dist(PG_FUNCTION_ARGS)
{
	Interval   *a = PG_GETARG_INTERVAL_P(0);
	Interval   *b = PG_GETARG_INTERVAL_P(1);
	Interval   *result = palloc_object(Interval);
	int64		days = (int64) a->day - b->day;
	int64		usecs;

	/*
	 * Return the absolute value of the difference.  This is only used for
	 * ordering, so that we must not throw an out-of-range error here: a
	 * distance that doesn't fit is reported as the largest possible one.
	 */
	days += a->time / USECS_PER_DAY - b->time / USECS_PER_DAY;
	usecs = a->time % USECS_PER_DAY - b->time % USECS_PER_DAY;
	days += usecs / USECS_PER_DAY;
	usecs %= USECS_PER_DAY;

	/* make both parts have the same sign */
	if (days > 0 && usecs < 0)
	{
		days--;
		usecs += USECS_PER_DAY;
	}
	else if (days < 0 && usecs > 0)
	{
		days++;
		usecs -= USECS_PER_DAY;
	}

	if (days < 0 || usecs < 0)
	{
		days = -days;
		usecs = -usecs;
	}

	if (days > PG_INT32_MAX)
	{
		days = PG_INT32_MAX;
		usecs = USECS_PER_DAY - 1;
	}

	result->month = 0;
	result->day = (int32) days;
	result->time = usecs;

	PG_RETURN_INTERVAL_P(result);
}


/**************************************************
 * interval ops
 **************************************************/


Datum
gbt_dsintv_compress(PG_FUNCTION_ARGS)
{
	GISTENTRY  *entry = (GISTENTRY *) PG_GETARG_POINTER(0);
	GISTENTRY  *retval = entry;

	if (entry->leafkey || INTERVALSIZE != sizeof(Interval))
	{
		char	   *r = (char *) palloc(2 * INTERVALSIZE);

		retval = palloc(sizeof(GISTENTRY));

		if (entry->leafkey)
		{
			Interval   *key = DatumGetIntervalP(entry->key);

			memcpy(r, key, INTERVALSIZE);
			memcpy(r + INTERVALSIZE, key, INTERVALSIZE);
		}
		else
		{
			intvKEY    *key = (intvKEY *) DatumGetPointer(entry->key);

			memcpy(r, &key->lower, INTERVALSIZE);
			memcpy(r + INTERVALSIZE, &key->upper, INTERVALSIZE);
		}
		gistentryinit(*retval, PointerGetDatum(r),
					  entry->rel, entry->page,
					  entry->offset, false);
	}

	PG_RETURN_POINTER(retval);
}

Datum
gbt_dsintv_fetch(PG_FUNCTION_ARGS)
{
	GISTENTRY  *entry = (GISTENTRY *) PG_GETARG_POINTER(0);

	PG_RETURN_POINTER(gbt_num_fetch(entry, &tinfo));
}

Datum
gbt_dsintv_decompress(PG_FUNCTION_ARGS)
{
	GISTENTRY  *entry = (GISTENTRY *) PG_GETARG_POINTER(0);
	GISTENTRY  *retval = entry;

	if (INTERVALSIZE != sizeof(Interval))
	{
		intvKEY    *r = palloc(sizeof(intvKEY));
		char	   *key = DatumGetPointer(entry->key);

		retval = palloc(sizeof(GISTENTRY));
		memcpy(&r->lower, key, INTERVALSIZE);
		memcpy(&r->upper, key + INTERVALSIZE, INTERVALSIZE);

		gistentryinit(*retval, PointerGetDatum(r),
					  entry->rel, entry->page,
					  entry->offset, false);
	}
	PG_RETURN_POINTER(retval);
}


Datum
gbt_dsintv_consistent(PG_FUNCTION_ARGS)
{
	GISTENTRY  *entry = (GISTENTRY *) PG_GETARG_POINTER(0);
	Interval   *query = PG_GETARG_INTERVAL_P(1);
	StrategyNumber strategy = (StrategyNumber) PG_GETARG_UINT16(2);

	/* Oid		subtype = PG_GETARG_OID(3); */
	bool	   *recheck = (bool *) PG_GETARG_POINTER(4);
	intvKEY    *kkk = (intvKEY *) DatumGetPointer(entry->key);
	GBT_NUMKEY_R key;

	/* All cases served by this function are exact */
	*recheck = false;

	key.lower = (GBT_NUMKEY *) &kkk->lower;
	key.upper = (GBT_NUMKEY *) &kkk->upper;

	PG_RETURN_BOOL(gbt_num_consistent(&key, (void *) query, &strategy,
									  GIST_LEAF(entry), &tinfo, fcinfo->flinfo));
}


Datum
gbt_dsintv_distance(PG_FUNCTION_ARGS)
{
	GISTENTRY  *entry = (GISTENTRY *) PG_GETARG_POINTER(0);
	Interval   *query = PG_GETARG_INTERVAL_P(1);

	/* Oid		subtype = PG_GETARG_OID(3); */
	intvKEY    *kkk = (intvKEY *) DatumGetPointer(entry->key);
	GBT_NUMKEY_R key;

	key.lower = (GBT_NUMKEY *) &kkk->lower;
	key.upper = (GBT_NUMKEY *) &kkk->upper;

	PG_RETURN_FLOAT8(gbt_num_distance(&key, (void *) query, GIST_LEAF(entry),
									  &tinfo, fcinfo->flinfo));
}


Datum
gbt_dsintv_union(PG_FUNCTION_ARGS)
{
	GistEntryVector *entryvec = (GistEntryVector *) PG_GETARG_POINTER(0);
	void	   *out = palloc(sizeof(intvKEY));

	*(int *) PG_GETARG_POINTER(1) = sizeof(intvKEY);
	PG_RETURN_POINTER(gbt_num_union((void *) out, entryvec, &tinfo, fcinfo->flinfo));
}


Datum
gbt_dsintv_penalty(PG_FUNCTION_ARGS)
{
	intvKEY    *origentry = (intvKEY *) DatumGetPointer(((GISTENTRY *) PG_GETARG_POINTER(0))->key);
	intvKEY    *newentry = (intvKEY *) DatumGetPointer(((GISTENTRY *) PG_GETARG_POINTER(1))->key);
	float	   *result = (float *) PG_GETARG_POINTER(2);
	double		iorg[2],
				inew[2];

	iorg[0] = intr2num(&origentry->lower);
	iorg[1] = intr2num(&origentry->upper);
	inew[0] = intr2num(&newentry->lower);
	inew[1] = intr2num(&newentry->upper);

	float_penalty_num(result, iorg[0], iorg[1], inew[0], inew[1]);

	PG_RETURN_POINTER(result);
}

Datum
gbt_dsintv_picksplit(PG_FUNCTION_ARGS)
{
	PG_RETURN_POINTER(gbt_num_picksplit((GistEntryVector *) PG_GETARG_POINTER(0),
										(GIST_SPLITVEC *) PG_GETARG_POINTER(1),
										&tinfo, fcinfo->flinfo));
}

Datum
gbt_dsintv_same(PG_FUNCTION_ARGS)
{
	intvKEY    *b1 = (intvKEY *) PG_GETARG_POINTER(0);
	intvKEY    *b2 = (intvKEY *) PG_GETARG_POINTER(1);
	bool	   *result = (bool *) PG_GETARG_POINTER(2);

	*result = gbt_num_same((void *) b1, (void *) b2, &tinfo, fcinfo->flinfo);
	PG_RETURN_POINTER(result);
}
