/*-------------------------------------------------------------------------
 *
 * ora_system_trigger.h
 *	  Oracle's triggers ON SCHEMA and ON DATABASE.
 *
 * Portions Copyright (c) 2023-2026, IvorySQL Global Development Team
 *
 * src/include/commands/ora_system_trigger.h
 *
 *-------------------------------------------------------------------------
 */
#ifndef ORA_SYSTEM_TRIGGER_H
#define ORA_SYSTEM_TRIGGER_H

#include "catalog/objectaddress.h"
#include "nodes/parsenodes.h"
#include "nodes/plannodes.h"
#include "tcop/utility.h"

/*
 * The grammar puts the bits for the events (see pg_system_trigger.h) above
 * those of table triggers.
 */
#define SYSTEM_TRIGGER_EVENT_SHIFT	16

/*
 * What the event functions, such as ORA_SYSEVENT, tell the trigger.  Names are
 * as they are stored; NULL and InvalidOid mean that there is no such value.
 */
typedef struct OraSystemEvent
{
	const char *sysevent;		/* name of the event, in upper case */
	const char *objtype;		/* type of the object, in upper case */
	const char *objname;		/* name of the object */
	Oid			objnamespace;	/* schema of the object */
	Oid			objowner;		/* owner of the object */
	const char *sqltext;		/* text of the command */
	Node	   *stmt;			/* its parse tree */
} OraSystemEvent;

/* The event for which a trigger runs, or NULL */
extern PGDLLIMPORT const OraSystemEvent *ora_system_event;

typedef struct OraDDLEvent OraDDLEvent;

extern ObjectAddress CreateSystemTrigger(CreateSystemTrigStmt *stmt,
										 const char *queryString);
extern CreateSystemTrigStmt *GetSystemTriggerForTruncate(CreateTrigStmt *stmt);
extern ObjectAddress AlterSystemTrigger(OraTrigStmt *stmt);
extern void ReassignSystemTrigger(Oid trigoid, Oid newowner);
extern void ReportInactiveSystemTriggers(Oid nspoid, Oid oldowner,
										 Oid newowner);
extern Oid	GetSystemTriggerOid(const char *trigname, Oid nspoid);
extern bool IsSystemTriggerCommand(Node *stmt);
extern char *GetSystemTriggerName(Oid trigoid, char **nspname);
extern bool SystemTriggerIsActive(Oid trigoid);

extern OraDDLEvent *BeginDDLEvent(PlannedStmt *pstmt, const char *queryString,
								  ProcessUtilityContext context);
extern void EndDDLEvent(OraDDLEvent *event);
extern void SkipDDLEvent(Node *stmt);
extern bool InSystemTrigger(void);
extern void FireLogonTriggers(void);
extern void FireLogoffTriggers(void);
extern int	ExecInternalUtility(const char *sql);

#endif							/* ORA_SYSTEM_TRIGGER_H */
