/*-------------------------------------------------------------------------
 * Copyright 2025 IvorySQL Global Development Team
 *
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *     http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 *
 * oratimestamptz.c
 *
 * Compatible with Oracle's TIMESTAMP WITH TIME ZONE data type.
 *
 * Portions Copyright (c) 2023-2026, IvorySQL Global Development Team
 *
 * contrib/ivorysql_ora/src/datatype/oratimestamptz.c
 *
 * add the file for Oracle's built-in data types
 *
 *-------------------------------------------------------------------------
 */

#include "postgres.h"
#include <ctype.h>
#include <math.h>
#include <float.h>
#include "fmgr.h"
#include <limits.h>
#include <sys/time.h>
#include "access/xact.h"
#include "catalog/pg_type.h"
#include "common/int.h"
#include "funcapi.h"
#include "libpq/pqformat.h"
#include "miscadmin.h"
#include "pgtime.h"
#include "nodes/makefuncs.h"
#include "nodes/nodeFuncs.h"
#include "parser/scansup.h"
#include "utils/array.h"
#include "utils/builtins.h"
#include "utils/datetime.h"
#include "utils/fmgrprotos.h"
#include "utils/formatting.h"
#include "utils/guc.h"
#include "utils/numeric.h"
#include "utils/ora_errnum.h"
#include "utils/ora_nls.h"
#include "utils/ora_compatible.h"
#include "utils/ora_timestamptz.h"
#include "utils/sortsupport.h"
#include "utils/timestamp.h"

#include "../include/common_datatypes.h"

PG_FUNCTION_INFO_V1(oratimestamptz_in);
PG_FUNCTION_INFO_V1(oratimestamptz_out);
PG_FUNCTION_INFO_V1(oratimestamptz_recv);
PG_FUNCTION_INFO_V1(oratimestamptz_send);
PG_FUNCTION_INFO_V1(oratimestamptztypmodin);
PG_FUNCTION_INFO_V1(oratimestamptztypmodout);
PG_FUNCTION_INFO_V1(oratimestamptz_eq);
PG_FUNCTION_INFO_V1(oratimestamptz_ne);
PG_FUNCTION_INFO_V1(oratimestamptz_lt);
PG_FUNCTION_INFO_V1(oratimestamptz_gt);
PG_FUNCTION_INFO_V1(oratimestamptz_le);
PG_FUNCTION_INFO_V1(oratimestamptz_ge);
PG_FUNCTION_INFO_V1(oratimestamptz);
PG_FUNCTION_INFO_V1(oratimestamptz_cmp);
PG_FUNCTION_INFO_V1(oratimestamptz_cmp_oradate);
PG_FUNCTION_INFO_V1(oratimestamptz_cmp_oratimestamp);
PG_FUNCTION_INFO_V1(oratimestamptz_cmp_oratimestampltz);
PG_FUNCTION_INFO_V1(oratimestamptz_hash);
PG_FUNCTION_INFO_V1(oratimestamptz_hash_extended);
PG_FUNCTION_INFO_V1(oratimestamptz_larger);
PG_FUNCTION_INFO_V1(oratimestamptz_smaller);

PG_FUNCTION_INFO_V1(oratimestamptz_eq_oradate);
PG_FUNCTION_INFO_V1(oratimestamptz_ne_oradate);
PG_FUNCTION_INFO_V1(oratimestamptz_lt_oradate);
PG_FUNCTION_INFO_V1(oratimestamptz_gt_oradate);
PG_FUNCTION_INFO_V1(oratimestamptz_le_oradate);
PG_FUNCTION_INFO_V1(oratimestamptz_ge_oradate);

PG_FUNCTION_INFO_V1(oratimestamptz_eq_oratimestamp);
PG_FUNCTION_INFO_V1(oratimestamptz_ne_oratimestamp);
PG_FUNCTION_INFO_V1(oratimestamptz_lt_oratimestamp);
PG_FUNCTION_INFO_V1(oratimestamptz_gt_oratimestamp);
PG_FUNCTION_INFO_V1(oratimestamptz_le_oratimestamp);
PG_FUNCTION_INFO_V1(oratimestamptz_ge_oratimestamp);

