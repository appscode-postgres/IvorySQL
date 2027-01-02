/*-------------------------------------------------------------------------
 *
 * nls_regexp.c
 *	  NLS_SORT in regular expressions
 *
 * In REGEXP_LIKE and the like, NLS_SORT decides which letters are equal, if it
 * ends in _CI or _AI, and with each value other than BINARY which characters a
 * range such as [a-c] contains, and in which order its ends must be.  The engine
 * for regular expressions asks for these characters when it compiles a pattern,
 * see regc_locale.c.
 *
 * Copyright (c) 2026, PostgreSQL Global Development Group
 *
 * contrib/ivorysql_ora/src/builtin_functions/nls_regexp.c
 *
 *-------------------------------------------------------------------------
 */
#include "postgres.h"

#include "common/unicode_category.h"
#include "mb/pg_wchar.h"
#include "miscadmin.h"
#include "utils/builtins.h"
#include "utils/hsearch.h"
#include "utils/memutils.h"
#include "varatt.h"

#include "nls_sort.h"

/*
 * The characters that a sort orders here: those of the alphabets, Hiragana
 * and Katakana, and the wide forms of ASCII.  Others, such as ideographs, are
 * ordered by their codes.
 */
#define LAST_ALPHABETIC		0x33FF
#define FIRST_WIDE			0xFF00
#define LAST_WIDE			0xFFEF

#define LETTER_MASK \
	((1 << PG_U_UPPERCASE_LETTER) | (1 << PG_U_LOWERCASE_LETTER) | \
	 (1 << PG_U_TITLECASE_LETTER) | (1 << PG_U_MODIFIER_LETTER) | \
	 (1 << PG_U_OTHER_LETTER))

typedef struct RegexpChar
{
	pg_wchar	c;
	bytea	   *key;
} RegexpChar;

typedef struct RegexpTable
{
	OraSort		sort;			/* hash key */
	int			nchars;
	RegexpChar *chars;			/* by their keys, or NULL if not complete */
	int		   *places;			/* where the characters are, by code */
} RegexpTable;

static HTAB *regexp_tables = NULL;
static MemoryContext regexp_context = NULL;

static inline bool
is_ordered(pg_wchar c)
{
	return (c > 0 && c <= LAST_ALPHABETIC) || (c >= FIRST_WIDE && c <= LAST_WIDE);
}

/* The place of a character in RegexpTable.places */
static inline int
char_index(pg_wchar c)
{
	return c <= LAST_ALPHABETIC ? c : c - FIRST_WIDE + LAST_ALPHABETIC + 1;
}

static int
compare_keys(const bytea *a, const bytea *b)
{
	int			len_a = VARSIZE(a) - VARHDRSZ;
	int			len_b = VARSIZE(b) - VARHDRSZ;
	int			result = memcmp(VARDATA(a), VARDATA(b), Min(len_a, len_b));

	return result != 0 ? result : len_a - len_b;
}

static int
compare_chars(const void *a, const void *b)
{
	const RegexpChar *char_a = a;
	const RegexpChar *char_b = b;
	int			result = compare_keys(char_a->key, char_b->key);

	return result != 0 ? result : (char_a->c > char_b->c) - (char_a->c < char_b->c);
}

/* Convert a character of a pattern to Unicode, or return 0 */
static char32_t
char_to_unicode(pg_wchar c)
{
	char		buf[MAX_MULTIBYTE_CHAR_LEN + 1];
	char	   *utf8;
	int			len;

	if (GetDatabaseEncoding() == PG_UTF8)
		return c;
	if (c < 0x80)
		return c;
	if (pg_database_encoding_max_length() > 1 || c > 0xFF)
		return 0;
	len = pg_wchar2mb_with_len(&c, buf, 1);
	utf8 = pg_server_to_any(buf, len, PG_UTF8);
	return utf8_to_unicode((unsigned char *) utf8);
}

