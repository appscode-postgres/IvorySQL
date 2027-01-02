/*-------------------------------------------------------------------------
 *
 * nls_sort.c
 *	  Keys for the linguistic sorts of NLS_SORT, and NLSSORT
 *
 * The key of a string has two parts.  The first one has the letters of the sort
 * without accents and case; the blanks, tabs and digits are among them.
 * Everything else doesn't count there.  The second part decides between strings
 * where the first is the same, and has all characters.  The first difference
 * counts: characters that aren't letters are less than those, in the order of
 * their code points.  Letters are ordered by their accent, and then by the case.
 *
 * The letters of each sort are in nls_sort_table.h, which is generated from
 * nls_sort_rules.txt.  Characters beyond ISO 8859-1 that aren't letters are after
 * the letters in the second part, or among them, where the high byte of their code
 * is compared with the number of the accent and case, from 1.
 *
 * Indexes have these keys, so they must never change: the number of a sort stands
 * for its table, and a table that has to change gets a new number.  A key has up
 * to 2000 bytes, as in Oracle, and then it's that of the beginning of the string.
 *
 * Copyright (c) 2026, PostgreSQL Global Development Group
 *
 * contrib/ivorysql_ora/src/builtin_functions/nls_sort.c
 *
 *-------------------------------------------------------------------------
 */
#include "postgres.h"

#include "catalog/pg_collation.h"
#include "catalog/pg_type.h"
#include "common/unicode_case.h"
#include "common/unicode_category.h"
#include "common/unicode_norm.h"
#include "common/hashfn.h"
#include "fmgr.h"
#include "lib/stringinfo.h"
#include "mb/pg_wchar.h"
#include "miscadmin.h"
#include "nodes/nodeFuncs.h"
#include "nodes/supportnodes.h"
#include "port/pg_bswap.h"
#include "utils/array.h"
#include "utils/builtins.h"
#include "utils/formatting.h"
#include "utils/lsyscache.h"
#include "utils/ora_nls.h"
#include "utils/sortsupport.h"
#include "varatt.h"

PG_FUNCTION_INFO_V1(ora_sort_key);
PG_FUNCTION_INFO_V1(ora_whole_key);
PG_FUNCTION_INFO_V1(ora_sort_lt);
PG_FUNCTION_INFO_V1(ora_sort_le);
PG_FUNCTION_INFO_V1(ora_sort_eq);
PG_FUNCTION_INFO_V1(ora_sort_ge);
PG_FUNCTION_INFO_V1(ora_sort_gt);
PG_FUNCTION_INFO_V1(ora_sort_cmp);
PG_FUNCTION_INFO_V1(ora_sort_hash);
PG_FUNCTION_INFO_V1(ora_sort_hash_extended);
PG_FUNCTION_INFO_V1(ora_sort_smaller);
PG_FUNCTION_INFO_V1(ora_sort_larger);
PG_FUNCTION_INFO_V1(ora_sort_greatest);
PG_FUNCTION_INFO_V1(ora_sort_sortsupport);
PG_FUNCTION_INFO_V1(ora_sort_char_sortsupport);
PG_FUNCTION_INFO_V1(ora_nlssort);
PG_FUNCTION_INFO_V1(ora_nlssort_support);
PG_FUNCTION_INFO_V1(ora_nls_upper);
PG_FUNCTION_INFO_V1(ora_nls_lower);
PG_FUNCTION_INFO_V1(ora_nls_initcap);

/* Bytes of the two parts of a key; between them is a zero byte */
#define MAX_WEIGHTS			1998

/*
 * The second part: the accent and the case of a letter.  Other characters of
 * ISO 8859-1 have lower bytes.
 */
#define WEIGHT_ACCENT		0xC0

/*
 * Instead of the accent of a letter: it is the same as the letters that it has in
 * the first part, as ß is in some sorts.  So it has the second part of each.
 */
#define ACCENT_SAME_LETTERS	1

/* The letters of a sort: nls_sort_rules.txt says what they are */
#define MAX_LETTER_CHARS	3

/* Two units of UTF-16 and a byte before them */
#define MAX_CHAR_WEIGHTS	5

