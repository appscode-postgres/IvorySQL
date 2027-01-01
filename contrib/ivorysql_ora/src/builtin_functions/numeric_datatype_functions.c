/*-------------------------------------------------------------------------
 * Copyright 2025 IvorySQL Global Development Team
 * 
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 * 
 *     http://www.apache.org/licenses/LICENSE-2.0
 * 
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 *
 * numeric_datatype_functions.c
 *
 * This file contains the implementation of Oracle's
 * numeric data type related built-in functions.
 *
 * Portions Copyright (c) 2023-2026, IvorySQL Global Development Team
 *
 * contrib/ivorysql_ora/src/builtin_functions/numeric_datatype_functions.c
 *
 * add the file for Oracle's built-in data types
 *
 *-------------------------------------------------------------------------
 */

#include "postgres.h"
#include <ctype.h>
#include <math.h>
#include "fmgr.h"
#include "lib/stringinfo.h"
#include "varatt.h"
#include "utils/builtins.h"
#include "utils/fmgrprotos.h"
#include "utils/formatting.h"
#include "utils/numeric.h"
#include "utils/ora_nls.h"
#include "utils/ora_number.h"

/* Functions implemented in contrib/ivorysql_ora/src/datatype/binary_float.c and contrib/ivorysql_ora/src/datatype/binary_double.c */
extern Datum binary_float_in(PG_FUNCTION_ARGS);
extern Datum binary_double_in(PG_FUNCTION_ARGS);
extern Datum number_binary_float(PG_FUNCTION_ARGS);
extern Datum number_binary_double(PG_FUNCTION_ARGS);

/* contrib/ivorysql_ora/src/datatype/number.c */
extern Datum ora_number_out(PG_FUNCTION_ARGS);

PG_FUNCTION_INFO_V1(number_bitand);
PG_FUNCTION_INFO_V1(ora_to_number);
PG_FUNCTION_INFO_V1(number_nanvl);
PG_FUNCTION_INFO_V1(binary_float_nanvl);
PG_FUNCTION_INFO_V1(binary_double_nanvl);
PG_FUNCTION_INFO_V1(ora_to_binary_float);
PG_FUNCTION_INFO_V1(ora_to_binary_double);

PG_FUNCTION_INFO_V1(ora_number_to_char);
PG_FUNCTION_INFO_V1(ora_number_to_char_default);

static int ora_to_number_hex_width(text *fmt);
static Numeric ora_to_number_hex(text *value, int width);

/*
 * Recognize the hexadecimal number format separately from the shared decimal
 * formatter, which has no X token.  Other format models retain their existing
 * parsing, including quoted literals containing X.
 */
static int
ora_to_number_hex_width(text *fmt)
{
	const char *p = VARDATA_ANY(fmt);
	const char *end = p + VARSIZE_ANY_EXHDR(fmt);
	const char *first_x;
	int			width = 0;

	if (end - p >= 2 && pg_strncasecmp(p, "FM", 2) == 0)
		p += 2;
	if (p < end && *p == '0')
	{
		width++;
		p++;
	}
	first_x = p;
	while (p < end && (*p == 'X' || *p == 'x'))
	{
		width++;
		p++;
	}

	if (p != end || p == first_x)
		return 0;
	return width;
}

static Numeric
ora_to_number_hex(text *value, int width)
{
	const char *start = VARDATA_ANY(value);
	const char *end = start + VARSIZE_ANY_EXHDR(value);
	int			len;
	int			i;
	char	   *hexstr;
	Numeric		result;

	/* Ignore surrounding blanks, including padding from CHAR inputs. */
	while (start < end && *start == ' ')
		start++;
	while (end > start && end[-1] == ' ')
		end--;
	len = end - start;

	if (len == 0 || len > width)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_TEXT_REPRESENTATION),
				 errmsg("ORA-01722: invalid number")));

	/* Reject signs, prefixes, separators, and non-ASCII hexadecimal digits. */
	for (i = 0; i < len; i++)
	{
		unsigned char c = start[i];

		if (!((c >= '0' && c <= '9') ||
			  (c >= 'A' && c <= 'F') ||
			  (c >= 'a' && c <= 'f')))
			ereport(ERROR,
					(errcode(ERRCODE_INVALID_TEXT_REPRESENTATION),
					 errmsg("ORA-01722: invalid number")));
	}

	/* numeric_in handles base-16 integers without int64 or float overflow. */
	hexstr = palloc(len + 3);
	hexstr[0] = '0';
	hexstr[1] = 'x';
	memcpy(hexstr + 2, start, len);
	hexstr[len + 2] = '\0';
	result = DatumGetNumeric(DirectFunctionCall3(numeric_in,
											   CStringGetDatum(hexstr),
											   ObjectIdGetDatum(InvalidOid),
											   Int32GetDatum(-1)));
	pfree(hexstr);

	return result;
}