static const RegexpTable *
get_table(OraSort sort)
{
	RegexpTable *table;
	RegexpChar *chars;
	int		   *places;
	int			n = 0;
	int			max = char_index(LAST_WIDE) + 1;
	int			last = pg_database_encoding_max_length() == 1 ? 0xFF :
		GetDatabaseEncoding() == PG_UTF8 ? LAST_WIDE : 0x7F;
	MemoryContext old;
	MemoryContext temp;
	bool		found;

	if (regexp_tables == NULL)
	{
		HASHCTL		ctl = {.keysize = sizeof(OraSort), .entrysize = sizeof(RegexpTable)};

		if (regexp_context == NULL)
			regexp_context = AllocSetContextCreate(TopMemoryContext, "regular expressions with NLS_SORT",
												   ALLOCSET_DEFAULT_SIZES);
		ctl.hcxt = regexp_context;
		regexp_tables = hash_create("sorts of regular expressions", 8, &ctl,
									HASH_ELEM | HASH_BLOBS | HASH_CONTEXT);
	}
	table = hash_search(regexp_tables, &sort, HASH_ENTER, &found);
	if (!found)
		table->chars = NULL;
	if (table->chars != NULL)
		return table;

	temp = AllocSetContextCreate(CurrentMemoryContext, "keys of characters", ALLOCSET_DEFAULT_SIZES);
	old = MemoryContextSwitchTo(temp);
	chars = palloc_array(RegexpChar, max);
	for (pg_wchar c = 1; c <= last; c++)
	{
		char		buf[MAX_MULTIBYTE_CHAR_LEN + 1];
		char32_t	code;

		if (!is_ordered(c))
			continue;
		code = char_to_unicode(c);
		if (code == 0 || unicode_category(code) == PG_U_UNASSIGNED)
			continue;
		if ((c & 0xFF) == 0)
			CHECK_FOR_INTERRUPTS();
		chars[n].c = c;
		chars[n++].key = ora_make_sort_key(cstring_to_text_with_len(buf, pg_wchar2mb_with_len(&c, buf, 1)),
										   sort);
	}
	qsort(chars, n, sizeof(RegexpChar), compare_chars);

	MemoryContextSwitchTo(regexp_context);
	places = palloc_array(int, max);
	for (int i = 0; i < max; i++)
		places[i] = -1;
	for (int i = 0; i < n; i++)
	{
		places[char_index(chars[i].c)] = i;
		/* Equal ones have the same key */
		if (i > 0 && compare_keys(chars[i].key, chars[i - 1].key) == 0)
			chars[i].key = chars[i - 1].key;
		else
			chars[i].key = memcpy(palloc(VARSIZE(chars[i].key)), chars[i].key,
								  VARSIZE(chars[i].key));
	}
	table->nchars = n;
	table->places = places;
	table->chars = (RegexpChar *) memcpy(palloc_array(RegexpChar, n), chars, n * sizeof(RegexpChar));
	MemoryContextSwitchTo(old);
	MemoryContextDelete(temp);
	return table;
}

static bool
is_letter(pg_wchar c)
{
	return ((1 << unicode_category(char_to_unicode(c))) & LETTER_MASK) != 0;
}

static int
compare_codes(const void *a, const void *b)
{
	pg_wchar	code_a = *(const pg_wchar *) a;
	pg_wchar	code_b = *(const pg_wchar *) b;

	return (code_a > code_b) - (code_a < code_b);
}

/* This is ora_regex_letters_hook */
int
ora_regexp_letters(pg_wchar first, pg_wchar last, OraSort sort, const pg_wchar **result)
{
	const RegexpTable *table = get_table(sort);
	int			first_place = is_ordered(first) ? table->places[char_index(first)] : -1;
	int			last_place = is_ordered(last) ? table->places[char_index(last)] : -1;
	bool	   *found;
	pg_wchar   *chars;
	int64		n = 0;

	if (first == last && (first_place < 0 || !is_letter(first)))
	{
		chars = palloc_object(pg_wchar);
		*chars = first;
		*result = chars;
		return 1;
	}

	if (first_place < 0 || last_place < 0)
	{
		/* A range of codes, and the letters that are equal to one of them */
		if (first > last)
			return -1;
		if (last - first > 0x10FFFF)
			last = first + 0x10FFFF;
		found = palloc0_array(bool, table->nchars);
		for (pg_wchar c = first; c <= last && c <= LAST_WIDE; c++)
		{
			int			place = is_ordered(c) ? table->places[char_index(c)] : -1;

			if (place < 0 || !is_letter(c))
				continue;
			while (place > 0 && table->chars[place - 1].key == table->chars[place].key)
				place--;
			if (found[place])
				continue;
			do
			{
				found[place] = true;
				place++;
			} while (place < table->nchars && table->chars[place].key == table->chars[place - 1].key);
		}
		chars = palloc_array_extended(pg_wchar, (Size) (last - first) + 1 + table->nchars,
									  MCXT_ALLOC_HUGE);
		for (int i = 0; i < table->nchars; i++)
		{
			pg_wchar	c = table->chars[i].c;

			if (found[i] && is_letter(c) && (c < first || c > last))
				chars[n++] = c;
		}
		for (pg_wchar c = first; c <= last; c++)
			chars[n++] = c;
		pfree(found);
	}
	else
	{
		if (first_place > last_place && table->chars[first_place].key != table->chars[last_place].key)
			return -1;
		while (first_place > 0 &&
			   table->chars[first_place - 1].key == table->chars[first_place].key)
			first_place--;
		while (last_place < table->nchars - 1 &&
			   table->chars[last_place + 1].key == table->chars[last_place].key)
			last_place++;
		chars = palloc_array(pg_wchar, last_place - first_place + 1);
		for (int i = first_place; i <= last_place; i++)
		{
			pg_wchar	c = table->chars[i].c;

			if (first != last || is_letter(c))
				chars[n++] = c;
		}
	}
	qsort(chars, n, sizeof(pg_wchar), compare_codes);
	*result = chars;
	return n;
}
