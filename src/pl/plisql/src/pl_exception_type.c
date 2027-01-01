/*-------------------------------------------------------------------------
 *
 * pl_exception_type.c
 *		Oracle-compatible EXCEPTION type implementation for PL/iSQL
 *
 * This module implements user-defined exception variables as found in
 * Oracle PL/SQL.
 *
 * Portions Copyright (c) 2025-2026, IvorySQL Global Development Team
 *
 * IDENTIFICATION
 *	  src/pl/plisql/src/pl_exception_type.c
 *
 *-------------------------------------------------------------------------
 */

#include "postgres.h"

#include "pl_exception_type.h"
#include "mb/pg_wchar.h"
#include "pl_package.h"
#include "utils/ora_errnum.h"
#include "plisql.h"

/*
 * Oracle error numbers that have a PostgreSQL counterpart.  A number listed
 * more than once is caught under all of its SQLSTATEs and raised with the
 * first one.  An SQLSTATE listed more than once reports the first number as
 * SQLCODE.
 */
typedef struct
{
	int			errnum;
	int			sqlerrstate;
} OraErrnumMap;

static const OraErrnumMap ora_errnum_map[] = {
	/* predefined exceptions of package STANDARD */
	{100, ERRCODE_NO_DATA_FOUND},	/* NO_DATA_FOUND */
	{-1, ERRCODE_UNIQUE_VIOLATION}, /* DUP_VAL_ON_INDEX */
	{-1001, ERRCODE_INVALID_CURSOR_STATE},	/* INVALID_CURSOR */
	{-1001, ERRCODE_UNDEFINED_CURSOR},
	{-1422, ERRCODE_TOO_MANY_ROWS}, /* TOO_MANY_ROWS */
	{-1476, ERRCODE_DIVISION_BY_ZERO},	/* ZERO_DIVIDE */
	{-6500, ERRCODE_OUT_OF_MEMORY}, /* STORAGE_ERROR */
	{-6501, ERRCODE_INTERNAL_ERROR},	/* PROGRAM_ERROR */
	{-6502, ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE},	/* VALUE_ERROR */
	{-6502, ERRCODE_STRING_DATA_RIGHT_TRUNCATION},
	{-6502, ERRCODE_NULL_VALUE_NOT_ALLOWED},
	{-1722, ERRCODE_INVALID_TEXT_REPRESENTATION},	/* INVALID_NUMBER */
	{-6511, ERRCODE_DUPLICATE_CURSOR},	/* CURSOR_ALREADY_OPEN */
	{-6592, ERRCODE_CASE_NOT_FOUND},	/* CASE_NOT_FOUND */

	/* other errors */
	{-54, ERRCODE_LOCK_NOT_AVAILABLE},
	{-60, ERRCODE_T_R_DEADLOCK_DETECTED},
	{-904, ERRCODE_UNDEFINED_COLUMN},
	{-942, ERRCODE_UNDEFINED_TABLE},
	{-955, ERRCODE_DUPLICATE_TABLE},
	{-1013, ERRCODE_QUERY_CANCELED},
	{-1031, ERRCODE_INSUFFICIENT_PRIVILEGE},
	{-1086, ERRCODE_S_E_INVALID_SPECIFICATION},
	{-1400, ERRCODE_NOT_NULL_VIOLATION},
	{-1427, ERRCODE_CARDINALITY_VIOLATION},
	{-1438, ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE},
	{-2290, ERRCODE_CHECK_VIOLATION},
	{-2291, ERRCODE_FOREIGN_KEY_VIOLATION},
	{-2292, ERRCODE_FOREIGN_KEY_VIOLATION},
	{-8177, ERRCODE_T_R_SERIALIZATION_FAILURE},
	{-12899, ERRCODE_STRING_DATA_RIGHT_TRUNCATION},
	{0, 0}
};

