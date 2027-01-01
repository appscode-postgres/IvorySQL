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

#include "fmgr.h"
#include "nodes/parsenodes.h"

/* NLS_DATE_LANGUAGE */
typedef enum OraLanguage
{
	ORA_LANG_AMERICAN,
	ORA_LANG_GERMAN,
	ORA_LANG_FRENCH,
} OraLanguage;

/* Values of NLS_SORT.  Indexes have the numbers, so they must not change. */
typedef enum OraSort
{
	ORA_SORT_BINARY = 0,
	ORA_SORT_GERMAN = 1,
	ORA_SORT_FRENCH = 2,
} OraSort;

/* The form of the long date (DL) */
typedef enum OraLongDate
{
	ORA_LONG_DATE_NONE,
	ORA_LONG_DATE_AMERICAN,
	ORA_LONG_DATE_BRITISH,
	ORA_LONG_DATE_GERMAN,
	ORA_LONG_DATE_FRENCH,
} OraLongDate;

/* What NLS_TERRITORY stands for; strings are in UTF-8 */
typedef struct OraTerritory
{
	const char *name;
	const char *date_format;
	const char *timestamp_format;
	const char *timestamp_tz_format;
	const char *time_format;
	const char *time_tz_format;
	const char *numeric_characters;
	const char *currency;		/* or NULL to leave the setting alone */
	const char *ascii_currency; /* if the encoding doesn't have the sign */
	const char *iso_currency;
	char		date_separator; /* DS is DD?MM?YYYY with this, and TS
								 * HH24:MI:SS; or 0 for those of AMERICA */
	bool		date_short_day; /* DS has no zero before a day below 10 */
	bool		week_starts_monday;
	OraLongDate long_date;
} OraTerritory;

/* The settings that a conversion between strings and other types depends on */
typedef struct OraNls
{
	char		decimal;
	char		group;
	OraLanguage language;
	const OraTerritory *territory;
	const OraTerritory *iso_currency;
	const char *currency;
	const char *dual_currency;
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
extern PGDLLIMPORT char *nls_numeric_characters;
extern PGDLLIMPORT char *nls_currency;
extern PGDLLIMPORT char *nls_iso_currency;
extern PGDLLIMPORT char *nls_dual_currency;
extern PGDLLIMPORT char *nls_sort;
extern PGDLLIMPORT char *nls_time_format;
extern PGDLLIMPORT char *nls_time_tz_format;

extern const OraTerritory *ora_find_territory(const char *name);
extern const char *ora_find_language(const char *name, OraLanguage *language);
extern char *ora_territory_currency(const OraTerritory *territory);
extern bool ora_valid_numeric_characters(const char *value);

/* parts of conversions */
extern char *ora_nls_month_name(int month, bool abbreviated, char letters, bool fill);
extern char *ora_nls_day_name(int day, bool abbreviated, char letters, bool fill);
extern int	ora_nls_match_month(const char *str, size_t *len);
extern int	ora_nls_match_day(const char *str, size_t *len);
extern char *ora_nls_number_in(const char *str);
extern char *ora_nls_number_out(char *str);
extern void ora_nls_parse_param(const char *param, bool is_number, OraNls *result);
extern Datum ora_nls_date_call(FunctionCallInfo fcinfo, PGFunction function);

/* use of the settings of the session */
extern bool ora_nls_in_use(void);
extern OraSort ora_session_sort(void);
extern Node *ora_nls_apply(Node *node);
extern Node *ora_nls_original(FuncExpr *expr);
extern Expr *ora_nls_prepare_expr(Expr *expr);
extern List *ora_nls_prepare_exprs(List *exprs);
extern bool ora_nls_converts(Oid type);
extern Datum ora_nls_input(Oid type, char *str, int32 typmod);

/* NLS_SORT, see ora_sort.c */
extern const char *ora_find_sort(const char *name, OraSort *sort);
extern bool ora_sort_supported(void);
extern OraSort ora_collation_sort(Oid collation);
extern Node *ora_sort_key_expr(Node *arg, OraSort sort);
extern void ora_sort_aggref(Aggref *agg, OraSort sort);
extern void ora_sort_windowfunc(WindowFunc *wfunc, OraSort sort);
extern Query *ora_sort_query(Query *query, OraSort sort);

#endif							/* ORA_NLS_H */
