/*-------------------------------------------------------------------------
 *
 * ora_calendar.c
 *	  The calendars of NLS_CALENDAR
 *
 * A date is a day of the Gregorian calendar.  These functions convert the number
 * of this day, as date2j() gives it, from and to the other calendars.
 *
 *	Thai Buddha, ROC Official: years with another number.
 *	Japanese Imperial: years with a number for each era.  The eras and their
 *		first days are a table, from the CLDR.  It begins when Japan introduced
 *		the Gregorian calendar.
 *	Arabic Hijrah, English Hijrah: the tabular Islamic calendar, with the leap
 *		years and the first day that Oracle's Globalization Support Guide
 *		describes.  These are the same calendar with other names.
 *	Ethiopian: twelve months of 30 days and one of 5 or 6, with a leap year every
 *		fourth year.
 *	Persian: the year begins on the day of the equinox in Tehran, if that is
 *		before noon, or on the next one.  In the years that we support, this is
 *		the same as a rule with a period of 33 years, which M. Heydari-Malayeri
 *		describes in "A concise review of the Iranian calendar" (2004).  Iran
 *		has used this calendar since 1925.
 *
 * None of this is an approximation.  A date that a calendar doesn't have, or for
 * which we don't know it, is an error.
 *
 * Portions Copyright (c) 2026-2027, IvorySQL Global Development Team
 *
 * IDENTIFICATION
 *	  src/backend/utils/adt/ora_calendar.c
 *
 *-------------------------------------------------------------------------
 */
#include "postgres.h"

#include "utils/datetime.h"
#include "utils/ora_nls.h"

/* The difference to the Gregorian year */
#define THAI_YEARS		543
#define ROC_YEARS		(-1911)

/* The day before the first one */
#define HIJRAH_EPOCH	1948439 /* 15 July 622 in the Julian calendar */
#define ETHIOPIAN_EPOCH 1724220 /* 28 August 8 in the Julian calendar */
#define PERSIAN_EPOCH	1948319 /* 20 March 622 in the Gregorian calendar */

/*
 * The years of the Persian calendar for which the rule gives the same days as a
 * calculation of the equinox.  For 1309 (1930) that is too close to noon to
 * decide, so there we have only the rule.
 */
#define PERSIAN_FIRST_YEAR	1278	/* 1899 */
#define PERSIAN_LAST_YEAR	1498	/* until March 2120 */

/* The day before the first one of a year; the years are positive */
static int
year_start(OraCalendar calendar, int year)
{
	switch (calendar)
	{
		case ORA_ARABIC_HIJRAH:
		case ORA_ENGLISH_HIJRAH:
			/* in 30 years, 2, 5, 7, 10, 13, 16, 18, 21, 24, 26 and 29 are long */
			return HIJRAH_EPOCH + (year - 1) * 354 + (11 * year + 3) / 30;
		case ORA_ETHIOPIAN:
			return ETHIOPIAN_EPOCH + (year - 1) * 365 + year / 4;
		case ORA_PERSIAN:
			return PERSIAN_EPOCH + (year - 1) * 365 + (8 * year + 21) / 33;
		default:
			elog(ERROR, "calendar %d has no years of its own", (int) calendar);
			return 0;			/* keep compiler quiet */
	}
}

/* The days of a year before this month, from 1 */
static int
month_start(OraCalendar calendar, int month)
{
	switch (calendar)
	{
		case ORA_ARABIC_HIJRAH:
		case ORA_ENGLISH_HIJRAH:
			/* 30 and 29 days in turn */
			return 29 * (month - 1) + month / 2;
		case ORA_PERSIAN:
			/* six months with 31 days, and then 30 */
			return 30 * (month - 1) + Min(month - 1, 6);
		default:
			return 30 * (month - 1);
	}
}

pg_noreturn static void
calendar_range_error(OraCalendar calendar)
{
	const char *name = ora_calendars[calendar].name;

	ereport(ERROR,
			(errcode(ERRCODE_DATETIME_VALUE_OUT_OF_RANGE),
			 errmsg("the date is out of the range of the calendar \"%s\"", name),
			 calendar == ORA_PERSIAN ?
			 errdetail("It can be used for the years %d to %d.",
					   PERSIAN_FIRST_YEAR, PERSIAN_LAST_YEAR) :
			 errdetail("It has no dates before its first year.")));
}

