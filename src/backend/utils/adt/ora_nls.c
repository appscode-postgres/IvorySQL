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
 * What the languages and territories stand for is in ora_nls_data.c, which is
 * generated.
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
#include "access/xact.h"
#include "catalog/catalog.h"
#include "catalog/namespace.h"
#include "catalog/pg_collation.h"
#include "catalog/pg_language.h"
#include "catalog/pg_namespace.h"
#include "catalog/pg_proc.h"
#include "catalog/pg_type.h"
#include "commands/extension.h"
#include "common/string.h"
#include "common/unicode_case.h"
#include "fmgr.h"
#include "mb/pg_wchar.h"
#include "miscadmin.h"
#include "nodes/makefuncs.h"
#include "nodes/nodeFuncs.h"
#include "optimizer/optimizer.h"
#include "parser/parse_coerce.h"
#include "parser/parse_func.h"
#include "replication/logicalworker.h"
#include "replication/walsender.h"
#include "utils/acl.h"
#include "utils/builtins.h"
#include "utils/datetime.h"
#include "utils/fmgroids.h"
#include "utils/guc.h"
#include "utils/guc_hooks.h"
#include "utils/lsyscache.h"
#include "utils/memutils.h"
#include "utils/ora_compatible.h"
#include "utils/ora_nls.h"
#include "utils/ora_timestamptz.h"
#include "utils/plancache.h"
#include "utils/syscache.h"
#include "utils/timestamp.h"

const OraNls ora_nls_default = {
	'.', ',', &ora_base_languages[0], &ora_base_territories[0], &ora_base_territories[0], "$", "$",
	ORA_GREGORIAN
};
const OraNls *ora_nls = &ora_nls_default;

/* settings */
char	   *nls_language = "AMERICAN";
char	   *nls_territory = "AMERICA";
char	   *nls_date_language = "AMERICAN";
int			nls_calendar = ORA_GREGORIAN;
char	   *nls_numeric_characters = ".,";
char	   *nls_currency = "$";
char	   *nls_iso_currency = "AMERICA";
char	   *nls_dual_currency = "$";
char	   *nls_sort = "BINARY";
int			nls_comp = ORA_COMP_BINARY;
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
#define NLS_CASE			0x20	/* capital and small letters */
#define NLS_COMPARE			0x10	/* comparisons of strings */

static int	session_changes = 0;

/* Names of a language or calendar in the encoding of the database */
#define MAX_NAMES	13

typedef enum LetterCase
{
	CASE_UPPER,
	CASE_INITIAL,				/* only the first letter of a word is large */
	CASE_LOWER,
} LetterCase;

typedef struct NameList
{
	int			count;
	int			width;			/* characters of the longest one */
	char	   *names[MAX_NAMES][CASE_LOWER + 1];
	int			nchars[MAX_NAMES];
	char32_t   *upper[MAX_NAMES];	/* to compare with */
} NameList;

/* Those of a calendar are a structure of their own */
typedef struct LanguageNames
{
	NameList	lists[ORA_NLS_NAME_KINDS];
	int			max_size;		/* bytes of the longest one, with blanks */
	const OraLanguage *language;
	OraCalendar calendar;
	struct LanguageNames *next;
} LanguageNames;

static LanguageNames *language_names = NULL;	/* the ones used so far */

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

/* States that don't exist any more.  Nothing can stand for them. */
static const OraNlsAlias former_territories[] = {
	{"CZECHOSLOVAKIA", "CZECH REPUBLIC, SLOVAKIA"},
	{"SERBIA AND MONTENEGRO", "SERBIA, MONTENEGRO"},
	{"YUGOSLAVIA", "BOSNIA AND HERZEGOVINA, CROATIA, MONTENEGRO, SERBIA, SLOVENIA"},
};

/* Which territories to use instead of an unknown one?  NULL if we don't know. */
const char *
ora_territory_hint(const char *name)
{
	for (int i = 0; i < lengthof(former_territories); i++)
	{
		if (pg_strcasecmp(name, former_territories[i].name) == 0)
			return former_territories[i].replacement;
	}
	return NULL;
}

/*
 * Characters that are usual in place of others that an encoding doesn't have.
 * They are replaced in this order until the encoding has all.
 */
static const struct
{
	char32_t	character;
	char32_t	replacement;
}			substitutes[] = {
	{0x02bc, 0x2019},			/* apostrophes, as in Ukrainian */
	{0x2019, '\''},
	{0x0218, 0x015e},			/* comma and cedilla in Romanian */
	{0x0219, 0x015f},
	{0x021a, 0x0162},
	{0x021b, 0x0163},
	{0x00a5, 0xffe5},			/* yen signs, narrow and wide */
	{0xffe5, 0x00a5},
	{0x060c, ','},				/* Arabic comma, in long dates */
};

/* Replace all places of a string */
static char *
replace_string(const char *str, const char *from, const char *to)
{
	StringInfoData result;
	const char *rest = str;
	const char *found;

	initStringInfo(&result);
	while ((found = strstr(rest, from)) != NULL)
	{
		appendBinaryStringInfo(&result, rest, found - rest);
		appendStringInfoString(&result, to);
		rest = found + strlen(from);
	}
	appendStringInfoString(&result, rest);
	return result.data;
}

