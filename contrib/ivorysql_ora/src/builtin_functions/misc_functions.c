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
 * misc_functions.c
 *
 * This file contains the implementation of Oracle's
 * datatype-independent built-in functions.
 *
 * Portions Copyright (c) 2023-2026, IvorySQL Global Development Team
 *
 * contrib/ivorysql_ora/src/builtin_functions/misc_functions.c
 *
 * add the file for Oracle's built-in data types
 *
 *-------------------------------------------------------------------------
 */

#include "postgres.h"
#include "fmgr.h"
#include "miscadmin.h"
#include "access/detoast.h"
#include "utils/formatting.h"
#include "utils/lsyscache.h"
#include "utils/numeric.h"
#include "varatt.h"
#include "lib/stringinfo.h"
#include "utils/builtins.h"
#include "utils/ora_errnum.h"

PG_FUNCTION_INFO_V1(uid);
PG_FUNCTION_INFO_V1(stragg_transfn);
PG_FUNCTION_INFO_V1(ora_vsize);


/*
 * ora_vsize
 *
 * Oracle-compatible VSIZE function.
 * Returns the number of bytes in the internal representation of the
 * argument.  NULL input yields NULL (the function is declared STRICT).
 *
 * For varlena types the logical (decompressed) data size is returned,
 * excluding the varlena header, so that VSIZE('abc') is 3, matching
 * Oracle's behavior for character data.  For fixed-width types the
 * type's storage width is returned.
 */
Datum
ora_vsize(PG_FUNCTION_ARGS)
{
	Datum		value = PG_GETARG_DATUM(0);
	int32		result;
	int			typlen;

	/* On first call, get the input type's typlen, and save at *fn_extra */
	if (fcinfo->flinfo->fn_extra == NULL)
	{
		/* Lookup the datatype of the supplied argument */
		Oid			argtypeid = get_fn_expr_argtype(fcinfo->flinfo, 0);

		typlen = get_typlen(argtypeid);
		if (typlen == 0)		/* should not happen */
			elog(ERROR, "cache lookup failed for type %u", argtypeid);

		fcinfo->flinfo->fn_extra = MemoryContextAlloc(fcinfo->flinfo->fn_mcxt,
													  sizeof(int));
		*((int *) fcinfo->flinfo->fn_extra) = typlen;
	}
	else
		typlen = *((int *) fcinfo->flinfo->fn_extra);

	if (typlen == -1)
	{
		/*
		 * varlena type.  toast_raw_datum_size() normalizes 1-byte/4-byte
		 * headers, compression and external (toasted) storage to the
		 * logical (decompressed) size using the 4-byte header convention,
		 * so subtracting VARHDRSZ yields the payload byte count in every
		 * case -- the same pattern octet_length() uses.
		 */
		result = toast_raw_datum_size(value) - VARHDRSZ;
	}
	else if (typlen == -2)
	{
		/* cstring */
		result = strlen(DatumGetCString(value)) + 1;
	}
	else
	{
		/* ordinary fixed-width type */
		result = typlen;
	}

	PG_RETURN_INT32(result);
}


Datum
uid(PG_FUNCTION_ARGS)
{
	PG_RETURN_UINT32(GetUserId());
}

/*
 * stragg_transfn
 *
 * Transition function for Oracle-compatible STRAGG aggregate.
 * Concatenates non-null text values with ',' as separator.
 * Uses the same StringInfo state layout as string_agg_transfn so that
 * string_agg_finalfn and string_agg_combine can be reused directly.
 *
 * State layout (mirrors string_agg internal state):
 *   data   = "," + val1 + "," + val2 + ...
 *   cursor = 1  (length of the leading delimiter to strip in finalfn)
 */
Datum
stragg_transfn(PG_FUNCTION_ARGS)
{
	StringInfo	state;
	MemoryContext aggcontext;
	MemoryContext oldcontext;

	if (!AggCheckCallContext(fcinfo, &aggcontext))
		elog(ERROR, "stragg_transfn called in non-aggregate context");

	state = PG_ARGISNULL(0) ? NULL : (StringInfo) PG_GETARG_POINTER(0);

	/* Skip NULL input values */
	if (!PG_ARGISNULL(1))
	{
		text	   *value = PG_GETARG_TEXT_PP(1);

		if (state == NULL)
		{
			oldcontext = MemoryContextSwitchTo(aggcontext);
			state = makeStringInfo();
			MemoryContextSwitchTo(oldcontext);

			/* Prepend delimiter so finalfn can strip it uniformly */
			appendStringInfoChar(state, ',');
			state->cursor = 1;	/* length of "," */
		}
		else
		{
			appendStringInfoChar(state, ',');
		}

		appendBinaryStringInfo(state, VARDATA_ANY(value), VARSIZE_ANY_EXHDR(value));
	}

	if (state)
		PG_RETURN_POINTER(state);
	PG_RETURN_NULL();
}

