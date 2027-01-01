/*-------------------------------------------------------------------------
 * Copyright 2026 IvorySQL Global Development Team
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
 * Implementation of Oracle's UTL_RAW package.
 * This module is part of ivorysql_ora extension.
 *
 * contrib/ivorysql_ora/src/builtin_packages/utl_raw/utl_raw.c
 *
 *-------------------------------------------------------------------------
 */

#include "postgres.h"

#include "fmgr.h"
#include "utils/builtins.h"
#include "varatt.h"

PG_FUNCTION_INFO_V1(ora_utl_raw_bit_and);
PG_FUNCTION_INFO_V1(ora_utl_raw_bit_or);
PG_FUNCTION_INFO_V1(ora_utl_raw_bit_xor);
PG_FUNCTION_INFO_V1(ora_utl_raw_bit_complement);
PG_FUNCTION_INFO_V1(ora_utl_raw_reverse);
PG_FUNCTION_INFO_V1(ora_utl_raw_compare);
PG_FUNCTION_INFO_V1(ora_utl_raw_from_integer);
PG_FUNCTION_INFO_V1(ora_utl_raw_to_integer);

/* the constants of the package */
#define BIG_ENDIAN_BYTES		1
#define LITTLE_ENDIAN_BYTES		2
#define MACHINE_ENDIAN_BYTES	3

/*
 * BIT_AND, BIT_OR and BIT_XOR: the bytes that only the longer argument has are
 * copied to the result.
 */
static Datum
bit_operation(FunctionCallInfo fcinfo, char op)
{
	bytea	   *arg1 = PG_GETARG_BYTEA_PP(0);
	bytea	   *arg2 = PG_GETARG_BYTEA_PP(1);
	bytea	   *result;
	uint8	   *out;
	const uint8 *other;
	int			len;

	if (VARSIZE_ANY_EXHDR(arg1) < VARSIZE_ANY_EXHDR(arg2))
	{
		bytea	   *tmp = arg1;

		arg1 = arg2;
		arg2 = tmp;
	}

	len = VARSIZE_ANY_EXHDR(arg1);
	result = palloc(VARHDRSZ + len);
	SET_VARSIZE(result, VARHDRSZ + len);
	out = (uint8 *) VARDATA(result);
	memcpy(out, VARDATA_ANY(arg1), len);

	other = (const uint8 *) VARDATA_ANY(arg2);
	len = VARSIZE_ANY_EXHDR(arg2);
	for (int i = 0; i < len; i++)
	{
		if (op == '&')
			out[i] &= other[i];
		else if (op == '|')
			out[i] |= other[i];
		else
			out[i] ^= other[i];
	}
	PG_RETURN_BYTEA_P(result);
}

Datum
ora_utl_raw_bit_and(PG_FUNCTION_ARGS)
{
	return bit_operation(fcinfo, '&');
}

Datum
ora_utl_raw_bit_or(PG_FUNCTION_ARGS)
{
	return bit_operation(fcinfo, '|');
}

Datum
ora_utl_raw_bit_xor(PG_FUNCTION_ARGS)
{
	return bit_operation(fcinfo, '^');
}

Datum
ora_utl_raw_bit_complement(PG_FUNCTION_ARGS)
{
	bytea	   *result = PG_GETARG_BYTEA_P_COPY(0);
	uint8	   *bytes = (uint8 *) VARDATA(result);
	int			len = VARSIZE(result) - VARHDRSZ;

	for (int i = 0; i < len; i++)
		bytes[i] = ~bytes[i];
	PG_RETURN_BYTEA_P(result);
}

Datum
ora_utl_raw_reverse(PG_FUNCTION_ARGS)
{
	bytea	   *arg = PG_GETARG_BYTEA_PP(0);
	const char *bytes = VARDATA_ANY(arg);
	int			len = VARSIZE_ANY_EXHDR(arg);
	bytea	   *result = palloc(VARHDRSZ + len);

	SET_VARSIZE(result, VARHDRSZ + len);
	for (int i = 0; i < len; i++)
		VARDATA(result)[i] = bytes[len - 1 - i];
	PG_RETURN_BYTEA_P(result);
}

/*
 * COMPARE: the position of the first difference, or 0.  The shorter argument
 * is extended with a byte, and NULL is the same as an empty value.
 */
Datum
ora_utl_raw_compare(PG_FUNCTION_ARGS)
{
	const uint8 *bytes[2] = {NULL, NULL};
	int			len[2] = {0, 0};
	uint8		pad = 0;

	for (int i = 0; i < 2; i++)
	{
		if (!PG_ARGISNULL(i))
		{
			bytea	   *arg = PG_GETARG_BYTEA_PP(i);

			bytes[i] = (const uint8 *) VARDATA_ANY(arg);
			len[i] = VARSIZE_ANY_EXHDR(arg);
		}
	}
	if (!PG_ARGISNULL(2))
	{
		bytea	   *arg = PG_GETARG_BYTEA_PP(2);

		if (VARSIZE_ANY_EXHDR(arg) > 0)
			pad = *(const uint8 *) VARDATA_ANY(arg);
	}

	for (int i = 0; i < Max(len[0], len[1]); i++)
	{
		if ((i < len[0] ? bytes[0][i] : pad) != (i < len[1] ? bytes[1][i] : pad))
			PG_RETURN_INT32(i + 1);
	}
	PG_RETURN_INT32(0);
}

/* Does the argument "endianess" stand for the order with the low byte first? */
static bool
is_little_endian(int endianess)
{
	switch (endianess)
	{
		case BIG_ENDIAN_BYTES:
			return false;
		case LITTLE_ENDIAN_BYTES:
			return true;
		case MACHINE_ENDIAN_BYTES:
#ifdef WORDS_BIGENDIAN
			return false;
#else
			return true;
#endif
		default:
			ereport(ERROR,
					(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
					 errmsg("ORA-06502: PL/SQL: numeric or value error: invalid byte order %d",
							endianess),
					 errhint("Use UTL_RAW.BIG_ENDIAN, UTL_RAW.LITTLE_ENDIAN or UTL_RAW.MACHINE_ENDIAN.")));
	}
	return false;				/* keep compiler quiet */
}

Datum
ora_utl_raw_from_integer(PG_FUNCTION_ARGS)
{
	uint32		value = (uint32) PG_GETARG_INT32(0);
	bool		little = is_little_endian(PG_GETARG_INT32(1));
	bytea	   *result = palloc(VARHDRSZ + 4);

	SET_VARSIZE(result, VARHDRSZ + 4);
	for (int i = 0; i < 4; i++)
		VARDATA(result)[i] = (char) (value >> (little ? 8 * i : 24 - 8 * i));
	PG_RETURN_BYTEA_P(result);
}

/* Less than four bytes are a number without a sign. */
Datum
ora_utl_raw_to_integer(PG_FUNCTION_ARGS)
{
	bytea	   *arg = PG_GETARG_BYTEA_PP(0);
	const uint8 *bytes = (const uint8 *) VARDATA_ANY(arg);
	int			len = VARSIZE_ANY_EXHDR(arg);
	bool		little = is_little_endian(PG_GETARG_INT32(1));
	uint32		value = 0;

	if (len == 0)
		PG_RETURN_NULL();
	if (len > 4)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_BINARY_REPRESENTATION),
				 errmsg("ORA-06502: PL/SQL: numeric or value error: RAW is too long for an integer")));
	for (int i = 0; i < len; i++)
		value = (value << 8) | bytes[little ? len - 1 - i : i];
	PG_RETURN_INT32((int32) value);
}
