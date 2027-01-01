/*-------------------------------------------------------------------------
 *
 * autonomous.c
 *	  A second top-level transaction inside of a transaction
 *
 * In Oracle, a routine with PRAGMA AUTONOMOUS_TRANSACTION runs in a transaction
 * of its own.  Its COMMIT and ROLLBACK have nothing to do with the transaction
 * of the caller, which goes on when the routine is done.  But both belong to
 * the same session, and share its variables, its settings and its temporary
 * tables.
 *
 * So the same backend has to run two top-level transactions at once.  The
 * modules of the backend keep what belongs to the current transaction in static
 * variables.  BeginAutonomousTransaction() lets each of them put its variables
 * aside, and then starts a transaction as if there were none.  After its end,
 * all variables get their old values back.
 *
 * For some things that isn't enough:
 *
 * - Other sessions must see that both transactions are running.  A PGPROC has
 *   room for the XID and the subtransactions of one.  Those of the suspended
 *   transaction move to a PGPROC without a process, as for a prepared
 *   transaction.  Because of that, the autonomous transaction sees them as the
 *   ones of somebody else, too.  The xmin and the virtual transaction ID of the
 *   suspended transaction stay in MyProc, and keep their values until it goes
 *   on.
 *
 * - The locks of both transactions are held by MyProc, so the lock manager sees
 *   no conflict between them.  The autonomous transaction would wait for itself
 *   in such a case.  LockAcquire() looks for that in the local lock table, and
 *   raises an error.  A deadlock through another session is found as usual.
 *   Because resource owners tell whose lock it is, the locks of the autonomous
 *   transaction are released one by one at its end.
 *
 * - Some lists belong to the session, and mark the entries with the ID of the
 *   subtransaction that made them.  The subtransaction IDs of the autonomous
 *   transaction are higher than all those of the suspended one.  So
 *   SubTransactionIsSuspended() tells whose entry it is.
 *
 * The current user and the settings belong to the session.  They are the same in
 * both transactions, and for SET the autonomous one is like a subtransaction of
 * the other, see PreCommit_AutonomousGUC().
 *
 * Any code that keeps a pointer or a number that belongs to the current
 * transaction in a static variable needs a function here, or has to do it when
 * its transaction callback gets XACT_EVENT_SUSPEND.
 *
 * Portions Copyright (c) 2026-2027, IvorySQL Global Development Team
 *
 * IDENTIFICATION
 *	  src/backend/access/transam/autonomous.c
 *
 *-------------------------------------------------------------------------
 */
#include "postgres.h"

#include "access/autonomous.h"
#include "access/parallel.h"
#include "access/xact.h"
#include "miscadmin.h"
#include "storage/lock.h"
#include "storage/proc.h"
#include "storage/procarray.h"
#include "utils/guc.h"
#include "utils/memutils.h"
#include "utils/ora_lob.h"
#include "utils/portal.h"
#include "utils/resowner.h"

/*
 * Each level needs its own memory, and the C stack of the routines.  This is
 * only meant to stop an endless recursion before the process array is full.
 */
#define MAX_SUSPENDED_TRANSACTIONS	32

/* This is much more than all modules need together. */
#define SET_ASIDE_SPACE		8192
#define MAX_SET_ASIDE		128

#ifdef USE_ASSERT_CHECKING
/* What must be the same when the suspended transaction goes on */
typedef struct SharedState
{
	TransactionId xid;
	TransactionId xmin;
	LocalTransactionId lxid;
	XidCacheStatus subxids;
	int			gucNestLevel;
	int			sec_context;
	int			nlocks;
} SharedState;
#endif

struct SuspendedTransaction
{
	SuspendedTransaction *outer;
	int			depth;
	MemoryContext memcontext;	/* CurrentMemoryContext of the caller */
	ResourceOwner resowner;		/* the same for CurrentResourceOwner */
	Oid			userid;			/* and for the user */
	int			sec_context;
	PGPROC	   *proc;			/* has its XID, NULL if it had none */
	TransactionId xmin;			/* MyProc->xmin, and */
	TransactionId outer_xmin;	/* MyProc->suspendedXmin before */
#ifdef USE_ASSERT_CHECKING
	SharedState state;
#endif

	/* the variables */
	int			nvariables;
	Size		used;
	struct
	{
		void	   *address;
		Size		offset;
		Size		size;
	}			variables[MAX_SET_ASIDE];
	alignas(MAXIMUM_ALIGNOF)
	char		values[SET_ASIDE_SPACE];
};

SuspendedTransaction *suspendedTransaction = NULL;

/* See AutonomousTransactionIsClean() */
static LocalTransactionId clean_transaction = InvalidLocalTransactionId;
static CommandId clean_command = FirstCommandId;
static int	clean_lob_pending = 0;

/* See AutonomousTransactionNeedsEnd() */
static LocalTransactionId unfinished_transaction = InvalidLocalTransactionId;