typedef struct SortLetter
{
	char32_t	chars[MAX_LETTER_CHARS];	/* the letter, filled up with 0 */
	uint8		first[MAX_LETTER_CHARS];	/* for the first part, as well */
	uint8		accent;			/* for the second part: an even number for the
								 * accent, */
	uint8		letter_case;	/* and one for the case that is added to it */
} SortLetter;

typedef struct SortTable
{
	const SortLetter *letters;	/* ordered by the first character, then long
								 * letters before shorter ones */
	int			nletters;
	bool		others_mixed;	/* characters beyond ISO 8859-1 are among the
								 * accents, not after them */
} SortTable;

#include "nls_sort.h"
#include "nls_sort_table.h"
#include "nls_uca.h"

static bool
is_mark(char32_t c)
{
	pg_unicode_category category = unicode_category(c);

	return category == PG_U_NONSPACING_MARK || category == PG_U_SPACING_MARK ||
		category == PG_U_ENCLOSING_MARK;
}

/*
 * The key for BINARY_CI, which is the string in small letters, or BINARY_AI,
 * where accents and other marks are also removed.  This doesn't depend on the
 * locale of the database.  Oracle adds a zero byte.
 */
static bytea *
make_binary_key(text *arg, OraSort sort)
{
	int			len = VARSIZE_ANY_EXHDR(arg);
	char	   *str = pg_server_to_any(text_to_cstring(arg), len, PG_UTF8);
	size_t		size;
	size_t		needed;
	bytea	   *result;

	if (sort == ORA_SORT_AI)
	{
		StringInfoData buf;

		initStringInfo(&buf);
		while (*str)
		{
			/*
			 * In parts, as unicode_normalize() is slow with many marks.
			 * Marks that it may put in another order stay together.
			 */
			char32_t	part[65];
			char32_t   *decomposed;
			int			n = 0;

			CHECK_FOR_INTERRUPTS();
			while (*str && n < lengthof(part) - 1)
			{
				char32_t	c = utf8_to_unicode((const unsigned char *) str);

				if (n >= 32 && !is_mark(c))
					break;
				part[n++] = c;
				str += pg_utf_mblen((const unsigned char *) str);
			}
			part[n] = 0;
			decomposed = unicode_normalize(UNICODE_NFKD, part);
			for (n = 0; decomposed[n]; n++)
			{
				unsigned char c[MAX_UNICODE_EQUIVALENT_STRING];

				if (unicode_category(decomposed[n]) == PG_U_NONSPACING_MARK)
					continue;
				unicode_to_utf8(decomposed[n], c);
				appendBinaryStringInfo(&buf, c, pg_utf_mblen(c));
			}
			pfree(decomposed);
		}
		str = buf.data;
	}

	size = strlen(str) + 1;
	result = palloc(VARHDRSZ + size);
	needed = unicode_strlower(VARDATA(result), size, str, strlen(str), false);
	if (needed >= size)
	{
		size = needed + 1;
		result = palloc(VARHDRSZ + size);
		needed = unicode_strlower(VARDATA(result), size, str, strlen(str), false);
	}
	SET_VARSIZE(result, VARHDRSZ + needed + 1);
	return result;
}

/*
 * Find the longest letter that a string starts with, or return NULL.  Its number
 * of bytes goes to *len.
 */
static const SortLetter *
find_letter(const SortTable *table, const unsigned char *p,
			const unsigned char *end, int *len)
{
	char32_t	c = utf8_to_unicode(p);
	int			low = 0;
	int			high = table->nletters;

	while (low < high)
	{
		int			mid = (low + high) / 2;

		if (table->letters[mid].chars[0] < c)
			low = mid + 1;
		else
			high = mid;
	}
	for (; low < table->nletters && table->letters[low].chars[0] == c; low++)
	{
		const SortLetter *letter = &table->letters[low];
		const unsigned char *next = p + pg_utf_mblen(p);
		int			n;

		for (n = 1; n < MAX_LETTER_CHARS && letter->chars[n] != 0; n++)
		{
			if (next >= end || utf8_to_unicode(next) != letter->chars[n])
				break;
			next += pg_utf_mblen(next);
		}
		if (n == MAX_LETTER_CHARS || letter->chars[n] == 0)
		{
			*len = next - p;
			return letter;
		}
	}
	return NULL;
}

