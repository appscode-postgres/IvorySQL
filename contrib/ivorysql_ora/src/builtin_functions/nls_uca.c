/*-------------------------------------------------------------------------
 *
 * nls_uca.c
 *	  The multilingual sorts of NLS_SORT: GENERIC_M and so on, and those of the
 *	  Unicode Collation Algorithm
 *
 * The algorithm is that of Unicode Technical Standard #10.  Each character has
 * collation elements, which have a primary weight for the letter, a secondary
 * one for the accent and a tertiary one for the case.  The key has the primary
 * weights of the whole string, then the secondary and the tertiary ones.  Blanks
 * and punctuation are "variable": they don't count in these, but only at the
 * end of the key.
 *
 * The weights are in nls_uca_table.h, and they are always those of the same
 * version of Unicode, since indexes have such keys.  Neither ICU nor a locale
 * of the operating system can promise that.  The number of a sort stands for its
 * table: the definition of an index has this number, so an index with an older
 * table can be found, and is never used for the order of a newer one.
 *
 * Copyright (c) 2026, PostgreSQL Global Development Group
 *
 * contrib/ivorysql_ora/src/builtin_functions/nls_uca.c
 *
 *-------------------------------------------------------------------------
 */
#include "postgres.h"

#include "common/unicode_norm.h"
#include "common/unicode_norm_table.h"
#include "mb/pg_wchar.h"
#include "miscadmin.h"
#include "utils/memutils.h"
#include "varatt.h"

#include "nls_uca.h"

#define MAX_LETTER_CHARS 3
#define FIRST_UCA_SORT ORA_SORT_FIRST_UCA

/* Keys have the length that they have in Oracle at most */
#define MAX_KEY_LENGTH 2000

/* Characters that unicode_normalize() gets at once, as it's slow with many marks */
#define MAX_DECOMPOSED_PART 32

typedef struct UcaRange
{
	uint32		first;			/* the first character */
	uint16		count;			/* how many */
	uint8		nelements;		/* of each character.  If it is 1, "value" is the
								 * element, and otherwise the place of the first
								 * one in uca_elements[] */
	uint8		step;			/* what the primary weight increases by from one
								 * character to the next */
	uint32		value;
} UcaRange;

typedef struct UcaContraction
{
	char32_t	chars[MAX_LETTER_CHARS];	/* filled up with 0 */
	uint16		elements;		/* place in uca_elements[] */
	uint8		nelements;
} UcaContraction;

typedef struct UcaTable
{
	bool		exists;
	const UcaContraction *changes;	/* letters that this sort has in another
									 * place */
	int			nchanges;
	bool		trimmed;		/* a string without punctuation is before the same
								 * one with it */
	bool		backward;		/* accents count from the end */
	bool		upper_first;
} UcaTable;

/*
 * The primary weight is in the upper 16 bits of an element, then there are 8
 * bits for the secondary one, one that says if it is variable, and the tertiary
 * weight.
 */
#define PRIMARY(element)	((element) >> 16)
#define SECONDARY(element)	(((element) >> 8) & 0xFF)
#define IS_VARIABLE(element) (((element) & 0x80) != 0)
#define TERTIARY(element)	((element) & 0x3F)
#define ELEMENT(primary, secondary, tertiary) \
	((uint32) (primary) << 16 | (secondary) << 8 | (tertiary))

#include "nls_uca_table.h"

/* The weights of a character that isn't in the table: 0020 and 0002 */
#define COMMON_SECONDARY 1
#define COMMON_TERTIARY 2

/* Tertiary weights from here on are those of capital letters */
#define FIRST_UPPER_TERTIARY 8
#define LAST_UPPER_TERTIARY 0x0C

typedef struct KeyBuilder
{
	bool		whole;			/* no limit? */
	int			allocated;		/* bytes in each of the parts */
	uint8	   *primary;
	uint8	   *secondary;
	uint8	   *tertiary;
	uint8	   *rest;
	int			nprimary;
	int			nsecondary;
	int			ntertiary;
	int			nrest;
	int			skipped;		/* elements since the last one in "rest" */
	bool		after_variable;
} KeyBuilder;

static uint8
combining_class(char32_t c)
{
	int			low = 0;
	int			high = lengthof(UnicodeDecompMain);

	if (c < 0x300)
		return 0;
	while (low < high)
	{
		int			mid = (low + high) / 2;

		if (UnicodeDecompMain[mid].codepoint < c)
			low = mid + 1;
		else
			high = mid;
	}
	if (low < lengthof(UnicodeDecompMain) && UnicodeDecompMain[low].codepoint == c)
		return UnicodeDecompMain[low].comb_class;
	return 0;
}

