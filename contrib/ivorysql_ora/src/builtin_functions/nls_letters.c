/*-------------------------------------------------------------------------
 *
 * nls_letters.c
 *	  LIKE, INSTR and other functions that find strings in others by NLS_SORT
 *
 * Queries use these if NLS_COMP is LINGUISTIC, see ora_compare.c.  Strings are
 * compared letter by letter, and two letters are equal if they have the same key.
 * A letter of the sort can have several characters: with NLS_SORT = XSPANISH, ch
 * is a letter, and LIKE 'c%' doesn't find it.  It is searched from each character
 * on, so LIKE '%h%' does find it, and the wildcard _ is one character.
 *
 * Characters that don't count in a sort, such as punctuation in GENERIC_M_CI, are
 * skipped before a letter that is searched, but not at the end of a string that
 * LIKE compares.  If only such characters are searched, they are found as they are.
 *
 * Copyright (c) 2026, PostgreSQL Global Development Group
 *
 * contrib/ivorysql_ora/src/builtin_functions/nls_letters.c
 *
 *-------------------------------------------------------------------------
 */
#include "postgres.h"

#include "common/hashfn.h"
#include "fmgr.h"
#include "lib/stringinfo.h"
#include "mb/pg_wchar.h"
#include "miscadmin.h"
#include "nodes/supportnodes.h"
#include "utils/builtins.h"
#include "utils/hsearch.h"
#include "utils/lsyscache.h"
#include "utils/memutils.h"
#include "utils/ora_nls.h"
#include "varatt.h"

#include "../include/common_datatypes.h"
#include "nls_sort.h"

PG_FUNCTION_INFO_V1(ora_linguistic_like);
PG_FUNCTION_INFO_V1(ora_compare_support);
PG_FUNCTION_INFO_V1(ora_same_string);
PG_FUNCTION_INFO_V1(ora_linguistic_instr);
PG_FUNCTION_INFO_V1(ora_linguistic_instr_number);
PG_FUNCTION_INFO_V1(ora_linguistic_replace);
PG_FUNCTION_INFO_V1(ora_linguistic_trim);
PG_FUNCTION_INFO_V1(ora_linguistic_translate);

/*
 * A letter is the number of its key.  Letters that don't count have a number for
 * their characters instead, which is odd.
 */
typedef int32 Letter;

#define DOES_NOT_COUNT(letter) (((letter) & 1) != 0)

/* A string whose letters are only looked up where they are needed */
typedef struct Letters
{
	OraSort		sort;
	const char *str;			/* in the encoding of the database */
	const unsigned char *utf8;
	int			n;				/* characters */
	int		   *starts;			/* first byte of each one, and the end */
	int		   *utf8_starts;
	Letter	   *letters;		/* that start at a character, or -1 */
	uint8	   *lengths;		/* their characters */
} Letters;

/*
 * The letters with a number.  They stay until another sort is used, or until there
 * are very many of them; "generation" is another number then.
 */
typedef struct LetterKey
{
	const char *key;
	int			len;
	bool		counts;
} LetterKey;

typedef struct KnownLetter
{
	LetterKey	key;			/* hash key */
	Letter		letter;
} KnownLetter;

typedef struct KnownChar
{
	char32_t	c;				/* hash key */
	Letter		letter;
} KnownChar;

#define MAX_KNOWN_LETTERS 20000

/* The longest letter that is cut from the end of a string */
#define MAX_TRIMMED_CHARS 4

static MemoryContext known_cxt = NULL;
static HTAB *known_letters = NULL;	/* by their keys */
static HTAB *known_chars = NULL;	/* those with one character */
static OraSort known_sort = ORA_SORT_BINARY;
static uint64 generation = 0;
static bytea *empty_key;		/* the key of an empty string */

static uint32
hash_letter(const void *key, Size size)
{
	const LetterKey *letter = (const LetterKey *) key;

	return hash_bytes((const unsigned char *) letter->key, letter->len);
}

