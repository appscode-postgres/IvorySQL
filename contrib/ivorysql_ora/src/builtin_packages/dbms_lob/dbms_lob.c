/*-------------------------------------------------------------------------
 *
 * dbms_lob.c
 *	  Functions of Oracle's package DBMS_LOB, EMPTY_CLOB and EMPTY_BLOB, and
 *	  the numbers of character sets.
 *
 * A LOB is a value here and not a locator: CLOB and NCLOB are domains over
 * text, BLOB is one over bytea.  So the functions that change a LOB return the
 * new value, and the package assigns it to its IN OUT parameter.  PL/iSQL
 * refuses the call if the variable got its value from a table in a way that
 * lets Oracle programs change the table, see exec_stmt_call().
 *
 * Offsets and amounts count characters in a CLOB and bytes in a BLOB, and
 * start with 1.
 *
 * Portions Copyright (c) 2026, IvorySQL Global Development Team
 *
 * contrib/ivorysql_ora/src/builtin_packages/dbms_lob/dbms_lob.c
 *
 *-------------------------------------------------------------------------
 */
#include "postgres.h"

#include <math.h>

#include "access/htup_details.h"
#include "catalog/namespace.h"
#include "catalog/pg_type.h"
#include "common/unicode_category.h"
#include "common/unicode_norm.h"
#include "fmgr.h"
#include "funcapi.h"
#include "lib/stringinfo.h"
#include "mb/pg_wchar.h"
#include "miscadmin.h"
#include "utils/builtins.h"
#include "utils/fmgrprotos.h"
#include "utils/lsyscache.h"
#include "utils/memutils.h"
#include "utils/numeric.h"
#include "utils/ora_errnum.h"
#include "utils/ora_lob.h"
#include "varatt.h"

PG_FUNCTION_INFO_V1(ora_empty_lob);
PG_FUNCTION_INFO_V1(ora_lob_substr);
PG_FUNCTION_INFO_V1(ora_lob_instr);
PG_FUNCTION_INFO_V1(ora_lob_compare);
PG_FUNCTION_INFO_V1(ora_lob_read);
PG_FUNCTION_INFO_V1(ora_lob_write);
PG_FUNCTION_INFO_V1(ora_lob_writeappend);
PG_FUNCTION_INFO_V1(ora_lob_append);
PG_FUNCTION_INFO_V1(ora_lob_copy);
PG_FUNCTION_INFO_V1(ora_lob_trim);
PG_FUNCTION_INFO_V1(ora_lob_erase);
PG_FUNCTION_INFO_V1(ora_lob_erased);
PG_FUNCTION_INFO_V1(ora_lob_put);
PG_FUNCTION_INFO_V1(ora_lob_convert);
PG_FUNCTION_INFO_V1(ora_convert);
PG_FUNCTION_INFO_V1(ora_nls_charset_id);
PG_FUNCTION_INFO_V1(ora_nls_charset_name);

/* largest amount that a RAW or VARCHAR2 buffer can have */
#define LOB_MAX_BUFFER		32767
/* stands for everything up to DBMS_LOB.LOBMAXSIZE, which is 2^64 - 1 */
#define LOB_MAX_ARG			(INT64CONST(1) << 62)
#define LOB_MAX_SIZE		((int64) (MaxAllocSize - VARHDRSZ))

/* error numbers of Oracle */
#define ORAERR_INVALID_ARGVAL	(-21560)
#define ORAERR_ACCESS_ERROR		(-22925)
#define ORAERR_TRIM_LENGTH		(-22926)
#define ORAERR_INPUT_AMOUNT		(-22993)
#define ORAERR_SOURCE_OFFSET	(-22994)

/* A LOB, or a part of one */
typedef struct Lob
{
	char	   *data;
	int			len;			/* in bytes */
	bool		mb;				/* can a character have more than one byte? */
} Lob;

/*
 * Character sets by Oracle's number.  Encoding -1 stands for UTF-16, which
 * PostgreSQL doesn't have.  An encoding can have several numbers.
 */
#define CS_UTF16	(-1)

static const struct
{
	int			id;
	const char *name;
	int			encoding;
}			charsets[] =
{
	{1, "US7ASCII", PG_SQL_ASCII},
	{31, "WE8ISO8859P1", PG_LATIN1},
	{32, "EE8ISO8859P2", PG_LATIN2},
	{35, "CL8ISO8859P5", PG_ISO_8859_5},
	{39, "WE8ISO8859P9", PG_LATIN5},
	{46, "WE8ISO8859P15", PG_LATIN9},
	{170, "EE8MSWIN1250", PG_WIN1250},
	{171, "CL8MSWIN1251", PG_WIN1251},
	{178, "WE8MSWIN1252", PG_WIN1252},
	{873, "AL32UTF8", PG_UTF8},
	{871, "UTF8", PG_UTF8},
	{2000, "AL16UTF16", CS_UTF16},
	{2002, "AL16UTF16LE", CS_UTF16},
};

