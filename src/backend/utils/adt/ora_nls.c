/*-------------------------------------------------------------------------
 *
 * ora_nls.c
 *	  Oracle's settings for languages and territories
 *
 * In Oracle, conversions between strings and numbers or dates depend on
 * settings of the session, such as the decimal character, also if they are
 * implicit.  Here they use the input and output functions of the types, or are
 * IMMUTABLE functions, and indexes, generated columns, constraints, the protocol
 * and dumps rely on that.
 *
 * So these functions always do the same, which is right for the default
 * settings.  Only if a session has others, its queries are changed before they
 * are planned: each such conversion is replaced by a call of ora_nls_call(),
 * which has the settings as a constant argument, and which calls the original
 * function with these settings.  Expressions that belong to a table are not
 * changed.  They don't match the changed ones of a query either, so that an
 * index on such an expression isn't used for it.
 *
 * Plans are made again after a change of the settings.
 *
 * Portions Copyright (c) 2026, IvorySQL Global Development Team
 *
 * IDENTIFICATION
 *	  src/backend/utils/adt/ora_nls.c
 *
 *-------------------------------------------------------------------------
 */
#include "postgres.h"

#include <ctype.h>

#include "access/htup_details.h"
#include "catalog/namespace.h"
#include "catalog/pg_collation.h"
#include "catalog/pg_language.h"
#include "catalog/pg_namespace.h"
#include "catalog/pg_proc.h"
#include "catalog/pg_type.h"
#include "commands/extension.h"
#include "common/string.h"
#include "fmgr.h"
#include "mb/pg_wchar.h"
#include "miscadmin.h"
#include "nodes/makefuncs.h"
#include "nodes/nodeFuncs.h"
#include "optimizer/optimizer.h"
#include "parser/parse_coerce.h"
#include "utils/acl.h"
#include "utils/builtins.h"
#include "utils/fmgroids.h"
#include "utils/guc.h"
#include "utils/guc_hooks.h"
#include "utils/lsyscache.h"
#include "utils/ora_compatible.h"
#include "utils/ora_nls.h"
#include "utils/plancache.h"
#include "utils/syscache.h"

#define EURO	"\xe2\x82\xac"
#define POUND	"\xc2\xa3"

/*
 * The first one is the default.  The values are those of Oracle's documentation
 * and what is usual in the country.  The short dates (DS) of Belgium and
 * Luxembourg are those of the Unicode CLDR 48, locales nl_BE, fr_BE, de_LU and
 * lb.  The order of the long dates (DL) is that of Oracle's documentation for
 * America and Germany, and of the CLDR for the others.  Strings are in UTF-8.
 */
static const OraTerritory territories[] = {
	{"AMERICA", "DD-MON-RR", "DD-MON-RR HH.MI.SSXFF AM", "DD-MON-RR HH.MI.SSXFF AM TZR",
		"HH.MI.SSXFF AM", "HH.MI.SSXFF AM TZR", ".,", "$", "$", "USD",
	0, false, false, ORA_LONG_DATE_AMERICAN},
	/* the currency is left alone: not every encoding has the sign */
	{"CHINA", "DD-MON-RR", "DD-MON-RR HH.MI.SSXFF AM", "DD-MON-RR HH.MI.SSXFF AM TZR",
		"HH.MI.SSXFF AM", "HH.MI.SSXFF AM TZR", ".,", NULL, NULL, "CNY",
	0, false, false, ORA_LONG_DATE_NONE},
	{"GERMANY", "DD.MM.RR", "DD.MM.RR HH24:MI:SSXFF", "DD.MM.RR HH24:MI:SSXFF TZR",
		"HH24:MI:SSXFF", "HH24:MI:SSXFF TZR", ",.", EURO, "EUR", "EUR",
	'.', false, true, ORA_LONG_DATE_GERMAN},
	{"AUSTRIA", "DD.MM.RR", "DD.MM.RR HH24:MI:SSXFF", "DD.MM.RR HH24:MI:SSXFF TZR",
		"HH24:MI:SSXFF", "HH24:MI:SSXFF TZR", ",.", EURO, "EUR", "EUR",
	'.', false, true, ORA_LONG_DATE_GERMAN},
	{"SWITZERLAND", "DD.MM.RR", "DD.MM.RR HH24:MI:SSXFF", "DD.MM.RR HH24:MI:SSXFF TZR",
		"HH24:MI:SSXFF", "HH24:MI:SSXFF TZR", ".'", "SFr.", "SFr.", "CHF",
	'.', false, true, ORA_LONG_DATE_GERMAN},
	{"FRANCE", "DD/MM/RR", "DD/MM/RR HH24:MI:SSXFF", "DD/MM/RR HH24:MI:SSXFF TZR",
		"HH24:MI:SSXFF", "HH24:MI:SSXFF TZR", ", ", EURO, "EUR", "EUR",
	'/', false, true, ORA_LONG_DATE_FRENCH},
	{"BELGIUM", "DD/MM/RR", "DD/MM/RR HH24:MI:SSXFF", "DD/MM/RR HH24:MI:SSXFF TZR",
		"HH24:MI:SSXFF", "HH24:MI:SSXFF TZR", ",.", EURO, "EUR", "EUR",
	'/', true, true, ORA_LONG_DATE_FRENCH},
	{"LUXEMBOURG", "DD/MM/RR", "DD/MM/RR HH24:MI:SSXFF", "DD/MM/RR HH24:MI:SSXFF TZR",
		"HH24:MI:SSXFF", "HH24:MI:SSXFF TZR", ",.", EURO, "EUR", "EUR",
	'.', false, true, ORA_LONG_DATE_GERMAN},
	{"UNITED KINGDOM", "DD-MON-RR", "DD-MON-RR HH24.MI.SSXFF", "DD-MON-RR HH24.MI.SSXFF TZR",
		"HH24.MI.SSXFF", "HH24.MI.SSXFF TZR", ".,", POUND, "GBP", "GBP",
	'/', false, true, ORA_LONG_DATE_BRITISH},
};