/* The two units of UTF-16 for a character beyond U+FFFF */
static inline int
surrogate_first(char32_t c)
{
	return 0xD800 + ((c - 0x10000) >> 10);
}

static inline int
surrogate_second(char32_t c)
{
	return 0xDC00 + ((c - 0x10000) & 0x3FF);
}

/*
 * Make the key of a string.  It has 2000 bytes at most, and then only belongs to
 * the beginning of the string, unless "whole" is true.
 */
static bytea *
make_sort_key(text *arg, OraSort sort, bool whole)
{
	const char *str = VARDATA_ANY(arg);
	int			len = VARSIZE_ANY_EXHDR(arg);
	const unsigned char *p;
	const unsigned char *end;
	char	   *utf8;
	uint8		first_buf[MAX_WEIGHTS];
	uint8		second_buf[MAX_WEIGHTS];
	uint8	   *first = first_buf;
	uint8	   *second = second_buf;
	int			nfirst = 0;
	int			nsecond = 0;
	int			number = ORA_SORT_NUMBER(sort);
	const SortTable *table;
	bytea	   *result;

	if (!ora_sort_supported())
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("sorts other than BINARY are not supported with the encoding %s",
						GetDatabaseEncodingName())));
	if (number == ORA_SORT_BINARY && (sort == ORA_SORT_CI || sort == ORA_SORT_AI))
		return make_binary_key(arg, sort);
	if (ora_uca_sort_exists(sort))
	{
		utf8 = pg_server_to_any(str, len, PG_UTF8);
		if (utf8 != str)
			len = strlen(utf8);
		result = ora_uca_sort_key(utf8, len, sort, whole);
		if (utf8 != str)
			pfree(utf8);
		return result;
	}
	if (number <= 0 || number >= lengthof(sort_tables) ||
		sort_tables[number].letters == NULL ||
		(sort & ~(ORA_SORT_CI | ORA_SORT_AI)) != number ||
		sort == (number | ORA_SORT_CI | ORA_SORT_AI))
	{
		if (ora_renewed_sort(sort) >= 0)
			ereport(ERROR,
					(errcode(ERRCODE_OBJECT_NOT_IN_PREREQUISITE_STATE),
					 errmsg("the order of sort %d has changed", number),
					 errhint("Indexes whose definition has this number must be built again with REINDEX.")));
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("invalid sort %d", sort)));
	}
	table = &sort_tables[number];

	/* Each letter has at least a byte in the second part */
	if (!whole && len > MAX_WEIGHTS * MAX_LETTER_CHARS)
		len = pg_mbcharcliplen(str, len, MAX_WEIGHTS * MAX_LETTER_CHARS);
	utf8 = pg_server_to_any(str, len, PG_UTF8);
	if (utf8 != str)
		len = strlen(utf8);

	/* No character has more weights than this in one of the parts */
	if (whole && (Size) len * MAX_CHAR_WEIGHTS > MAX_WEIGHTS)
	{
		first = palloc_extended((Size) len * MAX_CHAR_WEIGHTS, MCXT_ALLOC_HUGE);
		second = palloc_extended((Size) len * MAX_CHAR_WEIGHTS, MCXT_ALLOC_HUGE);
	}

	p = (const unsigned char *) utf8;
	end = p + len;
	while (p < end)
	{
		char32_t	c = utf8_to_unicode(p);
		uint8		weights[MAX_CHAR_WEIGHTS];
		int			nweights = 1;
		int			ncounts = 0;
		int			char_len = pg_utf_mblen(p);
		const SortLetter *letter = find_letter(table, p, end, &char_len);

		p += char_len;
		if (letter != NULL)
		{
			while (ncounts < MAX_LETTER_CHARS && letter->first[ncounts] != 0)
				ncounts++;
			weights[0] = WEIGHT_ACCENT;
			if ((sort & ORA_SORT_AI) == 0 && letter->accent != ACCENT_SAME_LETTERS)
				weights[0] += letter->accent;
			if ((sort & (ORA_SORT_AI | ORA_SORT_CI)) == 0)
				weights[0] += letter->letter_case;
			if (letter->accent == ACCENT_SAME_LETTERS)
			{
				for (nweights = 1; nweights < ncounts; nweights++)
					weights[nweights] = weights[0];
			}
		}
		else if (c < WEIGHT_ACCENT - 1)
			weights[0] = c;
		else if (c < 256)
		{
			weights[0] = WEIGHT_ACCENT - 1;
			weights[1] = c;
			nweights = 2;
		}
		else
		{
			/* UTF-16 */
			int			unit = c < 0x10000 ? c : surrogate_first(c);

			weights[0] = table->others_mixed ?
				WEIGHT_ACCENT + Min((unit >> 8) - 1, 0x3F) : 0xFF;
			weights[1] = unit >> 8;
			weights[2] = unit & 0xFF;
			nweights = 3;
			if (c >= 0x10000)
			{
				unit = surrogate_second(c);
				weights[3] = unit >> 8;
				weights[4] = unit & 0xFF;
				nweights = 5;
			}
		}

		if (!whole && nfirst + nsecond + nweights + ncounts > MAX_WEIGHTS)
			break;
		for (int i = 0; i < ncounts; i++)
			first[nfirst++] = letter->first[i];
		memcpy(second + nsecond, weights, nweights);
		nsecond += nweights;
	}
	if (utf8 != str)
		pfree(utf8);

	result = palloc(VARHDRSZ + (Size) nfirst + 1 + nsecond);
	SET_VARSIZE(result, VARHDRSZ + nfirst + 1 + nsecond);
	memcpy(VARDATA(result), first, nfirst);
	VARDATA(result)[nfirst] = 0;
	memcpy(VARDATA(result) + nfirst + 1, second, nsecond);
	if (first != first_buf)
	{
		pfree(first);
		pfree(second);
	}
	return result;
}