/*
 * The functions for CLOB and BLOB have the same C code.  The type of the first
 * argument tells which one it is.
 */
static bool
is_clob(FunctionCallInfo fcinfo)
{
	return getBaseType(get_fn_expr_argtype(fcinfo->flinfo, 0)) != BYTEAOID;
}

static Lob
make_lob(varlena *value, bool clob)
{
	Lob			lob;

	lob.data = VARDATA_ANY(value);
	lob.len = VARSIZE_ANY_EXHDR(value);
	lob.mb = clob && pg_database_encoding_max_length() > 1;
	return lob;
}

/* Number of characters or bytes */
static int
lob_length(Lob lob)
{
	return lob.mb ? pg_mbstrlen_with_len(lob.data, lob.len) : lob.len;
}

/*
 * Get the part that starts after "skip" characters or bytes and has not more
 * than "amount" of them.
 */
static Lob
lob_part(Lob lob, int64 skip, int64 amount)
{
	int			n = (int) Min(skip, lob.len);

	if (lob.mb)
		n = pg_mbcharcliplen(lob.data, lob.len, n);
	lob.data += n;
	lob.len -= n;

	n = (int) Min(amount, lob.len);
	if (lob.mb)
		n = pg_mbcharcliplen(lob.data, lob.len, n);
	lob.len = n;
	return lob;
}

static pg_noreturn void
invalid_argval(int argno)
{
	ereport(ERROR,
			(ora_errcode((ORAERR_INVALID_ARGVAL)),
			 errmsg("argument %d is null, invalid, or out of range", argno)));
}

static pg_noreturn void
null_lob(void)
{
	ereport(ERROR,
			(errcode(ERRCODE_NULL_VALUE_NOT_ALLOWED),
			 errmsg("LOB argument is null"),
			 errhint("Initialize it with DBMS_LOB.CREATETEMPORARY, EMPTY_CLOB() or EMPTY_BLOB().")));
}

/*
 * Get an argument that is an amount or an offset.  Returns false if it is NULL
 * or not between "min" and LOBMAXSIZE.
 */
static bool
get_size_arg(FunctionCallInfo fcinfo, int n, int64 min, int64 *result)
{
	Datum		value;
	double		approx;

	if (PG_ARGISNULL(n))
		return false;

	value = DirectFunctionCall2(numeric_round, PG_GETARG_DATUM(n), Int32GetDatum(0));
	approx = DatumGetFloat8(DirectFunctionCall1(numeric_float8, value));
	if (isnan(approx) || approx < (double) min || approx > ldexp(1.0, 64))
		return false;
	if (approx >= (double) LOB_MAX_ARG)
		*result = LOB_MAX_ARG;
	else
		*result = DatumGetInt64(DirectFunctionCall1(numeric_int8, value));
	return true;
}

/* The same in a procedure; argno is the number of its parameter */
static int64
need_size_arg(FunctionCallInfo fcinfo, int n, int64 min, int argno)
{
	int64		result;

	if (!get_size_arg(fcinfo, n, min, &result))
		invalid_argval(argno);
	return result;
}

/* May the function change the LOB that is its first argument? */
static bool
has_buffer(FunctionCallInfo fcinfo)
{
	return ora_lob_buffer != NULL &&
		DatumGetPointer(PG_GETARG_DATUM(0)) == (Pointer) ora_lob_buffer->value;
}

static Lob
need_lob_arg(FunctionCallInfo fcinfo, int n, bool clob)
{
	if (PG_ARGISNULL(n))
		null_lob();
	return make_lob(PG_GETARG_VARLENA_PP(n), clob);
}

/*
 * Make the result of a function that changes the LOB in its first argument:
 * "old_len" bytes after "start" are replaced by "pad" blanks or zeros and the
 * data.
 *
 * If PL/iSQL says that the LOB may be changed in place, then the result is the
 * LOB itself.
 */