static const struct
{
	const char *name;
	OraLanguage language;
}			languages[] = {
	{"AMERICAN", ORA_LANG_AMERICAN},
	{"ENGLISH", ORA_LANG_AMERICAN},
	{"GERMAN", ORA_LANG_GERMAN},
	{"FRENCH", ORA_LANG_FRENCH},
};

/* Names of months and days in UTF-8, where only letters in Latin-1 are allowed */
typedef struct DateNames
{
	const char *months[12];
	const char *short_months[12];
	const char *days[7];		/* from Sunday */
	const char *short_days[7];
} DateNames;

static const DateNames date_names[] = {
	[ORA_LANG_AMERICAN] = {
		{"January", "February", "March", "April", "May", "June", "July",
		"August", "September", "October", "November", "December"},
		{"Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct",
		"Nov", "Dec"},
		{"Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday",
		"Saturday"},
		{"Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"},
	},
	[ORA_LANG_GERMAN] = {
		{"Januar", "Februar", "M\xc3\xa4rz", "April", "Mai", "Juni", "Juli",
		"August", "September", "Oktober", "November", "Dezember"},
		{"Jan", "Feb", "Mrz", "Apr", "Mai", "Jun", "Jul", "Aug", "Sep", "Okt",
		"Nov", "Dez"},
		{"Sonntag", "Montag", "Dienstag", "Mittwoch", "Donnerstag", "Freitag",
		"Samstag"},
		{"So", "Mo", "Di", "Mi", "Do", "Fr", "Sa"},
	},
	[ORA_LANG_FRENCH] = {
		{"Janvier", "F\xc3\xa9vrier", "Mars", "Avril", "Mai", "Juin", "Juillet",
			"Ao\xc3\xbbt", "Septembre", "Octobre", "Novembre",
		"D\xc3\xa9" "cembre"},
		{"Janv.", "F\xc3\xa9vr.", "Mars", "Avr.", "Mai", "Juin", "Juil.",
		"Ao\xc3\xbbt", "Sept.", "Oct.", "Nov.", "D\xc3\xa9" "c."},
		{"Dimanche", "Lundi", "Mardi", "Mercredi", "Jeudi", "Vendredi",
		"Samedi"},
		{"Dim.", "Lun.", "Mar.", "Mer.", "Jeu.", "Ven.", "Sam."},
	},
};

const OraNls ora_nls_default = {
	'.', ',', ORA_LANG_AMERICAN, &territories[0], &territories[0], "$", "$"
};
const OraNls *ora_nls = &ora_nls_default;

/* settings */
char	   *nls_language = "AMERICAN";
char	   *nls_territory = "AMERICA";
char	   *nls_date_language = "AMERICAN";
char	   *nls_numeric_characters = ".,";
char	   *nls_currency = "$";
char	   *nls_iso_currency = "AMERICA";
char	   *nls_dual_currency = "$";
char	   *nls_sort = "BINARY";
char	   *nls_time_format = "HH.MI.SSXFF AM";
char	   *nls_time_tz_format = "HH.MI.SSXFF AM TZR";

/* Those of the session, where session_valid is false after a change */
static OraNls session_nls;
static OraSort session_sort;
static bool session_valid = false;

/*
 * Conversions are only changed if they can have another result.  These are
 * bits for the kinds of them.
 */
#define NLS_PLAIN_NUMBER	0x01	/* number without a format */
#define NLS_NUMBER			0x02	/* number with a format */
#define NLS_DATE			0x04	/* date or timestamp */
#define NLS_ORDER			0x08	/* order of strings */

static int	session_changes = 0;

/* State of a call of ora_nls_call() */
typedef struct NlsCall
{
	OraNls		nls;
	char	   *settings;		/* from the plan */
	FmgrInfo	target;			/* the function, or the type's output function */
	Oid			result_type;
	bool		to_string;		/* without a function: which direction? */
	FmgrInfo	input;			/* input function of the result's type */
	Oid			input_param;
} NlsCall;

static FuncExpr *make_nls_call(Oid target, Oid result_type, CoercionForm format,
							   Oid result_collation, Oid input_collation,
							   List *args, int location);


/* ----------
 * Names and values of settings
 * ----------
 */

const OraTerritory *
ora_find_territory(const char *name)
{
	for (int i = 0; i < lengthof(territories); i++)
	{
		if (pg_strcasecmp(name, territories[i].name) == 0)
			return &territories[i];
	}
	return NULL;
}

/* Returns the name as it is written in the table, or NULL */
const char *
ora_find_language(const char *name, OraLanguage *language)
{
	for (int i = 0; i < lengthof(languages); i++)
	{
		if (pg_strcasecmp(name, languages[i].name) == 0)
		{
			if (language)
				*language = languages[i].language;
			return languages[i].name;
		}
	}
	return NULL;
}