static int
compare_letters(const void *a, const void *b, Size size)
{
	const LetterKey *l = (const LetterKey *) a;
	const LetterKey *r = (const LetterKey *) b;

	return l->len == r->len && l->counts == r->counts &&
		memcmp(l->key, r->key, l->len) == 0 ? 0 : 1;
}

/* This comes before the other functions in each call from SQL */
static void
prepare_letters(OraSort sort)
{
	HASHCTL		ctl;
	MemoryContext oldcxt;

	if (known_chars != NULL && known_sort == sort &&
		hash_get_num_entries(known_letters) < MAX_KNOWN_LETTERS &&
		hash_get_num_entries(known_chars) < MAX_KNOWN_LETTERS)
		return;

	known_letters = known_chars = NULL;
	generation++;
	if (known_cxt == NULL)
		known_cxt = AllocSetContextCreate(TopMemoryContext, "letters of NLS_SORT",
										  ALLOCSET_DEFAULT_SIZES);
	else
		MemoryContextReset(known_cxt);

	oldcxt = MemoryContextSwitchTo(known_cxt);
	empty_key = ora_make_sort_key(cstring_to_text(""), sort);
	ctl.hcxt = known_cxt;
	ctl.keysize = sizeof(LetterKey);
	ctl.entrysize = sizeof(KnownLetter);
	ctl.hash = hash_letter;
	ctl.match = compare_letters;
	known_letters = hash_create("letters of NLS_SORT", 256, &ctl,
								HASH_ELEM | HASH_FUNCTION | HASH_COMPARE | HASH_CONTEXT);
	ctl.keysize = sizeof(char32_t);
	ctl.entrysize = sizeof(KnownChar);
	known_chars = hash_create("characters of NLS_SORT", 256, &ctl,
							  HASH_ELEM | HASH_BLOBS | HASH_CONTEXT);
	known_sort = sort;
	MemoryContextSwitchTo(oldcxt);
}

/* The number of a letter, which has these bytes in the encoding of the database */
static Letter
number_of_letter(const char *str, int len, OraSort sort)
{
	text	   *arg = cstring_to_text_with_len(str, len);
	bytea	   *key = ora_make_sort_key(arg, sort);
	LetterKey	letter;
	KnownLetter *known;
	bool		found;

	letter.counts = VARSIZE(key) != VARSIZE(empty_key) ||
		memcmp(VARDATA(key), VARDATA(empty_key), VARSIZE(key) - VARHDRSZ) != 0;
	letter.key = letter.counts ? VARDATA(key) : str;
	letter.len = letter.counts ? VARSIZE(key) - VARHDRSZ : len;

	known = hash_search(known_letters, &letter, HASH_FIND, NULL);
	if (known == NULL)
	{
		char	   *copy = MemoryContextAlloc(known_cxt, letter.len);
		Letter		number = (Letter) hash_get_num_entries(known_letters) * 2;

		memcpy(copy, letter.key, letter.len);
		letter.key = copy;

		/*
		 * In the binary sorts each character counts.  BINARY_AI compares whole
		 * strings without their accents, but doesn't skip them here.
		 */
		if (!letter.counts && ORA_SORT_NUMBER(sort) != 0)
			number++;
		known = hash_search(known_letters, &letter, HASH_ENTER, &found);
		known->letter = number;
	}
	pfree(key);
	pfree(arg);
	return known->letter;
}