/* Convert without substitutes; NULL if that isn't possible */
static char *
convert_from_utf8(const char *str, Oid proc)
{
	int			len = strlen(str);
	char	   *result = palloc(len * MAX_CONVERSION_GROWTH + 1);

	if (pg_do_encoding_conversion_buf(proc, PG_UTF8, GetDatabaseEncoding(),
									  (unsigned char *) unconstify(char *, str), len,
									  (unsigned char *) result,
									  len * MAX_CONVERSION_GROWTH + 1,
									  true) != len)
		return NULL;

	/* For EUC_TW, some characters are not what the server accepts itself */
	if (!pg_verify_mbstr(GetDatabaseEncoding(), result, strlen(result), true))
		return NULL;
	return result;
}

/*
 * Convert the beginning of a string from the encoding of the database to UTF-8,
 * at most this number of characters, and stop where that isn't possible.  In a
 * database with SQL_ASCII, our names are in UTF-8, so others can only match if
 * they are, too.  Sets *len to the length of what has been converted.
 */
static char *
convert_to_utf8(const char *str, int nchars, int *len)
{
	int			encoding = GetDatabaseEncoding();
	const char *end = str;
	unsigned char *result;
	Oid			proc;

	if (encoding == PG_SQL_ASCII)
		encoding = PG_UTF8;
	while (nchars-- > 0 && *end)
	{
		int			charlen = pg_encoding_mblen_or_incomplete(encoding, end, strlen(end));

		if (charlen > strlen(end) || !pg_verify_mbstr(encoding, end, charlen, true))
			break;
		end += charlen;
	}
	*len = end - str;
	if (encoding == PG_UTF8 || *len == 0)
		return pnstrdup(str, *len);

	proc = FindDefaultConversionProc(encoding, PG_UTF8);
	if (!OidIsValid(proc))
	{
		*len = 0;
		return pstrdup("");
	}
	result = palloc(*len * MAX_CONVERSION_GROWTH + 1);
	*len = pg_do_encoding_conversion_buf(proc, encoding, PG_UTF8,
										 (unsigned char *) pnstrdup(str, *len), *len,
										 result, *len * MAX_CONVERSION_GROWTH + 1,
										 true);
	return (char *) result;
}

/*
 * Convert a string from UTF-8 to the encoding of the database.  Returns NULL if
 * that doesn't have all the characters.  The number of characters stays the
 * same.
 */
char *
ora_nls_from_utf8(const char *str)
{
	int			encoding = GetDatabaseEncoding();
	char	   *result;
	Oid			proc;

	if (pg_is_ascii(str) || encoding == PG_UTF8 || encoding == PG_SQL_ASCII)
		return pstrdup(str);

	proc = FindDefaultConversionProc(PG_UTF8, encoding);
	if (!OidIsValid(proc))
		return NULL;
	result = convert_from_utf8(str, proc);

	for (int i = 0; result == NULL && i < lengthof(substitutes); i++)
	{
		char		character[MAX_MULTIBYTE_CHAR_LEN + 1] = {0};
		char		replacement[MAX_MULTIBYTE_CHAR_LEN + 1] = {0};

		unicode_to_utf8(substitutes[i].character, (unsigned char *) character);
		unicode_to_utf8(substitutes[i].replacement, (unsigned char *) replacement);
		if (strstr(str, character) != NULL)
		{
			str = replace_string(str, character, replacement);
			result = convert_from_utf8(str, proc);
		}
	}
	return result;
}

/*
 * A currency in the encoding of the database.  If that doesn't have the sign,
 * it is the code of ISO 4217.
 */
char *
ora_nls_currency(const char *currency, const OraTerritory *territory)
{
	char	   *result = ora_nls_from_utf8(currency);

	return result ? result : pstrdup(territory->iso_currency);
}

/*
 * Change the case of a character.  Everything is done one by one, so that a
 * name has the same number of characters in each case.
 */
static char32_t
change_case(const OraLanguage *language, char32_t c, LetterCase letters)
{
	if (language->dotless_i)
	{
		if (letters == CASE_LOWER)
		{
			if (c == 'I')
				return 0x0131;
			if (c == 0x0130)
				return 'i';
		}
		else
		{
			if (c == 'i')
				return 0x0130;
			if (c == 0x0131)
				return 'I';
		}
	}

	/*
	 * Georgian is written without capital letters.  Unicode has some for
	 * headlines, but no other encoding and few fonts do.
	 */
	if (c >= 0x10d0 && c <= 0x10ff)
		return c;

	return letters == CASE_LOWER ? unicode_lowercase_simple(c) :
		letters == CASE_INITIAL ? unicode_titlecase_simple(c) :
		unicode_uppercase_simple(c);
}

/* Returns false if the encoding doesn't have all characters */
static bool
load_name(const OraLanguage *language, const char *name, NameList *list, int index)
{
	const unsigned char *p;
	int			nchars = 0;
	int			len;
	char32_t   *chars = palloc_array(char32_t, strlen(name) + 1);

	for (p = (const unsigned char *) name; *p; p += pg_utf_mblen(p))
		chars[nchars++] = utf8_to_unicode(p);
	chars[nchars] = 0;

	/* as in INITCAP, each word begins with a capital letter */
	for (int letters = CASE_UPPER; letters <= CASE_LOWER; letters++)
	{
		unsigned char *buf = palloc0(nchars * MAX_MULTIBYTE_CHAR_LEN + 1);
		unsigned char *q = buf;

		for (int i = 0; i < nchars; i++)
		{
			LetterCase	how = letters;

			if (letters == CASE_INITIAL && i > 0 &&
				chars[i - 1] != ' ' && chars[i - 1] != '-')
				how = CASE_LOWER;
			unicode_to_utf8(change_case(language, chars[i], how), q);
			q += pg_utf_mblen(q);
		}
		list->names[index][letters] = ora_nls_from_utf8((char *) buf);
		if (list->names[index][letters] == NULL)
			return false;
	}

	/* to compare with, including substitutes that the encoding needed */
	name = convert_to_utf8(list->names[index][CASE_UPPER], nchars, &len);
	if (len != strlen(list->names[index][CASE_UPPER]))
		return false;
	nchars = 0;
	for (p = (const unsigned char *) name; *p; p += pg_utf_mblen(p))
		chars[nchars++] = change_case(language, utf8_to_unicode(p), CASE_UPPER);
	list->upper[index] = chars;
	list->nchars[index] = nchars;
	list->width = Max(list->width, nchars);
	return true;
}