Datum
number_bitand(PG_FUNCTION_ARGS)
{
	Numeric		arg1 = PG_GETARG_NUMERIC(0);
	Numeric		arg2 = PG_GETARG_NUMERIC(1);

	PG_RETURN_NUMERIC(numeric_bitand(arg1, arg2));
}

pg_noreturn static void
invalid_number(void)
{
	ereport(ERROR,
			(errcode(ERRCODE_INVALID_TEXT_REPRESENTATION),
			 errmsg("ORA-01722: invalid number")));
}

pg_noreturn static void
invalid_number_format(void)
{
	ereport(ERROR,
			(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
			 errmsg("ORA-01481: invalid number format model")));
}

/*
 * Remove the format element $, which can be anywhere.  Returns whether it was
 * there.
 */
static bool
remove_dollar(char *fmt)
{
	char	   *dollar = strchr(fmt, '$');

	if (dollar == NULL)
		return false;
	memmove(dollar, dollar + 1, strlen(dollar));
	if (strchr(fmt, '$') != NULL)
		invalid_number_format();
	return true;
}

/*
 * Remove a format element for a currency, which must be the first or the last
 * one: L is the local currency, C the ISO currency and U the dual currency.
 * Returns the currency, or NULL.  *width is set to the number of bytes that
 * TO_CHAR reserves.
 */
static const char *
remove_currency(char *fmt, const OraNls *nls, bool *trailing, int *width)
{
	char	   *start = fmt;
	char	   *end;
	char	   *p;
	char		element;

	if (pg_strncasecmp(start, "FM", 2) == 0)
		start += 2;
	if (*start == 'S' || *start == 's')
		start++;
	end = fmt + strlen(fmt);
	if (end - start >= 2 && (pg_strcasecmp(end - 2, "MI") == 0 ||
							 pg_strcasecmp(end - 2, "PR") == 0))
		end -= 2;
	else if (end > start && (end[-1] == 'S' || end[-1] == 's'))
		end--;
	if (end <= start)
		return NULL;

	if (strchr("LlCcUu", *start) != NULL)
	{
		p = start;
		*trailing = false;
	}
	else if (strchr("LlCcUu", end[-1]) != NULL &&
			 !(end[-1] != 'C' && end[-1] != 'c' && end - start >= 2 &&
			   (end[-2] == 'P' || end[-2] == 'p')))
	{
		p = end - 1;
		*trailing = true;
	}
	else
		return NULL;

	element = pg_ascii_toupper(*p);
	memmove(p, p + 1, strlen(p));
	*width = (element == 'C') ? 7 : 10;
	return element == 'L' ? nls->currency :
		element == 'C' ? nls->iso_currency->iso_currency : nls->dual_currency;
}

/*
 * Remove the currency from a number that is a string.  Returns false if it is
 * missing.
 */
static bool
skip_currency(char *str, const char *currency, bool trailing)
{
	size_t		len = strlen(currency);
	char	   *p = str;

	if (trailing)
	{
		char	   *end = str + strlen(str);

		if (end > str && strchr("+->", end[-1]) != NULL)
			end--;
		p = end - len;
		if (p < str)
			return false;
	}
	else if (*p == '-' || *p == '+' || *p == '<')
		p++;
	if (strncmp(p, currency, len) != 0)
		return false;
	memmove(p, p + len, strlen(p + len) + 1);
	return true;
}

/*
 * Convert text to a NUMBER.  fmt can be NULL.
 */