static varlena *
change_lob(FunctionCallInfo fcinfo, Lob lob, int64 start, int64 old_len,
		   int64 pad, Lob data)
{
	int64		len;
	int			fill = is_clob(fcinfo) ? ' ' : 0;
	varlena    *result;
	char	   *p;

	pad = Min(pad, LOB_MAX_SIZE);	/* no overflow */
	len = lob.len - old_len + pad + data.len;
	if (len > LOB_MAX_SIZE)
		ereport(ERROR,
				(ora_errcode((ORAERR_ACCESS_ERROR)),
				 errmsg("operation would exceed maximum size allowed for a LOB"),
				 errdetail("The maximum is %" PRId64 " bytes.", LOB_MAX_SIZE)));

	if (has_buffer(fcinfo))
	{
		/* it can be a part of the same LOB, which is going to move */
		if (data.data >= lob.data && data.data <= lob.data + lob.len)
			data.data = pnstrdup(data.data, data.len);
		p = OraLobBufferReplace(ora_lob_buffer, start, old_len, pad + data.len);
		memset(p, fill, pad);
		memcpy(p + pad, data.data, data.len);
		return ora_lob_buffer->value;
	}

	result = (varlena *) palloc(len + VARHDRSZ);
	SET_VARSIZE(result, len + VARHDRSZ);
	p = VARDATA(result);
	memcpy(p, lob.data, start);
	p += start;
	memset(p, fill, pad);
	p += pad;
	memcpy(p, data.data, data.len);
	p += data.len;
	memcpy(p, lob.data + start + old_len, lob.len - start - old_len);
	return result;
}

/*
 * Find the byte where the part starts that is after "skip" characters or bytes.
 * *pad is set to how many are missing if the LOB is shorter.
 */
static int64
lob_seek(FunctionCallInfo fcinfo, Lob lob, int64 skip, int64 *pad)
{
	int64		chars = 0;
	int64		start = 0;
	Lob			rest = lob;

	*pad = 0;
	if (!lob.mb)
	{
		start = Min(skip, lob.len);
		*pad = skip - start;
		return start;
	}

	if (has_buffer(fcinfo) && ora_lob_buffer->known_chars <= skip)
	{
		chars = ora_lob_buffer->known_chars;
		start = ora_lob_buffer->known_bytes;
	}
	rest.data += start;
	rest.len -= start;
	rest = lob_part(rest, 0, skip - chars);
	start += rest.len;
	if (start == lob.len)
		*pad = skip - chars - lob_length(rest);
	return start;
}

/*
 * Replace the part of the LOB that starts after "skip" characters or bytes by
 * "data", which has "amount" of them.  There are blanks or zeros between the
 * end of the LOB and the data if the LOB is too short.
 */
static varlena *
lob_replace(FunctionCallInfo fcinfo, Lob lob, int64 skip, Lob data, int64 amount)
{
	int64		pad;
	int64		start = lob_seek(fcinfo, lob, skip, &pad);
	Lob			old = lob;
	varlena    *result;

	old.data += start;
	old.len -= start;
	old = lob_part(old, 0, amount);

	result = change_lob(fcinfo, lob, start, old.len, pad, data);

	/* the next write is often behind this one */
	if (has_buffer(fcinfo))
	{
		ora_lob_buffer->known_chars = skip + amount;
		ora_lob_buffer->known_bytes = start + pad + data.len;
	}
	return result;
}

/* EMPTY_CLOB() and EMPTY_BLOB(): not NULL, in contrast to '' */
Datum
ora_empty_lob(PG_FUNCTION_ARGS)
{
	PG_RETURN_POINTER(cstring_to_text_with_len("", 0));
}

/* (lob, amount, offset) */
Datum
ora_lob_substr(PG_FUNCTION_ARGS)
{
	int64		amount;
	int64		offset;
	Lob			part;

	if (PG_ARGISNULL(0) || !get_size_arg(fcinfo, 1, 1, &amount) ||
		amount > LOB_MAX_BUFFER || !get_size_arg(fcinfo, 2, 1, &offset))
		PG_RETURN_NULL();

	part = lob_part(make_lob(PG_GETARG_VARLENA_PP(0), is_clob(fcinfo)),
					offset - 1, amount);
	if (part.len == 0)
		PG_RETURN_NULL();
	PG_RETURN_POINTER(cstring_to_text_with_len(part.data, part.len));
}

