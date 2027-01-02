/*-------------------------------------------------------------------------
 *
 * nls_uca.h
 *	  The multilingual sorts of NLS_SORT
 *
 * Copyright (c) 2026, PostgreSQL Global Development Group
 *
 * contrib/ivorysql_ora/src/builtin_functions/nls_uca.h
 *
 *-------------------------------------------------------------------------
 */
#ifndef NLS_UCA_H
#define NLS_UCA_H

#include "utils/ora_nls.h"

extern bool ora_uca_sort_exists(OraSort sort);
extern bytea *ora_uca_sort_key(const char *str, int len, OraSort sort, bool whole);
extern int	ora_uca_letter_length(const unsigned char *p, const unsigned char *end,
								  OraSort sort);

#endif							/* NLS_UCA_H */
