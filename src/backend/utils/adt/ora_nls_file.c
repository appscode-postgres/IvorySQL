/*-------------------------------------------------------------------------
 *
 * ora_nls_file.c
 *	  The languages and territories of Oracle that the server knows
 *
 * These are the ones in ora_nls_data.c, changed by the file ora_nls.conf in the
 * data directory.  That is for sites whose programs rely on other values.
 *
 * The postmaster reads the file when it starts and when the configuration is
 * reloaded, and the other processes read it again after a reload.  If there is
 * an error in it, the whole file is ignored and the values stay as they were.
 * So it never keeps the server from starting.
 *
 * Portions Copyright (c) 2026-2027, IvorySQL Global Development Team
 *
 * IDENTIFICATION
 *	  src/backend/utils/adt/ora_nls_file.c
 *
 *-------------------------------------------------------------------------
 */
#include "postgres.h"

#include <ctype.h>
#include <unistd.h>

#include "common/hashfn.h"
#include "mb/pg_wchar.h"
#include "miscadmin.h"
#include "storage/fd.h"
#include "utils/formatting.h"
#include "utils/guc.h"
#include "utils/memutils.h"
#include "utils/ora_compatible.h"
#include "utils/ora_nls.h"

#define NLS_FILE		"ora_nls.conf"
#define MAX_FILE_SIZE	(1024 * 1024)
#define MAX_NAME_LENGTH	63		/* of a language or territory */
#define MAX_VALUE_LENGTH 255	/* as for the settings */
#define MAX_COLUMNS		5

typedef struct FieldInfo
{
	const char *name;
	size_t		offset;
	int			count;			/* of strings */
} FieldInfo;

