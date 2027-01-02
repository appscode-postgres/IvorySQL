/*-------------------------------------------------------------------------
 *
 * ora_timestamptz.c
 *	  Values of Oracle's type TIMESTAMP WITH TIME ZONE
 *
 * A value keeps the time zone that it was entered with: an offset from UTC, or
 * a region.  Regions are stored as numbers, see ora_tz_regions.h.
 *
 * The functions of the type are in contrib/ivorysql_ora.  The code is here
 * because the parser, to_char and the exchange with other servers need it too.
 *
 * Portions Copyright (c) 2026-2027, IvorySQL Global Development Team
 *
 * src/backend/utils/adt/ora_timestamptz.c
 *
 *-------------------------------------------------------------------------
 */
#include "postgres.h"

#include <ctype.h>

#include "catalog/pg_type.h"
#include "libpq/pqformat.h"
#include "miscadmin.h"
#include "utils/builtins.h"
#include "utils/datetime.h"
#include "utils/formatting.h"
#include "utils/lsyscache.h"
#include "utils/memutils.h"
#include "utils/ora_errnum.h"
#include "utils/ora_nls.h"
#include "utils/ora_timestamptz.h"
#include "utils/timestamp.h"

/*
 * The regions.  The number of a region is its place in this list, so values on
 * disk depend on it.
 */
static const char *const regions[] = {
#include "utils/ora_tz_regions.h"
};

#define NREGIONS	((int) lengthof(regions))

/* ALTER SESSION SET ERROR_ON_OVERLAP_TIME */
bool		error_on_overlap_time = false;

/* GUC: write the offset and the region with the default format */
bool		ora_exact_timestamptz = false;

/* The numbers of the regions in the order of their names, for searches */
static int16 *sorted_regions = NULL;

/* The data of the regions used so far */
static pg_tz *region_data[lengthof(regions)];

static int
compare_regions(const void *a, const void *b)
{
	return pg_strcasecmp(regions[*(const int16 *) a],
						 regions[*(const int16 *) b]);
}

/* The zone for the name of a region, or -1 if there is none of this name */
int32
ora_tz_find_region(const char *name)
{
	int			low = 0;
	int			high = NREGIONS - 1;

	if (sorted_regions == NULL)
	{
		int16	   *list = MemoryContextAlloc(TopMemoryContext,
											  NREGIONS * sizeof(int16));

		for (int i = 0; i < NREGIONS; i++)
			list[i] = i;
		qsort(list, NREGIONS, sizeof(int16), compare_regions);
		sorted_regions = list;
	}

	while (low <= high)
	{
		int			middle = (low + high) / 2;
		int			cmp = pg_strcasecmp(name, regions[sorted_regions[middle]]);

		if (cmp == 0)
			return ORA_TZ_REGION + sorted_regions[middle];
		if (cmp < 0)
			high = middle - 1;
		else
			low = middle + 1;
	}
	return -1;
}

/*
 * Regions that Oracle's documentation lists, but the tz database doesn't have,
 * and those with the same rules.  The last two were links to these in former
 * versions of the tz database.
 */
static const char *const region_aliases[][2] = {
	{"PST", "America/Los_Angeles"},
	{"CST", "America/Chicago"},
	{"US/Pacific-New", "America/Los_Angeles"},
	{"Canada/East-Saskatchewan", "America/Regina"},
};

/* The name of the region in the tz database that has the rules of a region */
const char *
ora_tz_rules_name(const char *name)
{
	for (int i = 0; i < lengthof(region_aliases); i++)
		if (pg_strcasecmp(name, region_aliases[i][0]) == 0)
			return region_aliases[i][1];
	return name;
}

const char *
ora_tz_region_name(int32 zone)
{
	int			number = zone - ORA_TZ_REGION;

	if (number < 0 || number >= NREGIONS)
		ereport(ERROR,
				(errcode(ERRCODE_DATA_CORRUPTED),
				 errmsg("unknown time zone region %d", number)));
	return regions[number];
}