static const UcaRange *
find_range(char32_t c)
{
	int			low = 0;
	int			high = lengthof(uca_ranges);

	/* the last range that doesn't start after the character */
	while (low < high)
	{
		int			mid = (low + high) / 2;

		if (uca_ranges[mid].first <= c)
			low = mid + 1;
		else
			high = mid;
	}
	if (low > 0 && c - uca_ranges[low - 1].first < uca_ranges[low - 1].count)
		return &uca_ranges[low - 1];
	return NULL;
}

static const UcaContraction *
search_contractions(const UcaContraction *list, int n, const char32_t *chars)
{
	int			low = 0;
	int			high = n;

	while (low < high)
	{
		int			mid = (low + high) / 2;
		int			i = 0;

		while (i < MAX_LETTER_CHARS && list[mid].chars[i] == chars[i])
			i++;
		if (i == MAX_LETTER_CHARS)
			return &list[mid];
		if (list[mid].chars[i] < chars[i])
			low = mid + 1;
		else
			high = mid;
	}
	return NULL;
}

/* Find a letter of one to three characters.  The sort's own ones come first. */
static const UcaContraction *
find_contraction(const UcaTable *table, const char32_t *chars)
{
	const UcaContraction *result = NULL;

	if (table->nchanges > 0)
		result = search_contractions(table->changes, table->nchanges, chars);
	if (result == NULL && chars[1] != 0)
		result = search_contractions(uca_contractions, lengthof(uca_contractions), chars);
	return result;
}

/*
 * The first of the two primary weights of a character that isn't in the table,
 * by the rules of version 12.1
 */
static int
implicit_base(char32_t c)
{
	if ((c >= 0x17000 && c <= 0x18AFF))
		return 0xFB00;			/* Tangut */
	if (c >= 0x1B170 && c <= 0x1B2FF)
		return 0xFB01;			/* Nushu */
	if ((c >= 0x4E00 && c <= 0x9FEF) || c == 0xFA0E || c == 0xFA0F || c == 0xFA11 ||
		c == 0xFA13 || c == 0xFA14 || c == 0xFA1F || c == 0xFA21 || c == 0xFA23 ||
		c == 0xFA24 || (c >= 0xFA27 && c <= 0xFA29))
		return 0xFB40 + (c >> 15);
	if ((c >= 0x3400 && c <= 0x4DB5) || (c >= 0x20000 && c <= 0x2A6D6) ||
		(c >= 0x2A700 && c <= 0x2B734) || (c >= 0x2B740 && c <= 0x2B81D) ||
		(c >= 0x2B820 && c <= 0x2CEA1) || (c >= 0x2CEB0 && c <= 0x2EBE0))
		return 0xFB80 + (c >> 15);
	return 0xFBC0 + (c >> 15);
}

/*
 * Get the elements of a single character.  "space" is for those that aren't in
 * uca_elements[].
 */
static const uint32 *
character_elements(char32_t c, uint32 *space, int *nelements)
{
	const UcaRange *range = find_range(c);

	if (range != NULL)
	{
		*nelements = range->nelements;
		if (range->nelements != 1)
			return &uca_elements[range->value];
		space[0] = range->value + ((uint32) (range->step * (c - range->first)) << 16);
	}
	else
	{
		int			base = implicit_base(c);

		space[0] = ELEMENT(base, COMMON_SECONDARY, COMMON_TERTIARY);
		space[1] = ELEMENT((base < 0xFB40 ? c - (base == 0xFB00 ? 0x17000 : 0x1B170) :
							(c & 0x7FFF)) | 0x8000, 0, 0);
		*nelements = 2;
	}
	return space;
}

/*
 * Add elements to the parts of the key.  Returns false, and changes nothing, if
 * it would become too long.
 */
