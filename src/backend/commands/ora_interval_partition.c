/*-------------------------------------------------------------------------
 *
 * ora_interval_partition.c
 *	  The interval of Oracle's interval-partitioned tables
 *
 * A table with PARTITION BY RANGE (...) INTERVAL (...) gets a new partition
 * when a row is inserted for which there is none.  This file knows the
 * intervals, and how to get from a value to the bounds of its partition;
 * ora_partition.c has the commands and creates the partitions.
 *
 * The interval is stored in pg_class.reloptions of the table, as
 * "partition_interval", and partitions that were created because of it have the
 * option "interval_partition".  So, like the names of partitions, pg_dump and
 * pg_upgrade preserve them.  There are three forms:
 *
 *	1000						for numbers
 *	NUMTOYMINTERVAL(1, 'MONTH')	or 'YEAR', for dates and time stamps
 *	NUMTODSINTERVAL(1, 'DAY')	or 'HOUR', 'MINUTE', 'SECOND', likewise
 *
 * Portions Copyright (c) 2026, IvorySQL Global Development Team
 *
 * IDENTIFICATION
 *	  src/backend/commands/ora_interval_partition.c
 *
 *-------------------------------------------------------------------------
 */
#include "postgres.h"

#include <math.h>

#include "access/reloptions.h"
#include "catalog/pg_type.h"
#include "commands/ora_interval_partition.h"
#include "common/int.h"
#include "common/shortest_dec.h"
#include "datatype/timestamp.h"
#include "fmgr.h"
#include "nodes/makefuncs.h"
#include "utils/builtins.h"
#include "utils/date.h"
#include "utils/datetime.h"
#include "utils/fmgrprotos.h"
#include "utils/lsyscache.h"
#include "utils/numeric.h"
#include "utils/timestamp.h"

/* What a type of partition key can be */
typedef enum KeyClass
{
	KEY_UNSUPPORTED,
	KEY_NUMBER,
	KEY_TIME,
} KeyClass;

/* The units in NUMTOYMINTERVAL and NUMTODSINTERVAL; the largest come first */
static const struct
{
	const char *name;
	bool		months;			/* are the values months, or microseconds? */
	int64		value;
}			units[] =
{
	{"YEAR", true, MONTHS_PER_YEAR},
	{"MONTH", true, 1},
	{"DAY", false, USECS_PER_DAY},
	{"HOUR", false, USECS_PER_HOUR},
	{"MINUTE", false, USECS_PER_MINUTE},
	{"SECOND", false, USECS_PER_SEC},
};

/* The first time after the year 9999, where Oracle's types end */
#define ORA_END_TIMESTAMP \
	((Timestamp) (date2j(10000, 1, 1) - POSTGRES_EPOCH_JDATE) * USECS_PER_DAY)

static KeyClass
key_class(Oid type)
{
	switch (type)
	{
		case INT2OID:
		case INT4OID:
		case INT8OID:
		case NUMERICOID:
		case NUMBEROID:
		case FLOAT4OID:
		case FLOAT8OID:
		case BINARY_FLOATOID:
		case BINARY_DOUBLEOID:
			return KEY_NUMBER;
		case DATEOID:
		case TIMESTAMPOID:
		case ORADATEOID:
		case ORATIMESTAMPOID:
			return KEY_TIME;
	}

	/*
	 * Time stamps with a time zone are left out.  Their months and days begin
	 * at different times in different sessions.
	 */
	return KEY_UNSUPPORTED;
}

static Numeric
text_to_numeric(const char *str)
{
	return DatumGetNumeric(DirectFunctionCall3(numeric_in,
											   CStringGetDatum(str),
											   ObjectIdGetDatum(InvalidOid),
											   Int32GetDatum(-1)));
}

static char *
numeric_to_text(Numeric value)
{
	value = DatumGetNumeric(DirectFunctionCall1(numeric_trim_scale,
												NumericGetDatum(value)));
	return DatumGetCString(DirectFunctionCall1(numeric_out,
											   NumericGetDatum(value)));
}

static int
compare_numeric(Numeric a, Numeric b)
{
	return DatumGetInt32(DirectFunctionCall2(numeric_cmp, NumericGetDatum(a),
											 NumericGetDatum(b)));
}

/* ----------------------------------------------------------------
 *		Intervals
 * ----------------------------------------------------------------
 */

