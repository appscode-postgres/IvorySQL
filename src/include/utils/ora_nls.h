/*-------------------------------------------------------------------------
 *
 * ora_nls.h
 *	  Oracle's settings for languages and territories
 *
 * Portions Copyright (c) 2026, IvorySQL Global Development Team
 *
 * src/include/utils/ora_nls.h
 *
 *-------------------------------------------------------------------------
 */
#ifndef ORA_NLS_H
#define ORA_NLS_H

#include "datatype/timestamp.h"
#include "fmgr.h"
#include "mb/pg_wchar.h"
#include "nodes/parsenodes.h"

/* Fields with a source of their own, see ora_nls_file.c */
typedef enum OraLanguageField
{
	ORA_LANGUAGE_ABBREVIATION,
	ORA_LANGUAGE_DEFAULT_SORT,
	ORA_LANGUAGE_DEFAULT_TERRITORY,
	ORA_LANGUAGE_MONTHS,		/* and after this all names */
	ORA_LANGUAGE_DATE_MONTHS,
	ORA_LANGUAGE_SHORT_MONTHS,
	ORA_LANGUAGE_DAYS,
	ORA_LANGUAGE_SHORT_DAYS,
	ORA_LANGUAGE_AMPM,
	ORA_LANGUAGE_ERA,
} OraLanguageField;

typedef enum OraTerritoryField
{
	ORA_TERRITORY_DATE_FORMAT,
	ORA_TERRITORY_TIMESTAMP_FORMAT,
	ORA_TERRITORY_TIME_FORMAT,
	ORA_TERRITORY_NUMERIC_CHARACTERS,
	ORA_TERRITORY_CURRENCY,
	ORA_TERRITORY_DUAL_CURRENCY,
	ORA_TERRITORY_ISO_CURRENCY,
	ORA_TERRITORY_SHORT_DATE,
	ORA_TERRITORY_LONG_DATE,
	ORA_TERRITORY_SHORT_TIME,
	ORA_TERRITORY_FIRST_DAY,
} OraTerritoryField;

/* What NLS_LANGUAGE stands for; strings are in UTF-8 */
typedef struct OraLanguage
{
	const char *name;
	const char *abbreviation;	/* of Oracle, not that of ISO 639 */
	const char *default_sort;	/* value for NLS_SORT */
	const char *default_territory;
	bool		english;		/* has the names that are built in */
	bool		dotless_i;		/* i and dotless i are different letters */
	const char *months[12];
	const char *date_months[12];	/* the form after a day, or NULLs */
	const char *short_months[12];
	const char *days[7];		/* from Sunday */
	const char *short_days[7];
	const char *ampm[2];
	const char *era[2];			/* AD, BC */

	/* bits for fields; the other ones are from the CLDR */
	int			documented;		/* in the documentation of Oracle */
	int			chosen;			/* by us */
	int			local;			/* by this site */
} OraLanguage;

/*
 * Values of NLS_SORT: 0 for BINARY or a number of nls_sort_rules.txt, and a bit
 * for names with _CI or _AI.  Indexes have them, so they must not change.
 */
typedef int OraSort;

/* Values of NLS_COMP */
typedef enum OraComp
{
	ORA_COMP_BINARY,
	ORA_COMP_LINGUISTIC,
} OraComp;

#define ORA_SORT_BINARY	0
#define ORA_SORT_BENGALI 55
#define ORA_SORT_XDUTCH 25
#define ORA_SORT_XAZERBAIJANI 44
#define ORA_SORT_XTURKISH 70
/* These treat ß as ss, and have all numbers in between */
#define ORA_SORT_FIRST_SHARP_S	57
#define ORA_SORT_LAST_SHARP_S	70
#define ORA_SORT_CI		0x1000	/* the case doesn't count */
#define ORA_SORT_AI		0x2000	/* nor do accents */
/*
 * The multilingual sorts have numbers from here on, and more variants: 4 levels
 * of strength, where _CI is the second and _AI the first one, and what blanks and
 * punctuation count
 */