/*
 * The rules of a region.  Time zone data of the operating system can lack one.
 * That is an error, or NULL if missing_ok.
 */
static pg_tz *
region_rules(int32 zone, bool missing_ok)
{
	const char *name = ora_tz_region_name(zone);
	int			number = zone - ORA_TZ_REGION;

	if (region_data[number] == NULL)
	{
		pg_tz	   *tz = pg_tzset(ora_tz_rules_name(name));

		if (tz != NULL && !pg_tz_acceptable(tz))
			tz = NULL;
		if (tz == NULL && missing_ok)
			return NULL;
		if (tz == NULL)
			ereport(ERROR,
					(ora_errcode(1882),
					 errmsg("ORA-01882: timezone region not found"),
					 errdetail("The time zone data of this server doesn't have the region \"%s\".",
							   name)));
		region_data[number] = tz;
	}
	return region_data[number];
}

/*
 * The offset in seconds of a text such as +02:00, -5:30 or +01:28:14, or false
 * if it isn't one.
 */
static bool
parse_offset(const char *str, int32 *offset)
{
	int			parts[3] = {0, 0, 0};
	int			sign = *str == '-' ? -1 : 1;

	if (*str == '+' || *str == '-')
		str++;
	for (int i = 0; i < 3; i++)
	{
		size_t		digits = strspn(str, "0123456789");

		if (digits < 1 || digits > 2)
			return false;
		parts[i] = atoi(str);
		str += digits;
		if (*str == '\0')
			break;
		if (*str != ':' || i == 2)
			return false;
		str++;
	}
	if (parts[1] >= MINS_PER_HOUR || parts[2] >= SECS_PER_MINUTE)
		return false;
	*offset = sign * (parts[0] * SECS_PER_HOUR + parts[1] * SECS_PER_MINUTE + parts[2]);
	return *offset > -ORA_TZ_OFFSET_LIMIT && *offset < ORA_TZ_OFFSET_LIMIT;
}

/* The zone for an offset or the name of a region */
int32
ora_tz_parse(const char *name)
{
	char	   *copy = pstrdup(name);
	char	   *start = copy;
	int32		zone;

	while (isspace((unsigned char) *start))
		start++;
	for (size_t len = strlen(start); len > 0 && isspace((unsigned char) start[len - 1]); len--)
		start[len - 1] = '\0';

	if (*start == '+' || *start == '-' || isdigit((unsigned char) *start))
	{
		if (!parse_offset(start, &zone))
			zone = -1;
		else
		{
			pfree(copy);
			return zone;
		}
	}
	else
		zone = ora_tz_find_region(start);
	if (zone < 0)
		ereport(ERROR,
				(ora_errcode(1882),
				 errmsg("ORA-01882: timezone region not found"),
				 errdetail("The time zone is \"%s\".", name)));
	pfree(copy);
	return zone;
}

/* The name of a region, or an offset in the form +02:00 */
char *
ora_tz_name(int32 zone)
{
	int			seconds = abs(zone);

	if (ORA_TZ_IS_REGION(zone))
		return pstrdup(ora_tz_region_name(zone));
	if (seconds % SECS_PER_MINUTE != 0)
		return psprintf("%c%02d:%02d:%02d", zone < 0 ? '-' : '+',
						seconds / SECS_PER_HOUR,
						seconds % SECS_PER_HOUR / SECS_PER_MINUTE,
						seconds % SECS_PER_MINUTE);
	return psprintf("%c%02d:%02d", zone < 0 ? '-' : '+',
					seconds / SECS_PER_HOUR,
					seconds % SECS_PER_HOUR / SECS_PER_MINUTE);
}

/*
 * The offset of a time zone at a moment, positive east of Greenwich
 *
 * Oracle only has offsets of whole minutes.  Before standard time was
 * introduced, those of many regions have seconds, which don't count.
 */
