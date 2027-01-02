/*-------------------------------------------------------------------------
 *
 * ident_fold.c
 *	  Upper and lower case of the letters in names, in Oracle mode
 *
 * Without double quotes, names are the same if they have the same upper case, and
 * not only for the letters of ASCII.  Each character is converted by itself and
 * the result doesn't depend on a locale, so that a name means the same table in
 * every database, and in psql as in the server.
 *
 * This has some consequences.  The German sharp s has no upper case that is one
 * character, so it is a letter of its own, and not SS.  The Turkish dotless i has
 * the upper case I, so in a name it is the same as i, but the dotted capital I is
 * an upper case letter of its own.  Both forms of the Greek small sigma are the
 * same.
 *
 * Portions Copyright (c) 2026-2027, IvorySQL Global Development Team
 *
 * IDENTIFICATION
 *	  src/common/ident_fold.c
 *
 *-------------------------------------------------------------------------
 */
#ifndef FRONTEND
#include "postgres.h"
#else
#include "postgres_fe.h"
#endif

#include "common/ident_fold.h"
#include "common/unicode_case.h"
#include "mb/pg_wchar.h"

/*
 * The upper case of a character, or the lower case of this upper case.
 *
 * As the catalogs have the lower case, it must be possible to get the upper case
 * from that again.  If it isn't, the upper case letter stands for both.
 */
char32_t
ident_fold_char(char32_t c, bool upper)
{
	char32_t	low;

	if (c < 0x80)
	{
		if (upper)
			return c >= 'a' && c <= 'z' ? c - 'a' + 'A' : c;
		return c >= 'A' && c <= 'Z' ? c - 'A' + 'a' : c;
	}
	c = unicode_uppercase_simple(c);
	if (upper)
		return c;
	low = unicode_lowercase_simple(c);
	return unicode_uppercase_simple(low) == c ? low : c;
}

/*
 * Convert a string in UTF-8 in place and return its new length, which can only be
 * smaller.  It isn't terminated.  Bytes that aren't valid stay as they are.
 *
 * Letters whose two forms have different lengths stay as they are, too, since the
 * callers rely on a name not getting longer.  These are some fifty letters, mostly
 * phonetic ones and those of a few languages with small alphabets of their own.
 */
int
ident_fold_utf8(char *str, int len, bool upper)
{
	unsigned char *in = (unsigned char *) str;
	unsigned char *out = in;
	unsigned char *end = in + len;

	while (in < end)
	{
		int			l = pg_utf_mblen(in);
		char32_t	c;
		char32_t	up;
		char32_t	low;
		int			outlen;

		if (l == 1)
		{
			*out++ = *in < 0x80 ? (unsigned char) ident_fold_char(*in, upper) : *in;
			in++;
			continue;
		}
		if (l > end - in || !pg_utf8_islegal(in, l))
		{
			*out++ = *in++;
			continue;
		}
		c = utf8_to_unicode(in);
		up = ident_fold_char(c, true);
		low = ident_fold_char(c, false);
		outlen = unicode_utf8len(up);
		if (outlen > l || outlen != unicode_utf8len(low))
		{
			memmove(out, in, l);
			out += l;
		}
		else
		{
			(void) unicode_to_utf8(upper ? up : low, out);
			out += outlen;
		}
		in += l;
	}
	return (char *) out - str;
}