/* The same for other files: the whole key */
bytea *
ora_make_sort_key(text *arg, OraSort sort)
{
	return make_sort_key(arg, sort, true);
}

/*
 * How many bytes of a string in UTF-8 are the letter that it starts with?
 * In the multilingual sorts the marks after it, such as accents, belong to it.
 * The binary sorts compare characters.
 */
int
ora_letter_length(const unsigned char *p, const unsigned char *end, OraSort sort)
{
	int			number = ORA_SORT_NUMBER(sort);
	int			len = pg_utf_mblen(p);

	if (ora_uca_sort_exists(sort))
		len = ora_uca_letter_length(p, end, sort);
	else if (number > 0 && number < lengthof(sort_tables) &&
			 sort_tables[number].letters != NULL)
		(void) find_letter(&sort_tables[number], p, end, &len);
	return len;
}

/* Is the type that the operator or function is declared with a kind of CHAR? */
static bool
compares_char(FunctionCallInfo fcinfo)
{
	if (fcinfo->flinfo->fn_extra == NULL)
	{
		Oid		   *argtypes;
		int			nargs;
		bool	   *is_char = MemoryContextAlloc(fcinfo->flinfo->fn_mcxt, sizeof(bool));

		(void) get_func_signature(fcinfo->flinfo->fn_oid, &argtypes, &nargs);
		*is_char = argtypes[0] != TEXTOID;
		pfree(argtypes);
		fcinfo->flinfo->fn_extra = is_char;
	}
	return *(bool *) fcinfo->flinfo->fn_extra;
}

/* A string without the blanks at its end */
static text *
without_blanks(text *str)
{
	const char *data = VARDATA_ANY(str);
	int			len = VARSIZE_ANY_EXHDR(str);

	if (len == 0 || data[len - 1] != ' ')
		return str;
	while (len > 0 && data[len - 1] == ' ')
		len--;
	return cstring_to_text_with_len(data, len);
}

/* The string in the first argument, where blanks at the end of CHAR don't count */
static text *
string_arg(FunctionCallInfo fcinfo)
{
	text	   *str = PG_GETARG_TEXT_PP(0);

	return compares_char(fcinfo) ? without_blanks(str) : str;
}

/*
 * _ora_sort_key(string, sort): what queries are sorted by with NLS_SORT, see
 * ora_sort.c.  The sort is a value of OraSort.
 */