/*
 * Get an interval from its text form.  Returns false if it isn't valid.
 */
static bool
parse_interval(const char *str, OraPartitionInterval *result)
{
	char		func[16];
	char		number[24];
	char		unit[8];
	int			end = -1;
	bool		months;
	char	   *point;
	char	   *endptr;
	int64		whole;
	int64		fraction = 0;
	int64		value;

	memset(result, 0, sizeof(OraPartitionInterval));

	if (str[0] != '\0' && strspn(str, "0123456789.") == strlen(str) &&
		strpbrk(str, "0123456789") != NULL &&
		strchr(str, '.') == strrchr(str, '.') && strlen(str) <= 200)
	{
		result->kind = ORA_INTERVAL_NUMBER;
		result->number = text_to_numeric(str);
		return compare_numeric(result->number, int64_to_numeric(0)) > 0;
	}

	if (sscanf(str, " %15[A-Za-z] ( %23[0-9.] , ' %7[A-Za-z] ' ) %n",
			   func, number, unit, &end) != 3 ||
		end < 0 || str[end] != '\0')
		return false;
	if (pg_strcasecmp(func, "NUMTOYMINTERVAL") == 0)
		months = true;
	else if (pg_strcasecmp(func, "NUMTODSINTERVAL") == 0)
		months = false;
	else
		return false;

	/* the digits after the point are only for seconds */
	point = strchr(number, '.');
	if (point != NULL)
	{
		*point++ = '\0';
		if (pg_strcasecmp(unit, "SECOND") != 0 || strlen(point) > 6 ||
			strspn(point, "0123456789") != strlen(point))
			return false;
		for (int i = 0; i < 6; i++)
		{
			fraction = fraction * 10 + (*point ? *point - '0' : 0);
			if (*point)
				point++;
		}
	}
	errno = 0;
	whole = strtoi64(number, &endptr, 10);
	if (errno != 0 || *endptr != '\0')
		return false;

	for (int i = 0; i < lengthof(units); i++)
	{
		if (units[i].months != months || pg_strcasecmp(unit, units[i].name) != 0)
			continue;
		if (pg_mul_s64_overflow(whole, units[i].value, &value) ||
			pg_add_s64_overflow(value, fraction, &value) ||
			value <= 0 || (months && value > PG_INT32_MAX))
			return false;
		result->kind = months ? ORA_INTERVAL_MONTHS : ORA_INTERVAL_TIME;
		result->value = value;
		return true;
	}
	return false;
}

/*
 * The text form of an interval
 */
char *
OraPartitionIntervalToText(const OraPartitionInterval *interval)
{
	bool		months = (interval->kind == ORA_INTERVAL_MONTHS);

	if (interval->kind == ORA_INTERVAL_NUMBER)
		return numeric_to_text(interval->number);

	for (int i = 0; i < lengthof(units); i++)
	{
		if (units[i].months == months && interval->value % units[i].value == 0)
			return psprintf("%s(" INT64_FORMAT ", '%s')",
							months ? "NUMTOYMINTERVAL" : "NUMTODSINTERVAL",
							interval->value / units[i].value, units[i].name);
	}
	Assert(!months);
	return psprintf("NUMTODSINTERVAL(%s, 'SECOND')",
					numeric_to_text(text_to_numeric(psprintf(INT64_FORMAT ".%06d",
															 interval->value / USECS_PER_SEC,
															 (int) (interval->value % USECS_PER_SEC)))));
}

/* Check the value of the option "partition_interval" */
void
ValidateOraPartitionInterval(const char *value)
{
	OraPartitionInterval interval;

	if (!parse_interval(value, &interval))
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("invalid value for option \"%s\": \"%s\"",
						ORA_PARTITION_INTERVAL_OPTION, value),
				 errdetail("Valid values are positive numbers, NUMTOYMINTERVAL(n, 'YEAR' | 'MONTH') and NUMTODSINTERVAL(n, 'DAY' | 'HOUR' | 'MINUTE' | 'SECOND').")));
}

void
OraPartitionIntervalFromText(const char *value, OraPartitionInterval *result)
{
	ValidateOraPartitionInterval(value);
	(void) parse_interval(value, result);
}

/*
 * Make an interval from the value of the expression in INTERVAL (...).  For a
 * number, the type must be numeric.
 */
