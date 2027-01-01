/*-------------------------------------------------------------------------
 *
 * conversion_functions.c
 *	  Oracle's conversions with a result for errors, and functions that
 *	  depend on the bytes of a value
 *
 * Portions Copyright (c) 2023-2026, IvorySQL Global Development Team
 *
 * IDENTIFICATION
 *	  contrib/ivorysql_ora/src/builtin_functions/conversion_functions.c
 *
 *-------------------------------------------------------------------------
 */
#include "postgres.h"

#include <ctype.h>

#include "access/xact.h"
#include "catalog/namespace.h"
#include "catalog/pg_collation.h"
#include "catalog/pg_type.h"
#include "common/cryptohash.h"
#include "common/sha1.h"
#include "common/sha2.h"
#include "common/md5.h"
#include "common/unicode_category.h"
#include "common/unicode_norm.h"
#include "fmgr.h"
#include "mb/pg_wchar.h"
#include "nodes/value.h"
#include "parser/parse_func.h"
#include "utils/array.h"
#include "utils/builtins.h"
#include "utils/datetime.h"
#include "utils/fmgrprotos.h"
#include "utils/formatting.h"
#include "utils/memutils.h"
#include "utils/numeric.h"
#include "utils/ora_errnum.h"
#include "utils/resowner.h"
#include "utils/timestamp.h"
#include "varatt.h"

PG_FUNCTION_INFO_V1(ora_validate_conversion);
PG_FUNCTION_INFO_V1(ora_standard_hash_text);
PG_FUNCTION_INFO_V1(ora_standard_hash_number);
PG_FUNCTION_INFO_V1(ora_standard_hash_date);
PG_FUNCTION_INFO_V1(ora_soundex);
PG_FUNCTION_INFO_V1(ora_nlssort);
PG_FUNCTION_INFO_V1(ora_check_nls_case);
PG_FUNCTION_INFO_V1(ora_length2);
PG_FUNCTION_INFO_V1(ora_bin_to_num);
PG_FUNCTION_INFO_V1(ora_sys_guid_raw);
PG_FUNCTION_INFO_V1(ora_cast_from_number);
PG_FUNCTION_INFO_V1(ora_cast_to_number);

/* Oracle stores the mantissa of a NUMBER in up to 20 bytes */
#define ORA_NUMBER_DIGITS	20

/*
 * Find a conversion function such as sys.to_number with nargs arguments of
 * type text.
 */
static Oid
conversion_function(char *name, int nargs)
{
	Oid			argtypes[3] = {TEXTOID, TEXTOID, TEXTOID};

	return LookupFuncName(list_make2(makeString("sys"), makeString(name)),
						  nargs, argtypes, false);
}

static Datum
call_conversion(Oid funcid, int nargs, const Datum *args, bool *isnull)
{
	FmgrInfo	flinfo;
	LOCAL_FCINFO(fcinfo, 3);
	Datum		result;

	fmgr_info(funcid, &flinfo);
	InitFunctionCallInfoData(*fcinfo, &flinfo, nargs, DEFAULT_COLLATION_OID,
							 NULL, NULL);
	for (int i = 0; i < nargs; i++)
	{
		fcinfo->args[i].value = args[i];
		fcinfo->args[i].isnull = false;
	}
	result = FunctionCallInvoke(fcinfo);
	*isnull = fcinfo->isnull;
	return result;
}

/*
 * Call the function in a subtransaction, as PL/iSQL does for a block with an
 * exception handler.  Returns false if the value can't be converted.  Other
 * errors, also a wrong format, are not caught.
 */