PG_FUNCTION_INFO_V1(oratimestamptz_eq_oratimestampltz);
PG_FUNCTION_INFO_V1(oratimestamptz_ne_oratimestampltz);
PG_FUNCTION_INFO_V1(oratimestamptz_lt_oratimestampltz);
PG_FUNCTION_INFO_V1(oratimestamptz_gt_oratimestampltz);
PG_FUNCTION_INFO_V1(oratimestamptz_le_oratimestampltz);
PG_FUNCTION_INFO_V1(oratimestamptz_ge_oratimestampltz);

PG_FUNCTION_INFO_V1(oratimestamptz_oratimestamp);
PG_FUNCTION_INFO_V1(oratimestamptz_oradate);
PG_FUNCTION_INFO_V1(oradate_oratimestamptz);
PG_FUNCTION_INFO_V1(oratimestamp_oratimestamptz);
PG_FUNCTION_INFO_V1(oratimestamptz_timestamptz);
PG_FUNCTION_INFO_V1(timestamptz_oratimestamptz);
PG_FUNCTION_INFO_V1(oratimestamptz_sortsupport);

PG_FUNCTION_INFO_V1(oratimestamptz_at_zone);
PG_FUNCTION_INFO_V1(oratimestamptz_at_interval);
PG_FUNCTION_INFO_V1(oratimestamp_at_zone);
PG_FUNCTION_INFO_V1(oratimestamp_at_interval);

PG_FUNCTION_INFO_V1(ora_extract_timestamptz);
PG_FUNCTION_INFO_V1(ora_extract_timezone);

PG_FUNCTION_INFO_V1(oratimestamptz_add_interval);
PG_FUNCTION_INFO_V1(interval_add_oratimestamptz);
PG_FUNCTION_INFO_V1(oratimestamptz_subtract_interval);
PG_FUNCTION_INFO_V1(oratimestamptz_pl_number);
PG_FUNCTION_INFO_V1(number_pl_oratimestamptz);
PG_FUNCTION_INFO_V1(oratimestamptz_mi_number);
PG_FUNCTION_INFO_V1(oratimestamptz_mi);
PG_FUNCTION_INFO_V1(oratimestamptz_mi_oratimestampltz);
PG_FUNCTION_INFO_V1(oratimestampltz_mi_oratimestamptz);
PG_FUNCTION_INFO_V1(oratimestamptz_mi_oradatetime);
PG_FUNCTION_INFO_V1(oradatetime_mi_oratimestamptz);


/* common code for timestamptypmodin and timestamptztypmodin */
static int32
anytimestamp_typmodin(bool istz, ArrayType *ta)
{
	int32		typmod;
	int32	   *tl;
	int			n;

	tl = ArrayGetIntegerTypmods(ta, &n);

	/*
	 * we're not too tense about good error message here because grammar
	 * shouldn't allow wrong number of modifiers for TIMESTAMP
	 */
	if (n != 1)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("invalid type modifier")));

	if (*tl < 0)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("TIMESTAMP(%d)%s precision must not be negative",
						*tl, (istz ? " WITH TIME ZONE" : ""))));
	if (*tl > ORACLE_MAX_TIMESTAMP_PRECISION)
	{
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("the precision of datetime out of range")));
	}
	else
		typmod = *tl;

	return typmod;
}

/* common code for timestamptypmodout and timestamptztypmodout */
static char *
anytimestamp_typmodout(bool istz, int32 typmod)
{
	const char *tz = istz ? " with time zone" : "";

	if (typmod >= 0)
		return psprintf("(%d)%s", (int) typmod, tz);
	else
		return psprintf("%s", tz);
}

/* Cut off the fractional seconds, as in a DATE */
static Timestamp
timestamp_to_seconds(Timestamp value)
{
	struct pg_tm tm;
	fsec_t		fsec;

	if (TIMESTAMP_NOT_FINITE(value))
		return value;
	if (timestamp2tm(value, NULL, &tm, &fsec, NULL, NULL) != 0 ||
		tm2timestamp(&tm, 0, NULL, &value) != 0)
		ereport(ERROR,
				(errcode(ERRCODE_DATETIME_VALUE_OUT_OF_RANGE),
				 errmsg("timestamp out of range")));
	return value;
}

/*****************************************************************************
 *	 USER I/O ROUTINES														 *
 *****************************************************************************/

/* Round the fractional seconds to the precision of the type */
static OraTimestampTz
adjust_precision(OraTimestampTz value, int32 typmod)
{
	OraAdjustTimestampForTypmod(&value.moment, typmod);
	return value;
}