void
OraPartitionIntervalFromDatum(Datum value, Oid type,
							  OraPartitionInterval *result)
{
	bool		positive;

	memset(result, 0, sizeof(OraPartitionInterval));

	if (type == NUMERICOID)
	{
		result->kind = ORA_INTERVAL_NUMBER;
		result->number = DatumGetNumericCopy(value);
		positive = !numeric_is_nan(result->number) &&
			!numeric_is_inf(result->number) &&
			compare_numeric(result->number, int64_to_numeric(0)) > 0;
	}
	else
	{
		Interval   *interval = DatumGetIntervalP(value);

		Assert(type == YMINTERVALOID || type == DSINTERVALOID);
		if (INTERVAL_NOT_FINITE(interval))
			positive = false;
		else if (type == YMINTERVALOID)
		{
			result->kind = ORA_INTERVAL_MONTHS;
			result->value = interval->month;
			positive = result->value > 0;
		}
		else
		{
			result->kind = ORA_INTERVAL_TIME;
			if (pg_mul_s64_overflow(interval->day, USECS_PER_DAY,
									&result->value) ||
				pg_add_s64_overflow(result->value, interval->time,
									&result->value))
			{
				/* the days have the sign of the whole interval */
				if (interval->day > 0)
					ereport(ERROR,
							(errcode(ERRCODE_INTERVAL_FIELD_OVERFLOW),
							 errmsg("the interval between partitions is too large")));
				positive = false;
			}
			else
				positive = result->value > 0;
		}
	}

	if (!positive)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_TABLE_DEFINITION),
				 errmsg("the interval between partitions must be positive")));
}

/* ----------------------------------------------------------------
 *		Partition keys
 * ----------------------------------------------------------------
 */

/* The number of digits after the point that a numeric key can have, or -1 */
static int
numeric_key_scale(Oid type, int32 typmod)
{
	switch (type)
	{
		case INT2OID:
		case INT4OID:
		case INT8OID:
			return 0;
		case NUMERICOID:
		case NUMBEROID:
			/* see make_numeric_typmod(); the digits of FLOAT(p) have no scale */
			if (typmod >= (int32) VARHDRSZ && !is_number_float_typmod(typmod))
				return (((typmod - VARHDRSZ) & 0x7ff) ^ 1024) - 1024;
			break;
	}
	return -1;
}

/*
 * Get the smallest number that is too large for a key, or NULL if there is no
 * such limit, or none that matters.
 */
static Numeric
numeric_key_limit(Oid type, int32 typmod)
{
	switch (type)
	{
		case INT2OID:
			return int64_to_numeric((int64) PG_INT16_MAX + 1);
		case INT4OID:
			return int64_to_numeric((int64) PG_INT32_MAX + 1);
		case INT8OID:
			return text_to_numeric("9223372036854775808");
		case NUMERICOID:
		case NUMBEROID:
			if (typmod >= (int32) VARHDRSZ && !is_number_float_typmod(typmod))
			{
				int			precision = ((typmod - VARHDRSZ) >> 16) & 0xffff;

				return text_to_numeric(psprintf("1e%d", precision -
												numeric_key_scale(type, typmod)));
			}
			break;
	}
	return NULL;
}

/*
 * Can a partitioning column of Oracle's type FLOAT(p) have this value?  It
 * stores p binary digits, wherever the point is, so a bound can need more.  For
 * other columns, OraCheckPartitionInterval() has made sure of that.
 */
static bool
float_key_is_exact(Numeric value, int32 typmod)
{
	Numeric		rounded;

	if (!is_number_float_typmod(typmod))
		return true;
	rounded = DatumGetNumeric(DirectFunctionCall2(numeric,
												  NumericGetDatum(value),
												  Int32GetDatum(typmod)));
	return compare_numeric(rounded, value) == 0;
}

static Datum
numeric_to_key(Numeric value, Oid type)
{
	Oid			input;
	Oid			ioparam;

	if (type == NUMERICOID || type == NUMBEROID)
		return NumericGetDatum(value);

	getTypeInputInfo(type, &input, &ioparam);
	return OidInputFunctionCall(input, numeric_to_text(value), ioparam, -1);
}