static void
get_letters(Letters *result, const char *str, int len, OraSort sort)
{
	char	   *utf8 = len > 0 ? pg_server_to_any(str, len, PG_UTF8) : NULL;
	int			pos = 0;
	int			utf8_pos = 0;

	memset(result, 0, sizeof(Letters));
	result->sort = sort;
	result->str = str;
	result->utf8 = (unsigned char *) (utf8 != NULL ? utf8 : str);
	result->starts = MemoryContextAllocHuge(CurrentMemoryContext,
											(len + (Size) 1) * sizeof(int));
	result->utf8_starts = result->starts;
	if (utf8 != NULL && utf8 != str)
		result->utf8_starts = MemoryContextAllocHuge(CurrentMemoryContext,
													 (len + (Size) 1) * sizeof(int));
	while (pos < len)
	{
		result->starts[result->n] = pos;
		pos += pg_mblen_range(str + pos, str + len);
		if (result->utf8_starts != result->starts)
		{
			result->utf8_starts[result->n] = utf8_pos;
			utf8_pos += pg_utf_mblen(result->utf8 + utf8_pos);
		}
		result->n++;
	}
	result->starts[result->n] = len;
	if (result->utf8_starts != result->starts)
		result->utf8_starts[result->n] = utf8_pos;
	result->letters = MemoryContextAllocHuge(CurrentMemoryContext,
											 (result->n + (Size) 1) * sizeof(Letter));
	memset(result->letters, 0xFF, (result->n + (Size) 1) * sizeof(Letter));
	result->lengths = MemoryContextAllocHuge(CurrentMemoryContext, result->n + (Size) 1);
}

static void
get_letters_of_arg(Letters *result, FunctionCallInfo fcinfo, int arg, OraSort sort)
{
	text	   *str = PG_GETARG_TEXT_PP(arg);

	get_letters(result, VARDATA_ANY(str), VARSIZE_ANY_EXHDR(str), sort);
}

/* The letter of a single character, without what is after it */
static Letter
character_at(Letters *str, int index)
{
	char32_t	c = utf8_to_unicode(str->utf8 + str->utf8_starts[index]);
	KnownChar  *known = hash_search(known_chars, &c, HASH_FIND, NULL);
	Letter		letter;

	if (known != NULL)
		return known->letter;
	letter = number_of_letter(str->str + str->starts[index],
							  str->starts[index + 1] - str->starts[index], str->sort);
	known = hash_search(known_chars, &c, HASH_ENTER, NULL);
	known->letter = letter;
	return letter;
}

/* The letter that starts at a character, which isn't the end of the string */
static Letter
letter_at(Letters *str, int index)
{
	const unsigned char *start;
	const unsigned char *letter_end;
	int			nchars = 0;

	if (str->letters[index] >= 0)
		return str->letters[index];

	CHECK_FOR_INTERRUPTS();
	start = str->utf8 + str->utf8_starts[index];
	letter_end = start + ora_letter_length(start, str->utf8 + str->utf8_starts[str->n], str->sort);
	while (str->utf8 + str->utf8_starts[index + nchars] < letter_end)
		nchars++;
	Assert(nchars > 0 && nchars <= PG_UINT8_MAX);
	str->lengths[index] = nchars;
	if (nchars == 1)
		str->letters[index] = character_at(str, index);
	else
		str->letters[index] = number_of_letter(str->str + str->starts[index],
											   str->starts[index + nchars] - str->starts[index],
											   str->sort);
	return str->letters[index];
}

/*
 * Divide a string into the letters to search.  Returns their number.  If one of
 * them counts, those that don't are left out.
 */
static int
get_part(Letter *part, const char *str, int len, OraSort sort)
{
	Letters		letters;
	int			n = 0;
	bool		counts = false;

	get_letters(&letters, str, len, sort);
	for (int i = 0; i < letters.n; i += letters.lengths[i])
	{
		part[n] = letter_at(&letters, i);
		counts |= !DOES_NOT_COUNT(part[n]);
		n++;
	}
	if (counts)
	{
		int			all = n;

		n = 0;
		for (int i = 0; i < all; i++)
		{
			if (!DOES_NOT_COUNT(part[i]))
				part[n++] = part[i];
		}
	}
	return n;
}

/*
 * Are these letters in a string, and the first one at this character?  Returns
 * the character after them, or -1.
 */
