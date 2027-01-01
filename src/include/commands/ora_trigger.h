/*-------------------------------------------------------------------------
 *
 * ora_trigger.h
 *	  Oracle-style triggers with a PL/iSQL body.
 *
 * Portions Copyright (c) 2023-2026, IvorySQL Global Development Team
 *
 * src/include/commands/ora_trigger.h
 *
 *-------------------------------------------------------------------------
 */
#ifndef ORA_TRIGGER_H
#define ORA_TRIGGER_H

#include "access/htup.h"
#include "catalog/objectaddress.h"
#include "commands/trigger.h"
#include "nodes/parsenodes.h"
#include "tcop/utility.h"

/* Oracle error numbers for misuse of :NEW and :OLD */
#define ORA_ERR_WHEN_IN_TABLE_TRIGGER		(-4077)
#define ORA_ERR_ROW_REF_IN_TABLE_TRIGGER	(-4082)
#define ORA_ERR_CANNOT_CHANGE_NEW			(-4084)
#define ORA_ERR_CANNOT_CHANGE_OLD			(-4085)

/*
 * A body that starts with CALL is an SQL statement.  PL/iSQL puts it into a
 * block to compile it.
 */
#define INLINE_TRIGGER_CALL_PREFIX			"BEGIN "
#define INLINE_TRIGGER_CALL_SUFFIX			"; END"

extern ObjectAddress CreateInlineTrigger(const CreateTrigStmt *stmt,
										 const char *queryString);
extern void ExecOraTrigStmt(OraTrigStmt *stmt, PlannedStmt *pstmt,
							const char *queryString,
							ProcessUtilityContext context,
							ParamListInfo params, QueryEnvironment *queryEnv,
							DestReceiver *dest);

/*
 * The mark of a function with the body of a trigger ON SCHEMA or ON DATABASE
 * in pg_proc.probin; that of a table trigger are the names of the rows.
 */
#define SYSTEM_TRIGGER_MARK					"system"

extern void FindOraTrigger(List *names, bool missing_ok, Oid *relid,
						   Oid *systrigoid);
extern bool SchemaHasTableTrigger(Oid nspoid, const char *trigname);

extern Oid	CreateTriggerBodyFunction(const char *trigname, Oid nspoid,
									  Oid owner, Oid oldfuncoid, Oid rettype,
									  const char *body, const char *mark);
extern void ValidateTriggerBodyFunction(Oid funcoid, const char *queryString,
										int body_location);
extern void RenameTriggerBodyFunction(Oid funcoid, const char *newtrigname);
extern void ChangeTriggerBodyFunctionOwner(Oid funcoid, Oid newowner);

extern bool IsTriggerBodyFunction(HeapTuple proctup);
extern int	BeginTriggerBody(Oid funcoid);
extern bool GetInlineTriggerRowNames(HeapTuple proctup,
									 char **newname, char **oldname);
extern bool GetInlineTriggerOfFunction(Oid funcoid, Oid *trigoid,
									   Oid *relid, int16 *tgtype);
extern Oid	GetSystemTriggerOfFunction(Oid funcoid);
extern void CheckNotInlineTriggerFunction(Oid funcoid);
extern void AlterInlineTriggerFunctions(Oid relid, Oid newowner, Oid newnsp);
extern void RenameInlineTriggerFunction(Oid funcoid, Oid trigoid,
										const char *newtrigname);
extern void DropReplacedInlineTriggerFunction(Oid funcoid, Oid trigoid);

/*
 * A statement that is changing rows, see CheckMutatingTables.  These are local
 * variables of the functions that run the statement.
 */
typedef struct ChangingStatement
{
	List	   *perminfos;		/* RTEPermissionInfos of the statement */
	bool		single_row;		/* INSERT of one row with VALUES? */
	bool		active;			/* may its tables not be used now? */
	bool		save_in_ri_trigger;
	struct ChangingStatement *outer;
} ChangingStatement;

/* What to restore after a trigger */
typedef struct ChangingStatementState
{
	bool		active;
	bool		in_ri_trigger;
} ChangingStatementState;

extern PGDLLIMPORT bool check_mutating_tables;

extern void BeginChangingStatement(ChangingStatement *stmt, List *perminfos,
								   bool single_row);
extern void EndChangingStatement(ChangingStatement *stmt);
extern bool IsSingleRowInsert(PlannedStmt *pstmt);
extern void BeginTriggerOfStatement(TriggerData *trigdata,
									ChangingStatementState *state);
extern void EndTriggerOfStatement(ChangingStatementState *state);
extern void CheckMutatingTables(List *perminfos);
extern void AtSuspend_ChangingStatement(void);

#endif							/* ORA_TRIGGER_H */
