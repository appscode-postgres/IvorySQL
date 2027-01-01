/*-------------------------------------------------------------------------
 *
 * autonomous.h
 *	  A second top-level transaction inside of a transaction
 *
 * See src/backend/access/transam/autonomous.c.
 *
 * Portions Copyright (c) 2026-2027, IvorySQL Global Development Team
 *
 * src/include/access/autonomous.h
 *
 *-------------------------------------------------------------------------
 */
#ifndef AUTONOMOUS_H
#define AUTONOMOUS_H

typedef struct SuspendedTransaction SuspendedTransaction;

/* The innermost transaction that waits for an autonomous one, or NULL */
extern PGDLLIMPORT SuspendedTransaction *suspendedTransaction;

static inline bool
InAutonomousTransaction(void)
{
	return suspendedTransaction != NULL;
}

extern SuspendedTransaction *BeginAutonomousTransaction(void);
extern void CommitAutonomousTransaction(void);
extern void AbortAutonomousTransaction(SuspendedTransaction *s);
extern void AbortSuspendedTransactions(void);
extern void AutonomousTransactionIsClean(void);
extern void AutonomousTransactionNeedsEnd(void);
extern bool AutonomousTransactionHasChanges(void);

/*
 * For the modules that keep variables about the current transaction: put one
 * aside, and set it to zero.  It gets its value back when the transaction goes
 * on.  Only allowed while a transaction is being suspended.
 */
extern void SetAsideVariable(void *variable, Size size);
#define SET_ASIDE(variable) SetAsideVariable(&(variable), sizeof(variable))

/* One function for each of these modules, next to its variables */
extern void AtSuspend_Xact(void);
extern void AtSuspend_MultiXact(void);
extern void AtSuspend_Parallel(void);
extern void AtSuspend_Enum(void);
extern void AtSuspend_Index(void);
extern void AtSuspend_Namespace(void);
extern void AtSuspend_Storage(void);
extern void AtSuspend_GlobalTemp(void);
extern void AtResume_GlobalTemp(void);
extern void AtSuspend_Notify(void);
extern void AtSuspend_Trigger(void);
extern void AtSuspend_SPI(void);
extern void AtResume_SPI(void);
extern void AtSuspend_LargeObject(void);
extern void AtSuspend_LargeObjectAPI(void);
extern void AtSuspend_ApplyLauncher(void);
extern void AtSuspend_LogicalRepWorkers(void);
extern void AtSuspend_Files(void);
extern void AtSuspend_PredicateLocks(void);
extern void AtSuspend_OraLob(void);
extern void AtSuspend_RI(void);
extern void AtSuspend_PgStat(void);
extern void AtResume_PgStat(void);
extern void AtSuspend_Inval(void);
extern void AtResume_Inval(void);
extern void AtSuspend_RelationCache(void);
extern void AtSuspend_RelationMap(void);
extern void AtSuspend_HashTables(void);
extern void AtSuspend_Portals(void);
extern void StartAutonomousPortal(void);
extern void AtResume_Portals(void);
extern void TakeReturnedPortals(bool aborted);
extern void AtSuspend_ComboCid(void);
extern void AtSuspend_Snapshot(void);
extern void AtResume_Snapshot(void);

#endif							/* AUTONOMOUS_H */