/*
 * An Oracle error number without a PostgreSQL counterpart gets an SQLSTATE of
 * its own in class "O", which PostgreSQL does not use.  The absolute value of
 * the number is written in base 36 for the second character and base 35 for
 * the last three, which skip '0' so that the result is never mistaken for a
 * category code such as "O1000".  This covers every number down to -1000000.
 */
/* errnum_to_oracle_class_sqlstate() is in ora_errnum.h */

static int
sqlstate_digit_value(char ch)
{
	if (ch >= '0' && ch <= '9')
		return ch - '0';
	if (ch >= 'A' && ch <= 'Z')
		return ch - 'A' + 10;
	return -1;
}

static bool
oracle_class_sqlstate_to_errnum(int sqlerrstate, int *errnum)
{
	int			value;
	int			digit;

	if (PGUNSIXBIT(sqlerrstate) != 'O')
		return false;

	value = sqlstate_digit_value(PGUNSIXBIT(sqlerrstate >> 6));
	if (value < 0)
		return false;

	for (int i = 2; i < 5; i++)
	{
		digit = sqlstate_digit_value(PGUNSIXBIT(sqlerrstate >> (6 * i)));
		if (digit < 1)
			return false;
		value = value * 35 + digit - 1;
	}

	*errnum = -value;
	return true;
}

/*
 * plisql_errnum_to_sqlstate
 *		Return the SQLSTATE that an Oracle error number is raised with
 */
int
plisql_errnum_to_sqlstate(int errnum)
{
	for (int i = 0; ora_errnum_map[i].errnum != 0; i++)
	{
		if (ora_errnum_map[i].errnum == errnum)
			return ora_errnum_map[i].sqlerrstate;
	}

	return errnum_to_oracle_class_sqlstate(errnum);
}

/*
 * plisql_sqlstate_to_errnum
 *		Return the Oracle error number (SQLCODE) for an SQLSTATE
 *
 * Errors raised by RAISE without an Oracle error number report 1, as Oracle
 * does for user-defined exceptions.  Other errors that have no Oracle error
 * number report the SQLSTATE in its packed integer form, which is positive:
 * Oracle uses positive numbers other than 1 and 100 for non-Oracle errors.
 */
int
plisql_sqlstate_to_errnum(int sqlerrstate)
{
	int			errnum;

	if (sqlerrstate == ERRCODE_RAISE_EXCEPTION)
		return 1;

	for (int i = 0; ora_errnum_map[i].errnum != 0; i++)
	{
		if (ora_errnum_map[i].sqlerrstate == sqlerrstate)
			return ora_errnum_map[i].errnum;
	}

	if (oracle_class_sqlstate_to_errnum(sqlerrstate, &errnum))
		return errnum;

	return sqlerrstate;
}

/*
 * plisql_error_to_errnum
 *		Return the Oracle error number (SQLCODE) for an error
 */
int
plisql_error_to_errnum(const ErrorData *edata)
{
	int			errnum = plisql_message_errnum(edata);

	return errnum != 0 ? errnum : plisql_sqlstate_to_errnum(edata->sqlerrcode);
}

/*
 * plisql_error_text
 *		Return the message of an error as Oracle has it, "ORA-nnnnn: message"
 *
 * That is with the number that is in SQLCODE, except for a user's exception,
 * and for an error that has no number in Oracle.  The message that we send to
 * the client has such a prefix only if the number can't be told from the
 * SQLSTATE.
 */
const char *
plisql_error_text(const ErrorData *edata)
{
	const char *message = edata->message ? edata->message : "";
	const char *text;
	int			errnum = plisql_error_to_errnum(edata);

	if (errnum == 100)
		errnum = -1403;
	if (errnum < 0 && strcmp(message, "User-Defined Exception") == 0)
	{
		/* raised by its name, which PRAGMA EXCEPTION_INIT gave a number */
		message = ora_errnum_message(-errnum);
		if (message == NULL)
			message = "";
	}
	if (errnum > 0 || ora_message_errnum(message, &text) == -errnum)
		return message;
	return psprintf("ORA-%05d: %s", -errnum, message);
}