#define LANGUAGE_FIELD(field, count) \
	{#field, offsetof(OraLanguage, field), count}
#define TERRITORY_FIELD(field) \
	{#field, offsetof(OraTerritory, field), 1}

/* In the order of OraLanguageField */
static const FieldInfo language_fields[] = {
	LANGUAGE_FIELD(abbreviation, 1),
	LANGUAGE_FIELD(default_sort, 1),
	LANGUAGE_FIELD(default_territory, 1),
	LANGUAGE_FIELD(months, 12),
	LANGUAGE_FIELD(date_months, 12),
	LANGUAGE_FIELD(short_months, 12),
	LANGUAGE_FIELD(days, 7),
	LANGUAGE_FIELD(short_days, 7),
	LANGUAGE_FIELD(ampm, 2),
	LANGUAGE_FIELD(era, 2),
};

/* In the order of OraTerritoryField */
static const FieldInfo territory_fields[] = {
	TERRITORY_FIELD(date_format),
	TERRITORY_FIELD(timestamp_format),
	TERRITORY_FIELD(time_format),
	TERRITORY_FIELD(numeric_characters),
	TERRITORY_FIELD(currency),
	TERRITORY_FIELD(dual_currency),
	TERRITORY_FIELD(iso_currency),
	TERRITORY_FIELD(short_date),
	TERRITORY_FIELD(long_date),
	TERRITORY_FIELD(short_time),
	{"first_day", 0, 0},		/* the only number */
};

StaticAssertDecl(lengthof(language_fields) == ORA_LANGUAGE_ERA + 1,
				 "array length mismatch");
StaticAssertDecl(lengthof(territory_fields) == ORA_TERRITORY_FIRST_DAY + 1,
				 "array length mismatch");

#define STRINGS(entry, field) ((const char **) ((char *) (entry) + (field)->offset))

/* One set of values.  It is never freed, since calls keep pointers to it. */
typedef struct NlsTables
{
	const OraLanguage **languages;
	int			nlanguages;
	const OraTerritory **territories;
	int			nterritories;
} NlsTables;

static NlsTables *current_tables = NULL;
static char *current_text = NULL;	/* of the file, NULL if there is none */

uint32		ora_nls_file_version = 0;

/* State while reading the file */
typedef struct NlsFile
{
	NlsTables  *tables;
	int		   *language_lines; /* bits for the fields that it has set */
	int		   *territory_lines;
	int			line;
	int			elevel;
	bool		failed;
} NlsFile;

static NlsTables *
built_in_tables(int extra)
{
	NlsTables  *tables = palloc_object(NlsTables);

	tables->languages = palloc_array(const OraLanguage *, ora_base_language_count + extra);
	for (int i = 0; i < ora_base_language_count; i++)
		tables->languages[i] = &ora_base_languages[i];
	tables->nlanguages = ora_base_language_count;

	tables->territories = palloc_array(const OraTerritory *, ora_base_territory_count + extra);
	for (int i = 0; i < ora_base_territory_count; i++)
		tables->territories[i] = &ora_base_territories[i];
	tables->nterritories = ora_base_territory_count;
	return tables;
}

static const char *
current_name(const char *name, const OraNlsAlias *aliases, int count)
{
	for (int i = 0; i < count; i++)
	{
		if (pg_strcasecmp(name, aliases[i].name) == 0)
			return aliases[i].replacement;
	}
	return name;
}

static int
find_language(const NlsTables *tables, const char *name)
{
	name = current_name(name, ora_language_aliases, ora_language_alias_count);
	for (int i = 0; i < tables->nlanguages; i++)
	{
		if (pg_strcasecmp(name, tables->languages[i]->name) == 0)
			return i;
	}
	return -1;
}

static int
find_territory(const NlsTables *tables, const char *name)
{
	name = current_name(name, ora_territory_aliases, ora_territory_alias_count);
	for (int i = 0; i < tables->nterritories; i++)
	{
		if (pg_strcasecmp(name, tables->territories[i]->name) == 0)
			return i;
	}
	return -1;
}


/* ----------
 * Reading the file
 * ----------
 */

static void file_error(NlsFile *file, const char *fmt,...) pg_attribute_printf(2, 3);

static void
file_error(NlsFile *file, const char *fmt,...)
{
	char		message[1024];
	va_list		args;

	va_start(args, fmt);
	vsnprintf(message, sizeof(message), fmt, args);
	va_end(args);
	ereport(file->elevel,
			(errcode(ERRCODE_CONFIG_FILE_ERROR),
			 errmsg("error in file \"%s\" line %d: %s",
					NLS_FILE, file->line, message)));
	file->failed = true;
}

/* Remove blanks at both ends, in place */
static char *
trim(char *str)
{
	char	   *end;

	while (*str == ' ' || *str == '\t')
		str++;
	end = str + strlen(str);
	while (end > str && (end[-1] == ' ' || end[-1] == '\t' || end[-1] == '\r'))
		end--;
	*end = '\0';
	return str;
}

/* Get an entry that can be changed */
static OraLanguage *
own_language(NlsTables *tables, int index)
{
	OraLanguage *language;

	if (tables->languages[index]->local != 0)
		return unconstify(OraLanguage *, tables->languages[index]);
	language = palloc_object(OraLanguage);
	*language = *tables->languages[index];
	tables->languages[index] = language;
	return language;
}

static OraTerritory *
own_territory(NlsTables *tables, int index)
{
	OraTerritory *territory;

	if (tables->territories[index]->local != 0)
		return unconstify(OraTerritory *, tables->territories[index]);
	territory = palloc_object(OraTerritory);
	*territory = *tables->territories[index];
	tables->territories[index] = territory;
	return territory;
}

/* The name of a new language or territory.  Changed to upper case. */
static bool
check_new_name(NlsFile *file, char *name)
{
	if (*name == '\0' || strlen(name) > MAX_NAME_LENGTH || isdigit((unsigned char) *name))
	{
		file_error(file, "invalid name \"%s\"", name);
		return false;
	}
	for (char *p = name; *p; p++)
	{
		if (IS_HIGHBIT_SET(*p) || (!isalnum((unsigned char) *p) && *p != ' '))
		{
			file_error(file, "invalid name \"%s\"", name);
			return false;
		}
		*p = pg_ascii_toupper((unsigned char) *p);
	}
	return true;
}

static void
add_language(NlsFile *file, char **columns)
{
	NlsTables  *tables = file->tables;
	OraLanguage *language;
	int			base;

	if (!check_new_name(file, columns[0]))
		return;
	if (find_language(tables, columns[0]) >= 0)
	{
		file_error(file, "language \"%s\" exists already", columns[0]);
		return;
	}
	base = find_language(tables, columns[4]);
	if (base < 0)
	{
		file_error(file, "unknown language \"%s\"", columns[4]);
		return;
	}
	if (find_territory(tables, columns[3]) < 0)
	{
		file_error(file, "unknown territory \"%s\"", columns[3]);
		return;
	}
	if (*columns[1] == '\0' || *columns[2] == '\0')
	{
		file_error(file, "a language needs an abbreviation and a sort");
		return;
	}
	language = palloc_object(OraLanguage);
	*language = *tables->languages[base];
	language->name = pstrdup(columns[0]);
	language->abbreviation = pstrdup(columns[1]);
	language->default_sort = pstrdup(columns[2]);
	language->default_territory = pstrdup(columns[3]);
	language->local = (1 << lengthof(language_fields)) - 1;
	tables->languages[tables->nlanguages++] = language;
}

static void
add_territory(NlsFile *file, char **columns)
{
	NlsTables  *tables = file->tables;
	OraTerritory *territory;
	int			base;

	if (!check_new_name(file, columns[0]))
		return;
	if (find_territory(tables, columns[0]) >= 0)
	{
		file_error(file, "territory \"%s\" exists already", columns[0]);
		return;
	}
	base = find_territory(tables, columns[1]);
	if (base < 0)
	{
		file_error(file, "unknown territory \"%s\"", columns[1]);
		return;
	}
	territory = palloc_object(OraTerritory);
	*territory = *tables->territories[base];
	territory->name = pstrdup(columns[0]);
	territory->local = (1 << lengthof(territory_fields)) - 1;
	tables->territories[tables->nterritories++] = territory;
}

static void
change_names(NlsFile *file, char **columns)
{
	NlsTables  *tables = file->tables;
	int			index = find_language(tables, columns[0]);
	const FieldInfo *field = NULL;
	OraLanguage *language;
	char	   *names[12];
	int			count = 0;
	int			bit;

	if (index < 0)
	{
		file_error(file, "unknown language \"%s\"", columns[0]);
		return;
	}
	for (int i = ORA_LANGUAGE_MONTHS; i < lengthof(language_fields); i++)
	{
		if (strcmp(columns[1], language_fields[i].name) == 0)
			field = &language_fields[i];
	}
	if (field == NULL)
	{
		file_error(file, "unknown field \"%s\"", columns[1]);
		return;
	}

	for (char *p = columns[2]; p != NULL;)
	{
		char	   *next = strchr(p, ',');

		if (next)
			*next++ = '\0';
		p = trim(p);
		if (*p == '\0' || strlen(p) > MAX_VALUE_LENGTH)
		{
			file_error(file, "a name is empty or too long");
			return;
		}
		for (int i = 0; i < Min(count, lengthof(names)); i++)
		{
			if (strcmp(names[i], p) == 0)
			{
				file_error(file, "the name \"%s\" is there twice", p);
				return;
			}
		}
		if (count < lengthof(names))
			names[count] = p;
		count++;
		p = next;
	}
	if (count != field->count)
	{
		file_error(file, "field \"%s\" needs %d names, and not %d",
				   field->name, field->count, count);
		return;
	}

	bit = 1 << (field - language_fields);
	if (file->language_lines[index] & bit)
	{
		file_error(file, "field \"%s\" of \"%s\" is there twice",
				   field->name, tables->languages[index]->name);
		return;
	}
	file->language_lines[index] |= bit;

	language = own_language(tables, index);
	for (int i = 0; i < count; i++)
		STRINGS(language, field)[i] = pstrdup(names[i]);
	language->local |= bit;
	language->english = false;

	/* Without a line for them, the names in a long date are the same */
	if (field == &language_fields[ORA_LANGUAGE_MONTHS] &&
		!(file->language_lines[index] & (1 << ORA_LANGUAGE_DATE_MONTHS)))
	{
		memset(language->date_months, 0, sizeof(language->date_months));
		language->local |= 1 << ORA_LANGUAGE_DATE_MONTHS;
	}
}

/* Is this a format that can be set as NLS_DATE_FORMAT and the like? */
static bool
check_format(NlsFile *file, const char *format)
{
	MemoryContext oldcontext = CurrentMemoryContext;
	int			save_compatible_db = compatible_db;
	volatile bool ok = true;

	PG_TRY();
	{
		compatible_db = ORA_PARSER;
		ora_check_datetime_format(format);
	}
	PG_CATCH();
	{
		ErrorData  *edata;

		MemoryContextSwitchTo(oldcontext);
		edata = CopyErrorData();
		FlushErrorState();
		file_error(file, "%s", edata->message);
		FreeErrorData(edata);
		ok = false;
	}
	PG_END_TRY();
	compatible_db = save_compatible_db;
	return ok;
}

/* Is this one for ora_write_date()? */
static bool
check_pattern(NlsFile *file, const char *pattern)
{
	for (const char *p = strchr(pattern, '%'); p; p = strchr(p + 2, '%'))
	{
		if (p[1] == '\0' || strchr(ORA_DATE_PATTERN_FIELDS, p[1]) == NULL)
		{
			file_error(file, "invalid field \"%%%.1s\"", p + 1);
			return false;
		}
	}
	return true;
}

static void
change_format(NlsFile *file, char **columns)
{
	NlsTables  *tables = file->tables;
	int			index = find_territory(tables, columns[0]);
	char	   *value = columns[2];
	size_t		len = strlen(value);
	OraTerritory *territory;
	int			field;
	bool		ok = true;

	if (index < 0)
	{
		file_error(file, "unknown territory \"%s\"", columns[0]);
		return;
	}
	for (field = 0; field < lengthof(territory_fields); field++)
	{
		if (strcmp(columns[1], territory_fields[field].name) == 0)
			break;
	}
	if (len >= 2 && value[0] == '"' && value[len - 1] == '"')
	{
		value[len - 1] = '\0';
		value++;
	}
	if (*value == '\0' || strlen(value) > MAX_VALUE_LENGTH)
	{
		file_error(file, "a value is empty or too long");
		return;
	}

	switch ((OraTerritoryField) field)
	{
		case ORA_TERRITORY_DATE_FORMAT:
		case ORA_TERRITORY_TIMESTAMP_FORMAT:
		case ORA_TERRITORY_TIME_FORMAT:
			ok = check_format(file, value);
			break;
		case ORA_TERRITORY_NUMERIC_CHARACTERS:
			ok = ora_valid_numeric_characters(value);
			break;
		case ORA_TERRITORY_CURRENCY:
		case ORA_TERRITORY_DUAL_CURRENCY:
			ok = !isdigit((unsigned char) *value);
			break;
		case ORA_TERRITORY_ISO_CURRENCY:
			ok = strlen(value) == 3 && strspn(value, "ABCDEFGHIJKLMNOPQRSTUVWXYZ") == 3;
			break;
		case ORA_TERRITORY_SHORT_DATE:
		case ORA_TERRITORY_LONG_DATE:
		case ORA_TERRITORY_SHORT_TIME:
			ok = check_pattern(file, value);
			break;
		case ORA_TERRITORY_FIRST_DAY:
			ok = value[0] >= '0' && value[0] <= '6' && value[1] == '\0';
			break;
		default:
			file_error(file, "unknown field \"%s\"", columns[1]);
			return;
	}
	if (!ok)
	{
		if (!file->failed)
			file_error(file, "invalid value \"%s\" of %s", value, columns[1]);
		return;
	}

	if (file->territory_lines[index] & (1 << field))
	{
		file_error(file, "field \"%s\" of \"%s\" is there twice",
				   columns[1], tables->territories[index]->name);
		return;
	}
	file->territory_lines[index] |= 1 << field;

	territory = own_territory(tables, index);
	if (field == ORA_TERRITORY_FIRST_DAY)
		territory->first_day = value[0] - '0';
	else
		*STRINGS(territory, &territory_fields[field]) = pstrdup(value);
	territory->local |= 1 << field;
}

static const struct
{
	const char *name;
	int			ncolumns;
	int			pass;
	void		(*read_line) (NlsFile *file, char **columns);
}			sections[] = {
	{"[territories]", 2, 1, add_territory},
	{"[languages]", 5, 2, add_language},
	{"[names]", 3, 3, change_names},
	{"[formats]", 3, 3, change_format},
};

/* Read the sections that belong to this pass, and check the others */
static void
parse_lines(NlsFile *file, const char *text, int pass)
{
	char	   *line = pstrdup(text);
	int			section = -1;

	file->line = 0;
	while (line != NULL && !file->failed)
	{
		char	   *next = strchr(line, '\n');
		char	   *columns[MAX_COLUMNS];
		int			ncolumns = 0;

		if (next)
			*next++ = '\0';
		file->line++;
		if (file->line == 1 && strncmp(line, "\xef\xbb\xbf", 3) == 0)
			line += 3;			/* some editors put this there */

		if (!pg_verify_mbstr(PG_UTF8, line, strlen(line), true))
		{
			file_error(file, "this is not text in UTF-8");
			break;
		}
		line = trim(line);
		if (*line == '[')
		{
			for (section = 0; section < lengthof(sections); section++)
			{
				if (strcmp(line, sections[section].name) == 0)
					break;
			}
			if (section == lengthof(sections))
				file_error(file, "unknown section \"%s\"", line);
		}
		else if (*line != '\0' && *line != '#')
		{
			if (section < 0)
			{
				file_error(file, "there is no section");
				break;
			}
			for (char *p = line; p != NULL; ncolumns++)
			{
				char	   *end = strchr(p, '|');

				if (end)
					*end++ = '\0';
				if (ncolumns < MAX_COLUMNS)
					columns[ncolumns] = trim(p);
				p = end;
			}
			if (ncolumns != sections[section].ncolumns)
				file_error(file, "a line of the section %s has %d columns, and not %d",
						   sections[section].name, sections[section].ncolumns, ncolumns);
			else if (sections[section].pass == pass)
				sections[section].read_line(file, columns);
		}
		line = next;
	}
}

/*
 * Returns NULL after an error, which has been reported then.
 *
 * The result doesn't depend on the order of the lines.  New territories come
 * first, as a new language can have one of these.  Then both can be changed
 * anywhere.  They begin with the built-in values of another one, not with changed
 * ones.  If that one is new, too, it must be on a line before.
 */
static NlsTables *
parse_file(const char *text, int elevel)
{
	NlsFile		file;
	int			nlines = 1;

	for (const char *p = text; *p; p++)
	{
		if (*p == '\n')
			nlines++;
	}
	file.tables = built_in_tables(nlines);
	file.language_lines = palloc0_array(int, ora_base_language_count + nlines);
	file.territory_lines = palloc0_array(int, ora_base_territory_count + nlines);
	file.elevel = elevel;
	file.failed = false;

	for (int pass = 1; pass <= 3 && !file.failed; pass++)
		parse_lines(&file, text, pass);
	return file.failed ? NULL : file.tables;
}

/*
 * Read the whole file.  Returns false if that fails, and sets *text to NULL if
 * there is no file.
 */
static bool
read_text(char **text, int elevel)
{
	char		path[MAXPGPATH];
	FILE	   *file;
	size_t		len;

	*text = NULL;
	snprintf(path, sizeof(path), "%s/%s", DataDir, NLS_FILE);
	file = AllocateFile(path, "r");
	if (file == NULL)
	{
		if (errno == ENOENT)
			return true;
		ereport(elevel,
				(errcode_for_file_access(),
				 errmsg("could not open file \"%s\": %m", NLS_FILE)));
		return false;
	}
	*text = palloc(MAX_FILE_SIZE + 1);
	len = fread(*text, 1, MAX_FILE_SIZE + 1, file);
	if (ferror(file))
	{
		ereport(elevel,
				(errcode_for_file_access(),
				 errmsg("could not read file \"%s\": %m", NLS_FILE)));
		FreeFile(file);
		return false;
	}
	FreeFile(file);
	if (len > MAX_FILE_SIZE || memchr(*text, '\0', len) != NULL)
	{
		ereport(elevel,
				(errcode(ERRCODE_CONFIG_FILE_ERROR),
				 errmsg("file \"%s\" is too large or not a text file", NLS_FILE)));
		return false;
	}
	(*text)[len] = '\0';
	return true;
}

/* Read the file, at the start of the server or after a reload */
void
ora_nls_read_file(void)
{
	/* as for the other configuration files, one process complains */
	int			elevel = IsUnderPostmaster ? DEBUG2 : LOG;
	MemoryContext context;
	MemoryContext oldcontext;
	NlsTables  *tables = NULL;
	char	   *text;

	if (database_mode != DB_ORACLE || DataDir == NULL)
		return;

	context = AllocSetContextCreate(CurrentMemoryContext, "ora_nls.conf",
									ALLOCSET_SMALL_SIZES);
	oldcontext = MemoryContextSwitchTo(context);
	if (read_text(&text, elevel) &&
		(current_tables == NULL || (text == NULL) != (current_text == NULL) ||
		 (text != NULL && strcmp(text, current_text) != 0)))
	{
		tables = text ? parse_file(text, elevel) : built_in_tables(0);
		if (tables == NULL)
			ereport(elevel,
					(errmsg("file \"%s\" is ignored because of the error", NLS_FILE)));
	}
	MemoryContextSwitchTo(oldcontext);

	if (tables == NULL)
	{
		MemoryContextDelete(context);
		return;
	}
	MemoryContextSetParent(context, TopMemoryContext);
	current_tables = tables;
	current_text = text;
	ora_nls_file_version = text ? hash_bytes((unsigned char *) text, strlen(text)) : 0;
	ora_nls_settings_changed();
}


/* ----------
 * Access to the values
 * ----------
 */

static const NlsTables *
get_tables(void)
{
	if (current_tables == NULL)
	{
		MemoryContext oldcontext;

		/* without a postmaster, and where that can't pass it on */
		ora_nls_read_file();
		if (current_tables != NULL)
			return current_tables;

		/* not in Oracle mode, or an error */
		oldcontext = MemoryContextSwitchTo(TopMemoryContext);
		current_tables = built_in_tables(0);
		MemoryContextSwitchTo(oldcontext);
	}
	return current_tables;
}

int
ora_language_count(void)
{
	return get_tables()->nlanguages;
}

int
ora_territory_count(void)
{
	return get_tables()->nterritories;
}

const OraLanguage *
ora_get_language(int index)
{
	const NlsTables *tables = get_tables();

	if (index < 0 || index >= tables->nlanguages)
		elog(ERROR, "invalid number of a language: %d", index);
	return tables->languages[index];
}

const OraTerritory *
ora_get_territory(int index)
{
	const NlsTables *tables = get_tables();

	if (index < 0 || index >= tables->nterritories)
		elog(ERROR, "invalid number of a territory: %d", index);
	return tables->territories[index];
}

const OraLanguage *
ora_find_language(const char *name)
{
	const NlsTables *tables = get_tables();
	int			index = find_language(tables, name);

	return index < 0 ? NULL : tables->languages[index];
}

const OraTerritory *
ora_find_territory(const char *name)
{
	const NlsTables *tables = get_tables();
	int			index = find_territory(tables, name);

	return index < 0 ? NULL : tables->territories[index];
}

/* Where does a value come from? */
static const char *
value_source(int field, int documented, int chosen, int local)
{
	int			bit = 1 << field;

	return (local & bit) ? "LOCAL FILE" : (documented & bit) ? "DOCUMENTED" :
		(chosen & bit) ? "IVORYSQL" : "CLDR";
}

/*
 * Get a field of a language.  Returns false if there is none with this number.
 * *value is in UTF-8, and NULL if the language doesn't have the field.
 */
bool
ora_language_field(const OraLanguage *language, int field, const char **name,
				   char **value, const char **source)
{
	StringInfoData buf;
	const char **strings;

	if (field >= lengthof(language_fields))
		return false;
	*name = language_fields[field].name;
	*source = value_source(field, language->documented, language->chosen,
						   language->local);
	strings = STRINGS(language, &language_fields[field]);
	if (strings[0] == NULL)
	{
		*value = NULL;
		return true;
	}
	initStringInfo(&buf);
	for (int i = 0; i < language_fields[field].count; i++)
		appendStringInfo(&buf, "%s%s", i > 0 ? ", " : "", strings[i]);
	*value = buf.data;
	return true;
}

/* The same for a territory */
bool
ora_territory_field(const OraTerritory *territory, int field, const char **name,
					char **value, const char **source)
{
	if (field >= lengthof(territory_fields))
		return false;
	*name = territory_fields[field].name;
	*source = value_source(field, territory->documented, territory->chosen,
						   territory->local);
	if (field == ORA_TERRITORY_FIRST_DAY)
		*value = psprintf("%d", territory->first_day);
	else
		*value = pstrdup(*STRINGS(territory, &territory_fields[field]));
	return true;
}