/* (lob, pattern, offset, nth) */
Datum
ora_lob_instr(PG_FUNCTION_ARGS)
{
	int64		offset;
	int64		nth;
	Lob			lob;
	Lob			part;
	varlena    *pattern;
	char	   *pat;
	int			patlen;
	char	   *p;
	char	   *end;

	if (PG_ARGISNULL(0) || PG_ARGISNULL(1) ||
		!get_size_arg(fcinfo, 2, 1, &offset) ||
		!get_size_arg(fcinfo, 3, 1, &nth))
		PG_RETURN_NULL();

	pattern = PG_GETARG_VARLENA_PP(1);
	pat = VARDATA_ANY(pattern);
	patlen = VARSIZE_ANY_EXHDR(pattern);
	if (patlen == 0)
		PG_RETURN_NULL();

	lob = make_lob(PG_GETARG_VARLENA_PP(0), is_clob(fcinfo));
	part = lob_part(lob, offset - 1, LOB_MAX_ARG);
	end = part.data + part.len;
	for (p = part.data; end - p >= patlen; offset++)
	{
		if (*p == *pat && memcmp(p, pat, patlen) == 0 && --nth == 0)
			PG_RETURN_INT64(offset);
		p += lob.mb ? pg_mblen_range(p, end) : 1;
	}
	PG_RETURN_INT64(0);
}

/* (lob_1, lob_2, amount, offset_1, offset_2) */
Datum
ora_lob_compare(PG_FUNCTION_ARGS)
{
	bool		clob = is_clob(fcinfo);
	int64		amount;
	int64		offset1;
	int64		offset2;
	Lob			part1;
	Lob			part2;
	int			result;

	if (PG_ARGISNULL(0) || PG_ARGISNULL(1) ||
		!get_size_arg(fcinfo, 2, 1, &amount) ||
		!get_size_arg(fcinfo, 3, 1, &offset1) ||
		!get_size_arg(fcinfo, 4, 1, &offset2))
		PG_RETURN_NULL();

	part1 = lob_part(make_lob(PG_GETARG_VARLENA_PP(0), clob), offset1 - 1, amount);
	part2 = lob_part(make_lob(PG_GETARG_VARLENA_PP(1), clob), offset2 - 1, amount);
	result = memcmp(part1.data, part2.data, Min(part1.len, part2.len));
	if (result == 0)
		result = part1.len - part2.len;
	PG_RETURN_INT32(result < 0 ? -1 : result > 0 ? 1 : 0);
}

/* (lob, amount, offset) */
Datum
ora_lob_read(PG_FUNCTION_ARGS)
{
	Lob			lob = need_lob_arg(fcinfo, 0, is_clob(fcinfo));
	int64		amount = need_size_arg(fcinfo, 1, 1, 2);
	int64		offset = need_size_arg(fcinfo, 2, 1, 3);

	if (amount > LOB_MAX_BUFFER)
		invalid_argval(2);

	lob = lob_part(lob, offset - 1, amount);
	if (lob.len == 0)
		ereport(ERROR,
				(errcode(ERRCODE_NO_DATA_FOUND),
				 errmsg("no data found"),
				 errdetail("The offset is beyond the end of the LOB.")));
	PG_RETURN_POINTER(cstring_to_text_with_len(lob.data, lob.len));
}

/*
 * Get the first "amount" characters or bytes of a buffer.  It is an error if
 * it has less.
 */
static Lob
get_buffer(FunctionCallInfo fcinfo, int n, bool clob, int64 amount)
{
	Lob			buffer;

	if (PG_ARGISNULL(n) || amount > LOB_MAX_BUFFER)
		invalid_argval(2);
	buffer = lob_part(make_lob(PG_GETARG_VARLENA_PP(n), clob), 0, amount);
	if (lob_length(buffer) < amount)
		invalid_argval(2);
	return buffer;
}

/* (lob, amount, offset, buffer) */
Datum
ora_lob_write(PG_FUNCTION_ARGS)
{
	bool		clob = is_clob(fcinfo);
	Lob			lob = need_lob_arg(fcinfo, 0, clob);
	int64		amount = need_size_arg(fcinfo, 1, 1, 2);
	int64		offset = need_size_arg(fcinfo, 2, 1, 3);
	Lob			buffer = get_buffer(fcinfo, 3, clob, amount);

	PG_RETURN_POINTER(lob_replace(fcinfo, lob, offset - 1, buffer, amount));
}

static varlena *
lob_concat(FunctionCallInfo fcinfo, Lob a, Lob b)
{
	return change_lob(fcinfo, a, a.len, 0, 0, b);
}

/* (lob, amount, buffer) */
Datum
ora_lob_writeappend(PG_FUNCTION_ARGS)
{
	bool		clob = is_clob(fcinfo);
	Lob			lob = need_lob_arg(fcinfo, 0, clob);
	int64		amount = need_size_arg(fcinfo, 1, 1, 2);

	PG_RETURN_POINTER(lob_concat(fcinfo, lob, get_buffer(fcinfo, 2, clob, amount)));
}