Datum
ora_sort_key(PG_FUNCTION_ARGS)
{
	PG_RETURN_BYTEA_P(make_sort_key(string_arg(fcinfo), (OraSort) PG_GETARG_INT32(1),
									false));
}

/*
 * _ora_whole_key(string, sort): the same without a limit, to compare strings with
 * NLS_COMP = LINGUISTIC, see ora_compare.c.  Strings that only differ far from
 * their beginning have the same _ora_sort_key().
 */
Datum
ora_whole_key(PG_FUNCTION_ARGS)
{
	PG_RETURN_BYTEA_P(make_sort_key(string_arg(fcinfo), (OraSort) PG_GETARG_INT32(1),
									true));
}

/*
 * The operators |<|, |<=|, |=|, |>=| and |>| compare the keys of two strings.  Their
 * collation says which sort that is, and exists only for this.  Queries use them
 * where a key can't be another column, see ora_sort.c.
 *
 * For CHAR, blanks at the end don't count, as in _ora_sort_key().
 */
static OraSort
collation_sort(Oid collation)
{
	static Oid	last_collation = InvalidOid;
	static OraSort last_sort;

	if (collation != last_collation || !OidIsValid(collation))
	{
		OraSort		sort = ora_collation_sort(collation);

		if (sort == ORA_SORT_BINARY)
			ereport(ERROR,
					(errcode(ERRCODE_INDETERMINATE_COLLATION),
					 errmsg("this operator needs a collation for a sort of NLS_SORT")));
		last_sort = sort;
		last_collation = collation;
	}
	return last_sort;
}

static bytea *
datum_sort_key(Datum value, OraSort sort, bool is_char)
{
	text	   *str = DatumGetTextPP(value);
	bytea	   *key;

	if (is_char)
	{
		text	   *stripped = without_blanks(str);

		if (stripped != str && (Pointer) str != DatumGetPointer(value))
			pfree(str);
		str = stripped;
	}
	key = make_sort_key(str, sort, true);
	if ((Pointer) str != DatumGetPointer(value))
		pfree(str);
	return key;
}

static int
compare_by_key(Datum a, Datum b, OraSort sort, bool is_char)
{
	bytea	   *key_a = datum_sort_key(a, sort, is_char);
	bytea	   *key_b = datum_sort_key(b, sort, is_char);
	int			len_a = VARSIZE(key_a) - VARHDRSZ;
	int			len_b = VARSIZE(key_b) - VARHDRSZ;
	int			result = memcmp(VARDATA(key_a), VARDATA(key_b), Min(len_a, len_b));

	if (result == 0)
		result = (len_a > len_b) - (len_a < len_b);
	pfree(key_a);
	pfree(key_b);
	return result;
}

#define COMPARE_ARGS() \
	compare_by_key(PG_GETARG_DATUM(0), PG_GETARG_DATUM(1), \
				   collation_sort(PG_GET_COLLATION()), compares_char(fcinfo))

Datum
ora_sort_lt(PG_FUNCTION_ARGS)
{
	PG_RETURN_BOOL(COMPARE_ARGS() < 0);
}

Datum
ora_sort_le(PG_FUNCTION_ARGS)
{
	PG_RETURN_BOOL(COMPARE_ARGS() <= 0);
}

Datum
ora_sort_eq(PG_FUNCTION_ARGS)
{
	PG_RETURN_BOOL(COMPARE_ARGS() == 0);
}

Datum
ora_sort_ge(PG_FUNCTION_ARGS)
{
	PG_RETURN_BOOL(COMPARE_ARGS() >= 0);
}

Datum
ora_sort_gt(PG_FUNCTION_ARGS)
{
	PG_RETURN_BOOL(COMPARE_ARGS() > 0);
}

Datum
ora_sort_cmp(PG_FUNCTION_ARGS)
{
	PG_RETURN_INT32(COMPARE_ARGS());
}

Datum
ora_sort_hash(PG_FUNCTION_ARGS)
{
	bytea	   *key = datum_sort_key(PG_GETARG_DATUM(0), collation_sort(PG_GET_COLLATION()),
									 compares_char(fcinfo));

	return hash_any((unsigned char *) VARDATA(key), VARSIZE(key) - VARHDRSZ);
}