static bool
add_elements(KeyBuilder *key, const uint32 *elements, int nelements,
			 const UcaTable *table, OraSort sort)
{
	int			variable = ORA_SORT_VARIABLE(sort);

	if (key->whole)
	{
		/* four bytes of an element are the most for a part */
		if (Max(key->nprimary, Max(key->nsecondary, Max(key->ntertiary, key->nrest))) +
			nelements * 4 > key->allocated)
		{
			if (key->allocated > MaxAllocSize / 8)
				ereport(ERROR,
						(errcode(ERRCODE_PROGRAM_LIMIT_EXCEEDED),
						 errmsg("string is too long to compare it by NLS_SORT")));
			key->allocated *= 2;
			key->primary = repalloc(key->primary, key->allocated);
			key->secondary = repalloc(key->secondary, key->allocated);
			key->tertiary = repalloc(key->tertiary, key->allocated);
			key->rest = repalloc(key->rest, key->allocated);
		}
	}
	/* three separators, and the largest "rest" */
	else if (key->nprimary + key->nsecondary + key->ntertiary + key->nrest +
		nelements * 8 + 8 > MAX_KEY_LENGTH)
	{
		int			size = key->nprimary + key->nsecondary + key->ntertiary + key->nrest + 8;

		for (int i = 0; i < nelements; i++)
			size += (PRIMARY(elements[i]) != 0 ? 2 : 0) +
				(SECONDARY(elements[i]) != 0) + (TERTIARY(elements[i]) != 0) +
				(IS_VARIABLE(elements[i]) ? 4 : 0);
		if (size > MAX_KEY_LENGTH)
			return false;
	}

	for (int i = 0; i < nelements; i++)
	{
		uint32		element = elements[i];
		int			primary = PRIMARY(element);
		int			tertiary = TERTIARY(element);

		if (variable != ORA_SORT_NON_IGNORABLE)
		{
			if (IS_VARIABLE(element))
			{
				if (variable != ORA_SORT_BLANKED)
				{
					/* How many elements are before it, and its weight */
					/* A key with a limit has less than 2000 elements */
					key->rest[key->nrest++] = (Min(key->skipped, 0xFFFF)) >> 8;
					key->rest[key->nrest++] = Min(key->skipped, 0xFFFF) & 0xFF;
					key->rest[key->nrest++] = primary >> 8;
					key->rest[key->nrest++] = primary & 0xFF;
					key->skipped = 0;
				}
				key->after_variable = true;
				continue;
			}
			if (primary == 0)
			{
				if (key->after_variable || element == 0)
					continue;
			}
			else
				key->after_variable = false;
			key->skipped++;
		}

		if (primary != 0)
		{
			key->primary[key->nprimary++] = primary >> 8;
			key->primary[key->nprimary++] = primary & 0xFF;
		}
		if (SECONDARY(element) != 0)
			key->secondary[key->nsecondary++] = SECONDARY(element);
		if (tertiary != 0)
		{
			if (table->upper_first &&
				(tertiary < FIRST_UPPER_TERTIARY || tertiary > LAST_UPPER_TERTIARY))
				tertiary += 0x40;
			key->tertiary[key->ntertiary++] = tertiary;
		}
	}
	return true;
}

/*
 * The characters of a string, decomposed and with the marks in canonical order
 * (NFD).  They are read letter by letter when they are needed, as most of a long
 * string doesn't get into the key.
 */
typedef struct CharReader
{
	const unsigned char *next;	/* what isn't read yet */
	const unsigned char *end;
	char32_t   *chars;			/* 0 if it was part of a letter before it */
	uint8	   *classes;		/* their combining classes */
	int		   *same;			/* how many marks with the same class are here */
	int			nchars;
	int			allocated;
} CharReader;

static void
append_char(CharReader *reader, char32_t c)
{
	if (reader->nchars == reader->allocated)
	{
		reader->allocated *= 2;
		reader->chars = repalloc_array(reader->chars, char32_t, reader->allocated);
		reader->classes = repalloc_array(reader->classes, uint8, reader->allocated);
		reader->same = repalloc_array(reader->same, int, reader->allocated);
	}
	reader->chars[reader->nchars] = c;
	reader->classes[reader->nchars] = combining_class(c);
	reader->same[reader->nchars++] = 1;
}

/* Sort marks by their class, and keep the order of those with the same one */
static void
sort_marks(CharReader *reader, int start, int end)
{
	int			places[256] = {0};
	char32_t   *chars;
	int			place = start;

	for (int i = start; i < end; i++)
		places[reader->classes[i]]++;
	for (int class = 0; class < 256; class++)
	{
		int			n = places[class];

		places[class] = place;
		place += n;
	}
	chars = palloc_array(char32_t, end - start);
	memcpy(chars, reader->chars + start, (end - start) * sizeof(char32_t));
	for (int i = 0; i < end - start; i++)
	{
		uint8		class = combining_class(chars[i]);
		int			to = places[class]++;

		reader->chars[to] = chars[i];
		reader->classes[to] = class;
	}
	pfree(chars);
}