static Numeric
text_to_number(text *value, text *fmt, const OraNls *nls)
{
	const char *currency;
	bool		trailing;
	int			width;
	char	   *str;
	char	   *fmtstr;
	int			len;
	int			hex_width;

	if (fmt == NULL)
	{
		if (nls->decimal != '.')
			value = cstring_to_text(ora_nls_number_in(text_to_cstring(value)));
		return ora_to_number_internal(value, NULL);
	}

	hex_width = ora_to_number_hex_width(fmt);
	if (hex_width > 0)
		return ora_to_number_hex(value, hex_width);

	/*
	 * The format doesn't match the padding of CHAR inputs, nor the leading
	 * blanks that TO_CHAR makes.
	 */
	str = text_to_cstring(value);
	while (*str == ' ' && str[1] != '\0')
		str++;
	len = strlen(str);
	while (len > 1 && str[len - 1] == ' ')
		str[--len] = '\0';

	fmtstr = text_to_cstring(fmt);
	currency = remove_currency(fmtstr, nls, &trailing, &width);
	if (currency != NULL && !skip_currency(str, currency, trailing))
		ereport(ERROR,
				errcode(ERRCODE_INVALID_TEXT_REPRESENTATION),
				errmsg("ORA-01722: invalid number"),
				errdetail("The format has a currency, but the value doesn't have \"%s\" there.", currency));
	if (remove_dollar(fmtstr))
	{
		char	   *p = str;

		if (*p == '-' || *p == '+' || *p == '<')
			p++;
		if (*p != '$' || !(isdigit((unsigned char) p[1]) || p[1] == nls->decimal))
			invalid_number();
		memmove(p, p + 1, strlen(p));
	}

	if (nls->decimal != '.' || nls->group != ',')
	{
		if (strpbrk(fmtstr, "DdGg") != NULL)
		{
			for (char *p = str; *p; p++)
			{
				if (*p == nls->decimal)
					*p = '.';
				else if (*p == nls->group)
					*p = ',';
				else if (*p == '.' || *p == ',')
					invalid_number();
			}
		}
	}

	return ora_to_number_internal(cstring_to_text(str), cstring_to_text(fmtstr));
}

/*
 * ora_to_number
 * converts text to a value of NUMBER data type.
 */
Datum
ora_to_number(PG_FUNCTION_ARGS)
{
	text	   *value = PG_GETARG_TEXT_P(0);
	text	   *fmt = NULL;
	OraNls		nls = *ora_nls;
	Numeric		result;

	if (PG_NARGS() > 1)
		fmt = PG_GETARG_TEXT_P(1);
	if (PG_NARGS() > 2)
		ora_nls_parse_param(text_to_cstring(PG_GETARG_TEXT_PP(2)), true, &nls);

	result = text_to_number(value, fmt, &nls);
	if (result == NULL)
		PG_RETURN_NULL();
	else
		PG_RETURN_NUMERIC(result);
}

/*
 * Write the integer that is nearest to a number in hexadecimal, for the format
 * with "width" X, whose first digit can be a 0 to get leading zeros.
 */
static char *
number_to_hex(Numeric num, int width, bool upper, bool zeros, bool fill)
{
	const char *digits = upper ? "0123456789ABCDEF" : "0123456789abcdef";
	char	   *dec;
	char	   *result = palloc(width + 2);
	int			ndigits = 0;
	char	   *p;

	num = DatumGetNumeric(DirectFunctionCall2(numeric_round,
											  NumericGetDatum(num),
											  Int32GetDatum(0)));
	dec = DatumGetCString(DirectFunctionCall1(numeric_out, NumericGetDatum(num)));

	memset(result, ' ', width + 1);
	result[width + 1] = '\0';

	if (*dec < '0' || *dec > '9')
	{
		/* negative or not finite */
		memset(result, '#', width + 1);
		return result;
	}

	/* divide the decimal digits by 16 until nothing is left */
	for (;;)
	{
		int			remainder = 0;

		for (p = dec; *p; p++)
		{
			int			value = remainder * 10 + (*p - '0');

			*p = '0' + value / 16;
			remainder = value % 16;
		}
		if (ndigits == width)
		{
			if (remainder != 0 || strspn(dec, "0") != strlen(dec))
			{
				memset(result, '#', width + 1);
				return result;
			}
			break;
		}
		result[width - ndigits++] = digits[remainder];
		if (strspn(dec, "0") == strlen(dec))
			break;
	}
	while (zeros && ndigits < width)
		result[width - ndigits++] = '0';

	return fill ? result : result + width + 1 - ndigits;
}