/*
 * A string in a format of TO_TIMESTAMP_TZ.  Without a time zone it is the one
 * of the session.
 */
OraTimestampTz
ora_string_to_timestamptz(text *str, text *fmt, Oid collid)
{
	struct pg_tm tm;
	fsec_t		fsec;
	Timestamp	local;
	char	   *zone;
	char	   *abbrev;

	ora_do_to_timestamp(str, fmt, collid, false, &tm, &fsec, NULL, NULL, NULL);
	if (tm2timestamp(&tm, fsec, NULL, &local) != 0)
		ereport(ERROR,
				(errcode(ERRCODE_DATETIME_VALUE_OUT_OF_RANGE),
				 errmsg("timestamp with time zone out of range")));
	if (tm.tm_zone == NULL)
		return ora_timestamptz_from_session(local);

	/* an offset, or a region that can have an abbreviation behind it */
	zone = pstrdup(tm.tm_zone);
	abbrev = strchr(zone, ' ');
	if (abbrev)
		*abbrev++ = '\0';
	return ora_timestamptz_from_local(local, ora_tz_parse(zone), abbrev, true);
}

/*
 * The boot value of nls_timestamp_tz_format.  PostgreSQL's drivers send
 * timestamps such as 2026-07-01 12:00:00-08, which Oracle's rules for this format
 * would misread, so PostgreSQL mode uses its own rules unless another format is
 * set.
 */
#define DEFAULT_TZ_FORMAT "YYYY-MM-DD HH24:MI:SS.FF6 TZR"

static bool
has_default_format(void)
{
	return strcmp(nls_timestamp_tz_format, DEFAULT_TZ_FORMAT) == 0 ||
		strcmp(nls_timestamp_tz_format, "pg") == 0;
}

/* oratimestamptz_in()
 * Convert a string to internal form.
 */
Datum
oratimestamptz_in(PG_FUNCTION_ARGS)
{
	char	   *str = PG_GETARG_CSTRING(0);

#ifdef NOT_USED
	Oid			typelem = PG_GETARG_OID(1);
#endif
	int32		typmod = PG_GETARG_INT32(2);
	OraTimestampTz value;

	if (iso_datetime_io != ISO_DATETIME_OFF ||
		(has_default_format() && ora_is_exact_timestamptz(str)))
		value = ora_iso_timestamptz_in(str);
	else if (ora_nls_io_calendar())
		return ora_nls_io_call(fcinfo, oratimestamptz_in);
	else if (strcmp(nls_timestamp_tz_format, "pg") == 0 ||
			 (compatible_db != ORA_PARSER && has_default_format()) ||
			 DATETIME_IGNORE_NLS(datetime_ignore_nls_mask, ORATIMESTAMPTZ_MASK))
		value = ora_timestamptz_parse(str);
	else
		value = ora_string_to_timestamptz(cstring_to_text(str),
										  cstring_to_text(nls_timestamp_tz_format),
										  PG_GET_COLLATION());

	PG_RETURN_ORATIMESTAMPTZ(adjust_precision(value, typmod));
}

/*
 * oratimestamptz_out()
 * Convert a value to external form.
 */
Datum
oratimestamptz_out(PG_FUNCTION_ARGS)
{
	if (iso_datetime_io != ISO_DATETIME_OFF)
		PG_RETURN_CSTRING(ora_iso_timestamptz_out(PG_GETARG_ORATIMESTAMPTZ(0)));
	if (ora_exact_timestamptz && has_default_format())
		PG_RETURN_CSTRING(ora_exact_timestamptz_out(PG_GETARG_ORATIMESTAMPTZ(0)));
	if (ora_nls_io_calendar())
		return ora_nls_io_call(fcinfo, oratimestamptz_out);

	if (strcmp(nls_timestamp_tz_format, "pg") == 0)
		PG_RETURN_CSTRING(ora_timestamptz_print(PG_GETARG_ORATIMESTAMPTZ(0)));
	PG_RETURN_CSTRING(ora_timestamp_output(fcinfo, ORATIMESTAMPTZOID,
										   nls_timestamp_tz_format));
}

/*
 *	oratimestamptz_recv - converts external binary format to oratimestamptz
 *
 * See ora_timestamptz_receive() for the format.
 */