static bool
try_conversion(Oid funcid, int nargs, const Datum *args,
			   Datum *result, bool *isnull)
{
	MemoryContext oldcontext = CurrentMemoryContext;
	ResourceOwner oldowner = CurrentResourceOwner;
	volatile bool success = true;

	BeginInternalSubTransaction(NULL);
	MemoryContextSwitchTo(oldcontext);

	PG_TRY();
	{
		*result = call_conversion(funcid, nargs, args, isnull);
		ReleaseCurrentSubTransaction();
		MemoryContextSwitchTo(oldcontext);
		CurrentResourceOwner = oldowner;
	}
	PG_CATCH();
	{
		ErrorData  *edata;
		const char *text;
		int			errnum;

		MemoryContextSwitchTo(oldcontext);
		edata = CopyErrorData();
		FlushErrorState();

		RollbackAndReleaseCurrentSubTransaction();
		MemoryContextSwitchTo(oldcontext);
		CurrentResourceOwner = oldowner;

		errnum = ora_message_errnum(edata->message, &text);
		if (ERRCODE_TO_CATEGORY(edata->sqlerrcode) != ERRCODE_DATA_EXCEPTION ||
			errnum == 1481 || errnum == 1821 || errnum == 12702)
			ReThrowError(edata);
		FreeErrorData(edata);
		success = false;
	}
	PG_END_TRY();

	return success;
}

/*
 * TO_NUMBER(value DEFAULT default ON CONVERSION ERROR [, format [, nlsparam]])
 * and the same for other functions.  The arguments are in this order.
 */
static Datum
convert_or_default(FunctionCallInfo fcinfo, char *name)
{
	Datum		args[3];
	int			nargs = PG_NARGS() - 1;
	Oid			funcid;
	Datum		result;
	bool		isnull = false;

	for (int i = 0; i < PG_NARGS(); i++)
	{
		if (i != 1 && PG_ARGISNULL(i))
			PG_RETURN_NULL();
	}

	args[0] = PG_GETARG_DATUM(0);
	for (int i = 1; i < nargs; i++)
		args[i] = PG_GETARG_DATUM(i + 1);

	funcid = conversion_function(name, nargs);
	if (!try_conversion(funcid, nargs, args, &result, &isnull))
	{
		if (PG_ARGISNULL(1))
			PG_RETURN_NULL();
		args[0] = PG_GETARG_DATUM(1);
		result = call_conversion(funcid, nargs, args, &isnull);
	}

	if (isnull)
		PG_RETURN_NULL();
	PG_RETURN_DATUM(result);
}