/* (dest_lob, src_lob) */
Datum
ora_lob_append(PG_FUNCTION_ARGS)
{
	PG_RETURN_POINTER(lob_concat(fcinfo, need_lob_arg(fcinfo, 0, false),
								 need_lob_arg(fcinfo, 1, false)));
}

/* (dest_lob, src_lob, amount, dest_offset, src_offset) */
Datum
ora_lob_copy(PG_FUNCTION_ARGS)
{
	bool		clob = is_clob(fcinfo);
	Lob			dest = need_lob_arg(fcinfo, 0, clob);
	Lob			src = need_lob_arg(fcinfo, 1, clob);
	int64		amount = need_size_arg(fcinfo, 2, 1, 3);
	int64		dest_offset = need_size_arg(fcinfo, 3, 1, 4);
	int64		src_offset = need_size_arg(fcinfo, 4, 1, 5);

	src = lob_part(src, src_offset - 1, amount);
	if (src.len == 0)
		ereport(ERROR,
				(ora_errcode((ORAERR_SOURCE_OFFSET)),
				 errmsg("source offset is beyond the end of the source LOB")));
	PG_RETURN_POINTER(lob_replace(fcinfo, dest, dest_offset - 1, src,
								  lob_length(src)));
}

/* (lob, newlen) */
Datum
ora_lob_trim(PG_FUNCTION_ARGS)
{
	Lob			lob = need_lob_arg(fcinfo, 0, is_clob(fcinfo));
	int64		newlen = need_size_arg(fcinfo, 1, 0, 2);
	int64		pad;
	int64		start = lob_seek(fcinfo, lob, newlen, &pad);
	Lob			nothing = {.data = "", .len = 0};

	/* an empty LOB stays as it is, without an error */
	if (lob.len > 0 && pad > 0)
		ereport(ERROR,
				(ora_errcode((ORAERR_TRIM_LENGTH)),
				 errmsg("specified trim length is greater than current LOB value's length")));
	PG_RETURN_POINTER(change_lob(fcinfo, lob, start, lob.len - start, 0, nothing));
}

/* What ERASE with the arguments (lob, amount, offset) erases */
static Lob
part_to_erase(FunctionCallInfo fcinfo, Lob lob, int64 *offset)
{
	int64		amount = need_size_arg(fcinfo, 1, 1, 2);

	*offset = need_size_arg(fcinfo, 2, 1, 3);
	return lob_part(lob, *offset - 1, amount);
}

/* (lob, amount, offset) */
Datum
ora_lob_erase(PG_FUNCTION_ARGS)
{
	bool		clob = is_clob(fcinfo);
	Lob			lob = need_lob_arg(fcinfo, 0, clob);
	int64		offset;
	Lob			part = part_to_erase(fcinfo, lob, &offset);
	Lob			filler = part;
	int			amount = lob_length(part);

	if (amount == 0)
		PG_RETURN_DATUM(PG_GETARG_DATUM(0));
	filler.data = palloc(amount);
	filler.len = amount;
	memset(filler.data, clob ? ' ' : 0, amount);
	PG_RETURN_POINTER(lob_replace(fcinfo, lob, offset - 1, filler, amount));
}

/* (lob, amount, offset): how much does ERASE erase? */
Datum
ora_lob_erased(PG_FUNCTION_ARGS)
{
	int64		offset;
	Lob			lob = need_lob_arg(fcinfo, 0, is_clob(fcinfo));

	PG_RETURN_INT32(lob_length(part_to_erase(fcinfo, lob, &offset)));
}

/* (lob, offset, data): write converted data, of any length */
Datum
ora_lob_put(PG_FUNCTION_ARGS)
{
	bool		clob = is_clob(fcinfo);
	Lob			lob = need_lob_arg(fcinfo, 0, clob);
	int64		offset = need_size_arg(fcinfo, 1, 1, 4);
	Lob			data = need_lob_arg(fcinfo, 2, clob);

	if (data.len == 0)
		PG_RETURN_DATUM(PG_GETARG_DATUM(0));
	PG_RETURN_POINTER(lob_replace(fcinfo, lob, offset - 1, data, lob_length(data)));
}

/* ----------------
 * Conversion between CLOB and BLOB
 * ----------------
 */