/*
 * Put the currency before the first or after the last digit of a formatted
 * number, and fill it with blanks on the left to "width" more characters.
 */
static char *
add_currency(char *number, const char *currency, bool trailing, int width)
{
	StringInfoData buf;
	char	   *start = number;
	char	   *end = number + strlen(number);
	char	   *pos;

	while (*start == ' ')
		start++;
	width += start - number;

	initStringInfo(&buf);
	if (*start == '#')
	{
		/* the number doesn't fit */
		for (int i = width + (end - start); i > 0; i--)
			appendStringInfoChar(&buf, '#');
		return buf.data;
	}

	if (trailing)
	{
		pos = end;
		if (pos > start && strchr("+-> ", pos[-1]) != NULL)
			pos--;
	}
	else
		pos = (*start == '-' || *start == '+' || *start == '<') ? start + 1 : start;

	appendStringInfoSpaces(&buf, Max(0, width - (int) strlen(currency)));
	appendBinaryStringInfo(&buf, start, pos - start);
	appendStringInfoString(&buf, currency);
	appendStringInfoString(&buf, pos);
	return buf.data;
}

/*
 * A number less than 1 fits into a format such as .99, but the shared function
 * writes only #.  Add a digit to the format if this is the case.
 */
static bool
add_integer_digit(Numeric num, char **fmt)
{
	char	   *p = *fmt;
	int			decimals = 0;
	Datum		rounded;

	if (pg_strncasecmp(p, "FM", 2) == 0)
		p += 2;
	if (*p == 'S' || *p == 's')
		p++;
	if (*p != '.' && *p != 'D' && *p != 'd')
		return false;
	while (p[1 + decimals] == '9' || p[1 + decimals] == '0')
		decimals++;
	rounded = DirectFunctionCall2(numeric_round,
								  DirectFunctionCall1(numeric_abs, NumericGetDatum(num)),
								  Int32GetDatum(decimals));
	if (!DatumGetBool(DirectFunctionCall2(numeric_lt, rounded,
										  NumericGetDatum(int64_to_numeric(1)))))
		return false;
	*fmt = psprintf("%.*s9%s", (int) (p - *fmt), *fmt, p);
	return true;
}

/*
 * ora_number_to_char
 * TO_CHAR(number, fmt [, nlsparam])
 *
 * This does what the shared function for formats cannot do: the formats X and
 * TM, a dollar sign, which has its place before the first digit, and other
 * characters for D and G.
 */