/* The currency in the encoding of the database, or NULL */
char *
ora_territory_currency(const OraTerritory *territory)
{
	const char *sign = territory->currency;
	int			encoding = GetDatabaseEncoding();
	Oid			proc;

	if (sign == NULL || pg_is_ascii(sign) ||
		encoding == PG_UTF8 || encoding == PG_SQL_ASCII)
		return sign ? pstrdup(sign) : NULL;

	proc = FindDefaultConversionProc(PG_UTF8, encoding);
	if (OidIsValid(proc))
	{
		int			len = strlen(sign);
		char		dest[MAX_CONVERSION_GROWTH * 4 + 1];

		if (pg_do_encoding_conversion_buf(proc, PG_UTF8, encoding,
										  (unsigned char *) unconstify(char *, sign), len,
										  (unsigned char *) dest, sizeof(dest),
										  true) == len)
			return pstrdup(dest);
	}
	return pstrdup(territory->ascii_currency);
}

/* Two different characters of one byte, that can't be part of a number */
bool
ora_valid_numeric_characters(const char *value)
{
	return strlen(value) == 2 && value[0] != value[1] &&
		!IS_HIGHBIT_SET(value[0]) && !IS_HIGHBIT_SET(value[1]) &&
		!isalnum((unsigned char) value[0]) && !isalnum((unsigned char) value[1]) &&
		strpbrk(value, "+-<>") == NULL;
}

/* Replace the value of a setting by its usual spelling */
static bool
set_canonical(char **newval, const char *name)
{
	char	   *copy;

	if (strcmp(*newval, name) == 0)
		return true;
	copy = guc_strdup(LOG, name);
	if (copy == NULL)
		return false;
	guc_free(*newval);
	*newval = copy;
	return true;
}

bool
check_nls_territory(char **newval, void **extra, GucSource source)
{
	const OraTerritory *territory = ora_find_territory(*newval);

	/* not yet known while the server starts */
	if (database_mode != DB_ORACLE)
		return true;
	if (territory == NULL)
	{
		GUC_check_errcode(ERRCODE_INVALID_PARAMETER_VALUE);
		GUC_check_errmsg("Cannot access NLS data files "
						 "or invalid environment specified");
		return false;
	}
	return set_canonical(newval, territory->name);
}

bool
check_nls_language(char **newval, void **extra, GucSource source)
{
	const char *name = ora_find_language(*newval, NULL);

	if (name == NULL)
	{
		GUC_check_errdetail("The supported values are AMERICAN, ENGLISH, GERMAN and FRENCH.");
		return false;
	}
	return set_canonical(newval, name);
}

bool
check_nls_sort(char **newval, void **extra, GucSource source)
{
	OraSort		sort;
	const char *name = ora_find_sort(*newval, &sort);

	if (name == NULL)
	{
		GUC_check_errdetail("The supported values are BINARY, GERMAN and FRENCH.");
		return false;
	}
	/* The encoding is not known while the server starts */
	if (sort != ORA_SORT_BINARY && OidIsValid(MyDatabaseId) && !ora_sort_supported())
	{
		GUC_check_errdetail("The encoding %s of the database only allows BINARY.",
							GetDatabaseEncodingName());
		return false;
	}
	return set_canonical(newval, name);
}

bool
check_nls_numeric_characters(char **newval, void **extra, GucSource source)
{
	if (ora_valid_numeric_characters(*newval))
		return true;
	GUC_check_errdetail("These must be the decimal character and the group separator, two different characters that are not letters, digits or one of + - < >.");
	return false;
}

bool
check_nls_currency(char **newval, void **extra, GucSource source)
{
	if (database_mode != DB_ORACLE)
		return true;
	if (strlen(*newval) > 255)
	{
		GUC_check_errcode(ERRCODE_STRING_DATA_RIGHT_TRUNCATION);
		GUC_check_errmsg("parameter value longer than 255 characters");
		return false;
	}
	if (isdigit((unsigned char) **newval))
	{
		GUC_check_errcode(ERRCODE_INVALID_PARAMETER_VALUE);
		GUC_check_errmsg("Cannot access NLS data files "
						 "or invalid environment specified");
		return false;
	}
	return true;
}

/*
 * A setting has changed.  Plans have the old one, and so have constants that
 * were made from strings.
 */
static void
settings_changed(void)
{
	session_valid = false;
	ResetPlanCache();
}

#define NLS_ASSIGN_HOOK(setting) \
void \
assign_ ## setting(const char *newval, void *extra) \
{ \
	if (setting == NULL || newval == NULL || strcmp(setting, newval) != 0) \
		settings_changed(); \
}

NLS_ASSIGN_HOOK(nls_territory)
NLS_ASSIGN_HOOK(nls_date_language)
NLS_ASSIGN_HOOK(nls_numeric_characters)
NLS_ASSIGN_HOOK(nls_currency)
NLS_ASSIGN_HOOK(nls_iso_currency)
NLS_ASSIGN_HOOK(nls_dual_currency)
NLS_ASSIGN_HOOK(nls_sort)
NLS_ASSIGN_HOOK(nls_date_format)
NLS_ASSIGN_HOOK(nls_timestamp_format)
NLS_ASSIGN_HOOK(nls_timestamp_tz_format)

