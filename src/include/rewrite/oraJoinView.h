/*-------------------------------------------------------------------------
 *
 * oraJoinView.h
 *	  INSERT, UPDATE and DELETE on views with a join in Oracle mode
 *
 * Portions Copyright (c) 2023-2026, IvorySQL Global Development Team
 *
 * src/include/rewrite/oraJoinView.h
 *
 *-------------------------------------------------------------------------
 */
#ifndef ORAJOINVIEW_H
#define ORAJOINVIEW_H

#include "nodes/parsenodes.h"
#include "parser/parse_node.h"

extern bool OraIsJoinView(Query *viewquery);
extern void OraFlattenJoinAliases(Query *viewquery);
extern bool OraIsKeyPreserved(Query *viewquery, int rtindex);
extern List *OraKeyPreservedTables(Query *viewquery);
extern int	OraJoinViewTarget(ParseState *pstate, Query *viewquery,
							  CmdType command, Bitmapset *columns,
							  int location);
extern int	OraAppendJoinView(Query *parsetree, Query *viewquery);
extern void OraInsertJoinTree(Query *parsetree, FromExpr *jointree);

#endif							/* ORAJOINVIEW_H */