Datum
ora_number_to_char(PG_FUNCTION_ARGS)
{
	Numeric		num = PG_GETARG_NUMERIC(0);
	char	   *fmt = text_to_cstring(PG_GETARG_TEXT_PP(1));
	OraNls		param;
	const OraNls *nls = ora_nls;
	bool		dollar;
	bool		fraction;
	const char *currency;
	bool		trailing = false;
	int			width = 0;
	char	   *result;
	char	   *p;
	size_t		len;
	size_t		start;
	bool		fill = true;

	if (PG_NARGS() > 2)
	{
		ora_nls_parse_param(text_to_cstring(PG_GETARG_TEXT_PP(2)), true, &param);
		nls = &param;
	}

	p = fmt;
	if (pg_strncasecmp(p, "FM", 2) == 0)
	{
		fill = false;
		p += 2;
	}
	len = strlen(p);
	start = (*p == '0') ? 1 : 0;
	if (len > start && strspn(p + start, "Xx") == len - start)
		PG_RETURN_TEXT_P(cstring_to_text(number_to_hex(num, len,
													   p[start] == 'X',
													   start == 1, fill)));

	if (pg_strcasecmp(p, "TM") == 0 || pg_strcasecmp(p, "TM9") == 0 ||
		pg_strcasecmp(p, "TME") == 0)
	{
		const OraNls *save = ora_nls;

		ora_nls = nls;
		result = ora_number_tm(num, pg_strcasecmp(p, "TME") == 0);
		ora_nls = save;
		PG_RETURN_TEXT_P(cstring_to_text(result));
	}

	result = ora_number_eeee(num, fmt, nls->decimal);
	if (result != NULL)
		PG_RETURN_TEXT_P(cstring_to_text(result));

	currency = remove_currency(fmt, nls, &trailing, &width);
	dollar = remove_dollar(fmt);
	fraction = add_integer_digit(num, &fmt);
	result = TextDatumGetCString(DirectFunctionCall2(numeric_to_char,
													 NumericGetDatum(num),
													 CStringGetTextDatum(fmt)));
	if (fraction)
	{
		/* Remove the digit again, which is a space, or 0 with FM */
		char	   *digit = *result == ' ' ? result : result + strcspn(result, "0123456789.,");

		if (*digit == ' ' || (digit[0] == '0' && !isdigit((unsigned char) digit[1])))
			memmove(digit, digit + 1, strlen(digit));
	}

	/* The format decides only about other letters than the one for 10^n. */
	len = strlen(fmt);
	if (len >= 4 && pg_strcasecmp(fmt + len - 4, "EEEE") == 0 &&
		(p = strchr(result, 'e')) != NULL)
		*p = 'E';

	if (nls->decimal != '.' || nls->group != ',')
	{
		if (strpbrk(fmt, "DdGg") != NULL)
		{
			for (p = result; *p; p++)
			{
				if (*p == '.')
					*p = nls->decimal;
				else if (*p == ',')
					*p = nls->group;
			}
		}
	}

	if (dollar)
	{
		StringInfoData buf;

		for (p = result; *p == ' '; p++)
			;
		if (*p == '-' || *p == '+' || *p == '<')
			p++;
		initStringInfo(&buf);
		appendBinaryStringInfo(&buf, result, p - result);
		appendStringInfoChar(&buf, *p == '#' ? '#' : (*p == '\0' ? ' ' : '$'));
		appendStringInfoString(&buf, p);
		result = buf.data;
	}

	if (currency != NULL)
		result = add_currency(result, currency, trailing, fill ? width : 0);

	PG_RETURN_TEXT_P(cstring_to_text(result));
}

/* TO_CHAR(number) */
Datum
ora_number_to_char_default(PG_FUNCTION_ARGS)
{
	return DirectFunctionCall3(ora_number_to_text, PG_GETARG_DATUM(0),
							   Int32GetDatum(-1), BoolGetDatum(false));
}

/*
 * number_nanvl
 * Oracle NANVL(expr1, expr2) for NUMBER: returns expr2 when expr1
 * is NaN, otherwise returns expr1. PostgreSQL's numeric type (unlike
 * Oracle's NUMBER) can hold a NaN value, so this reuses the existing
 * numeric_is_nan() rather than assuming expr1 is never NaN.
 *
 * Oracle only inspects expr1: expr2 is evaluated (and thus only
 * matters) when expr1 is NaN, so this function cannot be STRICT --
 * a NULL expr2 must not force a NULL result when expr1 is a normal
 * (non-NaN) value.
 */
Datum
number_nanvl(PG_FUNCTION_ARGS)
{
	Numeric		arg1;

	if (PG_ARGISNULL(0))
		PG_RETURN_NULL();

	arg1 = PG_GETARG_NUMERIC(0);

	if (!numeric_is_nan(arg1))
		PG_RETURN_NUMERIC(arg1);

	if (PG_ARGISNULL(1))
		PG_RETURN_NULL();

	PG_RETURN_NUMERIC(PG_GETARG_NUMERIC(1));
}

/*
 * binary_float_nanvl
 * Oracle NANVL(expr1, expr2) for BINARY_FLOAT: returns expr2 when
 * expr1 is NaN, otherwise returns expr1. See number_nanvl() for why
 * this cannot be STRICT.
 */
Datum
binary_float_nanvl(PG_FUNCTION_ARGS)
{
	float4		arg1;

	if (PG_ARGISNULL(0))
		PG_RETURN_NULL();

	arg1 = PG_GETARG_FLOAT4(0);

	if (!isnan(arg1))
		PG_RETURN_FLOAT4(arg1);

	if (PG_ARGISNULL(1))
		PG_RETURN_NULL();

	PG_RETURN_FLOAT4(PG_GETARG_FLOAT4(1));
}

/*
 * binary_double_nanvl
 * Oracle NANVL(expr1, expr2) for BINARY_DOUBLE: returns expr2 when
 * expr1 is NaN, otherwise returns expr1. See number_nanvl() for why
 * this cannot be STRICT.
 */