static const OraNls *
session_settings(void)
{
	if (!session_valid)
	{
		OraNls	   *nls = &session_nls;

		nls->decimal = nls_numeric_characters[0];
		nls->group = nls_numeric_characters[1];
		nls->language = ORA_LANG_AMERICAN;
		(void) ora_find_language(nls_date_language, &nls->language);
		nls->territory = ora_find_territory(nls_territory);
		if (nls->territory == NULL)
			nls->territory = &territories[0];
		nls->iso_currency = ora_find_territory(nls_iso_currency);
		if (nls->iso_currency == NULL)
			nls->iso_currency = &territories[0];
		nls->currency = nls_currency;
		nls->dual_currency = nls_dual_currency;

		session_changes = 0;
		if (nls->decimal != '.')
			session_changes |= NLS_PLAIN_NUMBER | NLS_NUMBER | NLS_DATE;
		if (nls->group != ',' ||
			nls->iso_currency != &territories[0] ||
			strcmp(nls->currency, "$") != 0 ||
			strcmp(nls->dual_currency, "$") != 0)
			session_changes |= NLS_NUMBER;
		if (nls->language != ORA_LANG_AMERICAN ||
			nls->territory->week_starts_monday ||
			nls->territory->date_separator != 0 ||
			nls->territory->long_date != ORA_LONG_DATE_AMERICAN)
			session_changes |= NLS_DATE;

		session_sort = ORA_SORT_BINARY;
		if (ora_sort_supported())
			(void) ora_find_sort(nls_sort, &session_sort);
		if (session_sort != ORA_SORT_BINARY)
			session_changes |= NLS_ORDER;
		session_valid = true;
	}
	return &session_nls;
}

/* The order of strings in the queries of this session */
OraSort
ora_session_sort(void)
{
	(void) session_settings();
	return session_sort;
}

/* Do the queries of this session need other conversions than the default? */
bool
ora_nls_in_use(void)
{
	if (compatible_db != ORA_PARSER || creating_extension)
		return false;
	(void) session_settings();
	return session_changes != 0;
}


/* ----------
 * Parts of conversions.  These use ora_nls.
 * ----------
 */

/* Change the case of a name; its letters are in ASCII or Latin-1 */
static void
change_case(char *name, char letters)
{
	bool		first = true;

	for (char *p = name; *p; p++)
	{
		bool		upper = letters == 'U' || (letters == 'I' && first);

		if ((unsigned char) *p == 0xc3)
		{
			/* the second byte of a letter is 80..9e, or a0..be if it's small */
			p++;
			if (upper)
				*p &= ~0x20;
			else
				*p |= 0x20;
		}
		else
			*p = upper ? pg_ascii_toupper(*p) : pg_ascii_tolower(*p);
		first = false;
	}
}

/* Number of characters */
static int
utf8_length(const char *str)
{
	int			result = 0;

	for (; *str; str++)
	{
		if (((unsigned char) *str & 0xc0) != 0x80)
			result++;
	}
	return result;
}

static char *
make_name(const char *const *names, int count, int index, char letters, bool fill)
{
	StringInfoData buf;
	char	   *result;

	initStringInfo(&buf);
	appendStringInfoString(&buf, names[index]);
	change_case(buf.data, letters);
	if (fill)
	{
		int			width = 0;

		for (int i = 0; i < count; i++)
			width = Max(width, utf8_length(names[i]));
		appendStringInfoSpaces(&buf, width - utf8_length(buf.data));
	}
	result = pg_any_to_server(buf.data, buf.len, PG_UTF8);
	return result;
}

/*
 * The name of a month, from 1, or of a day, from 0 for Sunday.  "letters" is U
 * for upper case, L for lower case, and I if only the first letter is large.
 * With "fill" it gets the width of the longest one.
 */
char *
ora_nls_month_name(int month, bool abbreviated, char letters, bool fill)
{
	const DateNames *names = &date_names[ora_nls->language];

	return make_name(abbreviated ? names->short_months : names->months, 12,
					 month - 1, letters, fill);
}

char *
ora_nls_day_name(int day, bool abbreviated, char letters, bool fill)
{
	const DateNames *names = &date_names[ora_nls->language];

	return make_name(abbreviated ? names->short_days : names->days, 7,
					 day, letters, fill);
}

/*
 * Does the string start with one of the names?  Returns its number from 0, or
 * -1.  *len is set to the length in the string.
 */
static int
match_name(const char *const *names, int count, const char *str, size_t *len)
{
	char	   *utf8 = pg_server_to_any(str, strlen(str), PG_UTF8);

	for (int i = 0; i < count; i++)
	{
		size_t		namelen = strlen(names[i]);
		char	   *name;
		char	   *start;
		bool		found;

		if (strlen(utf8) < namelen)
			continue;
		name = pstrdup(names[i]);
		start = pnstrdup(utf8, namelen);
		if (pg_encoding_verifymbstr(PG_UTF8, start, namelen) != namelen)
			continue;
		change_case(name, 'U');
		change_case(start, 'U');
		found = strcmp(name, start) == 0;
		pfree(name);
		pfree(start);
		if (found)
		{
			int			nchars = utf8_length(names[i]);
			const char *p = str;

			while (nchars-- > 0)
				p += pg_mblen_cstr(p);
			*len = p - str;
			return i;
		}
	}
	*len = 0;
	return -1;
}

/* Full or abbreviated names */
int
ora_nls_match_month(const char *str, size_t *len)
{
	const DateNames *names = &date_names[ora_nls->language];
	int			result = match_name(names->months, 12, str, len);

	return result >= 0 ? result : match_name(names->short_months, 12, str, len);
}

int
ora_nls_match_day(const char *str, size_t *len)
{
	const DateNames *names = &date_names[ora_nls->language];
	int			result = match_name(names->days, 7, str, len);

	return result >= 0 ? result : match_name(names->short_days, 7, str, len);
}

/*
 * Make the input of a type's input function from a number with the decimal
 * character of ora_nls.  Group separators are not allowed without a format.
 */