static int
found_at(Letters *str, int index, const Letter *part, int npart)
{
	for (int i = 0; i < npart;)
	{
		Letter		letter;

		if (index >= str->n)
			return -1;
		letter = letter_at(str, index);
		if (letter == part[i])
			i++;
		else if (i == 0 || !DOES_NOT_COUNT(letter) || DOES_NOT_COUNT(part[i]))
			return -1;
		index += str->lengths[index];
	}
	return index;
}


/* ----------
 * LIKE
 * ----------
 */

/* Instead of a letter: the pattern has % or _ here */
#define ANY_STRING	(-1)
#define ANY_CHAR	(-2)

/* A pattern stays for the next call */
typedef struct LikePattern
{
	MemoryContext cxt;
	text	   *pattern;
	OraSort		sort;
	uint64		generation;		/* of the numbers of letters */
	Letter	   *parts;
	int			nparts;
} LikePattern;

/* Divide a pattern, where a backslash is the escape character */
static void
parse_pattern(LikePattern *like, text *pattern, OraSort sort)
{
	const char *p;
	const char *end;
	StringInfoData part;
	MemoryContext oldcxt;

	like->pattern = NULL;
	MemoryContextReset(like->cxt);
	oldcxt = MemoryContextSwitchTo(like->cxt);
	p = VARDATA_ANY(pattern);
	end = p + VARSIZE_ANY_EXHDR(pattern);
	like->parts = MemoryContextAllocHuge(like->cxt, (end - p + 1) * sizeof(Letter));
	like->nparts = 0;
	initStringInfo(&part);
	while (p < end)
	{
		if (*p == '%' || *p == '_')
		{
			like->nparts += get_part(like->parts + like->nparts, part.data, part.len, sort);
			resetStringInfo(&part);
			like->parts[like->nparts++] = *p == '%' ? ANY_STRING : ANY_CHAR;
			p++;
			continue;
		}
		if (*p == '\\' && ++p >= end)
			ereport(ERROR,
					(errcode(ERRCODE_INVALID_ESCAPE_SEQUENCE),
					 errmsg("LIKE pattern must not end with escape character")));
		appendBinaryStringInfo(&part, p, pg_mblen_range(p, end));
		p += pg_mblen_range(p, end);
	}
	like->nparts += get_part(like->parts + like->nparts, part.data, part.len, sort);
	like->sort = sort;
	like->generation = generation;
	like->pattern = (text *) palloc(VARSIZE_ANY(pattern));
	memcpy(like->pattern, pattern, VARSIZE_ANY(pattern));
	MemoryContextSwitchTo(oldcxt);
}

/* _ora_like(string, pattern, sort) */
Datum
ora_linguistic_like(PG_FUNCTION_ARGS)
{
	text	   *pattern = PG_GETARG_TEXT_PP(1);
	OraSort		sort = (OraSort) PG_GETARG_INT32(2);
	LikePattern *like = (LikePattern *) fcinfo->flinfo->fn_extra;
	Letters		str;
	int			i = 0,
				j = 0;
	int			last_any = -1;
	int			retry = 0;

	prepare_letters(sort);
	if (like == NULL)
	{
		like = MemoryContextAllocZero(fcinfo->flinfo->fn_mcxt, sizeof(LikePattern));
		like->cxt = AllocSetContextCreate(fcinfo->flinfo->fn_mcxt, "LIKE pattern",
										  ALLOCSET_SMALL_SIZES);
		fcinfo->flinfo->fn_extra = like;
	}
	if (like->pattern == NULL || like->sort != sort || like->generation != generation ||
		VARSIZE_ANY(like->pattern) != VARSIZE_ANY(pattern) ||
		memcmp(like->pattern, pattern, VARSIZE_ANY(pattern)) != 0)
		parse_pattern(like, pattern, sort);
	get_letters_of_arg(&str, fcinfo, 0, sort);

	/*
	 * Only the last % must be tried with more characters: what is between two of
	 * them can take the first place where it's found.
	 */
	while (i < str.n)
	{
		Letter		part = j < like->nparts ? like->parts[j] : 0;
		Letter		letter;

		CHECK_FOR_INTERRUPTS();
		if (part == ANY_STRING)
		{
			last_any = j++;
			/* The rest of the string is found by it */
			if (j == like->nparts)
				PG_RETURN_BOOL(true);
			retry = i;
			continue;
		}
		if (part == ANY_CHAR)
		{
			i++;
			j++;
			continue;
		}
		letter = letter_at(&str, i);
		if (j < like->nparts && letter == part)
		{
			i += str.lengths[i];
			j++;
		}
		else if (j < like->nparts && DOES_NOT_COUNT(letter) && !DOES_NOT_COUNT(part))
			i += str.lengths[i];
		else if (last_any >= 0)
		{
			j = last_any + 1;
			i = ++retry;
		}
		else
			PG_RETURN_BOOL(false);
	}
	while (j < like->nparts && like->parts[j] == ANY_STRING)
		j++;
	PG_RETURN_BOOL(j == like->nparts);
}