static int
offset_at(pg_tz *tz, TimestampTz moment, const char **abbrev)
{
	pg_time_t	time = timestamptz_to_time_t(moment);
	struct pg_tm *tm;

	/* timestamptz_to_time_t rounds to zero */
	if (moment % USECS_PER_SEC != 0 &&
		time_t_to_timestamptz(time) > moment)
		time--;
	tm = pg_localtime(&time, tz);
	if (tm == NULL)
		ereport(ERROR,
				(errcode(ERRCODE_DATETIME_VALUE_OUT_OF_RANGE),
				 errmsg("timestamp out of range")));
	if (abbrev)
		*abbrev = tm->tm_zone;
	return (int) tm->tm_gmtoff / SECS_PER_MINUTE * SECS_PER_MINUTE;
}

/*
 * The zone for a time zone of PostgreSQL, such as that of the session.  If it is
 * an offset or has no number, this is its offset at the moment.
 */
int32
ora_tz_of(pg_tz *tz, TimestampTz moment)
{
	static pg_tz *last_tz = NULL;
	static int32 last_zone = -1;

	if (tz != last_tz)
	{
		last_zone = ora_tz_find_region(pg_get_timezone_name(tz));
		last_tz = tz;
	}
	if (last_zone >= 0)
		return last_zone;
	return TIMESTAMP_NOT_FINITE(moment) ? 0 : offset_at(tz, moment, NULL);
}

Datum
OraTimestampTzGetDatum(OraTimestampTz value)
{
	char	   *result = palloc(ORA_TIMESTAMPTZ_SIZE);

	memcpy(result, &value, ORA_TIMESTAMPTZ_SIZE);
	return PointerGetDatum(result);
}


/* ----------
 * Conversions
 * ----------
 */

/*
 * DetermineTimeZoneOffset() and timestamp2tm() with whole minutes, see
 * offset_at().  They are for TIMESTAMP WITH LOCAL TIME ZONE, so the time zone is
 * that of the session, and the offset is positive west of Greenwich.
 */
int
ora_tm_offset(struct pg_tm *tm, pg_tz *tz)
{
	return DetermineTimeZoneOffset(tm, tz) / SECS_PER_MINUTE * SECS_PER_MINUTE;
}

int
ora_timestamp2tm(TimestampTz moment, int *offset, struct pg_tm *tm,
				 fsec_t *fsec, const char **abbrev, pg_tz *tz)
{
	if (timestamp2tm(moment, offset, tm, fsec, abbrev, tz) != 0)
		return -1;
	if (*offset % SECS_PER_MINUTE != 0)
	{
		int			isdst = tm->tm_isdst;
		const char *zone = tm->tm_zone;

		*offset = *offset / SECS_PER_MINUTE * SECS_PER_MINUTE;
		if (timestamp2tm(moment - *offset * USECS_PER_SEC, NULL, tm, fsec, NULL, NULL) != 0)
			return -1;
		tm->tm_isdst = isdst;
		tm->tm_gmtoff = -*offset;
		tm->tm_zone = zone;
	}
	return 0;
}

/*
 * Is this the abbreviation of a time zone?  Oracle has GMT for that of the
 * region UTC.
 */
static bool
is_abbreviation(const char *str, const char *abbrev)
{
	return pg_strcasecmp(str, abbrev) == 0 ||
		(strcmp(abbrev, "UTC") == 0 && pg_strcasecmp(str, "GMT") == 0);
}

/*
 * The abbreviation as TZD and TIMEZONE_ABBR show it, but for the case.  Only the
 * region UTC has GMT, and not others with the same rules, such as Etc/UTC.
 */
const char *
ora_tz_abbrev(const char *zone, const char *abbrev)
{
	return pg_strcasecmp(zone, "UTC") == 0 ? "GMT" : abbrev;
}

/* The offset of a value, and the abbreviation if it has a region, else NULL */
int
ora_timestamptz_offset(OraTimestampTz value, const char **abbrev)
{
	if (abbrev)
		*abbrev = NULL;
	if (TIMESTAMP_NOT_FINITE(value.moment))
		return 0;
	if (ORA_TZ_IS_REGION(value.zone))
		return offset_at(region_rules(value.zone, false), value.moment, abbrev);
	return value.zone;
}