/* The one that is being suspended */
static SuspendedTransaction *suspending = NULL;

void
SetAsideVariable(void *variable, Size size)
{
	SuspendedTransaction *s = suspending;

	/* The sizes are fixed, so this can only happen in development. */
	if (s == NULL || s->nvariables >= MAX_SET_ASIDE || s->used + size > SET_ASIDE_SPACE)
		elog(ERROR, "cannot put aside %zu bytes", size);

	s->variables[s->nvariables].address = variable;
	s->variables[s->nvariables].offset = s->used;
	s->variables[s->nvariables].size = size;
	s->nvariables++;
	memcpy(s->values + s->used, variable, size);
	s->used += size;
	memset(variable, 0, size);
}

#ifdef USE_ASSERT_CHECKING
/*
 * Both transactions use the PGPROC, the lock table and the stack of settings.
 * The variables that are put aside don't need a check.
 */
static void
get_shared_state(SharedState *state)
{
	Oid			userid;

	memset(state, 0, sizeof(SharedState));
	state->xid = MyProc->xid;
	state->xmin = MyProc->xmin;
	state->lxid = MyProc->vxid.lxid;
	state->subxids = MyProc->subxidStatus;
	state->gucNestLevel = GetGUCNestLevel();
	GetUserIdAndSecContext(&userid, &state->sec_context);
	state->nlocks = CountTransactionLocks();
}
#endif

/*
 * Give the variables the values that they had
 */
static void
restore_variables(SuspendedTransaction *s)
{
	for (int i = s->nvariables - 1; i >= 0; i--)
		memcpy(s->variables[i].address, s->values + s->variables[i].offset,
			   s->variables[i].size);
	s->nvariables = 0;
}

/*
 * Let each module put aside what belongs to the current transaction
 */
static void
suspend_modules(SuspendedTransaction *s)
{
	CallXactCallbacksForSuspend();
	AtSuspend_Snapshot();
	AtSuspend_Portals();
	AtSuspend_Trigger();
	AtSuspend_SPI();
	AtSuspend_Notify();
	AtSuspend_GlobalTemp();
	AtSuspend_Storage();
	AtSuspend_LargeObject();
	AtSuspend_LargeObjectAPI();
	AtSuspend_OraLob();
	AtSuspend_PredicateLocks();
	AtSuspend_MultiXact();
	AtSuspend_RelationMap();
	AtSuspend_RelationCache();
	AtSuspend_Namespace();
	AtSuspend_Enum();
	AtSuspend_Index();
	AtSuspend_Files();
	AtSuspend_HashTables();
	AtSuspend_ComboCid();
	AtSuspend_RI();
	AtSuspend_PgStat();
	AtSuspend_ApplyLauncher();
	AtSuspend_LogicalRepWorkers();
	AtSuspend_Parallel();
	AtSuspend_Xact();
	AtSuspend_Inval();

	SET_ASIDE(TopTransactionResourceOwner);
	SET_ASIDE(CurTransactionResourceOwner);
	SET_ASIDE(CurrentResourceOwner);
	SET_ASIDE(TopTransactionContext);
	SET_ASIDE(CurTransactionContext);
}

/*
 * Suspend the current transaction, and start another one.
 *
 * After this, the caller must use PG_TRY, and call AbortAutonomousTransaction()
 * in PG_CATCH, with the result of this function.  It gets control in the new
 * transaction, with the memory context that it had before.
 */
SuspendedTransaction *
BeginAutonomousTransaction(void)
{
	SuspendedTransaction *s;
	int			depth = suspendedTransaction ? suspendedTransaction->depth + 1 : 1;

	if (IsInParallelMode() || IsParallelWorker())
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_TRANSACTION_STATE),
				 errmsg("cannot start an autonomous transaction during a parallel operation")));
	if (!IsTransactionState())
		elog(ERROR, "no transaction to suspend");
	if (depth > MAX_SUSPENDED_TRANSACTIONS)
		ereport(ERROR,
				(errcode(ERRCODE_STATEMENT_TOO_COMPLEX),
				 errmsg("too many nested autonomous transactions"),
				 errdetail("The maximum is %d.", MAX_SUSPENDED_TRANSACTIONS)));

	s = MemoryContextAllocZero(TopMemoryContext, sizeof(SuspendedTransaction));
	s->outer = suspendedTransaction;
	s->depth = depth;
	s->memcontext = CurrentMemoryContext;
	s->resowner = CurrentResourceOwner;
	GetUserIdAndSecContext(&s->userid, &s->sec_context);
	PG_TRY();
	{
		if (TransactionIdIsValid(MyProc->xid))
			s->proc = AcquireSuspendedXactProc(depth);
	}
	PG_CATCH();
	{
		pfree(s);
		PG_RE_THROW();
	}
	PG_END_TRY();

	HOLD_INTERRUPTS();

#ifdef USE_ASSERT_CHECKING
	get_shared_state(&s->state);