/* Get the value of a key as numeric.  Returns false if it isn't finite. */
static bool
key_to_numeric(Datum value, Oid type, Numeric *result)
{
	char		buf[DOUBLE_SHORTEST_DECIMAL_LEN];

	StaticAssertDecl(DOUBLE_SHORTEST_DECIMAL_LEN >= FLOAT_SHORTEST_DECIMAL_LEN,
					 "buffer too small");

	switch (type)
	{
		case INT2OID:
			*result = int64_to_numeric(DatumGetInt16(value));
			return true;
		case INT4OID:
			*result = int64_to_numeric(DatumGetInt32(value));
			return true;
		case INT8OID:
			*result = int64_to_numeric(DatumGetInt64(value));
			return true;
		case NUMERICOID:
		case NUMBEROID:
			*result = DatumGetNumeric(value);
			return !numeric_is_nan(*result) && !numeric_is_inf(*result);

			/* The cast to numeric would round */
		case FLOAT4OID:
		case BINARY_FLOATOID:
			if (!isfinite(DatumGetFloat4(value)))
				return false;
			float_to_shortest_decimal_buf(DatumGetFloat4(value), buf);
			*result = text_to_numeric(buf);
			return true;
		case FLOAT8OID:
		case BINARY_DOUBLEOID:
			if (!isfinite(DatumGetFloat8(value)))
				return false;
			double_to_shortest_decimal_buf(DatumGetFloat8(value), buf);
			*result = text_to_numeric(buf);
			return true;
	}
	elog(ERROR, "unexpected type of partition key: %u", type);
	return false;
}

/* Get the value of a key as a time stamp.  Returns false if it isn't finite. */
static bool
key_to_timestamp(Datum value, Oid type, Timestamp *result)
{
	if (type == DATEOID)
	{
		DateADT		date = DatumGetDateADT(value);

		if (DATE_NOT_FINITE(date))
			return false;
		*result = DatumGetTimestamp(DirectFunctionCall1(date_timestamp, value));
		return true;
	}
	*result = DatumGetTimestamp(value);
	return !TIMESTAMP_NOT_FINITE(*result);
}

static Datum
timestamp_to_key(Timestamp value, Oid type)
{
	if (type == DATEOID)
		return DirectFunctionCall1(timestamp_date, TimestampGetDatum(value));
	return TimestampGetDatum(value);
}

/*
 * OraCheckPartitionInterval
 *		Check that a table with this partition key can have this interval.
 */
void
OraCheckPartitionInterval(PartitionKey key, const OraPartitionInterval *interval)
{
	Oid			type;
	int32		typmod;

	if (key->strategy != PARTITION_STRATEGY_RANGE)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_TABLE_DEFINITION),
				 errmsg("only range-partitioned tables can have an interval")));
	if (key->partnatts != 1)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_TABLE_DEFINITION),
				 errmsg("a table with an interval must have exactly one partitioning column")));

	type = getBaseType(key->parttypid[0]);
	typmod = key->parttypmod[0];

	switch (key_class(type))
	{
		case KEY_UNSUPPORTED:
			ereport(ERROR,
					(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
					 errmsg("the partitioning column of a table with an interval cannot have type %s",
							format_type_be(key->parttypid[0])),
					 errdetail("It must be a number, a date, or a time stamp without time zone.")));
			break;

		case KEY_NUMBER:
			{
				int			scale = numeric_key_scale(type, typmod);
				Numeric		rounded;

				if (interval->kind != ORA_INTERVAL_NUMBER)
					ereport(ERROR,
							(errcode(ERRCODE_DATATYPE_MISMATCH),
							 errmsg("the interval for a partitioning column of type %s must be a number",
									format_type_be(key->parttypid[0]))));
				if (type == FLOAT4OID || type == FLOAT8OID ||
					type == BINARY_FLOATOID || type == BINARY_DOUBLEOID ||
					(scale < 0 && typmod < 0))
					break;

				/* The bounds must be values that the column can have */
				if (is_number_float_typmod(typmod))
				{
					if (!float_key_is_exact(interval->number, typmod))
						ereport(ERROR,
								(errcode(ERRCODE_INVALID_TABLE_DEFINITION),
								 errmsg("the interval has more digits than the partitioning column")));
					break;
				}
				rounded = DatumGetNumeric(DirectFunctionCall2(numeric_round,
															  NumericGetDatum(interval->number),
															  Int32GetDatum(scale)));
				if (compare_numeric(rounded, interval->number) != 0)
					ereport(ERROR,
							(errcode(ERRCODE_INVALID_TABLE_DEFINITION),
							 errmsg("the interval has more digits than the partitioning column")));
				break;
			}

		case KEY_TIME:
			{
				int64		precision = 1;

				if (interval->kind == ORA_INTERVAL_NUMBER)
					ereport(ERROR,
							(errcode(ERRCODE_DATATYPE_MISMATCH),
							 errmsg("the interval for a partitioning column of type %s must be an interval of time",
									format_type_be(key->parttypid[0])),
							 errhint("Use NUMTOYMINTERVAL(n, 'MONTH') or NUMTODSINTERVAL(n, 'DAY').")));
				if (interval->kind == ORA_INTERVAL_MONTHS)
					break;

				if (type == DATEOID)
					precision = USECS_PER_DAY;
				else if (type == ORADATEOID)
					precision = USECS_PER_SEC;
				else
				{
					for (int i = (typmod < 0 ? 6 : typmod); i < 6; i++)
						precision *= 10;
				}
				if (interval->value % precision != 0)
					ereport(ERROR,
							(errcode(ERRCODE_INVALID_TABLE_DEFINITION),
							 errmsg("the interval is more precise than the partitioning column")));
				break;
			}
	}
}