/* Look up the number of a character set; 0 is that of the database */
static int
charset_encoding(FunctionCallInfo fcinfo, int n, int argno, bool *big_endian)
{
	int64		id;

	if (!get_size_arg(fcinfo, n, 0, &id))
		invalid_argval(argno);
	*big_endian = (id != 2002);
	if (id == 0)
		return GetDatabaseEncoding();
	for (int i = 0; i < lengthof(charsets); i++)
	{
		if (charsets[i].id == id)
			return charsets[i].encoding;
	}
	ereport(ERROR,
			(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
			 errmsg("character set %" PRId64 " is not supported", id),
			 errhint("NLS_CHARSET_ID returns the number of a supported character set.")));
}

/*
 * How many bytes need no conversion, because they are US-ASCII?  With "any",
 * everything but a zero byte is accepted.
 */
static int
ascii_prefix(const char *data, int len, bool any)
{
	int			n = 0;

	while (n < len && data[n] != 0 && (any || !IS_HIGHBIT_SET(data[n])))
		n++;
	return n;
}

/*
 * Convert between two encodings of PostgreSQL and append the result to buf.
 * What can't be converted becomes a question mark.  Returns the number of
 * bytes of the source that were used: an incomplete character at the end is
 * left over if "partial" is true.
 */
static int
convert_bytes(StringInfo buf, const char *src, int len, int from, int to,
			  bool partial, bool *inconvertible)
{
	Oid			proc = InvalidOid;
	int			pos = 0;

	if (from != to && from != PG_SQL_ASCII && to != PG_SQL_ASCII)
	{
		proc = FindDefaultConversionProc(from, to);
		if (!OidIsValid(proc))
			ereport(ERROR,
					(errcode(ERRCODE_UNDEFINED_FUNCTION),
					 errmsg("default conversion function for encoding \"%s\" to \"%s\" does not exist",
							pg_encoding_to_char(from), pg_encoding_to_char(to))));
	}

	while (pos < len)
	{
		int			chunk = Min(len - pos, 1024 * 1024);
		int			done = ascii_prefix(src + pos, chunk,
										   from == PG_SQL_ASCII && to == PG_SQL_ASCII);

		CHECK_FOR_INTERRUPTS();

		if (done > 0)
			appendBinaryStringInfo(buf, src + pos, done);
		else if (from != PG_SQL_ASCII)
		{
			/* a part that is valid, or nothing */
			int			valid = pg_encoding_verifymbstr(from, src + pos, chunk);

			if (valid > 0 && from == to)
			{
				appendBinaryStringInfo(buf, src + pos, valid);
				done = valid;
			}
			else if (valid > 0 && OidIsValid(proc))
			{
				unsigned char *dest;
				int			destlen;

				valid = Min(valid, 64 * 1024);
				valid = pg_encoding_mbcliplen(from, src + pos, valid, valid);
				destlen = valid * MAX_CONVERSION_GROWTH + 1;
				dest = palloc(destlen);
				done = pg_do_encoding_conversion_buf(proc, from, to,
													 (unsigned char *) unconstify(char *, src + pos),
													 valid, dest, destlen, true);
				appendStringInfoString(buf, (char *) dest);
				pfree(dest);
			}
		}

		if (done == 0)
		{
			int			mblen = (from == PG_SQL_ASCII) ? 1 :
				pg_encoding_mblen_or_incomplete(from, src + pos, len - pos);

			if (mblen > len - pos)
			{
				if (partial)
					break;
				mblen = len - pos;
			}
			/* an invalid byte doesn't take valid ones with it */
			if (from != PG_SQL_ASCII &&
				pg_encoding_verifymbchar(from, src + pos, mblen) != mblen)
				mblen = 1;
			appendStringInfoChar(buf, '?');
			*inconvertible = true;
			done = mblen;
		}
		pos += done;
	}
	return pos;
}

static void
append_utf16(StringInfo buf, char32_t c, bool big_endian)
{
	char		unit[2];

	if (c >= 0x10000)
	{
		c -= 0x10000;
		append_utf16(buf, 0xD800 + (c >> 10), big_endian);
		c = 0xDC00 + (c & 0x3FF);
	}
	unit[big_endian ? 0 : 1] = (char) (c >> 8);
	unit[big_endian ? 1 : 0] = (char) (c & 0xFF);
	appendBinaryStringInfo(buf, unit, 2);
}

/* Convert valid UTF-8 to UTF-16 */
static void
utf8_to_utf16(StringInfo buf, const char *src, int len, bool big_endian)
{
	const char *end = src + len;

	while (src < end)
	{
		append_utf16(buf, utf8_to_unicode((const unsigned char *) src), big_endian);
		src += pg_utf_mblen((const unsigned char *) src);
	}
}

