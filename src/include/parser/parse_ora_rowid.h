/*-------------------------------------------------------------------------
 *
 * parse_ora_rowid.h
 *	  Comparisons with Oracle's pseudocolumn ROWID
 *
 * Portions Copyright (c) 2023-2026, IvorySQL Global Development Team
 *
 * src/include/parser/parse_ora_rowid.h
 *
 *-------------------------------------------------------------------------
 */
#ifndef PARSE_ORA_ROWID_H
#define PARSE_ORA_ROWID_H

#include "parser/parse_node.h"

extern Var *QueryRowIdVar(Query *query);
extern Oid	ViewRowIdTable(Oid viewoid);
extern bool IsQueryRowIdEntry(TargetEntry *tle);
extern void ConvertRowIdOperands(ParseState *pstate, List *opname,
									Node **ltree, Node **rtree);
extern Node *ConvertRowIdArray(ParseState *pstate, Oid scalartype,
								  Node *array);
extern void UseCurrentRowIds(ParseState *pstate, Oid opno, List *args,
							 bool isarray);

#endif							/* PARSE_ORA_ROWID_H */