/*
 * _ora_same_string(a, b, sort): are their whole keys the same?
 */
Datum
ora_same_string(PG_FUNCTION_ARGS)
{
	OraSort		sort = (OraSort) PG_GETARG_INT32(2);
	bytea	   *a = ora_make_sort_key(PG_GETARG_TEXT_PP(0), sort);
	bytea	   *b = ora_make_sort_key(PG_GETARG_TEXT_PP(1), sort);

	PG_RETURN_BOOL(VARSIZE(a) == VARSIZE(b) &&
				   memcmp(VARDATA(a), VARDATA(b), VARSIZE(a) - VARHDRSZ) == 0);
}

/*
 * How many rows do these functions find?  _ora_same_string() is always used after
 * a comparison of keys, and _ora_like() after the operator LIKE if different
 * strings are never equal in the sort: then nearly all that is left.
 */
Datum
ora_compare_support(PG_FUNCTION_ARGS)
{
	Node	   *request = (Node *) PG_GETARG_POINTER(0);

	if (IsA(request, SupportRequestSelectivity))
	{
		SupportRequestSelectivity *req = (SupportRequestSelectivity *) request;
		Node	   *sort = list_length(req->args) == 3 ? lthird(req->args) : NULL;

		if (sort != NULL && IsA(sort, Const) && !((Const *) sort)->constisnull)
		{
			char	   *name = get_func_name(req->funcid);

			req->selectivity = (name != NULL && strcmp(name, "_ora_like") == 0 &&
								!ora_sort_is_exact(DatumGetInt32(((Const *) sort)->constvalue))) ?
				0.005 : 1.0;
			PG_RETURN_POINTER(req);
		}
	}
	PG_RETURN_POINTER(NULL);
}


/* ----------
 * Functions
 * ----------
 */

/*
 * _ora_instr(string, substring, position, occurrence, sort, bytes): as INSTR, or
 * INSTRB, where positions are bytes
 */
static int32
find_part(FunctionCallInfo fcinfo, int64 from, int32 occurrence)
{
	OraSort		sort = (OraSort) PG_GETARG_INT32(4);
	bool		bytes = PG_GETARG_BOOL(5);
	Letters		str;
	text	   *arg = PG_GETARG_TEXT_PP(1);
	Letter	   *part;
	int			npart;

	if (occurrence <= 0)
		ereport(ERROR,
				(errcode(ERRCODE_PROGRAM_LIMIT_EXCEEDED),
				 errmsg("The parameter of occurrence must be positive")));
	prepare_letters(sort);
	get_letters_of_arg(&str, fcinfo, 0, sort);
	part = MemoryContextAllocHuge(CurrentMemoryContext,
								  (VARSIZE_ANY_EXHDR(arg) + (Size) 1) * sizeof(Letter));
	npart = get_part(part, VARDATA_ANY(arg), VARSIZE_ANY_EXHDR(arg), sort);
	if (from == 0 || npart == 0)
		return 0;

#define PLACE(i) (bytes ? str.starts[i] : (i))
	if (from > 0)
	{
		for (int i = 0; i < str.n; i++)
		{
			CHECK_FOR_INTERRUPTS();
			if (PLACE(i) >= from - 1 && found_at(&str, i, part, npart) >= 0 && --occurrence == 0)
				return PLACE(i) + 1;
		}
	}
	else
	{
		from += PLACE(str.n);
		for (int i = str.n - 1; i >= 0; i--)
		{
			CHECK_FOR_INTERRUPTS();
			if (PLACE(i) <= from && found_at(&str, i, part, npart) >= 0 && --occurrence == 0)
				return PLACE(i) + 1;
		}
	}
#undef PLACE
	return 0;
}

