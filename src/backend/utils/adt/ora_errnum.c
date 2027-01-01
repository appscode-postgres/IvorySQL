/*-------------------------------------------------------------------------
 *
 * ora_errnum.c
 *	  Messages of Oracle's errors
 *
 * Portions Copyright (c) 2026-2027, IvorySQL Global Development Team
 *
 * IDENTIFICATION
 *	  src/backend/utils/adt/ora_errnum.c
 *
 *-------------------------------------------------------------------------
 */
#include "postgres.h"

#include "utils/ora_errnum.h"

/*
 * Set while RAISE_APPLICATION_ERROR raises an error that is to be added to the
 * ones before it, instead of replacing them.
 */
bool		ora_keep_former_errors = false;

/* Without the names of objects, which SQLERRM(number) leaves out, too */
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
	{21560, "argument  is null, invalid, or out of range"},
	{22925, "operation would exceed maximum size allowed for a LOB"},
	{24381, "error(s) in array DML"},
};

/*
 * The message for an Oracle error number, given without its sign, or NULL if we
 * don't know it.
 */
const char *
ora_errnum_message(int errnum)
{
	for (int i = 0; i < lengthof(error_messages); i++)
	{
		if (error_messages[i].errnum == errnum)
			return error_messages[i].message;
	}

	return NULL;
}