/*
 * The names of a language or, without one, of a calendar, in the encoding of the
 * database.  NULL if that doesn't have all the characters.
 */
static const LanguageNames *
load_names(const OraLanguage *language, OraCalendar calendar)
{
	const OraCalendarInfo *info = &ora_calendars[calendar];
	MemoryContext context;
	MemoryContext oldcontext;
	LanguageNames *result;
	bool		ok = true;

	for (const LanguageNames *names = language_names; names; names = names->next)
	{
		if (names->language == language && names->calendar == calendar)
			return names;
	}

	context = AllocSetContextCreate(CurrentMemoryContext, "names of a language",
									ALLOCSET_SMALL_SIZES);
	oldcontext = MemoryContextSwitchTo(context);
	result = palloc0_object(LanguageNames);
	for (int kind = 0; ok && kind < ORA_NLS_NAME_KINDS; kind++)
	{
		NameList   *list = &result->lists[kind];
		const char *const *names = NULL;

		if (language == NULL)
		{
			if (kind == ORA_NLS_CALENDAR_ERA || kind == ORA_NLS_SHORT_CALENDAR_ERA)
			{
				names = kind == ORA_NLS_CALENDAR_ERA ? info->eras : info->short_eras;
				list->count = info->neras;
			}
			else if (info->own_months && kind <= ORA_NLS_SHORT_MONTH)
			{
				names = kind == ORA_NLS_SHORT_MONTH ? info->short_months : info->months;
				list->count = info->months[12] ? 13 : 12;
			}
		}
		else switch ((OraNlsNames) kind)
		{
			case ORA_NLS_MONTH:
				names = language->months;
				list->count = 12;
				break;
			case ORA_NLS_DATE_MONTH:
				names = language->date_months[0] ? language->date_months :
					language->months;
				list->count = 12;
				break;
			case ORA_NLS_SHORT_MONTH:
				names = language->short_months;
				list->count = 12;
				break;
			case ORA_NLS_DAY:
				names = language->days;
				list->count = 7;
				break;
			case ORA_NLS_SHORT_DAY:
				names = language->short_days;
				list->count = 7;
				break;
			case ORA_NLS_AMPM:
				names = language->ampm;
				list->count = 2;
				break;
			case ORA_NLS_ERA:
				names = language->era;
				list->count = 2;
				break;
			case ORA_NLS_CALENDAR_ERA:
			case ORA_NLS_SHORT_CALENDAR_ERA:
				break;
		}
		for (int i = 0; ok && i < list->count; i++)
		{
			ok = load_name(language ? language : &ora_base_languages[0],
						   names[i], list, i);
			for (int letters = CASE_UPPER; ok && letters <= CASE_LOWER; letters++)
				result->max_size = Max(result->max_size,
									   (int) strlen(list->names[i][letters]));
		}
		result->max_size += list->width;
	}
	MemoryContextSwitchTo(oldcontext);

	if (!ok)
	{
		MemoryContextDelete(context);
		return NULL;
	}
	MemoryContextSetParent(context, TopMemoryContext);
	result->language = language;
	result->calendar = calendar;
	result->next = language_names;
	language_names = result;
	return result;
}

/*
 * Does the encoding of the database have all characters for the names?  This
 * must be called in a transaction.
 */
bool
ora_language_fits_encoding(const OraLanguage *language)
{
	return language->english || load_names(language, ORA_GREGORIAN) != NULL;
}

static bool
calendar_fits_encoding(OraCalendar calendar)
{
	return calendar == ORA_GREGORIAN || load_names(NULL, calendar) != NULL;
}

/* All calendars, for a message */
const char *
ora_calendar_names(void)
{
	StringInfoData buf;

	initStringInfo(&buf);
	for (int i = 0; i < ORA_CALENDAR_COUNT; i++)
		appendStringInfo(&buf, "%s%s", i > 0 ? ", " : "", ora_calendars[i].name);
	return buf.data;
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
		if (ora_territory_hint(*newval))
			GUC_check_errhint("Use one of these: %s.", ora_territory_hint(*newval));
		else
			GUC_check_errdetail("The supported values are in the view \"%s\".",
								"V$NLS_VALID_VALUES");
		return false;
	}
	return set_canonical(newval, territory->name);
}