/* Get the year of an era, and which era it is, for the day with this number */
static void
get_era(OraCalendar calendar, int jd, int year, OraCalendarDate *date)
{
	const OraCalendarInfo *info = &ora_calendars[calendar];

	for (int i = info->neras - 1; i >= 0; i--)
	{
		int			start = info->era_starts[i];

		if (jd >= date2j(start / 10000, start / 100 % 100, start % 100))
		{
			date->era = i;
			date->year = year - start / 10000 + 1;
			return;
		}
	}
	calendar_range_error(calendar);
}

void
ora_calendar_from_day(OraCalendar calendar, int jd, OraCalendarDate *date)
{
	date->era = 0;
	if (!ora_calendars[calendar].own_months)
	{
		int			year;

		j2date(jd, &year, &date->month, &date->day);
		if (calendar == ORA_JAPANESE_IMPERIAL)
			get_era(calendar, jd, year, date);
		else if (calendar == ORA_THAI_BUDDHA)
			date->year = year + THAI_YEARS;
		else if (calendar == ORA_ROC_OFFICIAL)
			date->year = year + ROC_YEARS;
		else
			date->year = year;
	}
	else
	{
		int			day;

		if (jd <= year_start(calendar, 1))
			calendar_range_error(calendar);

		/* If all years had the length of the short ones, this would be right */
		date->year = (jd - year_start(calendar, 1)) /
			(calendar == ORA_PERSIAN || calendar == ORA_ETHIOPIAN ? 365 : 354) + 1;
		while (jd <= year_start(calendar, date->year))
			date->year--;

		day = jd - year_start(calendar, date->year);
		date->month = calendar == ORA_ETHIOPIAN ? 13 : 12;
		while (day <= month_start(calendar, date->month))
			date->month--;
		date->day = day - month_start(calendar, date->month);
	}
	if (calendar != ORA_GREGORIAN && date->year < 1)
		calendar_range_error(calendar);
	if (calendar == ORA_PERSIAN &&
		(date->year < PERSIAN_FIRST_YEAR || date->year > PERSIAN_LAST_YEAR))
		calendar_range_error(calendar);
}

/* The reverse.  An error if there is no such date. */
int
ora_calendar_to_day(OraCalendar calendar, const OraCalendarDate *date)
{
	const OraCalendarInfo *info = &ora_calendars[calendar];
	OraCalendarDate check;
	int			jd;

	if (date->year < 1 || date->year > 99999)
		ereport(ERROR,
				(errcode(ERRCODE_DATETIME_FIELD_OVERFLOW),
				 errmsg("year %d is out of the range of the calendar \"%s\"",
						date->year, info->name)));
	if (date->month < 1 || date->month > (calendar == ORA_ETHIOPIAN ? 13 : 12))
		ereport(ERROR,
				(errcode(ERRCODE_DATETIME_FIELD_OVERFLOW),
				 errmsg("ORA-01843: not a valid month")));
	if (date->day < 1 || date->day > 31)
		ereport(ERROR,
				(errcode(ERRCODE_DATETIME_FIELD_OVERFLOW),
				 errmsg("ORA-01847: day of month must be between 1 and last day of month")));

	if (info->own_months)
		jd = year_start(calendar, date->year) +
			month_start(calendar, date->month) + date->day;
	else
	{
		int			year = date->year;

		if (calendar == ORA_JAPANESE_IMPERIAL)
			year += info->era_starts[date->era] / 10000 - 1;
		else if (calendar == ORA_THAI_BUDDHA)
			year -= THAI_YEARS;
		else if (calendar == ORA_ROC_OFFICIAL)
			year -= ROC_YEARS;
		jd = date2j(year, date->month, date->day);
	}

	/* A day that the month or the era doesn't have has become another one */
	ora_calendar_from_day(calendar, jd, &check);
	if (check.month != date->month || check.day != date->day)
		ereport(ERROR,
				(errcode(ERRCODE_DATETIME_FIELD_OVERFLOW),
				 errmsg("ORA-01839: date not valid for month specified")));
	if (check.era != date->era || check.year != date->year)
		ereport(ERROR,
				(errcode(ERRCODE_DATETIME_FIELD_OVERFLOW),
				 errmsg("ORA-01864: the date is out of range for the current calendar"),
				 errdetail("The date is not in this era of the calendar \"%s\".",
						   info->name)));
	return jd;
}
