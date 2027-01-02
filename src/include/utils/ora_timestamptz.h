/*-------------------------------------------------------------------------
 *
 * ora_timestamptz.h
 *	  Values of Oracle's type TIMESTAMP WITH TIME ZONE
 *
 * Portions Copyright (c) 2026-2027, IvorySQL Global Development Team
 *
 * src/include/utils/ora_timestamptz.h
 *
 *-------------------------------------------------------------------------
 */
#ifndef ORA_TIMESTAMPTZ_H
#define ORA_TIMESTAMPTZ_H

#include "datatype/timestamp.h"
#include "fmgr.h"
#include "lib/stringinfo.h"
#include "pgtime.h"

/*
 * A value is a moment and the time zone that it is shown in.  Comparisons only
 * look at the moment.
 *
 * zone is either the offset from UTC in seconds, positive east of Greenwich, or
 * ORA_TZ_REGION plus the number of a region in ora_tz_regions.h.
 *
 * A datum has the first 12 bytes of this struct and is only aligned for an
 * int32, so use the functions below to read and make one.
 */
typedef struct OraTimestampTz
{
	TimestampTz moment;
	int32		zone;
} OraTimestampTz;

#define ORA_TIMESTAMPTZ_SIZE	12

#define ORA_TZ_REGION			(1 << 24)
#define ORA_TZ_IS_REGION(zone)	((zone) >= ORA_TZ_REGION)

/* Offsets of time zones without a region, in seconds */
#define ORA_TZ_OFFSET_LIMIT		(16 * SECS_PER_HOUR)

static inline OraTimestampTz
DatumGetOraTimestampTz(Datum datum)
{
	OraTimestampTz result;

	memcpy(&result, DatumGetPointer(datum), ORA_TIMESTAMPTZ_SIZE);
	return result;
}

/* Only the moment, for comparisons */
static inline TimestampTz
OraTimestampTzMoment(Datum datum)
{
	TimestampTz result;

	memcpy(&result, DatumGetPointer(datum), sizeof(result));
	return result;
}

extern Datum OraTimestampTzGetDatum(OraTimestampTz value);

#define PG_GETARG_ORATIMESTAMPTZ(n)	DatumGetOraTimestampTz(PG_GETARG_DATUM(n))
#define PG_GETARG_ORATZ_MOMENT(n)	OraTimestampTzMoment(PG_GETARG_DATUM(n))
#define PG_RETURN_ORATIMESTAMPTZ(x)	return OraTimestampTzGetDatum(x)

/* Time zones */
extern PGDLLIMPORT bool error_on_overlap_time;
extern PGDLLIMPORT bool ora_exact_timestamptz;

extern int32 ora_tz_parse(const char *name);
extern int32 ora_tz_find_region(const char *name);
extern const char *ora_tz_region_name(int32 zone);
extern const char *ora_tz_rules_name(const char *name);
extern const char *ora_tz_abbrev(const char *zone, const char *abbrev);
extern char *ora_tz_name(int32 zone);
extern int32 ora_tz_of(pg_tz *tz, TimestampTz moment);

/* Conversions */
extern int	ora_tm_offset(struct pg_tm *tm, pg_tz *tz);
extern int	ora_timestamp2tm(TimestampTz moment, int *offset, struct pg_tm *tm,
							 fsec_t *fsec, const char **abbrev, pg_tz *tz);
extern int	ora_timestamptz_offset(OraTimestampTz value, const char **abbrev);
extern Timestamp ora_timestamptz_local(OraTimestampTz value);
extern OraTimestampTz ora_timestamptz_at_session(TimestampTz moment);
extern OraTimestampTz ora_timestamptz_from_local(Timestamp local, int32 zone,
												 const char *abbrev,
												 bool check_overlap);
extern OraTimestampTz ora_timestamptz_from_session(Timestamp local);

/* The moment of a DATE or TIMESTAMP that is compared with a value */
#define SESSION_MOMENT(local)	(ora_timestamptz_from_session(local).moment)

/* Text and binary formats */
extern OraTimestampTz ora_timestamptz_parse(const char *str);
extern char *ora_timestamptz_print(OraTimestampTz value);
extern OraTimestampTz ora_iso_timestamptz_in(const char *str);
extern char *ora_iso_timestamptz_out(OraTimestampTz value);
extern char *ora_exact_timestamptz_out(OraTimestampTz value);
extern bool ora_is_exact_timestamptz(const char *str);
extern void ora_copy_output_function(Oid type, FmgrInfo *finfo);
extern OraTimestampTz ora_timestamptz_receive(StringInfo buf);

#endif							/* ORA_TIMESTAMPTZ_H */