Datum
ora_sort_hash_extended(PG_FUNCTION_ARGS)
{
	bytea	   *key = datum_sort_key(PG_GETARG_DATUM(0), collation_sort(PG_GET_COLLATION()),
									 compares_char(fcinfo));

	return hash_any_extended((unsigned char *) VARDATA(key), VARSIZE(key) - VARHDRSZ,
							 PG_GETARG_INT64(1));
}

/*
 * Compare strings by their keys, and equal ones by their bytes, so that the result
 * of MIN and the like doesn't depend on the order of the rows.
 */
static int
compare_strings(text *a, text *b, OraSort sort, bool is_char)
{
	int			result = compare_by_key(PointerGetDatum(a), PointerGetDatum(b), sort, is_char);
	int			len_a = VARSIZE_ANY_EXHDR(a);
	int			len_b = VARSIZE_ANY_EXHDR(b);

	if (result == 0)
		result = memcmp(VARDATA_ANY(a), VARDATA_ANY(b), Min(len_a, len_b));
	return result != 0 ? result : (len_a > len_b) - (len_a < len_b);
}

/* The smaller and the larger string, for MIN and MAX with NLS_COMP = LINGUISTIC */
Datum
ora_sort_smaller(PG_FUNCTION_ARGS)
{
	text	   *a = PG_GETARG_TEXT_PP(0);
	text	   *b = PG_GETARG_TEXT_PP(1);

	PG_RETURN_TEXT_P(compare_strings(a, b, collation_sort(PG_GET_COLLATION()),
									 compares_char(fcinfo)) <= 0 ? a : b);
}

Datum
ora_sort_larger(PG_FUNCTION_ARGS)
{
	text	   *a = PG_GETARG_TEXT_PP(0);
	text	   *b = PG_GETARG_TEXT_PP(1);

	PG_RETURN_TEXT_P(compare_strings(a, b, collation_sort(PG_GET_COLLATION()),
									 compares_char(fcinfo)) >= 0 ? a : b);
}

/*
 * _ora_greatest(strings, largest, skip_nulls, is_char): GREATEST or LEAST.  In
 * Oracle these are NULL if one of the strings is.
 */
Datum
ora_sort_greatest(PG_FUNCTION_ARGS)
{
	OraSort		sort = collation_sort(PG_GET_COLLATION());
	bool		largest = PG_GETARG_BOOL(1);
	bool		skip_nulls = PG_GETARG_BOOL(2);
	bool		is_char = PG_GETARG_BOOL(3);
	Datum	   *strings;
	bool	   *nulls;
	int			n;
	text	   *result = NULL;

	deconstruct_array_builtin(PG_GETARG_ARRAYTYPE_P(0), TEXTOID, &strings, &nulls, &n);
	for (int i = 0; i < n; i++)
	{
		text	   *str;
		int			compared;

		if (nulls[i])
		{
			if (skip_nulls)
				continue;
			PG_RETURN_NULL();
		}
		str = DatumGetTextPP(strings[i]);
		compared = result != NULL ? compare_strings(str, result, sort, is_char) : 0;
		if (result == NULL || (largest ? compared > 0 : compared < 0))
			result = str;
	}
	if (result == NULL)
		PG_RETURN_NULL();
	PG_RETURN_TEXT_P(result);
}

/* Sorting first compares the first bytes of the keys, computed once per string */
typedef struct SortState
{
	OraSort		sort;
	bool		is_char;
} SortState;

static int
sort_compare(Datum a, Datum b, SortSupport ssup)
{
	SortState  *state = (SortState *) ssup->ssup_extra;

	return compare_by_key(a, b, state->sort, state->is_char);
}

static Datum
sort_abbreviate(Datum original, SortSupport ssup)
{
	SortState  *state = (SortState *) ssup->ssup_extra;
	bytea	   *key = datum_sort_key(original, state->sort, state->is_char);
	Datum		result = 0;

	memcpy(&result, VARDATA(key), Min(VARSIZE(key) - VARHDRSZ, sizeof(Datum)));
	pfree(key);
	return DatumBigEndianToNative(result);
}

static bool
sort_abbreviate_abort(int memtupcount, SortSupport ssup)
{
	return false;
}

