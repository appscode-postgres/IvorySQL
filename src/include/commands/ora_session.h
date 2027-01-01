/*-------------------------------------------------------------------------
 *
 * ora_session.h
 *	  Oracle's ALTER SESSION SET command
 *
 * Portions Copyright (c) 2026, IvorySQL Global Development Team
 *
 * src/include/commands/ora_session.h
 *
 *-------------------------------------------------------------------------
 */
#ifndef ORA_SESSION_H
#define ORA_SESSION_H

#include "nodes/parsenodes.h"

/* Values of ivorysql.session_constraints */
typedef enum
{
	ORA_CONSTRAINTS_DEFAULT,	/* each as it was declared */
	ORA_CONSTRAINTS_IMMEDIATE,
	ORA_CONSTRAINTS_DEFERRED,
} OraSessionConstraints;

extern PGDLLIMPORT int ora_session_constraints;

extern void ExecAlterSession(List *settings);
extern char *OraDatabaseLocale(void);

#endif							/* ORA_SESSION_H */