/*
 * plisql_error_stack_text
 *		The same for the error stack, where a user's exception is ORA-06510
 */
char *
plisql_error_stack_text(const ErrorData *edata)
{
	const char *message = edata->message ? edata->message : "";
	const char *text;

	if (plisql_error_to_errnum(edata) != 1)
		return pstrdup(plisql_error_text(edata));
	if (ora_message_errnum(message, &text) != 0)
		return pstrdup(message);
	if (strcmp(message, "User-Defined Exception") == 0)
		message = ora_errnum_message(6510);
	return psprintf("ORA-06510: %s", message);
}

/*
 * plisql_replaces_former_errors
 *		Does the error come from RAISE_APPLICATION_ERROR, without the argument
 *		that keeps the errors that were being handled in the error stack?
 */
bool
plisql_replaces_former_errors(const ErrorData *edata)
{
	const char *text;
	int			errnum;

	return oracle_class_sqlstate_to_errnum(edata->sqlerrcode, &errnum) &&
		errnum <= -20000 && errnum >= -20999 &&
		ora_message_errnum(edata->message, &text) == -errnum &&
		!ora_keep_former_errors;
}

/*
 * plisql_sqlerrm
 *		Return the value of SQLERRM for an error, which has up to 512 bytes
 */
char *
plisql_sqlerrm(const ErrorData *edata)
{
	const char *text = plisql_error_text(edata);

	return pnstrdup(text, pg_mbcliplen(text, strlen(text), 512));
}

/*
 * plisql_message_errnum
 *		Return the Oracle error number that the message of an error starts with
 *
 * The result is 0 if there is none.  The message of a user's error, which can
 * start with anything, doesn't count.
 */
int
plisql_message_errnum(const ErrorData *edata)
{
	const char *text;
	int			errnum;

	if (edata->sqlerrcode == ERRCODE_RAISE_EXCEPTION ||
		oracle_class_sqlstate_to_errnum(edata->sqlerrcode, &errnum))
		return 0;

	errnum = ora_message_errnum(edata->message, &text);

	/* Oracle reports "no data found", ORA-01403, as 100 */
	return errnum == 1403 ? 100 : -errnum;
}

/*
 * plisql_errnum_conditions
 *		Build the handler conditions that catch an Oracle error number, one
 *		for every SQLSTATE that it maps to; NULL if it is not in the table
 */
PLiSQL_condition *
plisql_errnum_conditions(int errnum, char *condname)
{
	PLiSQL_condition *result = NULL;

	for (int i = 0; ora_errnum_map[i].errnum != 0; i++)
	{
		PLiSQL_condition *new;

		if (ora_errnum_map[i].errnum != errnum)
			continue;

		new = palloc0_object(PLiSQL_condition);
		new->sqlerrstate = ora_errnum_map[i].sqlerrstate;
		new->errnum = errnum;
		new->condname = condname;
		new->next = result;
		result = new;
	}

	return result;
}

/*
 * plisql_exception_conditions
 *		Build the handler conditions that catch a user-defined exception
 */
PLiSQL_condition *
plisql_exception_conditions(PLiSQL_exception_var *exc, char *condname)
{
	PLiSQL_condition *result = plisql_errnum_conditions(exc->sqlcode, condname);

	if (result == NULL)
	{
		result = palloc0_object(PLiSQL_condition);
		result->sqlerrstate = exc->sqlerrstate;
		result->errnum = (exc->sqlcode == 1) ? 0 : exc->sqlcode;
		result->condname = condname;
		/* without an error number, only this very exception matches */
		result->exception_id = (exc->sqlcode == 1) ? exc->id : 0;
	}

	return result;
}