/* Convert UTF-16 to UTF-8.  Returns as convert_bytes(). */
static int
utf16_to_utf8(StringInfo buf, const char *src, int len, bool big_endian,
			  bool partial, bool *inconvertible)
{
	const unsigned char *s = (const unsigned char *) src;
	int			pos = 0;

#define UNIT(i) (big_endian ? (s[i] << 8 | s[(i) + 1]) : (s[(i) + 1] << 8 | s[i]))
	while (pos < len)
	{
		char32_t	c;
		int			size = 2;
		unsigned char utf8[8];

		if (len - pos < 2)
		{
			if (partial)
				break;
			c = 0;
			size = 1;
		}
		else
			c = UNIT(pos);

		if (is_utf16_surrogate_first(c))
		{
			if (len - pos < 4 && partial)
				break;
			if (len - pos >= 4 && is_utf16_surrogate_second(UNIT(pos + 2)))
			{
				c = surrogate_pair_to_codepoint(c, UNIT(pos + 2));
				size = 4;
			}
			else
				c = 0;
		}
		else if (is_utf16_surrogate_second(c))
			c = 0;

		if (c == 0)
		{
			c = '?';
			*inconvertible = true;
		}
		unicode_to_utf8(c, utf8);
		appendBinaryStringInfo(buf, utf8, pg_utf_mblen(utf8));
		pos += size;
	}
#undef UNIT
	return pos;
}

/*
 * (src_lob, amount, src_offset, csid, OUT data, OUT used, OUT warning)
 *
 * Convert a part of a CLOB to a BLOB or the other way round.  "used" is the
 * number of characters or bytes of the source.
 */
Datum
ora_lob_convert(PG_FUNCTION_ARGS)
{
	bool		clob = is_clob(fcinfo);
	Lob			src = need_lob_arg(fcinfo, 0, clob);
	int64		amount = need_size_arg(fcinfo, 1, 1, 3);
	int64		offset = need_size_arg(fcinfo, 2, 1, 5);
	int			db_encoding = GetDatabaseEncoding();
	bool		big_endian;
	int			encoding = charset_encoding(fcinfo, 3, 6, &big_endian);
	bool		inconvertible = false;
	StringInfoData buf;
	Lob			part = lob_part(src, offset - 1, amount);
	int			used = lob_length(part);
	TupleDesc	tupdesc;
	Datum		values[3];
	bool		nulls[3] = {0};

	if (used < amount && amount < LOB_MAX_ARG)
		ereport(ERROR,
				(ora_errcode((ORAERR_INPUT_AMOUNT)),
				 errmsg("specified input amount is greater than actual source amount")));
	if (get_call_result_type(fcinfo, NULL, &tupdesc) != TYPEFUNC_COMPOSITE)
		elog(ERROR, "return type must be a row type");

	if (encoding != db_encoding &&
		(db_encoding == PG_SQL_ASCII) && ascii_prefix(part.data, part.len, false) < part.len)
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("cannot convert from or to encoding \"%s\"",
						pg_encoding_to_char(db_encoding))));

	initStringInfo(&buf);
	if (encoding == CS_UTF16)
	{
		StringInfoData utf8;

		if (clob)
		{
			initStringInfo(&utf8);
			convert_bytes(&utf8, part.data, part.len, db_encoding, PG_UTF8,
						  false, &inconvertible);
			utf8_to_utf16(&buf, utf8.data, utf8.len, big_endian);
		}
		else
		{
			initStringInfo(&utf8);
			used = utf16_to_utf8(&utf8, part.data, part.len, big_endian,
								 part.data + part.len < src.data + src.len,
								 &inconvertible);
			convert_bytes(&buf, utf8.data, utf8.len, PG_UTF8, db_encoding,
						  false, &inconvertible);
		}
	}
	else if (clob)
		convert_bytes(&buf, part.data, part.len, db_encoding, encoding, false,
					  &inconvertible);
	else
		used = convert_bytes(&buf, part.data, part.len, encoding, db_encoding,
							 part.data + part.len < src.data + src.len,
							 &inconvertible);

	values[0] = PointerGetDatum(cstring_to_text_with_len(buf.data, buf.len));
	values[1] = Int32GetDatum(used);
	values[2] = Int32GetDatum(inconvertible ? 1 : 0);
	PG_RETURN_DATUM(HeapTupleGetDatum(heap_form_tuple(BlessTupleDesc(tupdesc),
													  values, nulls)));
}

/* The encoding of a character set for CONVERT */
static int
convert_charset(text *arg)
{
	char	   *name = text_to_cstring(arg);

	for (int i = 0; i < lengthof(charsets); i++)
	{
		if (pg_strcasecmp(name, charsets[i].name) == 0 &&
			charsets[i].encoding != CS_UTF16)
			return charsets[i].encoding;
	}
	ereport(ERROR,
			(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
			 errmsg("ORA-01482: unsupported character set"),
			 errdetail("The name is \"%s\".", name)));
}