#define ORA_SORT_FIRST_UCA		100
#define ORA_SORT_STRENGTH_3		(ORA_SORT_CI | ORA_SORT_AI)
#define ORA_SORT_STRENGTH(sort) \
	(((sort) & ORA_SORT_STRENGTH_3) == 0 ? 4 : \
	 ((sort) & ORA_SORT_STRENGTH_3) == ORA_SORT_CI ? 2 : \
	 ((sort) & ORA_SORT_STRENGTH_3) == ORA_SORT_AI ? 1 : 3)
#define ORA_SORT_SHIFTED		0
#define ORA_SORT_BLANKED		0x4000
#define ORA_SORT_NON_IGNORABLE	0x8000
#define ORA_SORT_VARIABLE(sort) ((sort) & (ORA_SORT_BLANKED | ORA_SORT_NON_IGNORABLE))
#define ORA_SORT_NUMBER(sort) ((sort) & 0x0FFF)

/*
 * What NLS_TERRITORY stands for; strings are in UTF-8.  See ora_write_date()
 * in formatting.c for the last three formats.
 */
typedef struct OraTerritory
{
	const char *name;
	const char *date_format;
	const char *timestamp_format;
	const char *time_format;
	const char *numeric_characters;
	const char *currency;
	const char *dual_currency;
	const char *iso_currency;
	const char *short_date;		/* DS */
	const char *long_date;		/* DL */
	const char *short_time;		/* TS */
	int			first_day;		/* of the week, 0 is Sunday */

	int			documented;		/* as above */
	int			chosen;
	int			local;
} OraTerritory;

/* NLS_CALENDAR */
typedef enum OraCalendar
{
	ORA_GREGORIAN,
	ORA_JAPANESE_IMPERIAL,
	ORA_ROC_OFFICIAL,
	ORA_THAI_BUDDHA,
	ORA_PERSIAN,
	ORA_ARABIC_HIJRAH,
	ORA_ENGLISH_HIJRAH,
	ORA_ETHIOPIAN,
} OraCalendar;

#define ORA_CALENDAR_COUNT	(ORA_ETHIOPIAN + 1)

/* What we know about a calendar; strings are in UTF-8 */
typedef struct OraCalendarInfo
{
	const char *name;
	const char *date_format;	/* NULL: that of the territory */
	bool		own_months;		/* or those of the Gregorian calendar? */
	const char *months[13];		/* the Ethiopian calendar has 13 */
	const char *short_months[13];
	int			neras;
	const char *eras[5];
	const char *short_eras[5];
	int			era_starts[5];	/* the first day as YYYYMMDD */
} OraCalendarInfo;

extern PGDLLIMPORT const OraCalendarInfo ora_calendars[];

typedef struct OraCalendarDate
{
	int			era;			/* from 0 */
	int			year;
	int			month;
	int			day;
} OraCalendarDate;

/* ora_calendar.c */
extern void ora_calendar_from_day(OraCalendar calendar, int jd, OraCalendarDate *date);
extern int	ora_calendar_to_day(OraCalendar calendar, const OraCalendarDate *date);

/* An obsolete name and the one that has replaced it */
typedef struct OraNlsAlias
{
	const char *name;
	const char *replacement;
} OraNlsAlias;

/* ora_nls_data.c; the first ones are the defaults */
extern PGDLLIMPORT const OraLanguage ora_base_languages[];
extern PGDLLIMPORT const int ora_base_language_count;
extern PGDLLIMPORT const OraTerritory ora_base_territories[];
extern PGDLLIMPORT const int ora_base_territory_count;
extern PGDLLIMPORT const OraNlsAlias ora_language_aliases[];
extern PGDLLIMPORT const int ora_language_alias_count;
extern PGDLLIMPORT const OraNlsAlias ora_territory_aliases[];
extern PGDLLIMPORT const int ora_territory_alias_count;