/*
 * plisql_predefined_exception_errnum
 *		Look up an exception predefined in Oracle's package STANDARD
 *
 * Names that are also PostgreSQL condition names (no_data_found,
 * too_many_rows, case_not_found) are left to the PostgreSQL table.
 */
int
plisql_predefined_exception_errnum(const char *name)
{
	static const struct
	{
		const char *name;
		int			errnum;
	}			predefined[] = {
		{"collection_is_null", -6531},
		{"cursor_already_open", -6511},
		{"dup_val_on_index", -1},
		{"invalid_cursor", -1001},
		{"invalid_number", -1722},
		{"no_data_needed", -6548},
		{"program_error", -6501},
		{"storage_error", -6500},
		{"subscript_beyond_count", -6533},
		{"subscript_outside_limit", -6532},
		{"value_error", -6502},
		{"zero_divide", -1476}
	};

	for (int i = 0; i < lengthof(predefined); i++)
	{
		if (strcmp(name, predefined[i].name) == 0)
			return predefined[i].errnum;
	}
	return 0;
}

/*
 * plisql_build_exception
 *		Build a user-defined exception variable
 *
 * This creates a new exception variable and optionally adds it to
 * the current namespace.
 */
PLiSQL_exception_var *
plisql_build_exception(const char *refname, int lineno, bool add2namespace)
{
	static uint64 last_exception_id = 0;
	PLiSQL_exception_var *exc;

	exc = palloc0(sizeof(PLiSQL_exception_var));
	exc->id = ++last_exception_id;
	exc->dtype = PLISQL_DTYPE_EXCEPTION;
	exc->refname = pstrdup(refname);
	exc->lineno = lineno;
	exc->sqlcode = 1;			/* Oracle's SQLCODE for user-defined exceptions */
	exc->sqlerrstate = ERRCODE_RAISE_EXCEPTION;
	exc->pkgoid = InvalidOid;

	/* Assign datum number and add to datum array */
	exc->dno = plisql_nDatums;
	plisql_adddatum((PLiSQL_datum *) exc);

	/* Add to namespace if requested */
	if (add2namespace)
		plisql_ns_additem(PLISQL_NSTYPE_VAR, exc->dno, refname);

	return exc;
}

/*
 * plisql_datum_is_exception
 *		Check if a datum is an exception variable
 */
bool
plisql_datum_is_exception(PLiSQL_datum *datum)
{
	if (datum == NULL)
		return false;

	return (datum->dtype == PLISQL_DTYPE_EXCEPTION);
}

/*
 * plisql_datum_get_exception
 *		Get exception variable from datum (with type checking)
 *
 * A reference to a package exception from outside the package, such as
 * pkg.exc, is a package datum; return the package's exception variable.
 */
PLiSQL_exception_var *
plisql_datum_get_exception(PLiSQL_datum *datum)
{
	if (datum != NULL && datum->dtype == PLISQL_DTYPE_PACKAGE_DATUM)
		datum = ((PLiSQL_pkg_datum *) datum)->pkgvar;

	if (!plisql_datum_is_exception(datum))
		return NULL;

	return (PLiSQL_exception_var *) datum;
}

/*
 * plisql_lookup_exception
 *		Lookup an exception by name in the current namespace
 */
PLiSQL_exception_var *
plisql_lookup_exception(const char *name)
{
	PLiSQL_nsitem *nse;

	nse = plisql_ns_lookup(plisql_ns_top(), false, name, NULL, NULL, NULL);

	if (nse == NULL)
		return NULL;

	if (plisql_Datums[nse->itemno]->dtype != PLISQL_DTYPE_EXCEPTION)
		return NULL;

	return (PLiSQL_exception_var *) plisql_Datums[nse->itemno];
}

/*
 * plisql_exception_set_sqlcode
 *		Set the SQLCODE for an exception variable
 *
 * This is used by PRAGMA EXCEPTION_INIT to associate a specific
 * Oracle error code with an exception.
 */