Datum
ora_linguistic_instr(PG_FUNCTION_ARGS)
{
	PG_RETURN_INT32(find_part(fcinfo, PG_GETARG_INT32(2), PG_GETARG_INT32(3)));
}

Datum
ora_linguistic_instr_number(PG_FUNCTION_ARGS)
{
	PG_RETURN_INT32(find_part(fcinfo, get_integer_arg(PG_GETARG_DATUM(2)),
							  get_integer_arg(PG_GETARG_DATUM(3))));
}

static Datum
string_result(FunctionCallInfo fcinfo, StringInfo buf)
{
	/* as an empty string is */
	if (buf->len == 0)
		PG_RETURN_NULL();
	PG_RETURN_TEXT_P(cstring_to_text_with_len(buf->data, buf->len));
}

/* _ora_replace(string, search, replacement, sort), which isn't strict */
Datum
ora_linguistic_replace(PG_FUNCTION_ARGS)
{
	OraSort		sort = (OraSort) PG_GETARG_INT32(3);
	Letters		str;
	Letter	   *search = NULL;
	int			nsearch = 0;
	text	   *to = PG_ARGISNULL(2) ? NULL : PG_GETARG_TEXT_PP(2);
	StringInfoData buf;

	if (PG_ARGISNULL(0))
		PG_RETURN_NULL();
	prepare_letters(sort);
	get_letters_of_arg(&str, fcinfo, 0, sort);
	if (!PG_ARGISNULL(1))
	{
		text	   *arg = PG_GETARG_TEXT_PP(1);

		search = MemoryContextAllocHuge(CurrentMemoryContext,
										(VARSIZE_ANY_EXHDR(arg) + (Size) 1) * sizeof(Letter));
		nsearch = get_part(search, VARDATA_ANY(arg), VARSIZE_ANY_EXHDR(arg), sort);
	}

	initStringInfo(&buf);
	for (int i = 0; i < str.n;)
	{
		int			end = nsearch > 0 ? found_at(&str, i, search, nsearch) : -1;

		CHECK_FOR_INTERRUPTS();
		if (end >= 0)
		{
			if (to != NULL)
				appendBinaryStringInfo(&buf, VARDATA_ANY(to), VARSIZE_ANY_EXHDR(to));
			i = end;
		}
		else
		{
			appendBinaryStringInfo(&buf, str.str + str.starts[i], str.starts[i + 1] - str.starts[i]);
			i++;
		}
	}
	return string_result(fcinfo, &buf);
}

/*
 * The places of the letters of a string, for functions that take letters from it.
 * Returns their number; the place after them is the end of the string.
 */
static int
divide_string(Letters *str, int **places)
{
	int			n = 0;

	*places = MemoryContextAllocHuge(CurrentMemoryContext, (str->n + (Size) 1) * sizeof(int));
	for (int i = 0; i < str->n; i += str->lengths[i])
	{
		(void) letter_at(str, i);
		(*places)[n++] = i;
	}
	(*places)[n] = str->n;
	return n;
}

/* Which one of the letters of a string is this?  Or -1. */
static int
find_letter_in(Letters *str, const int *places, int n, Letter letter)
{
	for (int i = 0; i < n; i++)
	{
		if (str->letters[places[i]] == letter)
			return i;
	}
	return -1;
}