/*
 * OraCheckIntervalStart
 *		Check that partitions can follow each other at this interval from the
 *		given bound on, which is that of the last partition.
 */
void
OraCheckIntervalStart(PartitionKey key, const OraPartitionInterval *interval,
					  Datum bound)
{
	Oid			type = getBaseType(key->parttypid[0]);
	Timestamp	timestamp;
	struct pg_tm tm;
	fsec_t		fsec;

	if (interval->kind == ORA_INTERVAL_NUMBER)
	{
		Numeric		number;

		if (!key_to_numeric(bound, type, &number))
			ereport(ERROR,
					(errcode(ERRCODE_INVALID_TABLE_DEFINITION),
					 errmsg("the bound of the last partition of a table with an interval must be finite")));
		return;
	}

	if (!key_to_timestamp(bound, type, &timestamp) ||
		timestamp2tm(timestamp, NULL, &tm, &fsec, NULL, NULL) != 0)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_TABLE_DEFINITION),
				 errmsg("the bound of the last partition of a table with an interval must be finite")));
	if (interval->kind == ORA_INTERVAL_MONTHS && tm.tm_mday > 28)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_TABLE_DEFINITION),
				 errmsg("an interval of months or years cannot start at day %d of a month",
						tm.tm_mday),
				 errdetail("Not every month has this day."),
				 errhint("Use a bound up to day 28 for the last partition.")));
}

/* Make an entry of a range bound, like transformPartitionRangeBounds() */
static PartitionRangeDatum *
make_range_datum(PartitionKey key, Datum value, bool maxvalue)
{
	PartitionRangeDatum *result = makeNode(PartitionRangeDatum);

	result->location = -1;
	if (maxvalue)
		result->kind = PARTITION_RANGE_DATUM_MAXVALUE;
	else
	{
		result->kind = PARTITION_RANGE_DATUM_VALUE;
		result->value = (Node *) makeConst(key->parttypid[0],
										   key->parttypmod[0],
										   key->parttypcoll[0],
										   key->parttyplen[0],
										   value, false,
										   key->parttypbyval[0]);
	}
	return result;
}

/* Add a number of months to a time stamp.  Returns false if out of range. */
static bool
add_months(const struct pg_tm *start, fsec_t fsec, int64 months,
		   Timestamp *result)
{
	struct pg_tm tm = *start;
	int64		month = (int64) tm.tm_year * MONTHS_PER_YEAR + tm.tm_mon - 1 + months;
	int64		year = month / MONTHS_PER_YEAR;

	if (month % MONTHS_PER_YEAR < 0)
		year--;
	if (year > JULIAN_MAXYEAR)
		return false;
	tm.tm_year = (int) year;
	tm.tm_mon = (int) (month - year * MONTHS_PER_YEAR) + 1;
	return tm2timestamp(&tm, fsec, NULL, result) == 0;
}

/*
 * OraIntervalBounds
 *		Get the bounds of the partition for a value.
 *
 * "start" is where the first one starts.  The upper bound is MAXVALUE if the
 * column can't have a higher value: then the bound would not be a valid value
 * of its type, so it could not be read from a dump.
 *
 * Returns false if there is no partition for the value, because it is lower
 * than the start or not finite.
 */