/*
 * RAISE_APPLICATION_ERROR(error_number, message [, keep_errors])
 *
 * Oracle reserves -20999 .. -20000 for applications and prefixes the message
 * with "ORA-<number>: ".  The SQLSTATE carries the number, so that PL/iSQL
 * reports it as SQLCODE and matches it with PRAGMA EXCEPTION_INIT.
 */
PG_FUNCTION_INFO_V1(ora_raise_application_error);
Datum
ora_raise_application_error(PG_FUNCTION_ARGS)
{
	int			errnum = 0;

	if (!PG_ARGISNULL(0))
		errnum = DatumGetInt32(DirectFunctionCall1(numeric_int4,
												   PG_GETARG_DATUM(0)));
	if (errnum > -20000 || errnum < -20999)
		ereport(ERROR,
				(errcode(errnum_to_oracle_class_sqlstate(-21000)),
				 errmsg("ORA-21000: error number argument to raise_application_error of %d is out of range",
						errnum)));

	ereport(ERROR,
			(errcode(errnum_to_oracle_class_sqlstate(errnum)),
			 errmsg_internal("ORA-%d: %s", -errnum,
							 PG_ARGISNULL(1) ? "" :
							 text_to_cstring(PG_GETARG_TEXT_PP(1)))));

	PG_RETURN_VOID();
}

/* Messages for SQLERRM(number), without the names that Oracle leaves out */
static const struct
{
	int			errnum;
	const char *message;
}			error_messages[] =
{
	{1, "unique constraint (.) violated"},
	{54, "resource busy and acquire with NOWAIT specified or timeout expired"},
	{60, "deadlock detected while waiting for resource"},
	{904, "invalid identifier"},
	{942, "table or view does not exist"},
	{955, "name is already used by an existing object"},
	{1001, "invalid cursor"},
	{1002, "fetch out of sequence"},
	{1012, "not logged on"},
	{1013, "user requested cancel of current operation"},
	{1017, "invalid username/password; logon denied"},
	{1031, "insufficient privileges"},
	{1086, "savepoint never established in this session or is invalid"},
	{1400, "cannot insert NULL"},
	{1403, "no data found"},
	{1410, "invalid ROWID"},
	{1422, "exact fetch returns more than requested number of rows"},
	{1427, "single-row subquery returns more than one row"},
	{1438, "value larger than specified precision allowed for this column"},
	{1476, "divisor is equal to zero"},
	{1722, "invalid number"},
	{2290, "check constraint (.) violated"},
	{2291, "integrity constraint (.) violated - parent key not found"},
	{2292, "integrity constraint (.) violated - child record found"},
	{4068, "existing state of packages has been discarded"},
	{4091, "table is mutating, trigger/function may not see it"},
	{6500, "PL/SQL: storage error"},
	{6501, "PL/SQL: program error"},
	{6502, "PL/SQL: numeric or value error"},
	{6504, "PL/SQL: Return types of Result Set variables or query do not match"},
	{6510, "PL/SQL: unhandled user-defined exception"},
	{6511, "PL/SQL: cursor already open"},
	{6519, "active autonomous transaction detected and rolled back"},
	{6530, "Reference to uninitialized composite"},
	{6531, "Reference to uninitialized collection"},
	{6532, "Subscript outside of limit"},
	{6533, "Subscript beyond count"},
	{6548, "no more rows needed"},
	{6592, "CASE not found while executing CASE statement"},
	{8177, "can't serialize access for this transaction"},
	{12899, "value too large for column"},
	{24381, "error(s) in array DML"},
};

/*
 * SQLERRM(number)
 *
 * The message that belongs to an Oracle error number.  PL/iSQL calls this; it
 * can't be used in SQL under its real name, as in Oracle.
 */
PG_FUNCTION_INFO_V1(ora_sqlerrm);
Datum
ora_sqlerrm(PG_FUNCTION_ARGS)
{
	int64		errnum = DatumGetInt32(DirectFunctionCall1(numeric_int4,
														   PG_GETARG_DATUM(0)));
	const char *message = NULL;
	char	   *result;

	if (errnum == 0)
		result = pstrdup("ORA-0000: normal, successful completion");
	else if (errnum == 1)
		result = pstrdup("User-Defined Exception");
	else if ((errnum > 0 && errnum != 100) || errnum < -65535)
		result = psprintf(" " INT64_FORMAT ": non-ORACLE exception ", -errnum);
	else
	{
		errnum = (errnum == 100) ? 1403 : -errnum;
		for (int i = 0; i < lengthof(error_messages); i++)
		{
			if (error_messages[i].errnum == errnum)
				message = error_messages[i].message;
		}
		if (message != NULL)
			result = psprintf("ORA-%05d: %s", (int) errnum, message);
		else if (errnum >= 20000 && errnum <= 20999)
			result = psprintf("ORA-%d: ", (int) errnum);
		else
			result = psprintf("ORA-%05d: Message %d not found;  product=RDBMS; facility=ORA",
							  (int) errnum, (int) errnum);
	}

	PG_RETURN_TEXT_P(cstring_to_text(result));
}