bool
check_nls_language(char **newval, void **extra, GucSource source)
{
	const OraLanguage *language = ora_find_language(*newval);

	if (language == NULL)
	{
		GUC_check_errdetail("The supported values are in the view \"%s\".",
							"V$NLS_VALID_VALUES");
		return false;
	}

	/*
	 * Find out now and not in the next query whether the names can be
	 * written.  That needs the catalogs.  If they aren't available yet, as
	 * for a value in the configuration file, the query has the error.
	 */
	if (IsTransactionState() && OidIsValid(MyDatabaseId) &&
		!ora_language_fits_encoding(language))
	{
		GUC_check_errcode(ERRCODE_UNTRANSLATABLE_CHARACTER);
		GUC_check_errdetail("The encoding \"%s\" of the database doesn't have all characters for the names of days and months.",
							GetDatabaseEncodingName());
		return false;
	}
	return set_canonical(newval, language->name);
}

bool
check_nls_sort(char **newval, void **extra, GucSource source)
{
	OraSort		sort;
	const char *name = ora_find_sort(*newval, &sort);

	if (name == NULL)
	{
		GUC_check_errdetail("The supported values are in the view \"%s\".",
							"V$NLS_VALID_VALUES");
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
check_nls_calendar(int *newval, void **extra, GucSource source)
{
	/* as for a language */
	if (IsTransactionState() && OidIsValid(MyDatabaseId) &&
		!calendar_fits_encoding(*newval))
	{
		GUC_check_errcode(ERRCODE_UNTRANSLATABLE_CHARACTER);
		GUC_check_errdetail("The encoding \"%s\" of the database doesn't have all characters for the names of this calendar.",
							GetDatabaseEncodingName());
		return false;
	}
	return true;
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
void
ora_nls_settings_changed(void)
{
	session_valid = false;
	ResetPlanCache();
}

#define NLS_ASSIGN_HOOK(setting) \
void \
assign_ ## setting(const char *newval, void *extra) \
{ \
	if (setting == NULL || newval == NULL || strcmp(setting, newval) != 0) \
		ora_nls_settings_changed(); \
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

void
assign_nls_calendar(int newval, void *extra)
{
	if (nls_calendar != newval)
		ora_nls_settings_changed();
}

void
assign_nls_comp(int newval, void *extra)
{
	if (nls_comp != newval)
		ora_nls_settings_changed();
}

/*
 * A setting has a name that is not in the tables.  It can come from the
 * configuration file, or have been in ora_nls.conf before.  Without Oracle mode
 * it doesn't matter.
 */
static void
check_known(const char *setting, const char *value)
{
	if (database_mode == DB_ORACLE)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("value \"%s\" of %s is not supported", value, setting),
				 errdetail("The supported values are in the view \"%s\".",
						   "V$NLS_VALID_VALUES")));
}

static const OraNls *
session_settings(void)
{
	if (!session_valid)
	{
		OraNls	   *nls = &session_nls;

		nls->decimal = nls_numeric_characters[0];
		nls->group = nls_numeric_characters[1];
		nls->language = ora_find_language(nls_date_language);
		if (nls->language == NULL)
		{
			check_known("NLS_DATE_LANGUAGE", nls_date_language);
			nls->language = &ora_base_languages[0];
		}
		nls->territory = ora_find_territory(nls_territory);
		if (nls->territory == NULL)
		{
			check_known("NLS_TERRITORY", nls_territory);
			nls->territory = &ora_base_territories[0];
		}
		nls->iso_currency = ora_find_territory(nls_iso_currency);
		if (nls->iso_currency == NULL)
		{
			check_known("NLS_ISO_CURRENCY", nls_iso_currency);
			nls->iso_currency = &ora_base_territories[0];
		}
		nls->currency = nls_currency;
		nls->dual_currency = nls_dual_currency;
		nls->calendar = nls_calendar;

		session_changes = 0;
		if (nls->decimal != '.')
			session_changes |= NLS_PLAIN_NUMBER | NLS_NUMBER | NLS_DATE;
		if (nls->group != ',' ||
			nls->iso_currency != &ora_base_territories[0] ||
			strcmp(nls->currency, "$") != 0 ||
			strcmp(nls->dual_currency, "$") != 0)
			session_changes |= NLS_NUMBER;
		if (!nls->language->english || nls->territory != &ora_base_territories[0] ||
			nls->calendar != ORA_GREGORIAN)
			session_changes |= NLS_DATE;

		session_sort = ORA_SORT_BINARY;
		if (ora_sort_supported())
			(void) ora_find_sort(nls_sort, &session_sort);
		if (session_sort != ORA_SORT_BINARY)
			session_changes |= NLS_ORDER;
		if (ora_sort_has_case_rules(session_sort))
			session_changes |= NLS_CASE;
		if (session_sort != ORA_SORT_BINARY && nls_comp == ORA_COMP_LINGUISTIC)
			session_changes |= NLS_COMPARE;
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

pg_noreturn static void
ora_language_error(const OraLanguage *language)
{
	ereport(ERROR,
			(errcode(ERRCODE_UNTRANSLATABLE_CHARACTER),
			 errmsg("the encoding \"%s\" of the database doesn't have all characters for the language \"%s\"",
					GetDatabaseEncodingName(), language->name)));
}

static const LanguageNames *
current_names(void)
{
	const LanguageNames *result = load_names(ora_nls->language, ORA_GREGORIAN);

	if (result == NULL)
		ora_language_error(ora_nls->language);
	return result;
}

static const LanguageNames *
current_calendar_names(void)
{
	const LanguageNames *result = load_names(NULL, ora_nls->calendar);

	if (result == NULL)
		ereport(ERROR,
				(errcode(ERRCODE_UNTRANSLATABLE_CHARACTER),
				 errmsg("the encoding \"%s\" of the database doesn't have all characters for the calendar \"%s\"",
						GetDatabaseEncodingName(),
						ora_calendars[ora_nls->calendar].name)));
	return result;
}

/* The names of the months can be those of the language or of the calendar */
static const NameList *
current_list(OraNlsNames kind)
{
	if (kind == ORA_NLS_CALENDAR_ERA || kind == ORA_NLS_SHORT_CALENDAR_ERA ||
		(kind <= ORA_NLS_SHORT_MONTH && ora_calendars[ora_nls->calendar].own_months))
		return &current_calendar_names()->lists[kind];
	return &current_names()->lists[kind];
}

/*
 * Write a name, and return where it ends.  "index" is from 0 for January, for
 * Sunday, for AM and for AD.  "letters" is U for upper case, L for lower case,
 * and I if only the first letter is large.  With "fill" it gets the width of the
 * longest one.
 */
char *
ora_nls_write_name(char *s, OraNlsNames kind, int index, char letters, bool fill)
{
	const NameList *list = current_list(kind);

	s = stpcpy(s, list->names[index][letters == 'U' ? CASE_UPPER :
									 letters == 'L' ? CASE_LOWER : CASE_INITIAL]);
	if (fill)
	{
		for (int i = list->nchars[index]; i < list->width; i++)
			*s++ = ' ';
		*s = '\0';
	}
	return s;
}

/* The space that a name can need, without the final zero */
int
ora_nls_max_name_size(void)
{
	int			result = current_names()->max_size;

	if (ora_nls->calendar != ORA_GREGORIAN)
		result = Max(result, current_calendar_names()->max_size);
	return result;
}

/*
 * Which is the longest name that the string starts with?  Returns its number
 * from 0, or -1.  If there is a longer one than *len characters, this is set to
 * its length.
 */
static int
match_list(const NameList *list, const char32_t *str, int *len)
{
	int			result = -1;

	for (int i = 0; i < list->count; i++)
	{
		if (list->nchars[i] > *len &&
			memcmp(str, list->upper[i], list->nchars[i] * sizeof(char32_t)) == 0)
		{
			result = i;
			*len = list->nchars[i];
		}
	}
	return result;
}

/*
 * Does the string start with one of the names of the one or two kinds?  Returns
 * its number from 0, or -1.  *len is set to the length in the string.
 */
static int
match_kinds(OraNlsNames kind1, OraNlsNames kind2, const char *str, size_t *len)
{
	const NameList *list1 = current_list(kind1);
	const NameList *list2 = current_list(kind2);
	int			width = Max(list1->width, list2->width);
	char32_t   *chars = palloc0_array(char32_t, width + 1);
	int			encoding = GetDatabaseEncoding();
	unsigned char *utf8;
	int			utf8_len;
	int			nchars = 0;
	int			result;
	int			other;

	/* a name can't be longer than this */
	utf8 = (unsigned char *) convert_to_utf8(str, width, &utf8_len);
	for (const unsigned char *p = utf8; *p && nchars < width; p += pg_utf_mblen(p))
		chars[nchars++] = change_case(ora_nls->language, utf8_to_unicode(p), CASE_UPPER);

	nchars = 0;
	result = match_list(list1, chars, &nchars);
	other = match_list(list2, chars, &nchars);
	if (other >= 0)
		result = other;

	*len = 0;
	if (encoding == PG_SQL_ASCII)
		encoding = PG_UTF8;
	while (nchars-- > 0)
		*len += pg_encoding_mblen(encoding, str + *len);
	pfree(chars);
	pfree(utf8);
	return result;
}

/* Full or abbreviated names */
int
ora_nls_match_month(const char *str, size_t *len)
{
	return match_kinds(ORA_NLS_MONTH, ORA_NLS_SHORT_MONTH, str, len);
}

int
ora_nls_match_day(const char *str, size_t *len)
{
	return match_kinds(ORA_NLS_DAY, ORA_NLS_SHORT_DAY, str, len);
}

int
ora_nls_match_name(OraNlsNames kind, const char *str, size_t *len)
{
	return match_kinds(kind, kind, str, len);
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
			result->language = ora_find_language(value.data);
			if (result->language == NULL)
				ereport(ERROR,
						(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
						 errmsg("value \"%s\" of %s is not supported",
								value.data, "NLS_DATE_LANGUAGE")));
			if (!ora_language_fits_encoding(result->language))
				ora_language_error(result->language);
		}
		else if (!is_number && pg_strcasecmp(name, "nls_calendar") == 0)
		{
			int			calendar;

			for (calendar = 0; calendar < ORA_CALENDAR_COUNT; calendar++)
			{
				if (pg_strcasecmp(value.data, ora_calendars[calendar].name) == 0)
					break;
			}
			if (calendar == ORA_CALENDAR_COUNT)
				ereport(ERROR,
						(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
						 errmsg("value \"%s\" of %s is not supported",
								value.data, "NLS_CALENDAR"),
						 errdetail("The supported values are: %s.",
								   ora_calendar_names())));
			result->calendar = calendar;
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


/*
 * The input and output functions of Oracle's types for dates have the format of
 * the session, such as NLS_DATE_FORMAT, and so they need its calendar: a year
 * doesn't show which one it is from.  Each begins with this:
 *
 *	if (ora_nls_io_calendar())
 *		return ora_nls_io_call(fcinfo, this function);
 *
 * Without other calendars, or if ora_nls_call() has set it already, there is
 * nothing to do.  A publisher doesn't tell the other side which calendar there
 * is, so it always uses the Gregorian one.
 */
bool
ora_nls_io_calendar(void)
{
	return nls_calendar != ORA_GREGORIAN && ora_nls == &ora_nls_default &&
		!am_walsender;
}

Datum
ora_nls_io_call(FunctionCallInfo fcinfo, PGFunction function)
{
	OraNls		nls = ora_nls_default;
	Datum		result = (Datum) 0;

	nls.calendar = nls_calendar;
	ora_nls = &nls;
	PG_TRY();
	{
		result = function(fcinfo);
	}
	PG_FINALLY();
	{
		ora_nls = &ora_nls_default;
	}
	PG_END_TRY();
	return result;
}


/* ----------
 * Values that come from or go to another server
 * ----------
 */

/*
 * postgres_fdw and the like can't use the formats of the session for the text
 * form of Oracle's types for dates, since the other server doesn't have them.
 * With this setting, which is internal and lasts only as long as such values are
 * converted, the input and output functions of these types ignore the formats and
 * the calendar and do what those of PostgreSQL's types do in the ISO style.
 * SET_TRANSMISSION_NLS_SQL gives a remote session in Oracle mode formats that fit
 * this.
 *
 * To change the NLS settings instead would be too expensive, as this makes all
 * plans invalid.
 *
 * TIMESTAMP WITH LOCAL TIME ZONE has no time zone in its text form.  It is that
 * of the session with "on", and GMT with "gmt".
 */
int			iso_datetime_io = ISO_DATETIME_OFF;

/* The caller must have begun a new nesting level for settings */
void
ora_set_iso_datetime_io(IsoDatetimeIO value)
{
	if (database_mode == DB_ORACLE && iso_datetime_io != value)
		(void) set_config_option("ivorysql.iso_datetime_io",
								 value == ISO_DATETIME_GMT ? "gmt" :
								 value == ISO_DATETIME_ON ? "on" : "off",
								 PGC_USERSET, PGC_S_SESSION,
								 GUC_ACTION_SAVE, true, 0, false);
}

/*
 * For the server's own use of expressions as text, which it writes and reads
 * again.  Settings of the session must not change them: its formats for dates can
 * leave out the time or the century, an empty string can become NULL, and numbers
 * with a floating point can lose digits.  This begins a new nesting level for
 * settings, which the caller ends with AtEOXact_GUC().  It does nothing in
 * databases that aren't in Oracle mode.
 */
int
ora_begin_exact_text(void)
{
	int			nestlevel = NewGUCNestLevel();

	if (database_mode == DB_ORACLE)
	{
		ora_set_iso_datetime_io(ISO_DATETIME_GMT);
		(void) set_config_option("ivorysql.enable_emptystring_to_NULL", "off",
								 PGC_USERSET, PGC_S_SESSION,
								 GUC_ACTION_SAVE, true, 0, false);
		(void) set_config_option("extra_float_digits", "1",
								 PGC_USERSET, PGC_S_SESSION,
								 GUC_ACTION_SAVE, true, 0, false);
	}
	return nestlevel;
}

static pg_tz *
iso_time_zone(void)
{
	pg_tz	   *gmt;

	if (iso_datetime_io != ISO_DATETIME_GMT)
		return session_timezone;
	gmt = pg_tzset("GMT");
	return gmt ? gmt : session_timezone;
}

/*
 * The input functions.  The result hasn't been rounded to the precision of the
 * column yet.
 */
Timestamp
ora_iso_timestamp_in(const char *str, Oid type)
{
	Timestamp	result;
	struct pg_tm tm;
	fsec_t		fsec;
	size_t		digits;
	bool		bc = false;

	/* The text of an invalid view can also have years as SYYYY writes them. */
	if (*str == ' ')
		str++;
	else if (*str == '-' && isdigit((unsigned char) str[1]))
	{
		bc = true;
		str++;
	}
	digits = strspn(str, "0123456789");

	/*
	 * A date in another format must not become a wrong one.  The functions below
	 * read many.
	 */
	if (strcmp(str, "infinity") != 0 && strcmp(str, "-infinity") != 0 &&
		(digits < 4 || str[digits] != '-' ||
		 strspn(str + digits + 1, "0123456789") != 2 || str[digits + 3] != '-'))
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_DATETIME_FORMAT),
				 errmsg("date \"%s\" from another server is not in the ISO format", str)));
	if (bc)
		str = psprintf("%s BC", str);

	if (type == ORATIMESTAMPTZOID)
		result = DatumGetTimestampTz(DirectFunctionCall3(timestamptz_in,
														 CStringGetDatum(str),
														 ObjectIdGetDatum(InvalidOid),
														 Int32GetDatum(-1)));
	else if (type == ORATIMESTAMPLTZOID && strpbrk(str + digits + 4, "+-") != NULL)
	{
		/* TIMESTAMP WITH TIME ZONE there */
		result = DatumGetTimestampTz(DirectFunctionCall3(timestamptz_in,
														 CStringGetDatum(str),
														 ObjectIdGetDatum(InvalidOid),
														 Int32GetDatum(-1)));
	}
	else
		result = DatumGetTimestamp(DirectFunctionCall3(timestamp_in,
													   CStringGetDatum(str),
													   ObjectIdGetDatum(InvalidOid),
													   Int32GetDatum(-1)));
	if (TIMESTAMP_NOT_FINITE(result))
		return result;

	/* the years that Oracle's types have */
	if (timestamp2tm(result, NULL, &tm, &fsec, NULL, NULL) != 0 ||
		tm.tm_year > 9999 || tm.tm_year < -4712)
		ereport(ERROR,
				(errcode(ERRCODE_DATETIME_VALUE_OUT_OF_RANGE),
				 errmsg("ORA-01841: (full) year must be between -4713 and +9999, and not be 0")));

	if (type == ORATIMESTAMPLTZOID && strpbrk(str + digits + 4, "+-") == NULL)
	{
		int			tz = ora_tm_offset(&tm, iso_time_zone());

		if (tm2timestamp(&tm, fsec, &tz, &result) != 0)
			ereport(ERROR,
					(errcode(ERRCODE_DATETIME_VALUE_OUT_OF_RANGE),
					 errmsg("timestamp out of range")));
	}
	else if (type == ORADATEOID && fsec != 0)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_DATETIME_FORMAT),
				 errmsg("ORA-01830: date format picture ends before converting entire input string"),
				 errdetail("DATE has no fractional seconds, but the value is \"%s\".", str)));
	return result;
}