/* The date and time of a value in its own time zone */
Timestamp
ora_timestamptz_local(OraTimestampTz value)
{
	Timestamp	result;

	if (TIMESTAMP_NOT_FINITE(value.moment))
		return value.moment;
	result = value.moment + ora_timestamptz_offset(value, NULL) * USECS_PER_SEC;
	if (!IS_VALID_TIMESTAMP(result))
		ereport(ERROR,
				(errcode(ERRCODE_DATETIME_VALUE_OUT_OF_RANGE),
				 errmsg("timestamp out of range")));
	return result;
}

/* The value for a moment, in the time zone of the session */
OraTimestampTz
ora_timestamptz_at_session(TimestampTz moment)
{
	OraTimestampTz result;

	result.moment = moment;
	result.zone = ora_tz_of(session_timezone, moment);
	return result;
}

/*
 * The moment of a local time in a time zone with changing offsets.
 *
 * Some local times don't exist, and some exist twice.  For the latter, abbrev
 * can be the abbreviation of the wanted one; otherwise it is the standard time,
 * or an error if check_overlap and ERROR_ON_OVERLAP_TIME are true.
 */
static TimestampTz
local_to_moment(Timestamp local, pg_tz *tz, const char *abbrev, bool check_overlap)
{
	TimestampTz moment[2];
	const char *name[2];
	bool		valid[2];
	int			choice;

	/* No time zone changes twice in two days */
	moment[0] = local - offset_at(tz, local - USECS_PER_DAY, NULL) * USECS_PER_SEC;
	moment[1] = local - offset_at(tz, local + USECS_PER_DAY, NULL) * USECS_PER_SEC;
	for (int i = 0; i < 2; i++)
		valid[i] = moment[i] + offset_at(tz, moment[i], &name[i]) * USECS_PER_SEC == local;

	if (!valid[0] && !valid[1])
		ereport(ERROR,
				(ora_errcode(1878),
				 errmsg("ORA-01878: specified field not found in datetime or interval"),
				 errdetail("The time doesn't exist in the time zone \"%s\", as the clocks were set forward.",
						   pg_get_timezone_name(tz))));
	if (!valid[0] || !valid[1] || moment[0] == moment[1])
		choice = valid[0] ? 0 : 1;
	else if (abbrev != NULL && is_abbreviation(abbrev, name[0]))
		return moment[0];
	else if (abbrev != NULL && is_abbreviation(abbrev, name[1]))
		return moment[1];
	else if (abbrev == NULL && check_overlap && error_on_overlap_time)
		ereport(ERROR,
				(ora_errcode(1883),
				 errmsg("ORA-01883: overlap was disabled during a region transition"),
				 errdetail("The time exists twice in the time zone \"%s\", as the clocks were set back.",
						   pg_get_timezone_name(tz))));
	else
		choice = 1;				/* the standard time is the second one */

	if (abbrev != NULL && !is_abbreviation(abbrev, name[choice]))
		ereport(ERROR,
				(ora_errcode(1857),
				 errmsg("ORA-01857: not a valid time zone"),
				 errdetail("The abbreviation \"%s\" isn't used at this time in the time zone \"%s\".",
						   asc_toupper(abbrev, strlen(abbrev)), pg_get_timezone_name(tz))));
	return moment[choice];
}

/* The value for a local time in a time zone, see local_to_moment */
OraTimestampTz
ora_timestamptz_from_local(Timestamp local, int32 zone, const char *abbrev,
						   bool check_overlap)
{
	OraTimestampTz result;

	result.zone = zone;
	if (TIMESTAMP_NOT_FINITE(local))
		result.moment = local;
	else if (ORA_TZ_IS_REGION(zone))
		result.moment = local_to_moment(local, region_rules(zone, false), abbrev,
										check_overlap);
	else
		result.moment = local - zone * USECS_PER_SEC;
	if (!TIMESTAMP_NOT_FINITE(result.moment) && !IS_VALID_TIMESTAMP(result.moment))
		ereport(ERROR,
				(errcode(ERRCODE_DATETIME_VALUE_OUT_OF_RANGE),
				 errmsg("timestamp out of range")));
	return result;
}