Datum
oratimestamptz_recv(PG_FUNCTION_ARGS)
{
	StringInfo	buf = (StringInfo) PG_GETARG_POINTER(0);

#ifdef NOT_USED
	Oid			typelem = PG_GETARG_OID(1);
#endif
	int32		typmod = PG_GETARG_INT32(2);

	PG_RETURN_ORATIMESTAMPTZ(adjust_precision(ora_timestamptz_receive(buf), typmod));
}

/*
 *	oratimestamptz_send - converts oratimestamptz to binary format
 */
Datum
oratimestamptz_send(PG_FUNCTION_ARGS)
{
	OraTimestampTz value = PG_GETARG_ORATIMESTAMPTZ(0);
	StringInfoData buf;

	pq_begintypsend(&buf);
	pq_sendint64(&buf, value.moment);
	pq_sendint32(&buf, ora_timestamptz_offset(value, NULL));
	if (ORA_TZ_IS_REGION(value.zone))
	{
		const char *region = ora_tz_region_name(value.zone);

		pq_sendtext(&buf, region, strlen(region));
	}
	PG_RETURN_BYTEA_P(pq_endtypsend(&buf));
}

Datum
oratimestamptztypmodin(PG_FUNCTION_ARGS)
{
	ArrayType  *ta = PG_GETARG_ARRAYTYPE_P(0);

	PG_RETURN_INT32(anytimestamp_typmodin(true, ta));
}

Datum
oratimestamptztypmodout(PG_FUNCTION_ARGS)
{
	int32		typmod = PG_GETARG_INT32(0);

	PG_RETURN_CSTRING(anytimestamp_typmodout(true, typmod));
}

/*****************************************************************************
 *	 Operator Function														 *
 *
 * Two values are equal if they are the same moment, whatever their time zones
 * are.  DATE and TIMESTAMP are in the time zone of the session.
 *****************************************************************************/
#define SAME_TYPE(n)	PG_GETARG_ORATZ_MOMENT(n)
#define LOCAL_TYPE(n)	SESSION_MOMENT(PG_GETARG_TIMESTAMP(n))
#define LTZ_TYPE(n)		PG_GETARG_TIMESTAMPTZ(n)

#define COMPARE(name, operator, other) \
Datum \
name(PG_FUNCTION_ARGS) \
{ \
	TimestampTz dt1 = PG_GETARG_ORATZ_MOMENT(0); \
	TimestampTz dt2 = other(1); \
\
	PG_RETURN_BOOL(timestamp_cmp_internal(dt1, dt2) operator 0); \
}

