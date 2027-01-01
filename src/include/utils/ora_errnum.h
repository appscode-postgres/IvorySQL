/*-------------------------------------------------------------------------
 *
 * ora_errnum.h
 *	  SQLSTATEs for Oracle error numbers that have no PostgreSQL counterpart
 *
 * Shared by PL/iSQL, which maps the numbers of PRAGMA EXCEPTION_INIT and
 * SQLCODE, and ivorysql_ora, which raises them in RAISE_APPLICATION_ERROR.
 *
 * Portions Copyright (c) 2023-2026, IvorySQL Global Development Team
 *
 * src/include/utils/ora_errnum.h
 *
 *-------------------------------------------------------------------------
 */
#ifndef ORA_ERRNUM_H
#define ORA_ERRNUM_H

#include "utils/elog.h"

/*
 * The absolute value of the number is written in base 36 for the second
 * character and base 35 for the last three, which skip '0' so that the result
 * is never mistaken for a category code such as "O1000".  This covers every
 * number down to -1000000.
 */
static inline int
errnum_to_oracle_class_sqlstate(int errnum)
{
	static const char digits[] = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ";
	unsigned int value = (errnum < 0) ? -(unsigned int) errnum : errnum;
	char		chars[4];

	for (int i = 3; i > 0; i--)
	{
		chars[i] = digits[1 + value % 35];
		value /= 35;
	}
	Assert(value < 36);
	chars[0] = digits[value];

	return MAKE_SQLSTATE('O', chars[0], chars[1], chars[2], chars[3]);
}

/*
 * Errors that have a suitable PostgreSQL SQLSTATE tell their Oracle number at
 * the start of the message, as in "ORA-01722: invalid number".  Return it,
 * without a sign, or 0.  *text is set to the rest of the message.
 */
static inline int
ora_message_errnum(const char *message, const char **text)
{
	int			errnum = 0;

	*text = message;
	if (message == NULL || strncmp(message, "ORA-", 4) != 0)
		return 0;
	for (int i = 4; i < 9; i++)
	{
		if (message[i] < '0' || message[i] > '9')
			return 0;
		errnum = errnum * 10 + (message[i] - '0');
	}
	if (message[9] != ':' || message[10] != ' ')
		return 0;
	*text = message + 11;
	return errnum;
}

/* errcode() for an Oracle error number given without its sign */
#define ora_errcode(errnum) errcode(errnum_to_oracle_class_sqlstate(errnum))

extern PGDLLIMPORT bool ora_keep_former_errors;

extern const char *ora_errnum_message(int errnum);

#endif							/* ORA_ERRNUM_H */
