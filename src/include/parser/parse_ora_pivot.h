/*-------------------------------------------------------------------------
 *
 * parse_ora_pivot.h
 *	  PIVOT and UNPIVOT of Oracle
 *
 * Portions Copyright (c) 2023-2026, IvorySQL Global Development Team
 *
 * src/include/parser/parse_ora_pivot.h
 *
 *-------------------------------------------------------------------------
 */
#ifndef PARSE_ORA_PIVOT_H
#define PARSE_ORA_PIVOT_H

#include "parser/parse_node.h"

extern List *OraPivotFromClause(ParseState *pstate, OraPivot *pivot,
								List *fromClause);
extern List *OraTransformPivot(ParseState *pstate, OraPivot *pivot,
							   List **groupClause, Node **qual);

#endif							/* PARSE_ORA_PIVOT_H */
