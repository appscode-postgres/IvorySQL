/*-------------------------------------------------------------------------
 *
 * scansup.c
 *	  scanner support routines used by the core lexer
 *
 * Portions Copyright (c) 1996-2026, PostgreSQL Global Development Group
 * Portions Copyright (c) 1994, Regents of the University of California
 * Portions Copyright (c) 2023-2026, IvorySQL Global Development Team
 *
 *
 * IDENTIFICATION
 *	  src/backend/parser/scansup.c
 *
 *-------------------------------------------------------------------------
 */
#include "postgres.h"

#include <ctype.h>

#include "common/ident_fold.h"
#include "mb/pg_wchar.h"
#include "parser/scansup.h"
#include "utils/guc.h"
#include "utils/ora_compatible.h"


/*
 * downcase_truncate_identifier() --- do appropriate downcasing and
 * truncation of an unquoted identifier.  Optionally warn of truncation.
 *
 * Returns a palloc'd string containing the adjusted identifier.
 *
 * Note: in some usages the passed string is not null-terminated.
 *
 * Note: the API of this function is designed to allow for downcasing
 * transformations that increase the string length, but we don't yet
 * support that.  If you want to implement it, you'll need to fix
 * SplitIdentifierString() in utils/adt/varlena.c.
 */
char *
downcase_truncate_identifier(const char *ident, int len, bool warn)
{
	return downcase_identifier(ident, len, warn, true);
}

/*
 * In Oracle mode, a name without double quotes is the same in upper and lower case
 * for all letters, see ident_fold.c.  This converts the characters outside ASCII
 * in place, in the encoding of the database, and returns the new length, which can
 * be smaller.
 *
 * It is a function of its own, as nearly all names are in ASCII.
 */
static pg_noinline int
fold_high_characters(char *str, int len, bool upper)
{
	static unsigned char single_byte[2][128];	/* 0 if not known yet */
	int			encoding = GetDatabaseEncoding();
	bool		single = pg_database_encoding_max_length() == 1;
	char	   *in = str;
	char	   *out = str;
	char	   *end = str + len;

	if (encoding == PG_SQL_ASCII)
		return len;
	if (encoding == PG_UTF8)
	{
		len = ident_fold_utf8(str, len, upper);
		str[len] = '\0';
		return len;
	}

	while (in < end)
	{
		unsigned char up[MAX_UNICODE_EQUIVALENT_STRING];
		unsigned char low[MAX_UNICODE_EQUIVALENT_STRING];
		unsigned char *cached = NULL;
		int			l = 1;
		int			outlen;
		char32_t	c;

		if (!IS_HIGHBIT_SET(*in))
		{
			*out++ = *in++;
			continue;
		}
		if (single)
		{
			cached = &single_byte[upper][(unsigned char) *in - 128];
			if (*cached != 0)
			{
				*out++ = (char) *cached;
				in++;
				continue;
			}
		}
		else
			l = pg_mblen_range(in, end);

		/*
		 * Both forms must exist in this encoding with the same length, as in
		 * ident_fold_utf8.
		 */
		c = pg_server_to_unicode(in, l);
		if (c >= 0x80 &&
			pg_unicode_to_server_noerror(ident_fold_char(c, true), up) &&
			pg_unicode_to_server_noerror(ident_fold_char(c, false), low) &&
			(outlen = strlen((char *) up)) <= l &&
			strlen((char *) low) == outlen)
			memcpy(out, upper ? up : low, outlen);
		else
		{
			outlen = l;
			memmove(out, in, l);
		}

		/*
		 * Without a code point, the conversion functions may not be loaded yet.
		 * The one from Unicode is loaded before the one that we got it from.
		 */
		if (cached && c != 0)
			*cached = (unsigned char) *out;
		out += outlen;
		in += l;
	}
	*out = '\0';
	return out - str;
}

/*
 * a workhorse for downcase_truncate_identifier
 */