/* ora_nls_file.c */
extern PGDLLIMPORT uint32 ora_nls_file_version; /* 0 if there is no file */
extern void ora_nls_read_file(void);
extern int	ora_language_count(void);
extern int	ora_territory_count(void);
extern const OraLanguage *ora_get_language(int index);
extern const OraTerritory *ora_get_territory(int index);
extern bool ora_language_field(const OraLanguage *language, int field,
							   const char **name, char **value, const char **source);
extern bool ora_territory_field(const OraTerritory *territory, int field,
								const char **name, char **value, const char **source);

/* The fields of short_date and so on, see ora_write_date() */
#define ORA_DATE_PATTERN_FIELDS "YmnBbhdeAaHkIlMSp"

/* Kinds of names of a language */
typedef enum OraNlsNames
{
	ORA_NLS_MONTH,
	ORA_NLS_DATE_MONTH,
	ORA_NLS_SHORT_MONTH,
	ORA_NLS_DAY,
	ORA_NLS_SHORT_DAY,
	ORA_NLS_AMPM,
	ORA_NLS_ERA,
	/* not of a language, but of the calendar */
	ORA_NLS_CALENDAR_ERA,
	ORA_NLS_SHORT_CALENDAR_ERA,
} OraNlsNames;

#define ORA_NLS_NAME_KINDS	(ORA_NLS_SHORT_CALENDAR_ERA + 1)

/* The settings that a conversion between strings and other types depends on */
typedef struct OraNls
{
	char		decimal;
	char		group;
	const OraLanguage *language;
	const OraTerritory *territory;
	const OraTerritory *iso_currency;
	const char *currency;
	const char *dual_currency;
	OraCalendar calendar;
} OraNls;

/*
 * The settings for the conversion that is running.  This is the default, unless
 * ora_nls_call() or the like has changed it for a moment: what the input and
 * output functions of types do must not depend on the session, and neither must
 * an index, a generated column or a constraint.
 */
extern PGDLLIMPORT const OraNls *ora_nls;
extern PGDLLIMPORT const OraNls ora_nls_default;

/* settings */
extern PGDLLIMPORT char *nls_language;
extern PGDLLIMPORT char *nls_territory;
extern PGDLLIMPORT char *nls_date_language;
extern PGDLLIMPORT int nls_calendar;
extern PGDLLIMPORT char *nls_numeric_characters;
extern PGDLLIMPORT char *nls_currency;
extern PGDLLIMPORT char *nls_iso_currency;
extern PGDLLIMPORT char *nls_dual_currency;
extern PGDLLIMPORT char *nls_sort;
extern PGDLLIMPORT int nls_comp;
extern PGDLLIMPORT char *nls_time_format;
extern PGDLLIMPORT char *nls_time_tz_format;

extern const OraTerritory *ora_find_territory(const char *name);
extern const OraLanguage *ora_find_language(const char *name);
extern bool ora_language_fits_encoding(const OraLanguage *language);
extern const char *ora_calendar_names(void);
extern const char *ora_territory_hint(const char *name);
extern void ora_nls_settings_changed(void);
extern char *ora_nls_from_utf8(const char *str);
extern char *ora_nls_currency(const char *currency, const OraTerritory *territory);
extern bool ora_valid_numeric_characters(const char *value);

/* parts of conversions */
extern char *ora_nls_write_name(char *s, OraNlsNames kind, int index,
								char letters, bool fill);
extern int	ora_nls_max_name_size(void);
extern int	ora_nls_match_month(const char *str, size_t *len);
extern int	ora_nls_match_day(const char *str, size_t *len);
extern int	ora_nls_match_name(OraNlsNames kind, const char *str, size_t *len);
extern char *ora_nls_number_in(const char *str);
extern char *ora_nls_number_out(char *str);
extern void ora_nls_parse_param(const char *param, bool is_number, OraNls *result);
extern Datum ora_nls_date_call(FunctionCallInfo fcinfo, PGFunction function);
extern bool ora_nls_io_calendar(void);