bool
OraIntervalBounds(PartitionKey key, const OraPartitionInterval *interval,
				  Datum start, Datum value,
				  PartitionRangeDatum **lower, PartitionRangeDatum **upper)
{
	Oid			type = getBaseType(key->parttypid[0]);
	Timestamp	tstart,
				tvalue,
				tlower,
				tupper = DT_NOEND;
	bool		overflow = false;

	if (interval->kind == ORA_INTERVAL_NUMBER)
	{
		Numeric		nstart,
					nvalue,
					nlower,
					nupper,
					count,
					limit;

		if (!key_to_numeric(start, type, &nstart) ||
			!key_to_numeric(value, type, &nvalue) ||
			compare_numeric(nvalue, nstart) < 0)
			return false;

		count = DatumGetNumeric(DirectFunctionCall2(numeric_div_trunc,
													NumericGetDatum(numeric_sub_safe(nvalue, nstart, NULL)),
													NumericGetDatum(interval->number)));
		nlower = numeric_add_safe(nstart,
								  numeric_mul_safe(count, interval->number, NULL),
								  NULL);
		nupper = numeric_add_safe(nlower, interval->number, NULL);

		/*
		 * The larger the value is, the larger is the distance to the next one
		 * that a FLOAT(p) can have.  Rounded bounds could be equal, or have the
		 * value in none of the partitions, and a dump would round them.
		 */
		if (!float_key_is_exact(nlower, key->parttypmod[0]) ||
			!float_key_is_exact(nupper, key->parttypmod[0]))
			ereport(ERROR,
					(errcode(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE),
					 errmsg("cannot create a partition for the value %s",
							numeric_to_text(nvalue)),
					 errdetail("It would be from %s to %s, which has more digits than the partitioning column of type %s.",
							   numeric_to_text(nlower), numeric_to_text(nupper),
							   format_type_with_typemod(key->parttypid[0],
														key->parttypmod[0])),
					 errhint("Create a partition for it with a larger range, or use a larger interval.")));

		*lower = make_range_datum(key, numeric_to_key(nlower, type), false);

		limit = numeric_key_limit(type, key->parttypmod[0]);
		if (limit != NULL && compare_numeric(nupper, limit) >= 0)
			*upper = make_range_datum(key, (Datum) 0, true);
		else
			*upper = make_range_datum(key, numeric_to_key(nupper, type), false);
		return true;
	}

	if (!key_to_timestamp(start, type, &tstart) ||
		!key_to_timestamp(value, type, &tvalue) || tvalue < tstart)
		return false;

	if (interval->kind == ORA_INTERVAL_MONTHS)
	{
		struct pg_tm tm,
					tm2;
		fsec_t		fsec,
					fsec2;
		int64		months;

		if (timestamp2tm(tstart, NULL, &tm, &fsec, NULL, NULL) != 0 ||
			timestamp2tm(tvalue, NULL, &tm2, &fsec2, NULL, NULL) != 0)
			ereport(ERROR,
					(errcode(ERRCODE_DATETIME_VALUE_OUT_OF_RANGE),
					 errmsg("timestamp out of range")));

		months = ((int64) tm2.tm_year - tm.tm_year) * MONTHS_PER_YEAR +
			tm2.tm_mon - tm.tm_mon;
		months -= months % interval->value;
		if (!add_months(&tm, fsec, months, &tlower))
			tlower = DT_NOEND;
		if (tlower > tvalue)
		{
			/* in the same month, but before the day where partitions start */
			months -= interval->value;
			if (!add_months(&tm, fsec, months, &tlower))
				elog(ERROR, "could not determine partition bound");
		}
		overflow = !add_months(&tm, fsec, months + interval->value, &tupper);
	}
	else
	{
		/* the difference isn't negative, but can be too large for int64 */
		uint64		diff = (uint64) tvalue - (uint64) tstart;

		tlower = tvalue - (int64) (diff % (uint64) interval->value);
		overflow = pg_add_s64_overflow(tlower, interval->value, &tupper);
	}

	if (type == ORADATEOID || type == ORATIMESTAMPOID)
		overflow |= (tupper >= ORA_END_TIMESTAMP);
	else
		overflow |= !IS_VALID_TIMESTAMP(tupper);

	*lower = make_range_datum(key, timestamp_to_key(tlower, type), false);
	*upper = make_range_datum(key,
							  overflow ? (Datum) 0 : timestamp_to_key(tupper, type),
							  overflow);
	return true;
}