char *
ora_nls_number_in(const char *str)
{
	char	   *result = pstrdup(str);

	if (ora_nls->decimal != '.')
	{
		for (char *p = result; *p; p++)
		{
			if (*p == '.')
				ereport(ERROR,
						(errcode(ERRCODE_INVALID_TEXT_REPRESENTATION),
						 errmsg("ORA-01722: invalid number")));
			if (*p == ora_nls->decimal)
				*p = '.';
		}
	}
	return result;
}

/* The reverse, which changes the string */
char *
ora_nls_number_out(char *str)
{
	char	   *p;

	if (ora_nls->decimal != '.' && (p = strchr(str, '.')) != NULL)
		*p = ora_nls->decimal;
	return str;
}

/*
 * Read the argument nlsparam of TO_CHAR and the like, for example
 * NLS_NUMERIC_CHARACTERS = ',.' NLS_CURRENCY = 'text' for numbers, and
 * NLS_DATE_LANGUAGE = GERMAN for dates.  What isn't there is taken from ora_nls.
 */
void
ora_nls_parse_param(const char *param, bool is_number, OraNls *result)
{
	const char *p = param;

	*result = *ora_nls;
	for (;;)
	{
		const char *start;
		char	   *name;
		StringInfoData value;

		while (isspace((unsigned char) *p))
			p++;
		if (*p == '\0')
			return;

		start = p;
		while (isalnum((unsigned char) *p) || *p == '_')
			p++;
		name = pnstrdup(start, p - start);
		while (isspace((unsigned char) *p))
			p++;
		if (*p++ != '=')
			break;
		while (isspace((unsigned char) *p))
			p++;

		initStringInfo(&value);
		if (*p == '\'')
		{
			for (p++; *p != '\0'; p++)
			{
				if (*p == '\'' && *++p != '\'')
					break;
				appendStringInfoChar(&value, *p);
			}
		}
		else
		{
			while (*p != '\0' && !isspace((unsigned char) *p))
				appendStringInfoChar(&value, *p++);
		}

		if (is_number && pg_strcasecmp(name, "nls_numeric_characters") == 0 &&
			ora_valid_numeric_characters(value.data))
		{
			result->decimal = value.data[0];
			result->group = value.data[1];
		}
		else if (is_number && pg_strcasecmp(name, "nls_currency") == 0)
			result->currency = value.data;
		else if (is_number && pg_strcasecmp(name, "nls_dual_currency") == 0)
			result->dual_currency = value.data;
		else if (is_number && pg_strcasecmp(name, "nls_iso_currency") == 0)
		{
			result->iso_currency = ora_find_territory(value.data);
			if (result->iso_currency == NULL)
				ereport(ERROR,
						(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
						 errmsg("value \"%s\" of %s is not supported",
								value.data, "NLS_ISO_CURRENCY")));
		}
		else if (!is_number && pg_strcasecmp(name, "nls_date_language") == 0)
		{
			if (ora_find_language(value.data, &result->language) == NULL)
				ereport(ERROR,
						(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
						 errmsg("value \"%s\" of %s is not supported",
								value.data, "NLS_DATE_LANGUAGE")));
		}
		else
			break;
	}

	ereport(ERROR,
			(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
			 errmsg("ORA-12702: invalid NLS parameter string used in SQL function")));
}


/*
 * Call a function for a date, whose third argument is nlsparam, with what this
 * says.  The function must not look at it itself.
 */
Datum
ora_nls_date_call(FunctionCallInfo fcinfo, PGFunction function)
{
	const OraNls *save = ora_nls;
	OraNls		nls;
	Datum		result = (Datum) 0;

	ora_nls_parse_param(text_to_cstring(PG_GETARG_TEXT_PP(2)), false, &nls);
	ora_nls = &nls;
	PG_TRY();
	{
		result = function(fcinfo);
	}
	PG_FINALLY();
	{
		ora_nls = save;
	}
	PG_END_TRY();
	return result;
}


/* ----------
 * Conversions with other settings than the default
 * ----------
 */

static bool
is_number_type(Oid type)
{
	return type == NUMBEROID || type == NUMERICOID ||
		type == FLOAT4OID || type == FLOAT8OID ||
		type == BINARY_FLOATOID || type == BINARY_DOUBLEOID;
}

/* Does the conversion of this type from and to strings depend on settings? */
bool
ora_nls_converts(Oid type)
{
	return is_number_type(type) || type == ORADATEOID ||
		type == ORATIMESTAMPOID || type == ORATIMESTAMPTZOID ||
		type == ORATIMESTAMPLTZOID;
}

static bool
is_string_type(Oid type)
{
	return type == UNKNOWNOID || TypeCategory(type) == TYPCATEGORY_STRING;
}

/* Call an input function with "nls" */
static Datum
call_input(const OraNls *nls, FmgrInfo *flinfo, Oid type, Oid ioparam,
		   char *str, int32 typmod)
{
	const OraNls *save = ora_nls;
	Datum		result;

	ora_nls = nls;
	PG_TRY();
	{
		if (str != NULL && is_number_type(type))
			str = ora_nls_number_in(str);
		result = InputFunctionCall(flinfo, str, ioparam, typmod);
	}
	PG_FINALLY();
	{
		ora_nls = save;
	}
	PG_END_TRY();
	return result;
}