static void
set_sortsupport(SortSupport ssup, bool is_char)
{
	SortState  *state = MemoryContextAlloc(ssup->ssup_cxt, sizeof(SortState));

	state->sort = collation_sort(ssup->ssup_collation);
	state->is_char = is_char;
	ssup->ssup_extra = state;
	ssup->comparator = sort_compare;
	if (ssup->abbreviate)
	{
		ssup->comparator = ssup_datum_unsigned_cmp;
		ssup->abbrev_converter = sort_abbreviate;
		ssup->abbrev_abort = sort_abbreviate_abort;
		ssup->abbrev_full_comparator = sort_compare;
	}
}

Datum
ora_sort_sortsupport(PG_FUNCTION_ARGS)
{
	set_sortsupport((SortSupport) PG_GETARG_POINTER(0), false);
	PG_RETURN_VOID();
}

Datum
ora_sort_char_sortsupport(PG_FUNCTION_ARGS)
{
	set_sortsupport((SortSupport) PG_GETARG_POINTER(0), true);
	PG_RETURN_VOID();
}

/*
 * Get the name of the sort from 'NLS_SORT = name'.
 */
static char *
parse_nls_sort(text *param)
{
	char	   *str = text_to_cstring(param);
	char	   *p = str;
	char	   *end;

	while (isspace((unsigned char) *p))
		p++;
	if (pg_strncasecmp(p, "nls_sort", 8) == 0)
	{
		p += 8;
		while (isspace((unsigned char) *p))
			p++;
		if (*p == '=')
		{
			p++;
			while (isspace((unsigned char) *p) || *p == '\'')
				p++;
			end = p;
			while (isalnum((unsigned char) *end) || *end == '_' || *end == ' ')
				end++;
			while (end > p && end[-1] == ' ')
				end--;
			if (end > p && strspn(end, " '") == strlen(end))
				return pnstrdup(p, end - p);
		}
	}

	ereport(ERROR,
			(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
			 errmsg("ORA-12702: invalid NLS parameter string used in SQL function")));
}

/*
 * NLSSORT: the bytes that a string is sorted by.  With one argument, queries get
 * the sort of the session from ora_sort.c.  BINARY keeps the blanks of CHAR.
 */
Datum
ora_nlssort(PG_FUNCTION_ARGS)
{
	char	   *str;
	char	   *sort = PG_NARGS() > 1 ? parse_nls_sort(PG_GETARG_TEXT_PP(1)) : "BINARY";
	OraSort		known = ORA_SORT_BINARY;
	const char *name = ora_find_sort(sort, &known);
	bytea	   *result;
	size_t		len;

	if (name != NULL && known != ORA_SORT_BINARY)
		PG_RETURN_BYTEA_P(make_sort_key(string_arg(fcinfo), known, false));

	if (name == NULL)
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("the sort \"%s\" is not supported", sort),
				 errdetail("The supported values are in the view \"%s\".",
						   "V$NLS_VALID_VALUES"),
				 errhint("Use COLLATE in ORDER BY for the order of another language.")));

	str = text_to_cstring(string_arg(fcinfo));

	/* Oracle adds a zero byte */
	len = strlen(str) + 1;
	result = palloc(VARHDRSZ + len);
	SET_VARSIZE(result, VARHDRSZ + len);
	memcpy(VARDATA(result), str, len);
	PG_RETURN_BYTEA_P(result);
}

/*
 * NLSSORT(string, 'NLS_SORT = GERMAN') with a constant is the same as the key
 * that queries are sorted by.  Replace it, so that they can use an index on it.
 */
Datum
ora_nlssort_support(PG_FUNCTION_ARGS)
{
	Node	   *request = (Node *) PG_GETARG_POINTER(0);
	Node	   *result = NULL;

	if (IsA(request, SupportRequestSimplify))
	{
		FuncExpr   *expr = ((SupportRequestSimplify *) request)->fcall;

		if (list_length(expr->args) == 2 && IsA(lsecond(expr->args), Const) &&
			!lsecond_node(Const, expr->args)->constisnull)
		{
			text	   *param = DatumGetTextPP(lsecond_node(Const, expr->args)->constvalue);
			OraSort		sort;

			if (ora_find_sort(parse_nls_sort(param), &sort) != NULL &&
				sort != ORA_SORT_BINARY)
				result = ora_sort_key_expr(linitial(expr->args), sort);
		}
	}
	PG_RETURN_POINTER(result);
}