/* Read a character and the marks after it.  Returns false at the end. */
static bool
read_letter(CharReader *reader)
{
	char32_t	part[MAX_DECOMPOSED_PART + 1];
	int			npart = 0;
	int			start = reader->nchars;

	if (reader->next >= reader->end)
		return false;
	do
	{
		char32_t	c = utf8_to_unicode(reader->next);

		CHECK_FOR_INTERRUPTS();
		reader->next += pg_utf_mblen(reader->next);
		if (c < 0xC0)
			append_char(reader, c);
		else
			part[npart++] = c;

		c = reader->next < reader->end ? utf8_to_unicode(reader->next) : 0;
		/* Three vowel signs of Tibetan have the class 0, but are two marks */
		if (combining_class(c) == 0 && c != 0x0F73 && c != 0x0F75 && c != 0x0F81)
			c = 0;
		if (npart > 0 && (c == 0 || npart == MAX_DECOMPOSED_PART))
		{
			char32_t   *decomposed;

			part[npart] = 0;
			decomposed = unicode_normalize(UNICODE_NFD, part);
			for (int i = 0; decomposed[i] != 0; i++)
				append_char(reader, decomposed[i]);
			pfree(decomposed);
			npart = 0;
		}
		if (c == 0)
			break;
	} while (true);

	/* Put the marks in order, unless the function above has seen all of them */
	for (int i = start, first = start; i <= reader->nchars; i++)
	{
		if (i < reader->nchars && reader->classes[i] != 0)
			continue;
		if (i - first > 1)
			sort_marks(reader, first, i);
		first = i + 1;
	}
	for (int i = reader->nchars - 2; i >= start; i--)
	{
		if (reader->classes[i] == reader->classes[i + 1])
			reader->same[i] = reader->same[i + 1] + 1;
	}
	return true;
}

/*
 * Make the key of a string in UTF-8.  If "whole" is false, it gets 2000 bytes at
 * most.
 */
