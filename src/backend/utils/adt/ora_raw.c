/*-------------------------------------------------------------------------
 *
 * ora_raw.c
 *	  Oracle's conversions between character strings and RAW
 *
 * In Oracle, a character string that is converted to RAW, LONG RAW or BLOB,
 * and the other way round, has the bytes as hexadecimal digits.  The input and
 * output functions of these types are the ones of bytea, which use other
 * formats.  They must stay as they are, since COPY, logical replication and
 * existing dumps depend on them.  So parse analysis uses the functions in this
 * file for the conversions in Oracle mode, see parse_ora_raw.c.
 *
 * Portions Copyright (c) 2023-2026, IvorySQL Global Development Team
 *
 *
 * IDENTIFICATION
 *	  src/backend/utils/adt/ora_raw.c
 *
 *-------------------------------------------------------------------------
 */
#include "postgres.h"

#include "fmgr.h"
#include "utils/builtins.h"
#include "utils/ora_raw.h"
#include "varatt.h"

static inline int
hex_digit(char c)
{
	if (c >= '0' && c <= '9')
		return c - '0';
	if (c >= 'A' && c <= 'F')
		return c - 'A' + 10;
	if (c >= 'a' && c <= 'f')
		return c - 'a' + 10;
	return -1;
}

/*
 * Report an error unless the string only consists of hexadecimal digits.
 */
static void
check_hex_digits(const char *str, size_t len)
{
	for (size_t i = 0; i < len; i++)
	{
		if (hex_digit(str[i]) < 0)
			ereport(ERROR,
					(errcode(ERRCODE_INVALID_TEXT_REPRESENTATION),
					 errmsg("ORA-01465: invalid hex number"),
					 errdetail("A string that is converted to RAW or BLOB can only contain hexadecimal digits.")));
	}
}

/* Does the string have the hex format of bytea? */
static inline bool
has_bytea_prefix(const char *str, size_t len)
{
	return len >= 2 && str[0] == '\\' && str[1] == 'x';
}

/* If the number of digits is odd, a zero is added before the first one */
static bytea *
hex_to_bytea(const char *str, size_t len)
{
	bytea	   *result;
	char	   *dst;
	size_t		size = (len + 1) / 2;
	size_t		i = 0;

	check_hex_digits(str, len);

	result = (bytea *) palloc(VARHDRSZ + size);
	SET_VARSIZE(result, VARHDRSZ + size);
	dst = VARDATA(result);
	if (len % 2 != 0)
		*dst++ = (char) hex_digit(str[i++]);
	for (; i < len; i += 2)
		*dst++ = (char) (hex_digit(str[i]) << 4 | hex_digit(str[i + 1]));

	return result;
}

/*
 * OraHexToByteaInput
 *		Turn hexadecimal digits into a string for the input function of bytea.
 *
 * This is for literals and parameters of a RAW or BLOB type.  The form that
 * starts with \x isn't valid in Oracle, and dumps and applications use it for
 * all binary types, so it keeps its meaning.
 */
char *
OraHexToByteaInput(char *str)
{
	size_t		len = strlen(str);

	if (has_bytea_prefix(str, len))
		return str;

	check_hex_digits(str, len);
	return psprintf("\\x%s%s", len % 2 != 0 ? "0" : "", str);
}

/*
 * The implicit conversion of a character string to RAW or BLOB
 */
Datum
ora_char_to_raw(PG_FUNCTION_ARGS)
{
	text	   *arg = PG_GETARG_TEXT_PP(0);
	char	   *str = VARDATA_ANY(arg);
	size_t		len = VARSIZE_ANY_EXHDR(arg);

	if (has_bytea_prefix(str, len))
	{
		str += 2;
		len -= 2;
		if (len % 2 != 0)
			ereport(ERROR,
					(errcode(ERRCODE_INVALID_TEXT_REPRESENTATION),
					 errmsg("ORA-01465: invalid hex number"),
					 errdetail("The number of hexadecimal digits after \\x is odd.")));
	}
	PG_RETURN_BYTEA_P(hex_to_bytea(str, len));
}

/*
 * HEXTORAW
 */
Datum
ora_hextoraw(PG_FUNCTION_ARGS)
{
	text	   *arg = PG_GETARG_TEXT_PP(0);

	PG_RETURN_BYTEA_P(hex_to_bytea(VARDATA_ANY(arg), VARSIZE_ANY_EXHDR(arg)));
}

/*
 * The implicit conversion of RAW to a character string
 *
 * As in RAWTOHEX, an empty value becomes NULL.
 */
Datum
ora_raw_to_char(PG_FUNCTION_ARGS)
{
	static const char digits[] = "0123456789ABCDEF";
	bytea	   *arg = PG_GETARG_BYTEA_PP(0);
	const unsigned char *src = (const unsigned char *) VARDATA_ANY(arg);
	size_t		len = VARSIZE_ANY_EXHDR(arg);
	text	   *result;
	char	   *dst;

	if (len == 0)
		PG_RETURN_NULL();

	/* palloc complains if the result is too long for a varlena value */
	result = (text *) palloc(VARHDRSZ + 2 * len);
	SET_VARSIZE(result, VARHDRSZ + 2 * len);
	dst = VARDATA(result);
	for (size_t i = 0; i < len; i++)
	{
		*dst++ = digits[src[i] >> 4];
		*dst++ = digits[src[i] & 0xF];
	}

	PG_RETURN_TEXT_P(result);
}