#define CONVERT_OR_DEFAULT(name) \
PG_FUNCTION_INFO_V1(ora_##name##_or_default); \
Datum \
ora_##name##_or_default(PG_FUNCTION_ARGS) \
{ \
	return convert_or_default(fcinfo, #name); \
}

CONVERT_OR_DEFAULT(to_number)
CONVERT_OR_DEFAULT(to_binary_float)
CONVERT_OR_DEFAULT(to_binary_double)
CONVERT_OR_DEFAULT(to_date)
CONVERT_OR_DEFAULT(to_timestamp)
CONVERT_OR_DEFAULT(to_timestamp_tz)
CONVERT_OR_DEFAULT(to_dsinterval)
CONVERT_OR_DEFAULT(to_yminterval)

/*
 * ora_validate_conversion(function, value [, format [, nlsparam]])
 *
 * VALIDATE_CONVERSION returns 1 if the value can be converted or is NULL,
 * otherwise 0.
 */
Datum
ora_validate_conversion(PG_FUNCTION_ARGS)
{
	Datum		args[3];
	int			nargs = PG_NARGS() - 1;
	Oid			funcid;
	Datum		result;
	bool		isnull;

	for (int i = 1; i < PG_NARGS(); i++)
	{
		if (PG_ARGISNULL(i))
			PG_RETURN_INT32(1);
		args[i - 1] = PG_GETARG_DATUM(i);
	}

	funcid = conversion_function(text_to_cstring(PG_GETARG_TEXT_PP(0)), nargs);
	PG_RETURN_INT32(try_conversion(funcid, nargs, args, &result, &isnull) ? 1 : 0);
}

/*
 * STANDARD_HASH for the bytes of a value
 */
static bytea *
standard_hash(const uint8 *data, size_t len, text *method)
{
	static const struct
	{
		const char *name;
		pg_cryptohash_type type;
		int			len;
	}			methods[] = {
		{"SHA1", PG_SHA1, SHA1_DIGEST_LENGTH},
		{"SHA256", PG_SHA256, PG_SHA256_DIGEST_LENGTH},
		{"SHA384", PG_SHA384, PG_SHA384_DIGEST_LENGTH},
		{"SHA512", PG_SHA512, PG_SHA512_DIGEST_LENGTH},
		{"MD5", PG_MD5, MD5_DIGEST_LENGTH}
	};
	char	   *name = text_to_cstring(method);

	for (int i = 0; i < lengthof(methods); i++)
	{
		if (pg_strcasecmp(name, methods[i].name) == 0)
		{
			bytea	   *result = palloc(VARHDRSZ + methods[i].len);
			pg_cryptohash_ctx *ctx = pg_cryptohash_create(methods[i].type);

			if (pg_cryptohash_init(ctx) < 0 ||
				pg_cryptohash_update(ctx, data, len) < 0 ||
				pg_cryptohash_final(ctx, (uint8 *) VARDATA(result),
									methods[i].len) < 0)
				elog(ERROR, "could not compute %s hash: %s", methods[i].name,
					 pg_cryptohash_error(ctx));
			pg_cryptohash_free(ctx);
			SET_VARSIZE(result, VARHDRSZ + methods[i].len);
			return result;
		}
	}

	ereport(ERROR,
			(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
			 errmsg("unrecognized hash method \"%s\"", name),
			 errhint("The methods are SHA1, SHA256, SHA384, SHA512 and MD5.")));
}

/* for text and RAW, which are both varlena */
Datum
ora_standard_hash_text(PG_FUNCTION_ARGS)
{
	struct varlena *value = PG_GETARG_VARLENA_PP(0);

	PG_RETURN_BYTEA_P(standard_hash((uint8 *) VARDATA_ANY(value),
									VARSIZE_ANY_EXHDR(value),
									PG_GETARG_TEXT_PP(1)));
}

/*
 * Write a NUMBER as Oracle stores it: a byte for the sign and the exponent,
 * and a byte for each base-100 digit.  Returns the number of bytes.
 */
static int
encode_number(Numeric num, uint8 *bytes)
{
	char	   *str = numeric_normalize(num);
	bool		negative = (*str == '-');
	char	   *point;
	int			int_len;
	int			frac_len;
	int			exponent;
	int			len = 0;
	StringInfoData digits;
	char	   *p;
	char	   *end;

	if (negative)
		str++;
	if (!isdigit((unsigned char) *str))
		ereport(ERROR,
				(errcode(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE),
				 errmsg("the value \"%s\" has no representation as an Oracle NUMBER", str)));
	if (strcmp(str, "0") == 0)
	{
		bytes[0] = 0x80;
		return 1;
	}

	/* decimal digits without the point, in pairs as seen from the point */
	point = strchr(str, '.');
	int_len = point ? point - str : strlen(str);
	frac_len = point ? strlen(point + 1) : 0;
	initStringInfo(&digits);
	if (int_len % 2 != 0)
		appendStringInfoChar(&digits, '0');
	appendBinaryStringInfo(&digits, str, int_len);
	if (point)
		appendStringInfoString(&digits, point + 1);
	if (frac_len % 2 != 0)
		appendStringInfoChar(&digits, '0');

	exponent = (int_len + 1) / 2;
	p = digits.data;
	end = p + digits.len;
	while (p < end && p[0] == '0' && p[1] == '0')
	{
		p += 2;
		exponent--;
	}
	while (end > p && end[-1] == '0' && end[-2] == '0')
		end -= 2;

	if ((end - p) / 2 > ORA_NUMBER_DIGITS || exponent > 63 || exponent < -64)
		ereport(ERROR,
				(errcode(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE),
				 errmsg("the value \"%s\" has no representation as an Oracle NUMBER", str)));

	bytes[len++] = negative ? 63 - exponent : 192 + exponent;
	for (; p < end; p += 2)
	{
		int			digit = (p[0] - '0') * 10 + (p[1] - '0');

		bytes[len++] = negative ? 101 - digit : digit + 1;
	}
	if (negative && len <= ORA_NUMBER_DIGITS)
		bytes[len++] = 102;
	return len;
}

Datum
ora_standard_hash_number(PG_FUNCTION_ARGS)
{
	uint8		bytes[ORA_NUMBER_DIGITS + 2];
	int			len = encode_number(PG_GETARG_NUMERIC(0), bytes);

	PG_RETURN_BYTEA_P(standard_hash(bytes, len, PG_GETARG_TEXT_PP(1)));
}

/* UTL_RAW.CAST_FROM_NUMBER */
Datum
ora_cast_from_number(PG_FUNCTION_ARGS)
{
	bytea	   *result = palloc(VARHDRSZ + ORA_NUMBER_DIGITS + 2);
	int			len = encode_number(PG_GETARG_NUMERIC(0),
									(uint8 *) VARDATA(result));

	SET_VARSIZE(result, VARHDRSZ + len);
	PG_RETURN_BYTEA_P(result);
}

/* UTL_RAW.CAST_TO_NUMBER, the reverse of encode_number() */
Datum
ora_cast_to_number(PG_FUNCTION_ARGS)
{
	bytea	   *arg = PG_GETARG_BYTEA_PP(0);
	const uint8 *bytes = (const uint8 *) VARDATA_ANY(arg);
	int			len = VARSIZE_ANY_EXHDR(arg);
	bool		negative;
	int			exponent;
	StringInfoData str;

	if (len == 1 && bytes[0] == 0x80)
		PG_RETURN_NUMERIC(int64_to_numeric(0));

	negative = (len > 0 && bytes[0] < 0x80);
	if (negative && len > 1 && bytes[len - 1] == 102)
		len--;
	if (len < 2 || len > ORA_NUMBER_DIGITS + 1)
		goto invalid;

	exponent = negative ? 63 - bytes[0] : bytes[0] - 192;
	initStringInfo(&str);
	appendStringInfoString(&str, negative ? "-0." : "0.");
	for (int i = 1; i < len; i++)
	{
		int			digit = negative ? 101 - bytes[i] : bytes[i] - 1;

		if (digit < 0 || digit > 99)
			goto invalid;
		appendStringInfo(&str, "%02d", digit);
	}
	appendStringInfo(&str, "e%d", exponent * 2);

	return DirectFunctionCall1(numeric_trim_scale,
							   DirectFunctionCall3(numeric_in,
												   CStringGetDatum(str.data),
												   ObjectIdGetDatum(InvalidOid),
												   Int32GetDatum(-1)));

invalid:
	ereport(ERROR,
			(errcode(ERRCODE_INVALID_BINARY_REPRESENTATION),
			 errmsg("ORA-06502: PL/SQL: numeric or value error: invalid representation of a NUMBER")));
}

/*
 * SYS_GUID: 16 bytes that are unique.  They are random, whereas Oracle mostly
 * derives them from the host and a sequence number.
 */
Datum
ora_sys_guid_raw(PG_FUNCTION_ARGS)
{
	bytea	   *result = palloc(VARHDRSZ + 16);

	SET_VARSIZE(result, VARHDRSZ + 16);
	if (!pg_strong_random(VARDATA(result), 16))
		ereport(ERROR,
				(errcode(ERRCODE_INTERNAL_ERROR),
				 errmsg("could not generate random values")));
	PG_RETURN_BYTEA_P(result);
}

/*
 * For DATE and TIMESTAMP, which have 7 bytes in Oracle.  Four more have the
 * nanoseconds if there is a fraction of a second.
 */
Datum
ora_standard_hash_date(PG_FUNCTION_ARGS)
{
	Timestamp	value = PG_GETARG_TIMESTAMP(0);
	struct pg_tm tm;
	fsec_t		fsec;
	uint8		bytes[11];
	int			year;
	int			len = 7;

	if (TIMESTAMP_NOT_FINITE(value) ||
		timestamp2tm(value, NULL, &tm, &fsec, NULL, NULL) != 0)
		ereport(ERROR,
				(errcode(ERRCODE_DATETIME_VALUE_OUT_OF_RANGE),
				 errmsg("timestamp out of range")));

	/* there is no year 0 */
	year = tm.tm_year > 0 ? tm.tm_year : tm.tm_year - 1;
	bytes[0] = year / 100 + 100;
	bytes[1] = year % 100 + 100;
	bytes[2] = tm.tm_mon;
	bytes[3] = tm.tm_mday;
	bytes[4] = tm.tm_hour + 1;
	bytes[5] = tm.tm_min + 1;
	bytes[6] = tm.tm_sec + 1;
	if (fsec != 0)
	{
		uint32		nsec = fsec * 1000;

		bytes[7] = nsec >> 24;
		bytes[8] = nsec >> 16;
		bytes[9] = nsec >> 8;
		bytes[10] = nsec;
		len = 11;
	}
	PG_RETURN_BYTEA_P(standard_hash(bytes, len, PG_GETARG_TEXT_PP(1)));
}

/*
 * SOUNDEX, after Knuth: the first letter and the codes of the next consonants.
 * Letters with the same code count once if they are adjacent, also if there is
 * only an H or W between them.
 */
Datum
ora_soundex(PG_FUNCTION_ARGS)
{
	/*                         ABCDEFGHIJKLMNOPQRSTUVWXYZ */
	static const char codes[] = "01230120022455012623010202";
	text	   *arg = PG_GETARG_TEXT_PP(0);
	const char *p = VARDATA_ANY(arg);
	const char *end = p + VARSIZE_ANY_EXHDR(arg);
	char		result[4] = {'0', '0', '0', '0'};
	int			len = 0;
	char		last = '0';

	for (; p < end && len < 4; p++)
	{
		char		c = pg_ascii_toupper((unsigned char) *p);
		char		code;

		if (c < 'A' || c > 'Z')
			continue;
		code = codes[c - 'A'];
		if (len == 0)
			result[len++] = c;
		else if (code != '0' && code != last)
			result[len++] = code;
		if (c != 'H' && c != 'W')
			last = code;
	}

	if (len == 0)
		PG_RETURN_NULL();
	PG_RETURN_TEXT_P(cstring_to_text_with_len(result, 4));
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
			while (isalnum((unsigned char) *end) || *end == '_')
				end++;
			if (end > p && strspn(end, " '") == strlen(end))
				return pnstrdup(p, end - p);
		}
	}

	ereport(ERROR,
			(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
			 errmsg("ORA-12702: invalid NLS parameter string used in SQL function")));
}