bytea *
ora_uca_sort_key(const char *str, int len, OraSort sort, bool whole)
{
	int			number = ORA_SORT_NUMBER(sort);
	const UcaTable *table = &uca_tables[number - FIRST_UCA_SORT];
	KeyBuilder *key = palloc(sizeof(KeyBuilder));
	CharReader	reader;
	int			strength = ORA_SORT_STRENGTH(sort);
	bytea	   *result;
	uint8	   *dest;
	int			size;

	reader.next = (const unsigned char *) str;
	reader.end = reader.next + len;
	reader.nchars = 0;
	reader.allocated = 64;
	reader.chars = palloc_array(char32_t, reader.allocated);
	reader.classes = palloc_array(uint8, reader.allocated);
	reader.same = palloc_array(int, reader.allocated);

	key->whole = whole;
	key->allocated = MAX_KEY_LENGTH;
	key->primary = palloc(key->allocated);
	key->secondary = palloc(key->allocated);
	key->tertiary = palloc(key->allocated);
	key->rest = palloc(key->allocated);
	key->nprimary = key->nsecondary = key->ntertiary = key->nrest = 0;
	key->skipped = 0;
	key->after_variable = false;

	for (int i = 0;;)
	{
		char32_t	letter[MAX_LETTER_CHARS] = {0};
		const UcaContraction *found = NULL;
		const uint32 *elements;
		uint32		space[2];
		int			nelements;
		int			n = 1;
		char32_t   *chars;
		int			nchars;

		CHECK_FOR_INTERRUPTS();

		/* Forget what is done if that is most of it */
		if (i > 1024 && i > reader.nchars - i)
		{
			reader.nchars -= i;
			memmove(reader.chars, reader.chars + i, reader.nchars * sizeof(char32_t));
			memmove(reader.classes, reader.classes + i, reader.nchars * sizeof(uint8));
			memmove(reader.same, reader.same + i, reader.nchars * sizeof(int));
			i = 0;
		}
		while (reader.nchars - i < MAX_LETTER_CHARS && read_letter(&reader))
			;
		if (i >= reader.nchars)
			break;
		chars = reader.chars;
		nchars = reader.nchars;
		letter[0] = chars[i];

		if (chars[i] == 0)
		{
			/* was part of a letter before */
			i++;
			continue;
		}

		/* The longest letter that starts here */
		if (table->nchanges > 0)
			found = find_contraction(table, letter);
		if (i + 1 < nchars && (chars[i + 1] >= 0x80 || table->nchanges > 0))
		{
			for (int length = 2; length <= MAX_LETTER_CHARS && i + length <= nchars; length++)
			{
				const UcaContraction *longer;

				if (chars[i + length - 1] == 0)
					break;
				letter[length - 1] = chars[i + length - 1];
				longer = find_contraction(table, letter);
				if (longer != NULL)
				{
					found = longer;
					n = length;
				}
			}
			for (int j = n; j < MAX_LETTER_CHARS; j++)
				letter[j] = 0;

			/*
			 * Marks can belong to it even if there are others between them.  Of
			 * those with the same class only the first one can, as it blocks the
			 * others.
			 */
			if (n < MAX_LETTER_CHARS)
			{
				int			used = n;

				for (int j = i + n; j < nchars && used < MAX_LETTER_CHARS;)
				{
					const UcaContraction *longer;

					if (chars[j] == 0 || reader.classes[j] == 0)
						break;
					letter[used] = chars[j];
					longer = find_contraction(table, letter);
					if (longer != NULL)
					{
						found = longer;
						used++;
						chars[j++] = 0;
					}
					else
					{
						letter[used] = 0;
						j += reader.same[j];
					}
				}
			}
		}

		if (found != NULL)
		{
			elements = &uca_elements[found->elements];
			nelements = found->nelements;
		}
		else
			elements = character_elements(chars[i], space, &nelements);
		if (!add_elements(key, elements, nelements, table, sort))
			break;
		i += n;
	}
	pfree(reader.chars);
	pfree(reader.classes);
	pfree(reader.same);

	size = key->nprimary + 2 + key->nsecondary + 1 + key->ntertiary + 1 + key->nrest + 2;
	result = palloc(VARHDRSZ + size);
	dest = (uint8 *) VARDATA(result);
	memcpy(dest, key->primary, key->nprimary);
	dest += key->nprimary;
	if (strength > 1)
	{
		*dest++ = 0;
		*dest++ = 0;
		if (table->backward)
		{
			for (int i = key->nsecondary - 1; i >= 0; i--)
				*dest++ = key->secondary[i];
		}
		else
		{
			memcpy(dest, key->secondary, key->nsecondary);
			dest += key->nsecondary;
		}
	}
	if (strength > 2)
	{
		*dest++ = 0;
		memcpy(dest, key->tertiary, key->ntertiary);
		dest += key->ntertiary;
	}
	if (strength > 3 && ORA_SORT_VARIABLE(sort) == ORA_SORT_SHIFTED)
	{
		*dest++ = 0;
		memcpy(dest, key->rest, key->nrest);
		dest += key->nrest;
		if (!table->trimmed)
		{
			/* The string ends here, which is less than another character */
			*dest++ = Min(key->skipped, 0xFFFF) >> 8;
			*dest++ = Min(key->skipped, 0xFFFF) & 0xFF;
		}
	}
	SET_VARSIZE(result, dest - (uint8 *) result);
	pfree(key->primary);
	pfree(key->secondary);
	pfree(key->tertiary);
	pfree(key->rest);
	pfree(key);
	return result;
}

/*
 * How many bytes are the letter that a string starts with?  This is the longest
 * one of up to three characters, and the marks after it.  No language has more
 * than a few marks, but other strings can, so their number has a limit.
 */
int
ora_uca_letter_length(const unsigned char *p, const unsigned char *end, OraSort sort)
{
	const UcaTable *table = &uca_tables[ORA_SORT_NUMBER(sort) - FIRST_UCA_SORT];
	char32_t	letter[MAX_LETTER_CHARS] = {utf8_to_unicode(p)};
	int			len = pg_utf_mblen(p);
	const unsigned char *next = p + len;

	for (int n = 1; n < MAX_LETTER_CHARS && next < end; n++)
	{
		letter[n] = utf8_to_unicode(next);
		next += pg_utf_mblen(next);
		if (find_contraction(table, letter) != NULL)
			len = next - p;
	}
	for (int n = 0; n < 32 && p + len < end &&
		 combining_class(utf8_to_unicode(p + len)) != 0; n++)
		len += pg_utf_mblen(p + len);
	return len;
}

/* Does nls_uca_rules.txt have this sort? */
bool
ora_uca_sort_exists(OraSort sort)
{
	int			number = ORA_SORT_NUMBER(sort);

	return number >= FIRST_UCA_SORT && number - FIRST_UCA_SORT < lengthof(uca_tables) &&
		uca_tables[number - FIRST_UCA_SORT].exists &&
		ORA_SORT_VARIABLE(sort) != (ORA_SORT_BLANKED | ORA_SORT_NON_IGNORABLE) &&
		(sort & ~(ORA_SORT_STRENGTH_3 | ORA_SORT_BLANKED | ORA_SORT_NON_IGNORABLE)) == number;
}
