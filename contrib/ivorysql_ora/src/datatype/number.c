/*-------------------------------------------------------------------------
 *
 * number.c
 *    Output and type modifiers of Oracle's NUMBER data type.
 *
 * Copyright (c) 2026, IvorySQL Global Development Team
 *
 * IDENTIFICATION
 *    contrib/ivorysql_ora/src/datatype/number.c
 *
 *-------------------------------------------------------------------------
 */

#include "postgres.h"

#include "fmgr.h"
#include "miscadmin.h"
#include "utils/array.h"
#include "utils/fmgrprotos.h"
#include "utils/numeric.h"

/* the lowest scale of a NUMBER that is not a FLOAT */
#define NUMBER_MIN_SCALE		(-84)

PG_FUNCTION_INFO_V1(ora_number_out);
PG_FUNCTION_INFO_V1(ora_number_typmod_in);

/*
 * NUMBER's scale constrains input rounding, but should not force trailing
 * fractional zeros in its default text representation.  Normalize a copy for
 * output so the stored value, typmod and PostgreSQL numeric output are intact.
 * numeric_trim_scale also preserves the existing handling of special values.
 */
Datum
ora_number_out(PG_FUNCTION_ARGS)
{
	Datum		normalized;
	char	   *result;

	normalized = DirectFunctionCall1(numeric_trim_scale, PG_GETARG_DATUM(0));
	result = DatumGetCString(DirectFunctionCall1(numeric_out, normalized));
	pfree(DatumGetPointer(normalized));

	PG_RETURN_CSTRING(result);
}

/*
 * The type modifier of NUMBER(p), NUMBER(p,s) or NUMBER(p,-127).  The last one
 * is FLOAT(p), with a precision in bits.  Oracle describes the type like this,
 * too, and both parsers can read it.
 */
Datum
ora_number_typmod_in(PG_FUNCTION_ARGS)
{
	ArrayType  *ta = PG_GETARG_ARRAYTYPE_P(0);
	int32	   *typmods;
	int			n;

	typmods = ArrayGetIntegerTypmods(ta, &n);

	if (n == 2 && typmods[1] == NUMBER_FLOAT_SCALE)
	{
		if (typmods[0] < 1 || typmods[0] > NUMBER_FLOAT_MAX_PRECISION)
			ereport(ERROR,
					(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
					 errmsg("ORA-01724: floating point precision is out of range (1 to 126)")));
		PG_RETURN_INT32(make_number_float_typmod(typmods[0]));
	}

	/* older versions accepted any scale of PostgreSQL's numeric */
	if (n == 2 && typmods[1] < NUMBER_MIN_SCALE && !IsBinaryUpgrade)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("ORA-01728: numeric scale specifier is out of range (-84 to 127)")));

	return numerictypmodin(fcinfo);
}