/* Make a constant of a string literal, with the settings of the session */
Datum
ora_nls_input(Oid type, char *str, int32 typmod)
{
	Oid			input;
	Oid			ioparam;
	FmgrInfo	flinfo;

	getTypeInputInfo(type, &input, &ioparam);
	fmgr_info(input, &flinfo);
	return call_input(session_settings(), &flinfo, type, ioparam, str, typmod);
}

/*
 * ora_convert_literal(literal, null of the type)
 *
 * The parser makes a call of this function for a literal that can't be converted
 * to the type of an expression, but may never be reached; see
 * coerce_literal_later.  It is volatile so that the planner doesn't execute it.
 */
Datum
ora_convert_literal(PG_FUNCTION_ARGS)
{
	Oid			type = get_fn_expr_argtype(fcinfo->flinfo, 1);
	char	   *literal;
	Oid			input;
	Oid			ioparam;

	if (!OidIsValid(type))
		elog(ERROR, "could not determine data type of the literal");
	if (PG_ARGISNULL(0))
		PG_RETURN_NULL();
	literal = text_to_cstring(PG_GETARG_TEXT_PP(0));
	if (ora_nls_converts(type) && ora_nls_in_use())
		PG_RETURN_DATUM(ora_nls_input(type, literal, -1));
	getTypeInputInfo(type, &input, &ioparam);
	PG_RETURN_DATUM(OidInputFunctionCall(input, literal, ioparam, -1));
}

/* Settings as a string for the plan, and back */
static char *
write_settings(const OraNls *nls)
{
	return psprintf("%c%c%d,%d,%d,%d,%s%s", nls->decimal, nls->group,
					(int) nls->language, (int) (nls->territory - territories),
					(int) (nls->iso_currency - territories),
					(int) strlen(nls->currency), nls->currency, nls->dual_currency);
}

static void
read_settings(char *str, OraNls *nls)
{
	int			language;
	int			territory;
	int			iso;
	int			len;
	int			pos = 0;

	if (strlen(str) < 2 ||
		sscanf(str + 2, "%d,%d,%d,%d,%n", &language, &territory, &iso, &len, &pos) != 4 ||
		pos == 0)
		elog(ERROR, "invalid NLS settings in a plan");
	nls->decimal = str[0];
	nls->group = str[1];
	nls->language = (OraLanguage) language;
	nls->territory = &territories[territory];
	nls->iso_currency = &territories[iso];
	nls->currency = pnstrdup(str + 2 + pos, len);
	nls->dual_currency = pstrdup(str + 2 + pos + len);
}

static NlsCall *
init_nls_call(FunctionCallInfo fcinfo)
{
	FuncExpr   *expr = (FuncExpr *) fcinfo->flinfo->fn_expr;
	NlsCall    *call;
	Const	   *target;
	Const	   *settings;
	MemoryContext oldcontext;

	/* Only ora_nls_apply() can make a call with these arguments */
	if (expr == NULL || !IsA(expr, FuncExpr) || PG_NARGS() < 3 ||
		list_length(expr->args) != PG_NARGS() ||
		!IsA(linitial(expr->args), Const) || !IsA(lsecond(expr->args), Const))
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("function %s cannot be called directly", "ora_nls_call")));
	target = linitial_node(Const, expr->args);
	settings = lsecond_node(Const, expr->args);

	oldcontext = MemoryContextSwitchTo(fcinfo->flinfo->fn_mcxt);
	call = palloc0_object(NlsCall);
	read_settings(TextDatumGetCString(settings->constvalue), &call->nls);
	call->result_type = getBaseType(expr->funcresulttype);

	if (OidIsValid(DatumGetObjectId(target->constvalue)))
	{
		Oid			funcid = DatumGetObjectId(target->constvalue);
		AclResult	aclresult;
		FuncExpr   *inner;

		aclresult = object_aclcheck(ProcedureRelationId, funcid, GetUserId(), ACL_EXECUTE);
		if (aclresult != ACLCHECK_OK)
			aclcheck_error(aclresult, OBJECT_FUNCTION, get_func_name(funcid));
		fmgr_info_cxt(funcid, &call->target, fcinfo->flinfo->fn_mcxt);
		inner = copyObject(expr);
		inner->funcid = funcid;
		inner->args = list_delete_first_n(inner->args, 2);
		fmgr_info_set_expr((Node *) inner, &call->target);
	}
	else
	{
		Oid			argtype = getBaseType(exprType(lthird(expr->args)));
		Oid			input;

		call->to_string = ora_nls_converts(argtype);
		if (call->to_string || argtype != UNKNOWNOID)
		{
			Oid			output;
			bool		isvarlena;

			getTypeOutputInfo(argtype, &output, &isvarlena);
			fmgr_info_cxt(output, &call->target, fcinfo->flinfo->fn_mcxt);
			/* It looks there for the precision of its argument */
			fmgr_info_set_expr(copyObject(ora_nls_original(expr)), &call->target);
		}
		getTypeInputInfo(call->result_type, &input, &call->input_param);
		fmgr_info_cxt(input, &call->input, fcinfo->flinfo->fn_mcxt);
	}
	MemoryContextSwitchTo(oldcontext);
	return call;
}

/*
 * ora_nls_call(function, settings, arguments ...)
 *
 * This calls the function with the settings.  If it is 0, there is one argument,
 * which is converted to the type of the result as CoerceViaIO does it.
 *
 * In the catalog, this has one argument of the type internal, so that users
 * can't call it.
 */