#endif
	s->xmin = MyProc->xmin;
	s->outer_xmin = MyProc->suspendedXmin;
	suspending = s;

	PG_TRY();
	{
		suspend_modules(s);
	}
	PG_CATCH();
	{
		HOLD_INTERRUPTS();		/* the error has reset that */
		suspending = NULL;
		restore_variables(s);
		AtResume_Snapshot();
		AtResume_PgStat();
		if (s->proc != NULL && depth > 1)
			ReleaseSuspendedXactProc(depth);
		pfree(s);
		RESUME_INTERRUPTS();
		PG_RE_THROW();
	}
	PG_END_TRY();

	suspending = NULL;
	ProcArraySuspendTransaction(s->proc);
	suspendedTransaction = s;

	RESUME_INTERRUPTS();

	PG_TRY();
	{
		StartTransactionCommand();
		StartAutonomousPortal();
	}
	PG_CATCH();
	{
		AbortAutonomousTransaction(s);
		PG_RE_THROW();
	}
	PG_END_TRY();
	MemoryContextSwitchTo(s->memcontext);
	return s;
}

/*
 * The autonomous transaction is over, go on with the one that waited for it
 */
static void
resume_transaction(bool aborted)
{
	SuspendedTransaction *s = suspendedTransaction;

	Assert(!IsTransactionState());

	HOLD_INTERRUPTS();

	AtResume_Portals();
	AtResume_SPI();
	if (TopTransactionContext != NULL)
		MemoryContextDelete(TopTransactionContext);

	/* With only a part of it, nothing could go on. */
	START_CRIT_SECTION();

	restore_variables(s);

	ProcArrayResumeTransaction(s->proc, s->xmin, s->outer_xmin, s->outer != NULL);
	if (s->depth > 1)
		ReleaseSuspendedXactProc(s->depth);
	MyXactFlags |= XACT_FLAGS_HADAUTONOMOUSXACT;
	AtResume_GlobalTemp();
	AtResume_Snapshot();
	AtResume_PgStat();
	MemoryContextSwitchTo(s->memcontext);
	CurrentResourceOwner = s->resowner;

	/* The abort has restored the user that the last transaction began with. */
	if (aborted)
		SetUserIdAndSecContext(s->userid, s->sec_context);
	suspendedTransaction = s->outer;
#ifdef USE_ASSERT_CHECKING
	{
		SharedState state;

		get_shared_state(&state);
		Assert(memcmp(&state, &s->state, sizeof(state)) == 0);
	}
#endif
	pfree(s);

	END_CRIT_SECTION();
	RESUME_INTERRUPTS();

	TakeReturnedPortals(aborted);
}

/*
 * If this fails, the caller must still call AbortAutonomousTransaction().  That
 * finds out whether the suspended transaction already goes on.
 */
void
CommitAutonomousTransaction(void)
{
	Assert(InAutonomousTransaction());
	HoldPinnedPortals();
	ForgetPortalSnapshots();
	CommitTransactionCommand();
	resume_transaction(false);
	AtResume_Inval();
}

void
AbortAutonomousTransaction(SuspendedTransaction *s)
{
	if (suspendedTransaction != s)
		return;
	AbortOutOfAnyTransaction();
	resume_transaction(true);
	AtResume_Inval();
}

/*
 * For the end of the session: abort those that wait, when the current one was.
 */
void
AbortSuspendedTransactions(void)
{
	while (InAutonomousTransaction())
	{
		resume_transaction(true);
		AbortOutOfAnyTransaction();
	}
}

/*
 * The command ID that the next change would get
 */
static CommandId
next_command(void)
{
	return GetCurrentCommandId(false) + (CommandIdWasUsed() ? 1 : 0);
}

/*
 * There's nothing left of what was done until now: it was rolled back, or the
 * statement was one that commits in Oracle.  We don't do that, but there is no
 * change for which Oracle would demand a COMMIT.
 */
void
AutonomousTransactionIsClean(void)
{
	clean_transaction = MyLocalTransactionId;
	clean_command = next_command();
	clean_lob_pending = ora_lob_pending;
}

/*
 * SAVEPOINT and LOCK TABLE make a COMMIT necessary, too.
 */
void
AutonomousTransactionNeedsEnd(void)
{
	unfinished_transaction = MyLocalTransactionId;
}

/*
 * Is there something to commit?  Like in Oracle, that's the case after any
 * statement that can change or lock rows, even if it didn't find any.  An XID
 * isn't a sign of that, as it's assigned for a sequence, too.
 */
bool
AutonomousTransactionHasChanges(void)
{
	if (unfinished_transaction == MyLocalTransactionId)
		return true;
	if (clean_transaction == MyLocalTransactionId)
		return next_command() > clean_command || ora_lob_pending > clean_lob_pending;
	return next_command() > FirstCommandId || ora_lob_pending > 0;
}