/* The values of ivorysql.iso_datetime_io */
typedef enum
{
	ISO_DATETIME_OFF,
	ISO_DATETIME_ON,
	ISO_DATETIME_GMT,
} IsoDatetimeIO;

extern PGDLLIMPORT int iso_datetime_io;

extern void ora_set_iso_datetime_io(IsoDatetimeIO value);
extern int	ora_begin_exact_text(void);
extern Timestamp ora_iso_timestamp_in(const char *str, Oid type);
extern char *ora_iso_timestamp_out(Timestamp timestamp, Oid type);
extern Datum ora_nls_io_call(FunctionCallInfo fcinfo, PGFunction function);

/* use of the settings of the session */
extern bool ora_nls_in_use(void);
extern OraSort ora_session_sort(void);
extern Node *ora_nls_apply(Node *node, bool binary);
extern bool ora_is_system_schema(Oid namespace);
extern Node *ora_nls_original(FuncExpr *expr);
extern Expr *ora_nls_prepare_expr(Expr *expr);
extern List *ora_nls_prepare_exprs(List *exprs);
extern bool ora_nls_converts(Oid type);
extern Datum ora_nls_input(Oid type, char *str, int32 typmod);

/* NLS_SORT, see ora_sort.c */
extern const char *ora_find_sort(const char *name, OraSort *sort);
extern const char *ora_get_sort(int index);
extern bool ora_sort_supported(void);
extern OraSort ora_collation_sort(Oid collation);

/* The same sort with another suffix: 4 is none, 2 is _CI and 1 is _AI */
static inline OraSort
ora_sort_with_strength(OraSort sort, int strength)
{
	return (sort & ~ORA_SORT_STRENGTH_3) |
		(strength == 2 ? ORA_SORT_CI : strength == 1 ? ORA_SORT_AI : 0);
}

/*
 * For regular expressions: get the characters that are in the range from first to
 * last, and those that are equal to one of them, in the order of their codes.
 * Returns their number, or -1 if last is before first.
 */
typedef int (*ora_regex_letters_hook_type) (pg_wchar first, pg_wchar last,
											OraSort sort, const pg_wchar **chars);
extern PGDLLIMPORT ora_regex_letters_hook_type ora_regex_letters_hook;
extern Node *ora_string_function_expr(const char *name, Node *arg, OraSort sort);
extern Node *ora_sort_key_expr(Node *arg, OraSort sort);
extern bool ora_is_sort_key_function(Oid funcid);
extern bool ora_is_key_equality(Oid opno);
extern Oid	ora_sort_collation(OraSort sort);
extern void ora_distinct_aggref(Aggref *agg, OraSort sort);
extern void ora_sort_regexp(FuncExpr *expr, OraSort sort);
extern void ora_group_query(Query *query, OraSort sort);
extern Node *ora_sort_index_expr(Node *node);
extern OraSort ora_renewed_sort(OraSort sort);
extern Node *ora_renew_sorts(Node *node);
extern void ora_renew_index_sorts(Oid indexid);
extern void ora_sort_aggref(Aggref *agg, OraSort sort);
extern void ora_sort_windowfunc(WindowFunc *wfunc, OraSort sort, bool fixed);
extern Query *ora_sort_query(Query *query, OraSort sort, bool fixed);

/* NLS_COMP, see ora_compare.c */
typedef struct OraCompareContext
{
	OraSort		sort;
	bool		linguistic;		/* is NLS_COMP = LINGUISTIC? */
	bool		fixed;			/* must equal strings be the same in all sessions?
								 * Then linguistic is false. */
	List	   *queries;		/* those around an expression, the innermost one
								 * first */
} OraCompareContext;

extern bool ora_sort_is_exact(OraSort sort);
extern bool ora_sort_has_case_rules(OraSort sort);
extern Node *ora_compare_expr(Node *node, OraCompareContext *context);
pg_noreturn extern void ora_old_extension(void);

#endif							/* ORA_NLS_H */