Datum
ora_nls_call(PG_FUNCTION_ARGS)
{
	NlsCall    *call = (NlsCall *) fcinfo->flinfo->fn_extra;
	const OraNls *save = ora_nls;
	Datum		result = (Datum) 0;
	char	   *str;

	if (call == NULL)
	{
		call = init_nls_call(fcinfo);
		fcinfo->flinfo->fn_extra = call;
	}

	if (!OidIsValid(call->input.fn_oid))
	{
		LOCAL_FCINFO(inner, FUNC_MAX_ARGS);

		InitFunctionCallInfoData(*inner, &call->target, PG_NARGS() - 2,
								 PG_GET_COLLATION(), NULL, NULL);
		for (int i = 2; i < PG_NARGS(); i++)
		{
			if (PG_ARGISNULL(i) && call->target.fn_strict)
				PG_RETURN_NULL();
			inner->args[i - 2] = fcinfo->args[i];
		}

		ora_nls = &call->nls;
		PG_TRY();
		{
			result = FunctionCallInvoke(inner);
		}
		PG_FINALLY();
		{
			ora_nls = save;
		}
		PG_END_TRY();
		if (inner->isnull)
			PG_RETURN_NULL();
		return result;
	}

	if (PG_ARGISNULL(2))
		PG_RETURN_NULL();

	if (!call->to_string)
	{
		str = OidIsValid(call->target.fn_oid) ?
			OutputFunctionCall(&call->target, PG_GETARG_DATUM(2)) : PG_GETARG_CSTRING(2);
		return call_input(&call->nls, &call->input, call->result_type,
						  call->input_param, str, -1);
	}

	ora_nls = &call->nls;
	PG_TRY();
	{
		str = OutputFunctionCall(&call->target, PG_GETARG_DATUM(2));
		if (is_number_type(getBaseType(get_fn_expr_argtype(fcinfo->flinfo, 2))))
			str = ora_nls_number_out(str);
	}
	PG_FINALLY();
	{
		ora_nls = save;
	}
	PG_END_TRY();
	return InputFunctionCall(&call->input, str, call->input_param, -1);
}


/* ----------
 * Changing a query
 * ----------
 */

static FuncExpr *
make_nls_call(Oid target, Oid result_type, CoercionForm format,
			  Oid result_collation, Oid input_collation, List *args, int location)
{
	char	   *settings = write_settings(session_settings());
	FuncExpr   *result;

	args = list_concat(list_make2(makeConst(OIDOID, -1, InvalidOid, sizeof(Oid),
											ObjectIdGetDatum(target), false, true),
								  makeConst(TEXTOID, -1, DEFAULT_COLLATION_OID, -1,
											CStringGetTextDatum(settings), false, false)),
					   args);
	result = makeFuncExpr(F_ORA_NLS_CALL, result_type, args, result_collation,
						  input_collation, format);
	result->location = location;
	return result;
}

/*
 * Is this one of the functions in the schema sys that depend on settings?  If
 * so, return the kinds of conversions that it does.
 */
static int
function_kind(Form_pg_proc proc)
{
	static const struct
	{
		const char *name;
		int			kind;
	}			functions[] = {
		{"to_number", NLS_NUMBER},
		{"to_binary_float", NLS_NUMBER},
		{"to_binary_double", NLS_NUMBER},
		{"to_date", NLS_DATE},
		{"to_timestamp", NLS_DATE},
		{"to_timestamp_tz", NLS_DATE},
		{"next_day", NLS_DATE},
		{"ora_to_number_or_default", NLS_NUMBER},
		{"ora_to_binary_float_or_default", NLS_NUMBER},
		{"ora_to_binary_double_or_default", NLS_NUMBER},
		{"ora_to_date_or_default", NLS_DATE},
		{"ora_to_timestamp_or_default", NLS_DATE},
		{"ora_to_timestamp_tz_or_default", NLS_DATE},
		{"ora_validate_conversion", NLS_NUMBER | NLS_DATE},
	};
	const char *name = NameStr(proc->proname);
	Oid			argtype;
	int			kind = 0;

	if (proc->oid == F_ORA_NUMBER_TO_TEXT || proc->oid == F_ORA_FLOAT4_TO_TEXT ||
		proc->oid == F_ORA_FLOAT8_TO_TEXT)
		return NLS_PLAIN_NUMBER;

	/* Those in SQL call one of the others */
	if (proc->pronamespace != PG_SYS_NAMESPACE ||
		proc->prolang != ClanguageId || proc->pronargs == 0)
		return 0;

	argtype = proc->proargtypes.values[0];
	if (strcmp(name, "nlssort") == 0)
		return proc->pronargs == 1 ? NLS_ORDER : 0;
	if (strcmp(name, "to_char") == 0)
	{
		if (ora_nls_converts(argtype))
			kind = is_number_type(argtype) ? NLS_NUMBER : NLS_DATE;
	}
	else if (strcmp(name, "trunc") == 0 || strcmp(name, "round") == 0)
	{
		/* the start of the week */
		if (proc->pronargs == 2 && argtype == ORADATEOID)
			kind = NLS_DATE;
	}
	else
	{
		for (int i = 0; i < lengthof(functions); i++)
		{
			if (strcmp(name, functions[i].name) == 0)
				kind = functions[i].kind;
		}
	}
	return kind == NLS_NUMBER && proc->pronargs == 1 ? NLS_PLAIN_NUMBER : kind;
}

static int
type_kind(Oid type)
{
	return is_number_type(type) ? NLS_PLAIN_NUMBER :
		ora_nls_converts(type) ? NLS_DATE : 0;
}