/* The value for a local time in the time zone of the session */
OraTimestampTz
ora_timestamptz_from_session(Timestamp local)
{
	OraTimestampTz result;
	int32		zone = ora_tz_of(session_timezone, local);

	if (TIMESTAMP_NOT_FINITE(local) || ORA_TZ_IS_REGION(zone))
		return ora_timestamptz_from_local(local, zone, NULL, true);

	/* The offset can depend on the time also without a region */
	result.moment = local_to_moment(local, session_timezone, NULL, true);
	return ora_timestamptz_at_session(result.moment);
}


/* ----------
 * Text
 * ----------
 */

/*
 * The formats of PostgreSQL.  The time zone can also be a region, which
 * timestamptz_in forgets.
 */
OraTimestampTz
ora_timestamptz_parse(const char *str)
{
	OraTimestampTz result;
	struct pg_tm tm;
	fsec_t		fsec;
	int			tz = 0;
	int			dtype;
	int			nf;
	int			dterr;
	char	   *field[MAXDATEFIELDS];
	int			ftype[MAXDATEFIELDS];
	char		workbuf[MAXDATELEN + MAXDATEFIELDS];
	DateTimeErrorExtra extra;
	bool		has_zone = false;
	Timestamp	local;

	for (;;)
	{
		dterr = ParseDateTime(str, workbuf, sizeof(workbuf),
							  field, ftype, MAXDATEFIELDS, &nf);

		/* without a place for the time zone, it is an error if there is one */
		if (dterr == 0)
			dterr = DecodeDateTime(field, ftype, nf, &dtype, &tm, &fsec,
								   has_zone ? &tz : NULL, &extra);
		if (dterr == 0)
			break;
		if (has_zone)
			DateTimeParseError(dterr, &extra, str, "timestamp with time zone",
							   NULL);
		has_zone = true;
	}

	switch (dtype)
	{
		case DTK_DATE:
			if (tm2timestamp(&tm, fsec, NULL, &local) != 0)
				ereport(ERROR,
						(errcode(ERRCODE_DATETIME_VALUE_OUT_OF_RANGE),
						 errmsg("timestamp out of range: \"%s\"", str)));
			break;
		case DTK_EPOCH:
			return ora_timestamptz_at_session(SetEpochTimestamp());
		case DTK_LATE:
			result.zone = 0;
			TIMESTAMP_NOEND(result.moment);
			return result;
		case DTK_EARLY:
			result.zone = 0;
			TIMESTAMP_NOBEGIN(result.moment);
			return result;
		default:
			elog(ERROR, "unexpected dtype %d while parsing timestamp with time zone \"%s\"",
				 dtype, str);
	}
	if (!has_zone)
		return ora_timestamptz_from_session(local);

	for (int i = 0; i < nf; i++)
	{
		int32		zone;

		if (!isalpha((unsigned char) field[i][0]))
			continue;
		zone = ora_tz_find_region(field[i]);
		if (zone >= 0)
			return ora_timestamptz_from_local(local, zone, NULL, false);
	}
	/* positive is west of Greenwich here */
	return ora_timestamptz_from_local(local, -tz, NULL, false);
}

/* The text in DateStyle, as for timestamptz.  It has the offset, not the region. */
char *
ora_timestamptz_print(OraTimestampTz value)
{
	char		buf[MAXDATELEN + 1];
	struct pg_tm tm;
	fsec_t		fsec;
	const char *abbrev;

	if (TIMESTAMP_NOT_FINITE(value.moment))
		EncodeSpecialTimestamp(value.moment, buf);
	else
	{
		int			offset = ora_timestamptz_offset(value, &abbrev);

		if (timestamp2tm(ora_timestamptz_local(value), NULL, &tm, &fsec, NULL, NULL) != 0)
			ereport(ERROR,
					(errcode(ERRCODE_DATETIME_VALUE_OUT_OF_RANGE),
					 errmsg("timestamp out of range")));
		tm.tm_isdst = 0;
		EncodeDateTime(&tm, fsec, true, -offset, abbrev, DateStyle, buf);
	}
	return pstrdup(buf);
}