#define COMPARE_TYPES(suffix, other) \
COMPARE(oratimestamptz_eq##suffix, ==, other) \
COMPARE(oratimestamptz_ne##suffix, !=, other) \
COMPARE(oratimestamptz_lt##suffix, <, other) \
COMPARE(oratimestamptz_gt##suffix, >, other) \
COMPARE(oratimestamptz_le##suffix, <=, other) \
COMPARE(oratimestamptz_ge##suffix, >=, other) \
\
Datum \
oratimestamptz_cmp##suffix(PG_FUNCTION_ARGS) \
{ \
	TimestampTz dt1 = PG_GETARG_ORATZ_MOMENT(0); \
	TimestampTz dt2 = other(1); \
\
	PG_RETURN_INT32(timestamp_cmp_internal(dt1, dt2)); \
}

COMPARE_TYPES(, SAME_TYPE)
COMPARE_TYPES(_oradate, LOCAL_TYPE)
COMPARE_TYPES(_oratimestamp, LOCAL_TYPE)
COMPARE_TYPES(_oratimestampltz, LTZ_TYPE)

/*****************************************************************************
 *	 B-tree index support procedure
 *****************************************************************************/
static int
oratimestamptz_fastcmp(Datum x, Datum y, SortSupport ssup)
{
	return timestamp_cmp_internal(OraTimestampTzMoment(x), OraTimestampTzMoment(y));
}

/* The moment itself is the abbreviated key */
static Datum
oratimestamptz_abbrev_convert(Datum original, SortSupport ssup)
{
	return TimestampTzGetDatum(OraTimestampTzMoment(original));
}

static bool
oratimestamptz_abbrev_abort(int memtupcount, SortSupport ssup)
{
	return false;
}

Datum
oratimestamptz_sortsupport(PG_FUNCTION_ARGS)
{
	SortSupport ssup = (SortSupport) PG_GETARG_POINTER(0);

	ssup->comparator = oratimestamptz_fastcmp;
	if (ssup->abbreviate)
	{
		ssup->comparator = ssup_datum_signed_cmp;
		ssup->abbrev_converter = oratimestamptz_abbrev_convert;
		ssup->abbrev_abort = oratimestamptz_abbrev_abort;
		ssup->abbrev_full_comparator = oratimestamptz_fastcmp;
	}
	PG_RETURN_VOID();
}

/*****************************************************************************
 *	 Hash index support procedure
 *****************************************************************************/
Datum
oratimestamptz_hash(PG_FUNCTION_ARGS)
{
	return DirectFunctionCall1(hashint8, Int64GetDatum(PG_GETARG_ORATZ_MOMENT(0)));
}

Datum
oratimestamptz_hash_extended(PG_FUNCTION_ARGS)
{
	return DirectFunctionCall2(hashint8extended,
							   Int64GetDatum(PG_GETARG_ORATZ_MOMENT(0)),
							   PG_GETARG_DATUM(1));
}

/*****************************************************************************
 *	 Aggregate Function
 *****************************************************************************/
Datum
oratimestamptz_larger(PG_FUNCTION_ARGS)
{
	OraTimestampTz dt1 = PG_GETARG_ORATIMESTAMPTZ(0);
	OraTimestampTz dt2 = PG_GETARG_ORATIMESTAMPTZ(1);

	PG_RETURN_ORATIMESTAMPTZ(timestamp_cmp_internal(dt1.moment, dt2.moment) >= 0 ? dt1 : dt2);
}

Datum
oratimestamptz_smaller(PG_FUNCTION_ARGS)
{
	OraTimestampTz dt1 = PG_GETARG_ORATIMESTAMPTZ(0);
	OraTimestampTz dt2 = PG_GETARG_ORATIMESTAMPTZ(1);

	PG_RETURN_ORATIMESTAMPTZ(timestamp_cmp_internal(dt1.moment, dt2.moment) <= 0 ? dt1 : dt2);
}

/*****************************************************************************
 *	 Cast Function															 *
 *****************************************************************************/

/* To the precision of the typmod */
Datum
oratimestamptz(PG_FUNCTION_ARGS)
{
	int32		typmod = PG_GETARG_INT32(1);

	PG_RETURN_ORATIMESTAMPTZ(adjust_precision(PG_GETARG_ORATIMESTAMPTZ(0), typmod));
}

/* DATE and TIMESTAMP get the date and time in the time zone of the value */
Datum
oratimestamptz_oradate(PG_FUNCTION_ARGS)
{
	Timestamp	result = ora_timestamptz_local(PG_GETARG_ORATIMESTAMPTZ(0));

	PG_RETURN_TIMESTAMP(timestamp_to_seconds(result));
}

Datum
oratimestamptz_oratimestamp(PG_FUNCTION_ARGS)
{
	PG_RETURN_TIMESTAMP(ora_timestamptz_local(PG_GETARG_ORATIMESTAMPTZ(0)));
}

/* from DATE and TIMESTAMP, in the time zone of the session */
Datum
oradate_oratimestamptz(PG_FUNCTION_ARGS)
{
	PG_RETURN_ORATIMESTAMPTZ(ora_timestamptz_from_session(PG_GETARG_TIMESTAMP(0)));
}

Datum
oratimestamp_oratimestamptz(PG_FUNCTION_ARGS)
{
	PG_RETURN_ORATIMESTAMPTZ(ora_timestamptz_from_session(PG_GETARG_TIMESTAMP(0)));
}

/* to and from TIMESTAMP WITH LOCAL TIME ZONE and PostgreSQL's timestamptz */
Datum
oratimestamptz_timestamptz(PG_FUNCTION_ARGS)
{
	PG_RETURN_TIMESTAMPTZ(PG_GETARG_ORATZ_MOMENT(0));
}

Datum
timestamptz_oratimestamptz(PG_FUNCTION_ARGS)
{
	PG_RETURN_ORATIMESTAMPTZ(ora_timestamptz_at_session(PG_GETARG_TIMESTAMPTZ(0)));
}

/*****************************************************************************
 *	 AT TIME ZONE
 *****************************************************************************/
static int32
interval_to_zone(Interval *interval)
{
	int64		seconds = interval->time / USECS_PER_SEC;

	if (INTERVAL_NOT_FINITE(interval) || interval->month != 0 ||
		interval->day != 0 || interval->time % USECS_PER_SEC != 0 ||
		seconds <= -ORA_TZ_OFFSET_LIMIT || seconds >= ORA_TZ_OFFSET_LIMIT)
		ereport(ERROR,
				(ora_errcode(1882),
				 errmsg("ORA-01882: timezone region not found")));
	return (int32) seconds;
}

/* The same moment in another time zone */
Datum
oratimestamptz_at_zone(PG_FUNCTION_ARGS)
{
	OraTimestampTz value = PG_GETARG_ORATIMESTAMPTZ(1);

	value.zone = ora_tz_parse(text_to_cstring(PG_GETARG_TEXT_PP(0)));
	PG_RETURN_ORATIMESTAMPTZ(value);
}

Datum
oratimestamptz_at_interval(PG_FUNCTION_ARGS)
{
	OraTimestampTz value = PG_GETARG_ORATIMESTAMPTZ(1);

	value.zone = interval_to_zone(PG_GETARG_INTERVAL_P(0));
	PG_RETURN_ORATIMESTAMPTZ(value);
}

/* TIMESTAMP is in the time zone of the session */
Datum
oratimestamp_at_zone(PG_FUNCTION_ARGS)
{
	OraTimestampTz value = ora_timestamptz_from_session(PG_GETARG_TIMESTAMP(1));

	value.zone = ora_tz_parse(text_to_cstring(PG_GETARG_TEXT_PP(0)));
	PG_RETURN_ORATIMESTAMPTZ(value);
}

Datum
oratimestamp_at_interval(PG_FUNCTION_ARGS)
{
	OraTimestampTz value = ora_timestamptz_from_session(PG_GETARG_TIMESTAMP(1));

	value.zone = interval_to_zone(PG_GETARG_INTERVAL_P(0));
	PG_RETURN_ORATIMESTAMPTZ(value);
}

/*****************************************************************************
 *	 EXTRACT
 *****************************************************************************/

/* The parts of date and time are those in UTC */
Datum
ora_extract_timestamptz(PG_FUNCTION_ARGS)
{
	char	   *field = text_to_cstring(PG_GETARG_TEXT_PP(0));
	OraTimestampTz value = PG_GETARG_ORATIMESTAMPTZ(1);
	int			offset = ora_timestamptz_offset(value, NULL);

	if (pg_strcasecmp(field, "timezone") == 0)
		PG_RETURN_NUMERIC(int64_to_numeric(offset));
	if (pg_strcasecmp(field, "timezone_hour") == 0)
		PG_RETURN_NUMERIC(int64_to_numeric(offset / SECS_PER_HOUR));
	if (pg_strcasecmp(field, "timezone_minute") == 0)
		PG_RETURN_NUMERIC(int64_to_numeric(offset % SECS_PER_HOUR / SECS_PER_MINUTE));
	return DirectFunctionCall2(extract_timestamp, PG_GETARG_DATUM(0),
							   TimestampGetDatum(value.moment));
}

/* TIMEZONE_REGION and TIMEZONE_ABBR, which a value with an offset doesn't have */
Datum
ora_extract_timezone(PG_FUNCTION_ARGS)
{
	char	   *field = text_to_cstring(PG_GETARG_TEXT_PP(0));
	OraTimestampTz value = PG_GETARG_ORATIMESTAMPTZ(1);
	const char *result = NULL;

	if (pg_strcasecmp(field, "timezone_region") == 0)
		result = ORA_TZ_IS_REGION(value.zone) ? ora_tz_region_name(value.zone) : "UNKNOWN";
	else
	{
		/* the offset if the region has no letters, as TZD in TO_CHAR */
		(void) ora_timestamptz_offset(value, &result);
		if (!ORA_TZ_IS_REGION(value.zone) || result == NULL)
			result = "UNK";
		else
			result = ora_tz_abbrev(ora_tz_region_name(value.zone), result);
	}
	PG_RETURN_TEXT_P(cstring_to_text(result));
}

/*****************************************************************************
 *	 Arithmetic
 *****************************************************************************/

/*
 * All parts of the interval are added to the date and time in UTC.  So the hour
 * in the time zone of the value can change.
 */
static OraTimestampTz
add_interval(OraTimestampTz value, const Interval *span)
{
	if (TIMESTAMP_NOT_FINITE(value.moment))
		return value;

	if (span->month != 0)
	{
		Interval	months = {.month = span->month};

		value.moment = DatumGetTimestamp(DirectFunctionCall2(oratimestamp_pl_interval,
															 TimestampGetDatum(value.moment),
															 IntervalPGetDatum(&months)));
	}
	if (pg_add_s64_overflow(value.moment, span->day * USECS_PER_DAY, &value.moment) ||
		pg_add_s64_overflow(value.moment, span->time, &value.moment) ||
		!IS_VALID_TIMESTAMP(value.moment))
		ereport(ERROR,
				(errcode(ERRCODE_DATETIME_VALUE_OUT_OF_RANGE),
				 errmsg("timestamp out of range")));
	return value;
}

Datum
oratimestamptz_add_interval(PG_FUNCTION_ARGS)
{
	PG_RETURN_ORATIMESTAMPTZ(add_interval(PG_GETARG_ORATIMESTAMPTZ(0),
										  PG_GETARG_INTERVAL_P(1)));
}

Datum
interval_add_oratimestamptz(PG_FUNCTION_ARGS)
{
	PG_RETURN_ORATIMESTAMPTZ(add_interval(PG_GETARG_ORATIMESTAMPTZ(1),
										  PG_GETARG_INTERVAL_P(0)));
}

Datum
oratimestamptz_subtract_interval(PG_FUNCTION_ARGS)
{
	Interval   *span = PG_GETARG_INTERVAL_P(1);
	Interval	negative;

	negative.month = -span->month;
	negative.day = -span->day;
	negative.time = -span->time;
	PG_RETURN_ORATIMESTAMPTZ(add_interval(PG_GETARG_ORATIMESTAMPTZ(0), &negative));
}

/* With a number of days, the result is a DATE */
static Timestamp
add_days(OraTimestampTz value, Numeric days, int sign)
{
	Timestamp	result = timestamp_to_seconds(ora_timestamptz_local(value));
	float8		usecs;

	if (TIMESTAMP_NOT_FINITE(result))
		return result;
	usecs = DatumGetFloat8(DirectFunctionCall1(numeric_float8, NumericGetDatum(days)));
	return result + sign * rint(usecs * USECS_PER_DAY);
}

Datum
oratimestamptz_pl_number(PG_FUNCTION_ARGS)
{
	PG_RETURN_TIMESTAMP(add_days(PG_GETARG_ORATIMESTAMPTZ(0), PG_GETARG_NUMERIC(1), 1));
}

Datum
number_pl_oratimestamptz(PG_FUNCTION_ARGS)
{
	PG_RETURN_TIMESTAMP(add_days(PG_GETARG_ORATIMESTAMPTZ(1), PG_GETARG_NUMERIC(0), 1));
}

Datum
oratimestamptz_mi_number(PG_FUNCTION_ARGS)
{
	PG_RETURN_TIMESTAMP(add_days(PG_GETARG_ORATIMESTAMPTZ(0), PG_GETARG_NUMERIC(1), -1));
}

/* The difference of two moments */
static Datum
subtract(TimestampTz dt1, TimestampTz dt2)
{
	return DirectFunctionCall2(oratimestamp_mi, TimestampTzGetDatum(dt1),
							   TimestampTzGetDatum(dt2));
}

Datum
oratimestamptz_mi(PG_FUNCTION_ARGS)
{
	return subtract(PG_GETARG_ORATZ_MOMENT(0), PG_GETARG_ORATZ_MOMENT(1));
}

Datum
oratimestamptz_mi_oratimestampltz(PG_FUNCTION_ARGS)
{
	return subtract(PG_GETARG_ORATZ_MOMENT(0), PG_GETARG_TIMESTAMPTZ(1));
}

Datum
oratimestampltz_mi_oratimestamptz(PG_FUNCTION_ARGS)
{
	return subtract(PG_GETARG_TIMESTAMPTZ(0), PG_GETARG_ORATZ_MOMENT(1));
}

/* DATE and TIMESTAMP are in the time zone of the session */
Datum
oratimestamptz_mi_oradatetime(PG_FUNCTION_ARGS)
{
	return subtract(PG_GETARG_ORATZ_MOMENT(0),
					SESSION_MOMENT(PG_GETARG_TIMESTAMP(1)));
}

Datum
oradatetime_mi_oratimestamptz(PG_FUNCTION_ARGS)
{
	return subtract(SESSION_MOMENT(PG_GETARG_TIMESTAMP(0)),
					PG_GETARG_ORATZ_MOMENT(1));
}