static Node *
apply_mutator(Node *node, void *context)
{
	if (node == NULL)
		return NULL;

	if (IsA(node, Query))
	{
		Query	   *query = query_tree_mutator((Query *) node, apply_mutator, context, 0);

		if ((session_changes & NLS_ORDER) != 0)
			query = ora_sort_query(query, session_sort);
		return (Node *) query;
	}

	if (IsA(node, Aggref) && (session_changes & NLS_ORDER) != 0)
	{
		node = expression_tree_mutator(node, apply_mutator, context);
		ora_sort_aggref((Aggref *) node, session_sort);
		return node;
	}

	if (IsA(node, WindowFunc) && (session_changes & NLS_ORDER) != 0)
	{
		node = expression_tree_mutator(node, apply_mutator, context);
		ora_sort_windowfunc((WindowFunc *) node, session_sort);
		return node;
	}

	if (IsA(node, OnConflictExpr))
	{
		/*
		 * The expressions that must be those of an index stay as they are.
		 * Simplify them now, as the planner changes the SQL functions that it
		 * inlines.
		 */
		OnConflictExpr *old = (OnConflictExpr *) node;
		OnConflictExpr *result;

		result = (OnConflictExpr *) expression_tree_mutator(node, apply_mutator, context);
		result->arbiterElems = (List *)
			eval_const_expressions(NULL, (Node *) copyObject(old->arbiterElems));
		result->arbiterWhere =
			eval_const_expressions(NULL, copyObject(old->arbiterWhere));
		return (Node *) result;
	}

	if (IsA(node, CoerceViaIO))
	{
		CoerceViaIO *result;
		Oid			from;
		Oid			to;

		result = (CoerceViaIO *) expression_tree_mutator(node, apply_mutator, context);
		from = getBaseType(exprType((Node *) result->arg));
		to = getBaseType(result->resulttype);
		if (((session_changes & type_kind(from)) != 0 && is_string_type(to)) ||
			((session_changes & type_kind(to)) != 0 && is_string_type(from)))
			return (Node *) make_nls_call(InvalidOid, result->resulttype,
										  result->coerceformat, result->resultcollid,
										  InvalidOid, list_make1(result->arg),
										  result->location);
		return (Node *) result;
	}

	if (IsA(node, FuncExpr) && ((FuncExpr *) node)->funcid != F_ORA_NLS_CALL &&
		FUNC_EXPR_FROM_PG_PROC(((FuncExpr *) node)->function_from))
	{
		FuncExpr   *expr = (FuncExpr *) node;
		FuncExpr   *result;
		HeapTuple	tup;
		int			kind;
		bool		replace;

		tup = SearchSysCache1(PROCOID, ObjectIdGetDatum(expr->funcid));
		if (!HeapTupleIsValid(tup))
			elog(ERROR, "cache lookup failed for function %u", expr->funcid);
		kind = function_kind((Form_pg_proc) GETSTRUCT(tup));
		replace = (session_changes & kind) != 0;

		/* A default value is part of the query, too */
		if (((Form_pg_proc) GETSTRUCT(tup))->pronargdefaults > 0)
		{
			expr = copyObject(expr);
			expr->args = expand_function_arguments(expr->args, false,
												   expr->funcresulttype, tup);
		}
		ReleaseSysCache(tup);

		result = (FuncExpr *) expression_tree_mutator((Node *) expr, apply_mutator, context);
		if (replace && kind == NLS_ORDER)
		{
			Node	   *key = ora_sort_key_expr(linitial(result->args), session_sort);

			return key ? key : (Node *) result;
		}
		if (replace)
			return (Node *) make_nls_call(result->funcid, result->funcresulttype,
										  result->funcformat, result->funccollid,
										  result->inputcollid, result->args,
										  result->location);
		return (Node *) result;
	}

	return expression_tree_mutator(node, apply_mutator, context);
}

/*
 * Replace the conversions in a query or an expression by those with the settings
 * of the session.  This must not be used for expressions that belong to a table,
 * such as those of an index.
 */
Node *
ora_nls_apply(Node *node)
{
	return ora_nls_in_use() ? apply_mutator(node, NULL) : node;
}

/* The expression that was replaced by this one, to show it */
Node *
ora_nls_original(FuncExpr *expr)
{
	Oid			target = DatumGetObjectId(linitial_node(Const, expr->args)->constvalue);
	CoerceViaIO *cast;

	if (OidIsValid(target))
	{
		FuncExpr   *result = makeNode(FuncExpr);

		*result = *expr;
		result->funcid = target;
		result->args = list_copy_tail(expr->args, 2);
		return (Node *) result;
	}

	cast = makeNode(CoerceViaIO);
	cast->arg = lthird(expr->args);
	cast->resulttype = expr->funcresulttype;
	cast->resultcollid = expr->funccollid;
	cast->coerceformat = expr->funcformat;
	cast->location = expr->location;
	return (Node *) cast;
}

/*
 * ora_nls_apply() for an expression that is executed without a query, such as an
 * argument of CALL.
 */
Expr *
ora_nls_prepare_expr(Expr *expr)
{
	List	   *relations;
	List	   *items;

	if (!ora_nls_in_use())
		return expr;
	return expression_planner_with_deps((Expr *) ora_nls_apply((Node *) expr),
										&relations, &items);
}

List *
ora_nls_prepare_exprs(List *exprs)
{
	List	   *result = NIL;

	if (!ora_nls_in_use())
		return exprs;
	foreach_ptr(Expr, expr, exprs)
		result = lappend(result, ora_nls_prepare_expr(expr));
	return result;
}