Datum
binary_double_nanvl(PG_FUNCTION_ARGS)
{
	float8		arg1;

	if (PG_ARGISNULL(0))
		PG_RETURN_NULL();

	arg1 = PG_GETARG_FLOAT8(0);

	if (!isnan(arg1))
		PG_RETURN_FLOAT8(arg1);

	if (PG_ARGISNULL(1))
		PG_RETURN_NULL();

	PG_RETURN_FLOAT8(PG_GETARG_FLOAT8(1));
}

/*
 * ora_to_binary_float_internal
 * Convert a character string, with an optional number format model, to a
 * single-precision floating-point value in the same manner as Oracle's
 * TO_BINARY_FLOAT function.
 *
 * When a format model is supplied, the string is first converted to a
 * NUMBER value using the same number format model logic as TO_NUMBER,
 * and then that value is converted to BINARY_FLOAT.  Otherwise the string
 * is parsed directly as a floating-point literal, which also accepts the
 * Oracle special values 'NaN', 'Infinity' (or 'INF') and their negations.
 */
static float4
ora_to_binary_float_internal(text *value, text *fmt, bool *isnull)
{
	Datum		result;

	*isnull = false;

	if (fmt)
	{
		Numeric		num = text_to_number(value, fmt, ora_nls);

		if (num == NULL)
		{
			*isnull = true;
			return (float4) 0;
		}

		result = DirectFunctionCall1(number_binary_float,
									 NumericGetDatum(num));
	}
	else
	{
		char	   *numstr = ora_nls_number_in(text_to_cstring(value));

		result = DirectFunctionCall1(binary_float_in,
									 CStringGetDatum(numstr));
		pfree(numstr);
	}

	return DatumGetFloat4(result);
}

/*
 * ora_to_binary_double_internal
 * Convert a character string, with an optional number format model, to a
 * double-precision floating-point value in the same manner as Oracle's
 * TO_BINARY_DOUBLE function.
 *
 * This is the double-precision counterpart of
 * ora_to_binary_float_internal().
 */
static float8
ora_to_binary_double_internal(text *value, text *fmt, bool *isnull)
{
	Datum		result;

	*isnull = false;

	if (fmt)
	{
		Numeric		num = text_to_number(value, fmt, ora_nls);

		if (num == NULL)
		{
			*isnull = true;
			return (float8) 0;
		}

		result = DirectFunctionCall1(number_binary_double,
									 NumericGetDatum(num));
	}
	else
	{
		char	   *numstr = ora_nls_number_in(text_to_cstring(value));

		result = DirectFunctionCall1(binary_double_in,
									 CStringGetDatum(numstr));
		pfree(numstr);
	}

	return DatumGetFloat8(result);
}

/*
 * ora_to_binary_float
 * Oracle compatible TO_BINARY_FLOAT function.
 *
 * Converts a character string to a value of BINARY_FLOAT data type.
 * The optional second argument is a number format model that describes
 * how the character string should be interpreted.
 */
Datum
ora_to_binary_float(PG_FUNCTION_ARGS)
{
	text	   *value = PG_GETARG_TEXT_P(0);
	text	   *fmt = NULL;
	float4		result;
	bool		isnull;

	if (PG_NARGS() > 1)
		fmt = PG_GETARG_TEXT_P(1);

	result = ora_to_binary_float_internal(value, fmt, &isnull);

	if (isnull)
		PG_RETURN_NULL();

	PG_RETURN_FLOAT4(result);
}

/*
 * ora_to_binary_double
 * Oracle compatible TO_BINARY_DOUBLE function.
 *
 * Converts a character string to a value of BINARY_DOUBLE data type.
 * The optional second argument is a number format model that describes
 * how the character string should be interpreted.
 */
Datum
ora_to_binary_double(PG_FUNCTION_ARGS)
{
	text	   *value = PG_GETARG_TEXT_P(0);
	text	   *fmt = NULL;
	float8		result;
	bool		isnull;

	if (PG_NARGS() > 1)
		fmt = PG_GETARG_TEXT_P(1);

	result = ora_to_binary_double_internal(value, fmt, &isnull);

	if (isnull)
		PG_RETURN_NULL();

	PG_RETURN_FLOAT8(result);
}
