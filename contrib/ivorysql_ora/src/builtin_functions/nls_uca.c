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

/*
 * The orders of ideographs, which the files nls_han_*.txt have.  Those of a file
 * have the primary weights from HAN_FIRST_PRIMARY on, and the others follow them
 * by their radicals.  Nothing else in the table has these weights.
 */
typedef enum HanOrder
{
	HAN_UNICODE,				/* that of their codes */
	HAN_RADICAL,
	HAN_STROKE,
	HAN_PINYIN,
	HAN_JAPANESE,
	HAN_KOREAN,
} HanOrder;

#define HAN_FIRST_CHAR		0x3400
#define HAN_FIRST_PRIMARY	0xFB10
#define HAN_OTHER_PRIMARY	0xFB18
#define HAN_LAST_PRIMARY	0xFB1F

/* Keys have the length that they have in Oracle at most */
#define MAX_KEY_LENGTH 2000

/* Characters that unicode_normalize() gets at once, as it's slow with many marks */
#define MAX_DECOMPOSED_PART 32

typedef struct UcaRange
{
	uint32		first;			/* the first character */
	uint16		count;			/* how many */
	uint8		nelements;		/* of each character.  If it is 1, "value" is
								 * the element, and otherwise the place of the
								 * first one in uca_elements[] */
	uint8		step;			/* what the primary weight increases by from
								 * one character to the next */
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
	bool		trimmed;		/* a string without punctuation is before the
								 * same one with it */
	bool		backward;		/* accents count from the end */
	bool		upper_first;
	bool		kana;			/* the rules for Hiragana and Katakana? */
	HanOrder	han;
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
#include "nls_han_table.h"

#define HAN(name) \
	{han_##name##_pages, han_##name##_index, lengthof(han_##name##_index)}

static const struct
{
	const uint8 (*pages)[256][3];
	const uint16 *index;		/* number of the page from 1 on, or 0 */
	int			nindex;
}			han_orders[] = {
	[HAN_RADICAL] = HAN(radical),
	[HAN_STROKE] = HAN(stroke),
	[HAN_PINYIN] = HAN(pinyin),
	[HAN_JAPANESE] = HAN(japanese),
	[HAN_KOREAN] = HAN(korean),
};

/* The weights of a character that isn't in the table: 0020 and 0002 */
#define COMMON_SECONDARY 1
#define COMMON_TERTIARY 2

/* Tertiary weights from here on are those of capital letters */
#define FIRST_UPPER_TERTIARY 8
#define LAST_UPPER_TERTIARY 0x0C

/* Those of Hiragana and Katakana in Japanese sorts */
#define KANA_LENGTH_MARK	0x0C
#define KANA_SMALL			0x0D
#define KANA_ITERATION_MARK 0x0E
#define KANA_LARGE			0x0F

/* What decides after that.  Other characters have none of these. */
#define KANA_NONE			0
#define KANA_HIRAGANA		1
#define KANA_KATAKANA		2
#define KANA_NARROW			3

typedef struct KeyBuilder
{
	bool		whole;			/* no limit? */
	int			allocated;		/* bytes in each of the parts */
	uint8	   *primary;
	uint8	   *secondary;
	uint8	   *tertiary;
	uint8	   *rest;
	uint8	   *kana;			/* NULL if the sort has no rules for it */
	int			nprimary;
	int			nsecondary;
	int			ntertiary;
	int			nrest;
	int			nkana;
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

/* The place of an ideograph in an order, from 1 on, or 0 if it isn't there */
static int
han_place(HanOrder order, char32_t c)
{
	const uint8 *place;
	char32_t	page = (c - HAN_FIRST_CHAR) >> 8;

	if (c < HAN_FIRST_CHAR || page >= han_orders[order].nindex ||
		han_orders[order].index[page] == 0)
		return 0;
	place = han_orders[order].pages[han_orders[order].index[page] - 1][c & 0xFF];
	return place[0] << 16 | place[1] << 8 | place[2];
}

/*
 * Replace the weights of ideographs, which the table has by their codes, by those
 * of an order.  They can also be a part of another character, such as a radical or
 * an ideograph in a circle.
 */
static void
order_ideographs(uint32 *elements, int nelements, HanOrder order)
{
	for (int i = 0; i < nelements - 1; i++)
	{
		int			primary = PRIMARY(elements[i]);
		char32_t	c;
		int			place;
		int			first = HAN_FIRST_PRIMARY;

		/* Two weights, of which the first has the upper bits of the code */
		if (primary < 0xFB40 || primary >= 0xFC00)
			continue;
		c = (primary & 0x3F) << 15 | (PRIMARY(elements[i + 1]) & 0x7FFF);
		place = han_place(order, c);
		if (place == 0)
		{
			first = HAN_OTHER_PRIMARY;
			place = han_place(HAN_RADICAL, c);
		}
		if (place > 0)
		{
			Assert(first + (place >> 15) <= HAN_LAST_PRIMARY);
			elements[i] = (uint32) (first + (place >> 15)) << 16 | (elements[i] & 0xFFFF);
			elements[i + 1] = (uint32) ((place & 0x7FFF) | 0x8000) << 16 |
				(elements[i + 1] & 0xFFFF);
		}
		i++;
	}
}

/*
 * Hiragana and Katakana: returns what kind of it a character is, and its vowel,
 * or 'N' if it has none.  This is for letters in normalization form D.
 */
static int
kana_kind(char32_t c, char *vowel)
{
	/* from U+3041 and U+30A1 on, by rows such as KA, GA, KI, GI */
	static const char wide[] = "AAIIUUEEOO" "AAIIUUEEOO" "AAIIUUEEOO"
		"AAIIUUUEEOO" "AIUEO" "AAAIIIUUUEEEOOO" "AIUEO" "AAUUOO" "AIUEO"
		"AAIEONUAE";

	/* from U+31F0 on: KU, SI, SU, TO, NU, HA to HO, MU, RA to RO */
	static const char small[] = "UIUOUAIUEOUAIUEO";

	/* from U+FF66 on: WO, small letters, the length mark, A to N */
	static const char narrow[] = "OAIUEOAUOUN" "AIUEO" "AIUEO" "AIUEO" "AIUEO"
		"AIUEO" "AIUEO" "AIUEO" "AUO" "AIUEO" "AN";

	StaticAssertDecl(lengthof(wide) == 0x3097 - 0x3041 + 1, "wrong number of letters");
	StaticAssertDecl(lengthof(small) == 0x3200 - 0x31F0 + 1, "wrong number of letters");
	StaticAssertDecl(lengthof(narrow) == 0xFF9E - 0xFF66 + 1, "wrong number of letters");

	if (c >= 0x3041 && c <= 0x3096)
	{
		*vowel = wide[c - 0x3041];
		return KANA_HIRAGANA;
	}
	if (c >= 0x30A1 && c <= 0x30F6)
	{
		*vowel = wide[c - 0x30A1];
		return KANA_KATAKANA;
	}
	if (c >= 0x31F0 && c <= 0x31FF)
	{
		*vowel = small[c - 0x31F0];
		return KANA_KATAKANA;
	}
	if (c >= 0xFF66 && c <= 0xFF9D && c != 0xFF70)
	{
		*vowel = narrow[c - 0xFF66];
		return KANA_NARROW;
	}
	return KANA_NONE;
}

/*
 * The rules for Hiragana and Katakana, see nls_uca_rules.txt.  "before" is the
 * letter before this character, or 0, and gets the one before the next character.
 * Returns what kind it is, if this changes the elements, which are in "space" then.
 */
static int
japanese_elements(char32_t c, char32_t *before, const uint32 **elements,
				  uint32 *space, int *nelements)
{
	char32_t	last = *before;
	char		vowel;
	char		last_vowel = 'N';
	int			last_kind = kana_kind(last, &last_vowel);
	int			kind = kana_kind(c, &vowel);
	char32_t	like = 0;
	int			tertiary = 0;

	/* Marks of voiced letters stay out of account for the one after them */
	if (c == 0x3099 || c == 0x309A)
		return KANA_NONE;
	if (c == 0xFF9E || c == 0xFF9F)
	{
		*elements = character_elements(c == 0xFF9E ? 0x3099 : 0x309A, space, nelements);
		return KANA_NARROW;
	}

	*before = kind != KANA_NONE ? c : 0;
	if (kind != KANA_NONE)
	{
		switch (TERTIARY((*elements)[0]))
		{
			case 0x0D:			/* small, small Katakana, and the same narrow */
			case 0x0F:
			case 0x10:
				tertiary = KANA_SMALL;
				break;
			default:
				tertiary = KANA_LARGE;
				break;
		}
		like = c;
	}
	else if ((c == 0x30FC || c == 0xFF70) && last_vowel != 'N')
	{
		kind = c == 0x30FC ? KANA_KATAKANA : KANA_NARROW;
		tertiary = KANA_LENGTH_MARK;
		like = last_vowel == 'A' ? 0x3042 : last_vowel == 'I' ? 0x3044 :
			last_vowel == 'U' ? 0x3046 : last_vowel == 'E' ? 0x3048 : 0x304A;
	}
	else if ((c == 0x309D && last_kind == KANA_HIRAGANA) ||
			 (c == 0x30FD && last_kind >= KANA_KATAKANA))
	{
		kind = c == 0x309D ? KANA_HIRAGANA : KANA_KATAKANA;
		tertiary = KANA_ITERATION_MARK;
		like = last;
	}
	else
		return KANA_NONE;

	*elements = character_elements(like, space, nelements);
	Assert(*elements == space && *nelements == 1);
	space[0] = (space[0] & ~(uint32) 0x3F) | tertiary;
	return kind;
}

/*
 * Add elements to the parts of the key.  Returns false, and changes nothing, if
 * it would become too long.
 */
static bool
add_elements(KeyBuilder *key, const uint32 *elements, int nelements, int kana,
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
			if (key->kana != NULL)
				key->kana = repalloc(key->kana, key->allocated);
		}
	}
	/* four separators, and the largest "rest" */
	else if (key->nprimary + key->nsecondary + key->ntertiary + key->nrest + key->nkana +
			 nelements * 8 + 8 > MAX_KEY_LENGTH)
	{
		int			size = key->nprimary + key->nsecondary + key->ntertiary + key->nrest +
			key->nkana + 8 + (kana != KANA_NONE);

		for (int i = 0; i < nelements; i++)
			size += (PRIMARY(elements[i]) != 0 ? 2 : 0) +
				(SECONDARY(elements[i]) != 0) + (TERTIARY(elements[i]) != 0) +
				(IS_VARIABLE(elements[i]) ? 4 : 0);
		if (size > MAX_KEY_LENGTH)
			return false;
	}

	if (kana != KANA_NONE)
		key->kana[key->nkana++] = kana;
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
	char32_t	before = 0;		/* the letter of Japanese before this one */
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
	key->kana = table->kana ? palloc(key->allocated) : NULL;
	key->nprimary = key->nsecondary = key->ntertiary = key->nrest = key->nkana = 0;
	key->skipped = 0;
	key->after_variable = false;

	for (int i = 0;;)
	{
		char32_t	letter[MAX_LETTER_CHARS] = {0};
		const UcaContraction *found = NULL;
		const uint32 *elements;
		uint32		space[MAX_CHAR_ELEMENTS];
		int			nelements;
		int			kana = KANA_NONE;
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
			 * Marks can belong to it even if there are others between them.
			 * Of those with the same class only the first one can, as it
			 * blocks the others.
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

		if (table->kana)
		{
			if (found != NULL)
				before = 0;
			else
				kana = japanese_elements(chars[i], &before, &elements, space, &nelements);
		}
		if (table->han != HAN_UNICODE && nelements > 1)
		{
			if (elements != space)
				elements = memcpy(space, elements, nelements * sizeof(uint32));
			order_ideographs(space, nelements, table->han);
		}
		if (!add_elements(key, elements, nelements, kana, table, sort))
			break;
		i += n;
	}
	pfree(reader.chars);
	pfree(reader.classes);
	pfree(reader.same);

	size = key->nprimary + 2 + key->nsecondary + 1 + key->ntertiary + 1 + key->nrest + 2 +
		key->nkana + 1;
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
	if (strength > 3 && table->kana)
	{
		*dest++ = 0;
		memcpy(dest, key->kana, key->nkana);
		dest += key->nkana;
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
	if (key->kana != NULL)
		pfree(key->kana);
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
