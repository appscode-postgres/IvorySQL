/*-------------------------------------------------------------------------
 *
 * ora_number.h
 *	  Strings made of numbers as Oracle does it, see ora_number.c
 *
 * Portions Copyright (c) 2026-2027, IvorySQL Global Development Team
 *
 * src/include/utils/ora_number.h
 *
 *-------------------------------------------------------------------------
 */
#ifndef ORA_NUMBER_H
#define ORA_NUMBER_H

#include "parser/parse_node.h"
#include "utils/numeric.h"

extern char *ora_number_tm(Numeric num, bool scientific);
extern char *ora_number_eeee(Numeric num, const char *fmt, char decimal);

extern Node *OraCoerceNumberToString(ParseState *pstate, Node *node, Oid target,
									 int32 typmod, CoercionContext ccontext,
									 CoercionForm cformat, int location);
extern bool OraIsPostgresNumberText(Node *number, Oid target);
extern Node *OraPlsqlToChar(ParseState *pstate, Node *node);

#endif							/* ORA_NUMBER_H */