/*
 * The first character that stays if these letters are cut at the start.  A
 * character that doesn't count goes together with the letter after it.
 */
static int
trim_start(Letters *str, Letters *set, const int *set_places, int nset)
{
	int			first = 0;

	for (int i = 0; i < str->n;)
	{
		Letter		letter = letter_at(str, i);

		i += str->lengths[i];
		if (find_letter_in(set, set_places, nset, letter) >= 0)
			first = i;
		else if (!DOES_NOT_COUNT(letter))
			break;
	}
	return first;
}

/*
 * The same at the end, before which "first" characters are cut already.  This goes
 * character by character, so h is found in ch, too.
 */
static int
trim_end(Letters *str, Letters *set, const int *set_places, int nset, int first)
{
	int			last = str->n;

	for (int i = last; i > first;)
	{
		Letter		letter = 0;
		int			length;

		/* A letter of several characters that ends here, or one character */
		for (length = Min(i - first, MAX_TRIMMED_CHARS); length > 1; length--)
		{
			letter = letter_at(str, i - length);
			if (str->lengths[i - length] == length &&
				find_letter_in(set, set_places, nset, letter) >= 0)
				break;
		}
		if (length == 1)
			letter = character_at(str, i - 1);
		i -= length;
		if (find_letter_in(set, set_places, nset, letter) >= 0)
			last = i;
		else if (!DOES_NOT_COUNT(letter))
			break;
	}
	return last;
}

/* _ora_trim(string, letters, left, right, sort) */
Datum
ora_linguistic_trim(PG_FUNCTION_ARGS)
{
	OraSort		sort = (OraSort) PG_GETARG_INT32(4);
	Letters		str;
	Letters		set;
	int		   *set_places;
	int			nset;
	int			first = 0;
	int			last;

	prepare_letters(sort);
	get_letters_of_arg(&str, fcinfo, 0, sort);
	get_letters_of_arg(&set, fcinfo, 1, sort);
	nset = divide_string(&set, &set_places);
	last = str.n;
	if (PG_GETARG_BOOL(2))
		first = trim_start(&str, &set, set_places, nset);
	if (PG_GETARG_BOOL(3))
		last = trim_end(&str, &set, set_places, nset, first);
	if (last <= first)
		PG_RETURN_NULL();
	PG_RETURN_TEXT_P(cstring_to_text_with_len(str.str + str.starts[first],
											  str.starts[last] - str.starts[first]));
}

/* _ora_translate(string, from, to, sort) */
Datum
ora_linguistic_translate(PG_FUNCTION_ARGS)
{
	OraSort		sort = (OraSort) PG_GETARG_INT32(3);
	Letters		str;
	Letters		from;
	Letters		to;
	int		   *places;
	int		   *from_places;
	int		   *to_places;
	int			n;
	int			nfrom;
	int			nto;
	StringInfoData buf;

	prepare_letters(sort);
	get_letters_of_arg(&str, fcinfo, 0, sort);
	get_letters_of_arg(&from, fcinfo, 1, sort);
	get_letters_of_arg(&to, fcinfo, 2, sort);
	n = divide_string(&str, &places);
	nfrom = divide_string(&from, &from_places);
	nto = divide_string(&to, &to_places);
	initStringInfo(&buf);
	for (int i = 0; i < n; i++)
	{
		Letters    *source = &str;
		int			start = places[i];
		int			end = places[i + 1];
		int			index = find_letter_in(&from, from_places, nfrom, str.letters[start]);

		CHECK_FOR_INTERRUPTS();
		if (index >= nto)
			continue;
		if (index >= 0)
		{
			source = &to;
			start = to_places[index];
			end = to_places[index + 1];
		}
		appendBinaryStringInfo(&buf, source->str + source->starts[start],
							   source->starts[end] - source->starts[start]);
	}
	return string_result(fcinfo, &buf);
}