/* Remove accents and other marks */
static char *
strip_marks(const char *str)
{
	int			len = strlen(str);
	char32_t   *chars;
	char32_t   *decomposed;
	char	   *result;
	char	   *p;
	int			n;

	if (GetDatabaseEncoding() != PG_UTF8)
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("the sort BINARY_AI is only supported if the server encoding is UTF8")));

	chars = palloc((len + 1) * sizeof(char32_t));
	for (n = 0; *str; n++)
	{
		chars[n] = utf8_to_unicode((const unsigned char *) str);
		str += pg_utf_mblen((const unsigned char *) str);
	}
	chars[n] = 0;

	decomposed = unicode_normalize(UNICODE_NFKD, chars);
	for (n = 0; decomposed[n]; n++)
		;
	result = p = palloc(n * MAX_UNICODE_EQUIVALENT_STRING + 1);
	for (int i = 0; i < n; i++)
	{
		if (unicode_category(decomposed[i]) == PG_U_NONSPACING_MARK)
			continue;
		unicode_to_utf8(decomposed[i], (unsigned char *) p);
		p += pg_utf_mblen((unsigned char *) p);
	}
	*p = '\0';
	return result;
}

/*
 * NLSSORT: the bytes that a string is sorted by.  Only the binary sorts are
 * supported, as the keys of linguistic ones would not be those of Oracle.
 */