/*
 * The format for other servers and for dumps, see ivorysql.iso_datetime_io:
 *
 *	2026-07-01 14:00:00.000000+02:00 Europe/Berlin
 *
 * The offset and the time define the moment, also if the rules of the region are
 * not the same on the other server.
 */
OraTimestampTz
ora_iso_timestamptz_in(const char *str)
{
	OraTimestampTz result;
	char	   *copy = pstrdup(str);
	char	   *region = NULL;
	char	   *p = strrchr(copy, ' ');
	size_t		date = strcspn(copy, " ");

	if (p != NULL && isalpha((unsigned char) p[1]) && strcmp(p + 1, "BC") != 0)
	{
		region = p + 1;
		*p = '\0';
	}
	result.moment = ora_iso_timestamp_in(copy, ORATIMESTAMPTZOID);
	if (TIMESTAMP_NOT_FINITE(result.moment))
		result.zone = 0;
	else if (region != NULL)
	{
		result.zone = ora_tz_find_region(region);
		if (result.zone < 0)
			ereport(ERROR,
					(ora_errcode(1882),
					 errmsg("ORA-01882: timezone region not found"),
					 errdetail("The time zone is \"%s\".", region)));
	}
	else if (copy[date] != '\0' && (p = strpbrk(copy + date, "+-")) != NULL)
	{
		p[strcspn(p, " ")] = '\0';
		if (!parse_offset(p, &result.zone))
			ereport(ERROR,
					(errcode(ERRCODE_INVALID_DATETIME_FORMAT),
					 errmsg("date \"%s\" from another server is not in the ISO format", str)));
	}
	else
		result.zone = ora_tz_of(session_timezone, result.moment);
	pfree(copy);
	return result;
}

static char *
exact_text(OraTimestampTz value, const char *separator)
{
	OraTimestampTz shown = value;
	char	   *local;
	char	   *bc;
	char	   *offset;
	char	   *result;

	if (TIMESTAMP_NOT_FINITE(value.moment))
		return ora_iso_timestamp_out(value.moment, ORATIMESTAMPOID);

	/* A dump must be possible without the rules of the region */
	if (ORA_TZ_IS_REGION(value.zone) && region_rules(value.zone, true) == NULL)
		shown.zone = 0;
	local = ora_iso_timestamp_out(ora_timestamptz_local(shown), ORATIMESTAMPOID);
	offset = ora_tz_name(ora_timestamptz_offset(shown, NULL));
	bc = strstr(local, " BC");
	if (bc != NULL)
		*bc = '\0';
	result = psprintf("%s%s%s%s%s%s", local, separator, offset, bc ? " BC" : "",
					  ORA_TZ_IS_REGION(value.zone) ? " " : "",
					  ORA_TZ_IS_REGION(value.zone) ? ora_tz_region_name(value.zone) : "");
	pfree(local);
	pfree(offset);
	return result;
}

char *
ora_iso_timestamptz_out(OraTimestampTz value)
{
	return exact_text(value, "");
}

/*
 * The same for COPY and dblink, with a blank before the offset.  Values with only
 * an offset look as with the default format of Oracle mode then.
 */
char *
ora_exact_timestamptz_out(OraTimestampTz value)
{
	return exact_text(value, " ");
}

/*
 * Is this a text of ora_exact_timestamptz_out()?  If so, it can be read with
 * ora_iso_timestamptz_in(), in any mode.
 */
