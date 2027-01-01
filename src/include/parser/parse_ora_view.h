/*-------------------------------------------------------------------------
 *
 * parse_ora_view.h
 *	  INSERT, UPDATE and DELETE on an inline view
 *
 * Portions Copyright (c) 2023-2026, IvorySQL Global Development Team
 *
 * src/include/parser/parse_ora_view.h
 *
 *-------------------------------------------------------------------------
 */
#ifndef PARSE_ORA_VIEW_H
#define PARSE_ORA_VIEW_H

#include "parser/parse_node.h"

typedef struct OraInlineTarget
{
	CmdType		command;
	Query	   *query;			/* the subquery */
	int			ncolumns;		/* number of its columns without ROWID */
	int			base_index;		/* range table index of the table in it */
	bool		is_join;		/* does it have more than one table? */
	bool		check_option;	/* WITH CHECK OPTION? */
	bool		has_hidden_rowid;	/* was ROWID added as the last column? */
	ParseLoc	location;
	ParseNamespaceItem *base_nsitem;	/* the real target of the command */
	ParseNamespaceItem *view_nsitem;	/* the subquery in the command */
} OraInlineTarget;

extern OraInlineTarget *OraSetInlineViewTarget(ParseState *pstate,
											   RangeVar *relation,
											   CmdType command,
											   List *columns);
extern List *OraInlineViewTargetColumns(ParseState *pstate,
										OraInlineTarget *target,
										List *columns);
extern Query *OraFinishInlineView(Query *qry, OraInlineTarget *target);
extern void OraRejectStoredInlineView(Node *query);

#endif							/* PARSE_ORA_VIEW_H */