Datum
ora_nlssort(PG_FUNCTION_ARGS)
{
	char	   *str = text_to_cstring(PG_GETARG_TEXT_PP(0));
	char	   *sort = PG_NARGS() > 1 ? parse_nls_sort(PG_GETARG_TEXT_PP(1)) : "BINARY";
	bytea	   *result;
	size_t		len;

	if (pg_strcasecmp(sort, "BINARY_AI") == 0)
		str = str_tolower(strip_marks(str), strlen(strip_marks(str)),
						  DEFAULT_COLLATION_OID);
	else if (pg_strcasecmp(sort, "BINARY_CI") == 0)
		str = str_tolower(str, strlen(str), DEFAULT_COLLATION_OID);
	else if (pg_strcasecmp(sort, "BINARY") != 0)
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("the sort \"%s\" is not supported", sort),
				 errdetail("The sorts that NLSSORT supports are BINARY, BINARY_CI and BINARY_AI."),
				 errhint("Use COLLATE in ORDER BY for the order of a language.")));

	/* Oracle adds a zero byte */
	len = strlen(str) + 1;
	result = palloc(VARHDRSZ + len);
	SET_VARSIZE(result, VARHDRSZ + len);
	memcpy(VARDATA(result), str, len);
	PG_RETURN_BYTEA_P(result);
}