/*
 * The output functions.  Unlike those of PostgreSQL's types, they always write all
 * digits of the seconds, since a format with FF6 and BC needs them.
 */
char *
ora_iso_timestamp_out(Timestamp timestamp, Oid type)
{
	char		buf[MAXDATELEN + 1];
	struct pg_tm tm;
	fsec_t		fsec;
	int			tz;
	pg_tz	   *zone = NULL;
	int			year;
	int			len;

	if (TIMESTAMP_NOT_FINITE(timestamp))
	{
		EncodeSpecialTimestamp(timestamp, buf);
		return pstrdup(buf);
	}

	if (type == ORATIMESTAMPLTZOID)
		zone = iso_time_zone();
	if ((zone ? ora_timestamp2tm(timestamp, &tz, &tm, &fsec, NULL, zone) :
		 timestamp2tm(timestamp, NULL, &tm, &fsec, NULL, NULL)) != 0)
		ereport(ERROR,
				(errcode(ERRCODE_DATETIME_VALUE_OUT_OF_RANGE),
				 errmsg("timestamp out of range")));
	year = tm.tm_year > 0 ? tm.tm_year : 1 - tm.tm_year;
	len = snprintf(buf, sizeof(buf), "%04d-%02d-%02d %02d:%02d:%02d",
				   year, tm.tm_mon, tm.tm_mday, tm.tm_hour, tm.tm_min, tm.tm_sec);
	if (type != ORADATEOID)
		len += snprintf(buf + len, sizeof(buf) - len, ".%06d", (int) fsec);
	if (tm.tm_year <= 0)
		snprintf(buf + len, sizeof(buf) - len, " BC");
	return pstrdup(buf);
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
	int			language = 0;
	int			territory = 0;
	int			iso = 0;

	while (ora_get_language(language) != nls->language)
		language++;
	while (ora_get_territory(territory) != nls->territory)
		territory++;
	while (ora_get_territory(iso) != nls->iso_currency)
		iso++;
	return psprintf("%c%c%u,%d,%d,%d,%d,%d,%s%s", nls->decimal, nls->group,
					ora_nls_file_version, language, territory, iso, nls->calendar,
					(int) strlen(nls->currency), nls->currency, nls->dual_currency);
}

