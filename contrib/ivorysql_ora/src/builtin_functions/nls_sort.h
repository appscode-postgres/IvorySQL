/*-------------------------------------------------------------------------
 *
 * nls_sort.h
 *	  Keys of strings for NLS_SORT
 *
 * Copyright (c) 2026, PostgreSQL Global Development Group
 *
 * contrib/ivorysql_ora/src/builtin_functions/nls_sort.h
 *
 *-------------------------------------------------------------------------
 */
#ifndef NLS_SORT_H
#define NLS_SORT_H

#include "utils/ora_nls.h"

extern bytea *ora_make_sort_key(text *arg, OraSort sort);
extern int	ora_letter_length(const unsigned char *p, const unsigned char *end,
							  OraSort sort);
extern int	ora_regexp_letters(pg_wchar first, pg_wchar last, OraSort sort,
							   const pg_wchar **result);

#endif							/* NLS_SORT_H */