/*
 * The argument nlsparam of NLS_UPPER, NLS_LOWER and NLS_INITCAP only matters
 * for the extended sorts, such as XGERMAN, which have special cases.
 */
Datum
ora_check_nls_case(PG_FUNCTION_ARGS)
{
	char	   *sort = parse_nls_sort(PG_GETARG_TEXT_PP(1));

	if (pg_toupper((unsigned char) sort[0]) == 'X')
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("the sort \"%s\" is not supported", sort)));
	PG_RETURN_DATUM(PG_GETARG_DATUM(0));
}

/*
 * LENGTH2: the number of UCS2 code points, two for a character beyond U+FFFF
 */
Datum
ora_length2(PG_FUNCTION_ARGS)
{
	text	   *arg = PG_GETARG_TEXT_PP(0);
	const char *p = VARDATA_ANY(arg);
	int			len = VARSIZE_ANY_EXHDR(arg);
	int			result = pg_mbstrlen_with_len(p, len);

	if (GetDatabaseEncoding() == PG_UTF8)
	{
		for (int i = 0; i < len; i++)
		{
			if (((unsigned char) p[i] & 0xF8) == 0xF0)
				result++;
		}
	}
	PG_RETURN_INT32(result);
}

/*
 * BIN_TO_NUM: the arguments are the bits of the result
 */
Datum
ora_bin_to_num(PG_FUNCTION_ARGS)
{
	ArrayType  *array = PG_GETARG_ARRAYTYPE_P(0);
	Datum	   *bits;
	bool	   *nulls;
	int			nbits;
	int64		result = 0;

	deconstruct_array(array, ARR_ELEMTYPE(array), -1, false, TYPALIGN_INT,
					  &bits, &nulls, &nbits);
	if (nbits > 62)
		ereport(ERROR,
				(errcode(ERRCODE_PROGRAM_LIMIT_EXCEEDED),
				 errmsg("BIN_TO_NUM cannot have more than %d arguments", 62)));

	for (int i = 0; i < nbits; i++)
	{
		int			bit;

		if (nulls[i])
			PG_RETURN_NULL();
		bit = DatumGetInt32(DirectFunctionCall1(numeric_int4, bits[i]));
		if (bit != 0 && bit != 1)
			ereport(ERROR,
					(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
					 errmsg("ORA-01428: argument '%d' is out of range", bit)));
		result = result * 2 + bit;
	}
	PG_RETURN_NUMERIC(int64_to_numeric(result));
}