void
plisql_exception_set_sqlcode(PLiSQL_exception_var *exc, int sqlcode)
{
	if (exc == NULL)
		return;

	exc->sqlcode = sqlcode;
	exc->sqlerrstate = plisql_errnum_to_sqlstate(sqlcode);
}

/*
 * plisql_validate_exception_error_code
 *		Validate error code for PRAGMA EXCEPTION_INIT (Oracle compatibility)
 *
 * Oracle documentation states valid error codes are:
 *   - Error code 100 (ANSI NO_DATA_FOUND)
 *   - Any negative integer >= -1000000, except -1403
 *
 * Oracle rejects at compile time with PLS-00701:
 *   - Error code 0 (zero is not a valid error code)
 *   - Error code -1403 (Oracle-specific NO_DATA_FOUND; must use 100 instead)
 *   - All positive error codes EXCEPT 100
 *   - Error codes less than -1000000
 *
 * Returns true if valid, false if invalid.
 */
static bool
plisql_validate_exception_error_code(int sqlcode)
{
	/* Reject zero */
	if (sqlcode == 0)
		return false;

	/* Reject -1403 (Oracle-specific NO_DATA_FOUND) */
	if (sqlcode == -1403)
		return false;

	/* For positive codes, only 100 (ANSI NO_DATA_FOUND) is allowed */
	if (sqlcode > 0 && sqlcode != 100)
		return false;

	/* For negative codes, must be >= -1000000 */
	if (sqlcode < -1000000)
		return false;

	/* All other codes are valid */
	return true;
}

/*
 * plisql_process_pragma_exception_init
 *		Process PRAGMA EXCEPTION_INIT directive at compile time
 *
 * This associates a user-defined exception with a specific error code.
 * Called during compilation when PRAGMA EXCEPTION_INIT is encountered.
 *
 * Syntax: PRAGMA EXCEPTION_INIT(exception_name, error_code);
 */
void
plisql_process_pragma_exception_init(const char *exc_name, int sqlcode,
									  int location, void *yyscanner)
{
	PLiSQL_nsitem *nse;
	PLiSQL_exception_var *exc;

	/* Lookup exception in current namespace */
	nse = plisql_ns_lookup(plisql_ns_top(), false, exc_name, NULL, NULL, NULL);

	if (nse == NULL)
		ereport(ERROR,
				(errcode(ERRCODE_UNDEFINED_OBJECT),
				 errmsg("exception \"%s\" does not exist", exc_name),
				 plisql_scanner_errposition(location, yyscanner)));

	/* Verify it's an exception variable */
	if (plisql_Datums[nse->itemno]->dtype != PLISQL_DTYPE_EXCEPTION)
		ereport(ERROR,
				(errcode(ERRCODE_WRONG_OBJECT_TYPE),
				 errmsg("\"%s\" is not an exception", exc_name),
				 plisql_scanner_errposition(location, yyscanner)));

	/* Validate error code (Oracle compatibility) */
	if (!plisql_validate_exception_error_code(sqlcode))
		ereport(ERROR,
				(errcode(ERRCODE_SYNTAX_ERROR),
				 errmsg("illegal ORACLE error number %d for PRAGMA EXCEPTION_INIT", sqlcode),
				 plisql_scanner_errposition(location, yyscanner)));

	/* Set the exception's sqlcode */
	exc = (PLiSQL_exception_var *) plisql_Datums[nse->itemno];
	plisql_exception_set_sqlcode(exc, sqlcode);
}

/*
 * plisql_dump_exception
 *		Dump exception info for debugging
 */
void
plisql_dump_exception(PLiSQL_exception_var *exc)
{
	if (exc == NULL)
		return;

	printf("    EXCEPTION %s (dno %d, sqlcode %d, sqlstate %s, line %d)\n",
		   exc->refname, exc->dno, exc->sqlcode,
		   unpack_sql_state(exc->sqlerrstate), exc->lineno);
}