/*
 * Convert UTF-8 to US-ASCII: a letter with an accent becomes the letter, and
 * what isn't in US-ASCII a question mark.
 */
static void
utf8_to_ascii(StringInfo buf, const char *src, int len)
{
	const char *end = src + len;

	while (src < end)
	{
		char32_t	chars[2] = {utf8_to_unicode((const unsigned char *) src), 0};
		char		result = '?';

		if (chars[0] < 128)
			result = (char) chars[0];
		else if (chars[0] != 0x00D5 && chars[0] != 0x00F5)	/* not O with tilde */
		{
			char32_t   *parts = unicode_normalize(UNICODE_NFD, chars);
			int			i = 1;

			while (parts[0] != 0 && parts[i] != 0 &&
				   unicode_category(parts[i]) == PG_U_NONSPACING_MARK)
				i++;
			if (parts[0] < 128 && i > 1 && parts[i] == 0)
				result = (char) parts[0];
			pfree(parts);
		}
		appendStringInfoChar(buf, result);
		src += pg_utf_mblen((const unsigned char *) src);
	}
}

/*
 * CONVERT(string, destination [, source])
 *
 * The result has the bytes that the string has in the other character set.  But
 * it is a string of the database, so they must also be valid there.
 */
Datum
ora_convert(PG_FUNCTION_ARGS)
{
	int			db_encoding = GetDatabaseEncoding();
	text	   *arg;
	char	   *str;
	int			len;
	int			to;
	int			from = db_encoding;
	bool		inconvertible = false;
	StringInfoData buf;

	if (PG_ARGISNULL(0) || PG_ARGISNULL(1))
		PG_RETURN_NULL();
	arg = PG_GETARG_TEXT_PP(0);
	str = VARDATA_ANY(arg);
	len = VARSIZE_ANY_EXHDR(arg);
	to = convert_charset(PG_GETARG_TEXT_PP(1));
	if (PG_NARGS() > 2)
	{
		if (PG_ARGISNULL(2))
			PG_RETURN_NULL();
		from = convert_charset(PG_GETARG_TEXT_PP(2));
	}

	if (ascii_prefix(str, len, false) == len || (from == to && from == db_encoding))
		PG_RETURN_TEXT_P(arg);
	if (db_encoding == PG_SQL_ASCII)
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("cannot convert from or to encoding \"%s\"",
						pg_encoding_to_char(db_encoding))));

	initStringInfo(&buf);
	if (to == PG_SQL_ASCII)
	{
		StringInfoData utf8;

		initStringInfo(&utf8);
		convert_bytes(&utf8, str, len, from, PG_UTF8, false, &inconvertible);
		utf8_to_ascii(&buf, utf8.data, utf8.len);
	}
	else
		convert_bytes(&buf, str, len, from, to, false, &inconvertible);

	if (!pg_verify_mbstr(db_encoding, buf.data, buf.len, true))
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("the result of CONVERT is not valid in the character set of the database"),
				 errhint("Use DBMS_LOB.CONVERTTOBLOB for a string in another character set.")));
	PG_RETURN_TEXT_P(cstring_to_text_with_len(buf.data, buf.len));
}

/* NLS_CHARSET_ID(name) */
Datum
ora_nls_charset_id(PG_FUNCTION_ARGS)
{
	char	   *name = text_to_cstring(PG_GETARG_TEXT_PP(0));
	int			encoding = GetDatabaseEncoding();
	bool		own = pg_strcasecmp(name, "CHAR_CS") == 0 ||
		pg_strcasecmp(name, "NCHAR_CS") == 0;

	for (int i = 0; i < lengthof(charsets); i++)
	{
		if (own ? charsets[i].encoding == encoding :
			pg_strcasecmp(name, charsets[i].name) == 0)
			PG_RETURN_INT32(charsets[i].id);
	}
	PG_RETURN_NULL();
}

/* NLS_CHARSET_NAME(id) */
Datum
ora_nls_charset_name(PG_FUNCTION_ARGS)
{
	int64		id;

	if (get_size_arg(fcinfo, 0, 1, &id))
	{
		for (int i = 0; i < lengthof(charsets); i++)
		{
			if (charsets[i].id == id)
				PG_RETURN_TEXT_P(cstring_to_text(charsets[i].name));
		}
	}
	PG_RETURN_NULL();
}