bool
ora_is_exact_timestamptz(const char *str)
{
	size_t		digits = strspn(str, "0123456789");

	/* 9 is a digit, others are themselves */
	for (const char *p = "-99-99 99:99:99.999999 "; digits >= 4 && *p; p++)
	{
		char		c = str[digits + (p - "-99-99 99:99:99.999999 ")];

		if (*p == '9' ? !isdigit((unsigned char) c) : c != *p)
			return false;
	}
	if (digits < 4)
		return false;
	str += digits + strlen("-99-99 99:99:99.999999 ");

	/* the offset, perhaps with seconds */
	if ((*str != '+' && *str != '-') || strspn(str + 1, "0123456789:") < 5)
		return false;
	str += 1 + strspn(str + 1, "0123456789:");
	if (strncmp(str, " BC", 3) == 0 && (str[3] == '\0' || str[3] == ' '))
		str += 3;
	return *str == '\0' || (*str == ' ' && ora_tz_find_region(str + 1) >= 0);
}

/* See ora_copy_output_function() */
static Datum
exact_output(PG_FUNCTION_ARGS)
{
	FmgrInfo   *output = (FmgrInfo *) fcinfo->flinfo->fn_extra;
	bool		saved = ora_exact_timestamptz;
	char	   *result;

	PG_TRY();
	{
		ora_exact_timestamptz = true;
		result = OutputFunctionCall(output, PG_GETARG_DATUM(0));
	}
	PG_FINALLY();
	{
		ora_exact_timestamptz = saved;
	}
	PG_END_TRY();
	PG_RETURN_CSTRING(result);
}

/*
 * COPY TO in the formats text and csv must not lose the region of a value, or the
 * offset in an hour that exists twice.  So this changes the output function for a
 * type that is or contains TIMESTAMP WITH TIME ZONE: it writes the exact form as
 * long as nls_timestamp_tz_format has its default.
 */
void
ora_copy_output_function(Oid type, FmgrInfo *finfo)
{
	Oid			base = getBaseType(type);
	Oid			element = get_element_type(base);
	char		kind;
	FmgrInfo   *output;

	if (OidIsValid(element))
		base = getBaseType(element);
	kind = get_typtype(base);
	if (base != ORATIMESTAMPTZOID && kind != TYPTYPE_COMPOSITE &&
		kind != TYPTYPE_RANGE && kind != TYPTYPE_MULTIRANGE && base != RECORDOID)
		return;

	output = palloc_object(FmgrInfo);
	*output = *finfo;
	finfo->fn_addr = exact_output;
	finfo->fn_extra = output;
}


/* ----------
 * The binary format
 * ----------
 */

/*
 * 8 bytes with the moment, 4 bytes with its offset in seconds, and the name of
 * the region if there is one.  With a region, the offset is only information for
 * the client.  Only the first 8 bytes, as for timestamptz, stand for a value in
 * the time zone of the session.
 */
OraTimestampTz
ora_timestamptz_receive(StringInfo buf)
{
	OraTimestampTz result;
	struct pg_tm tm;
	fsec_t		fsec;

	result.moment = (TimestampTz) pq_getmsgint64(buf);
	if (!TIMESTAMP_NOT_FINITE(result.moment) &&
		(!IS_VALID_TIMESTAMP(result.moment) ||
		 timestamp2tm(result.moment, NULL, &tm, &fsec, NULL, NULL) != 0))
		ereport(ERROR,
				(errcode(ERRCODE_DATETIME_VALUE_OUT_OF_RANGE),
				 errmsg("timestamp out of range")));
	if (buf->cursor == buf->len)
		return ora_timestamptz_at_session(result.moment);

	result.zone = pq_getmsgint(buf, 4);
	if (result.zone <= -ORA_TZ_OFFSET_LIMIT || result.zone >= ORA_TZ_OFFSET_LIMIT)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_BINARY_REPRESENTATION),
				 errmsg("invalid time zone offset in binary timestamp: %d", result.zone)));
	if (buf->cursor < buf->len)
	{
		int			nbytes;
		char	   *name = pq_getmsgtext(buf, buf->len - buf->cursor, &nbytes);

		result.zone = ora_tz_find_region(name);
		if (result.zone < 0)
			ereport(ERROR,
					(ora_errcode(1882),
					 errmsg("ORA-01882: timezone region not found"),
					 errdetail("The time zone is \"%s\".", name)));
	}
	return result;
}