static void
read_settings(char *str, OraNls *nls)
{
	unsigned int version;
	int			language;
	int			territory;
	int			iso;
	int			calendar;
	int			len;
	int			pos = 0;

	if (strlen(str) < 2 ||
		sscanf(str + 2, "%u,%d,%d,%d,%d,%d,%n", &version, &language, &territory, &iso,
			   &calendar, &len, &pos) != 6 ||
		pos == 0 || calendar < 0 || calendar >= ORA_CALENDAR_COUNT)
		elog(ERROR, "invalid NLS settings in a plan");

	/* A query that is still running, or a worker for it that starts now */
	if (version != ora_nls_file_version)
		ereport(ERROR,
				(errcode(ERRCODE_OBJECT_NOT_IN_PREREQUISITE_STATE),
				 errmsg("the file \"%s\" has changed while the query was running",
						"ora_nls.conf"),
				 errhint("Run the query again.")));
	nls->decimal = str[0];
	nls->group = str[1];
	nls->language = ora_get_language(language);
	nls->territory = ora_get_territory(territory);
	nls->iso_currency = ora_get_territory(iso);
	nls->calendar = calendar;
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

	if (proc->pronamespace == PG_SYS_NAMESPACE && proc->pronargs == 1 &&
		(strcmp(name, "nls_upper") == 0 || strcmp(name, "nls_lower") == 0 ||
		 strcmp(name, "nls_initcap") == 0))
		return NLS_CASE;

	/* Those in SQL call one of the others */
	if (proc->pronamespace != PG_SYS_NAMESPACE ||
		proc->prolang != ClanguageId || proc->pronargs == 0)
		return 0;

	argtype = proc->proargtypes.values[0];
	if (strcmp(name, "nlssort") == 0 || strcmp(name, "_nlssort_char") == 0)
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

/* Give NLS_UPPER, NLS_LOWER and NLS_INITCAP with one argument the sort */
static Node *
use_case_rules(FuncExpr *expr)
{
	static const Oid argtypes[] = {TEXTOID, TEXTOID};
	char	   *name = get_func_name(expr->funcid);
	Oid			funcid = LookupFuncName(list_make2(makeString("sys"), makeString(name)),
										lengthof(argtypes), argtypes, false);

	expr->funcid = funcid;
	expr->args = lappend(expr->args,
						 makeConst(TEXTOID, -1, DEFAULT_COLLATION_OID, -1,
								   CStringGetTextDatum(psprintf("NLS_SORT=%s", nls_sort)),
								   false, false));
	return (Node *) expr;
}

static Node *apply_mutator(Node *node, void *context);

/*
 * Change a query where NLS_SORT decides which strings are equal.
 *
 * The views of the system keep their own meaning.  So do policies for the rows
 * of a table and views with security_barrier: the session of a user must not
 * decide which rows these let through.
 */
static Query *
apply_to_query(Query *query, OraCompareContext *context)
{
	OraCompareContext inner = *context;
	OraCompareContext binary;
	List	   *rtable = NIL;
	Query	   *result;

	inner.queries = lcons(query, context->queries);
	binary = inner;
	binary.linguistic = false;
	binary.fixed = true;

	result = query_tree_mutator(query, apply_mutator, &inner, QTW_IGNORE_RANGE_TABLE);
	foreach_node(RangeTblEntry, rte, query->rtable)
	{
		bool		is_binary = false;
		RangeTblEntry *newrte = makeNode(RangeTblEntry);

		if (rte->rtekind == RTE_SUBQUERY && OidIsValid(rte->relid))
			is_binary = rte->security_barrier ||
				ora_is_system_schema(get_rel_namespace(rte->relid));

		*newrte = *rte;
		newrte->securityQuals = NIL;
		newrte = linitial(range_table_mutator(list_make1(newrte), apply_mutator,
											  is_binary ? &binary : &inner, 0));
		newrte->securityQuals = (List *) apply_mutator((Node *) rte->securityQuals, &binary);
		rtable = lappend(rtable, newrte);
	}
	result->rtable = rtable;
	if (context->linguistic)
		ora_group_query(result, context->sort);
	return result;
}

static Node *
apply_mutator(Node *node, void *context)
{
	OraCompareContext *compare = (OraCompareContext *) context;

	if (node == NULL)
		return NULL;

	if (IsA(node, Query))
	{
		Query	   *query;

		if ((session_changes & NLS_ORDER) != 0 && !compare->fixed)
			query = apply_to_query((Query *) node, compare);
		else
			query = query_tree_mutator((Query *) node, apply_mutator, context, 0);

		if ((session_changes & NLS_ORDER) != 0)
			query = ora_sort_query(query, session_sort, compare->fixed);
		return (Node *) query;
	}

	if (IsA(node, WithCheckOption) && !compare->fixed &&
		((WithCheckOption *) node)->kind != WCO_VIEW_CHECK &&
		((WithCheckOption *) node)->kind != WCO_VIEW_CONFLICT_CHECK)
	{
		/* A policy for rows, see apply_to_query() */
		OraCompareContext binary = *compare;

		binary.linguistic = false;
		binary.fixed = true;
		return expression_tree_mutator(node, apply_mutator, &binary);
	}

	if (IsA(node, Aggref) && (session_changes & NLS_ORDER) != 0)
	{
		node = expression_tree_mutator(node, apply_mutator, context);
		if (compare->linguistic)
			node = ora_compare_expr(node, compare);
		ora_sort_aggref(castNode(Aggref, IsA(node, RelabelType) ?
								 ((RelabelType *) node)->arg : (Expr *) node), session_sort);
		return node;
	}

	if (IsA(node, WindowFunc) && (session_changes & NLS_ORDER) != 0)
	{
		node = expression_tree_mutator(node, apply_mutator, context);
		ora_sort_windowfunc((WindowFunc *) node, session_sort, compare->fixed);
		return compare->linguistic ? ora_compare_expr(node, compare) : node;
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
		if (replace && kind == NLS_CASE)
			return compare->fixed ? (Node *) result : use_case_rules(result);
		if (replace)
			return (Node *) make_nls_call(result->funcid, result->funcresulttype,
										  result->funcformat, result->funccollid,
										  result->inputcollid, result->args,
										  result->location);
		if ((session_changes & NLS_ORDER) != 0 && !compare->fixed)
			ora_sort_regexp(result, session_sort);
		return compare->linguistic ? ora_compare_expr((Node *) result, compare) :
			(Node *) result;
	}

	node = expression_tree_mutator(node, apply_mutator, context);
	return compare->linguistic ? ora_compare_expr(node, compare) : node;
}

/*
 * Replace the conversions in a query or an expression by those with the settings
 * of the session.  This must not be used for expressions that belong to a table,
 * such as those of an index.
 *
 * If "binary" is true, this is a query of the server itself, where NLS_SORT
 * doesn't decide which strings are equal, whatever NLS_COMP is.
 */
Node *
ora_nls_apply(Node *node, bool binary)
{
	OraCompareContext context = {0};

	if (!ora_nls_in_use())
		return node;
	context.sort = session_sort;
	context.fixed = binary || am_walsender || IsLogicalWorker();
	context.linguistic = !context.fixed && (session_changes & NLS_COMPARE) != 0;
	return apply_mutator(node, &context);
}

/*
 * The schemas whose views and functions don't depend on NLS_COMP
 */
bool
ora_is_system_schema(Oid namespace)
{
	return namespace == PG_SYS_NAMESPACE || IsCatalogNamespace(namespace) ||
		namespace == get_namespace_oid("information_schema", true);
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
	return expression_planner_with_deps((Expr *) ora_nls_apply((Node *) expr, false),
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