char *
downcase_identifier(const char *ident, int len, bool warn, bool truncate)
{
	char	   *result;
	int			i;
	bool		enc_is_single_byte;
	bool		oracle = (compatible_db == ORA_PARSER);
	bool		high = false;

	result = palloc(len + 1);
	enc_is_single_byte = pg_database_encoding_max_length() == 1;

	/*
	 * SQL99 specifies Unicode-aware case normalization, which we don't yet
	 * have the infrastructure for.  Instead we use tolower() to provide a
	 * locale-aware translation.  However, there are some locales where this
	 * is not right either (eg, Turkish may do strange things with 'i' and
	 * 'I').  Our current compromise is to use tolower() for characters with
	 * the high bit set, as long as they aren't part of a multi-byte
	 * character, and use an ASCII-only downcasing for 7-bit characters.
	 *
	 * Oracle mode has a rule of its own for characters with the high bit set.
	 */
	for (i = 0; i < len; i++)
	{
		unsigned char ch = (unsigned char) ident[i];

		if (ch >= 'A' && ch <= 'Z')
			ch += 'a' - 'A';
		else if (IS_HIGHBIT_SET(ch))
		{
			if (oracle)
				high = true;
			else if (enc_is_single_byte && isupper(ch))
				ch = tolower(ch);
		}
		result[i] = (char) ch;
	}
	result[i] = '\0';

	if (high)
		len = fold_high_characters(result, len, false);

	if (len >= NAMEDATALEN && truncate)
		truncate_identifier(result, len, warn);

	return result;
}

char *
upcase_identifier(const char *ident, int len, bool warn, bool truncate)
{
	char	   *result;
	int			i;
	bool		enc_is_single_byte;
	bool		oracle = (compatible_db == ORA_PARSER);
	bool		high = false;

	result = palloc(len + 1);
	enc_is_single_byte = pg_database_encoding_max_length() == 1;

	/* See downcase_identifier */
	for (i = 0; i < len; i++)
	{
		unsigned char ch = (unsigned char) ident[i];

		if (ch >= 'a' && ch <= 'z')
			ch -= 'a' - 'A';
		else if (IS_HIGHBIT_SET(ch))
		{
			if (oracle)
				high = true;
			else if (enc_is_single_byte && islower(ch))
				ch = toupper(ch);
		}
		result[i] = (char) ch;
	}
	result[i] = '\0';

	if (high)
		len = fold_high_characters(result, len, true);

	if (len >= NAMEDATALEN && truncate)
		truncate_identifier(result, len, warn);

	return result;
}

/* Does upcase_identifier or downcase_identifier return the same name? */
static bool
same_identifier(const char *ident, int len, bool upper)
{
	char	   *other;
	bool		result;

	other = upper ? upcase_identifier(ident, len, false, false) :
		downcase_identifier(ident, len, false, false);
	result = strlen(other) == len && memcmp(other, ident, len) == 0;
	pfree(other);
	return result;
}

bool
identifier_is_upper(const char *ident, int len)
{
	return same_identifier(ident, len, true);
}

bool
identifier_is_lower(const char *ident, int len)
{
	return same_identifier(ident, len, false);
}

char *
identifier_case_transform(const char *ident, int len)
{
	char *upper_ident = NULL, *lower_ident = NULL, *result = NULL;

	/* The caller cuts a name that is too long; it couldn't be compared here. */
	upper_ident = upcase_identifier(ident, len, false, false);
	lower_ident = downcase_identifier(ident, len, false, false);

	if (strcmp(upper_ident, ident) == 0)
	{
		result = lower_ident;
		pfree(upper_ident);
	}
	else if (strcmp(lower_ident, ident) == 0)
	{
		result = upper_ident;
		pfree(lower_ident);
	}
	else
	{
		result = palloc0(len + 1);
		memcpy(result, ident, len);
		pfree(upper_ident);
		pfree(lower_ident);
	}

	return result;
}

/*
 * truncate_identifier() --- truncate an identifier to NAMEDATALEN-1 bytes.
 *
 * The given string is modified in-place, if necessary.  A warning is
 * issued if requested.
 *
 * We require the caller to pass in the string length since this saves a
 * strlen() call in some common usages.
 */
void
truncate_identifier(char *ident, int len, bool warn)
{
	if (len >= NAMEDATALEN)
	{
		len = pg_mbcliplen(ident, len, NAMEDATALEN - 1);
		if (warn)
			ereport(NOTICE,
					(errcode(ERRCODE_NAME_TOO_LONG),
					 errmsg("identifier \"%s\" will be truncated to \"%.*s\"",
							ident, len, ident)));
		ident[len] = '\0';
	}
}

/*
 * scanner_isspace() --- return true if flex scanner considers char whitespace
 *
 * This should be used instead of the potentially locale-dependent isspace()
 * function when it's important to match the lexer's behavior.
 *
 * In principle we might need similar functions for isalnum etc, but for the
 * moment only isspace seems needed.
 */
bool
scanner_isspace(char ch)
{
	/* This must match scan.l's list of {space} characters */
	if (ch == ' ' ||
		ch == '\t' ||
		ch == '\n' ||
		ch == '\r' ||
		ch == '\v' ||
		ch == '\f')
		return true;
	return false;
}