/*
 * NLS_UPPER, NLS_LOWER and NLS_INITCAP with the sort in the second argument.  Some
 * extended sorts have rules of their own:
 *
 * ß is SS in capital letters in the sorts where it is the same as ss.  In XTURKISH
 * and XAZERBAIJANI, i and İ belong together, and ı and I.  In XDUTCH, ij at the
 * start of a word gets two capital letters.
 *
 * In these sorts, the other letters follow Unicode, and not the locale of the
 * database, where C only knows those of ASCII.
 */
typedef char *(*CaseFunction) (const char *buff, size_t nbytes, Oid collid);

static Datum
nls_case(FunctionCallInfo fcinfo, CaseFunction function)
{
	text	   *arg = PG_GETARG_TEXT_PP(0);
	char	   *name = parse_nls_sort(PG_GETARG_TEXT_PP(1));
	OraSort		sort = ORA_SORT_BINARY;
	bool		has_sharp_s;
	bool		is_turkish;
	StringInfoData buf;
	char	   *str;
	char	   *p;
	bool		in_word = false;

	if (ora_find_sort(name, &sort) == NULL && pg_toupper((unsigned char) name[0]) == 'X')
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("the sort \"%s\" is not supported", name)));
	if (!ora_sort_has_case_rules(sort))
		PG_RETURN_TEXT_P(cstring_to_text(function(VARDATA_ANY(arg), VARSIZE_ANY_EXHDR(arg),
												  PG_GET_COLLATION())));
	if (!ora_sort_supported())
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("sorts other than BINARY are not supported with the encoding %s",
						GetDatabaseEncodingName())));
	sort = ORA_SORT_NUMBER(sort);
	has_sharp_s = sort >= ORA_SORT_FIRST_SHARP_S && sort <= ORA_SORT_LAST_SHARP_S;
	is_turkish = sort == ORA_SORT_XTURKISH || sort == ORA_SORT_XAZERBAIJANI;

	str = text_to_cstring(arg);
	str = pg_server_to_any(str, strlen(str), PG_UTF8);
	initStringInfo(&buf);
	for (p = str; *p; p += pg_utf_mblen((unsigned char *) p))
	{
		char32_t	c = utf8_to_unicode((unsigned char *) p);
		bool		upper = function == str_toupper || (function == str_initcap && !in_word);
		unsigned char utf8[5] = {0};

		in_word = pg_u_isalnum(c, false);
		if (upper && is_turkish && c == 'i')
			c = 0x0130;
		else if (!upper && is_turkish && c == 'I')
			c = 0x0131;
		else if (!upper && c == 0x0130)
			c = 'i';
		else if (function == str_toupper && has_sharp_s && c == 0x00DF)
		{
			appendStringInfoString(&buf, "SS");
			continue;
		}
		else if (function == str_initcap && upper && sort == ORA_SORT_XDUTCH &&
				 (c == 'i' || c == 'I') && (p[1] == 'j' || p[1] == 'J'))
		{
			appendStringInfoString(&buf, "IJ");
			p++;
			continue;
		}
		else if (upper)
			c = function == str_initcap ? unicode_titlecase_simple(c) : unicode_uppercase_simple(c);
		else
			c = unicode_lowercase_simple(c);
		unicode_to_utf8(c, utf8);
		appendStringInfoString(&buf, (char *) utf8);
	}
	PG_RETURN_TEXT_P(cstring_to_text(pg_any_to_server(buf.data, buf.len, PG_UTF8)));
}

Datum
ora_nls_upper(PG_FUNCTION_ARGS)
{
	return nls_case(fcinfo, str_toupper);
}

Datum
ora_nls_lower(PG_FUNCTION_ARGS)
{
	return nls_case(fcinfo, str_tolower);
}

Datum
ora_nls_initcap(PG_FUNCTION_ARGS)
{
	return nls_case(fcinfo, str_initcap);
}
