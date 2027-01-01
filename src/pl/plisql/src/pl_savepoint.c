/*-------------------------------------------------------------------------
 *
 * pl_savepoint.c
 *	  Savepoints of PL/iSQL, and the subtransactions that a routine runs in
 *
 * A savepoint is a subtransaction that begins at the SAVEPOINT statement.
 * Oracle knows only savepoints of the whole transaction, which stay until it
 * ends.  Subtransactions are nested, and have to end in the routine that
 * began them, because the code that called it relies on that.  So a savepoint
 * ends with the execution of the routine that set it, and when a block with
 * exception handlers ends, which is a subtransaction as well.  Using it later
 * is an error.
 *
 * All the subtransactions that routines are in are kept in one stack.
 *
 * Portions Copyright (c) 2026-2027, IvorySQL Global Development Team
 *
 * IDENTIFICATION
 *	  src/pl/plisql/src/pl_savepoint.c
 *
 *-------------------------------------------------------------------------
 */
#include "postgres.h"

#include "access/transam.h"
#include "access/xact.h"
#include "executor/executor.h"
#include "executor/spi.h"
#include "utils/memutils.h"
#include "utils/portal.h"
#include "utils/resowner.h"

#include "plisql.h"

/*
 * A subtransaction of a routine.  These are in TopTransactionContext, like the
 * subtransactions themselves.
 */
struct PLiSQL_subxact
{
	PLiSQL_subxact *next;		/* the one that this one is in */
	PLiSQL_execstate *estate;	/* the execution of a routine it belongs to */
	bool		is_block;		/* body of a block with exception handlers */
	const char *name;			/* name of the savepoint, NULL if it is a block
								 * or the name was used again since */
	bool		moved;			/* was the name used by a called routine? */
	bool		parent_worked;	/* had the enclosing subtransaction done
								 * anything when this one began? */
	int			level;			/* nesting level */
	SubTransactionId subid;
	SubTransactionId parent_subid;

	/* what to go back to when it ends */
	ResourceOwner oldowner;
	ExprContext *old_econtext;
};

static PLiSQL_subxact *subxact_stack = NULL;

static void begin_subxact(PLiSQL_subxact *subxact);
static PLiSQL_subxact *push_subxact(PLiSQL_execstate *estate, const char *name,
									bool parent_worked);
static void abort_to_level(int level);
static void leave_subxact(PLiSQL_subxact *subxact);
static void commit_top_subxact(void);
static PLiSQL_subxact *own_subxact(PLiSQL_execstate *estate);
static PLiSQL_subxact *find_savepoint(PLiSQL_execstate *estate,
									  const char *name);
static void check_not_in_trigger(PLiSQL_execstate *estate,
								 const char *command);

/*
 * Begin the subtransaction of an entry.  The caller has to create an
 * expression context for it.
 */
static void
begin_subxact(PLiSQL_subxact *subxact)
{
	MemoryContext oldcontext = CurrentMemoryContext;

	subxact->oldowner = CurrentResourceOwner;
	subxact->old_econtext = subxact->estate->eval_econtext;
	subxact->parent_subid = GetCurrentSubTransactionId();

	BeginInternalSubTransaction(NULL);
	/* Want to run statements inside function's memory context */
	MemoryContextSwitchTo(oldcontext);

	subxact->subid = GetCurrentSubTransactionId();
	subxact->level = GetCurrentTransactionNestLevel();
}

static PLiSQL_subxact *
push_subxact(PLiSQL_execstate *estate, const char *name, bool parent_worked)
{
	PLiSQL_subxact *subxact;

	subxact = (PLiSQL_subxact *)
		MemoryContextAllocZero(TopTransactionContext, sizeof(PLiSQL_subxact));
	subxact->estate = estate;
	subxact->is_block = (name == NULL);
	subxact->name = name;
	subxact->parent_worked = parent_worked;

	begin_subxact(subxact);

	subxact->next = subxact_stack;
	subxact_stack = subxact;

	return subxact;
}

/*
 * Roll back all subtransactions down to the given level, including those that
 * code called from there has left behind.
 */
static void
abort_to_level(int level)
{
	while (GetCurrentTransactionNestLevel() >= level)
		RollbackAndReleaseCurrentSubTransaction();
}

/*
 * Restore the environment of the time before the subtransaction, which has
 * ended.
 */
static void
leave_subxact(PLiSQL_subxact *subxact)
{
	CurrentResourceOwner = subxact->oldowner;

	/* The inner econtext was cleaned up at the end of the subtransaction */
	subxact->estate->eval_econtext = subxact->old_econtext;
}

static void
commit_top_subxact(void)
{
	MemoryContext oldcontext = CurrentMemoryContext;
	PLiSQL_subxact *subxact = subxact_stack;

	Assert(subxact->level == GetCurrentTransactionNestLevel());

	ReleaseCurrentSubTransaction();
	MemoryContextSwitchTo(oldcontext);
	leave_subxact(subxact);

	subxact_stack = subxact->next;
	pfree(subxact);
}

/*
 * The innermost subtransaction if it belongs to this execution, else NULL
 */
static PLiSQL_subxact *
own_subxact(PLiSQL_execstate *estate)
{
	if (subxact_stack != NULL && subxact_stack->estate == estate)
		return subxact_stack;
	return NULL;
}

/*
 * Begin the subtransaction for the body of a block with exception handlers.
 * The caller has to create an expression context for it.
 */
PLiSQL_subxact *
plisql_begin_block(PLiSQL_execstate *estate)
{
	return push_subxact(estate, NULL,
						TransactionIdIsValid(GetCurrentTransactionIdIfAny()));
}

/*
 * The nesting level of a block's subtransaction, for
 * plisql_release_subxacts()
 */
int
plisql_block_level(PLiSQL_subxact *subxact)
{
	return subxact->level;
}

/*
 * Commit the subtransactions of this execution down to the given level.
 */
void
plisql_release_subxacts(PLiSQL_execstate *estate, int level)
{
	while (own_subxact(estate) != NULL && subxact_stack->level >= level)
		commit_top_subxact();
}

/*
 * The body of a block is done, but its handlers are to run without undoing
 * it.  Returns true if there are savepoints in it.  Then its subtransaction
 * stays, so that the handlers can use them.
 */
bool
plisql_keep_block(PLiSQL_execstate *estate, PLiSQL_subxact *subxact)
{
	if (subxact_stack == subxact)
		return false;

	/* This makes it like a savepoint whose name was used again */
	subxact->is_block = false;
	return true;
}

/*
 * Roll back the body of a block after an error.
 *
 * Oracle does not do that: a handler sees what the body did up to the
 * statement that failed, and rolls back to a savepoint to get rid of it.  If
 * nothing was changed in the block before the savepoint, the savepoint is the
 * state that we are in now, so set it again for the handler.  Else that state
 * is lost, and so is the savepoint.
 */
void
plisql_abort_block(PLiSQL_execstate *estate, PLiSQL_subxact *block)
{
	MemoryContext oldcontext = CurrentMemoryContext;
	bool		parent_worked = block->parent_worked;
	PLiSQL_subxact *subxact;
	List	   *inner = NIL;
	List	   *names = NIL;
	ListCell   *lc;

	/* outermost first */
	for (subxact = subxact_stack; subxact != block; subxact = subxact->next)
		inner = lcons(subxact, inner);

	foreach(lc, inner)
	{
		subxact = (PLiSQL_subxact *) lfirst(lc);
		if (subxact->estate != estate || subxact->parent_worked)
			break;
		if (subxact->name != NULL && !subxact->moved)
			names = lappend(names, unconstify(char *, subxact->name));
	}

	abort_to_level(block->level);
	MemoryContextSwitchTo(oldcontext);
	leave_subxact(block);

	subxact_stack = block->next;
	list_free_deep(inner);
	pfree(block);

	/*
	 * Must clean up the econtext too.  However, any tuple table made in the
	 * subxact will have been thrown away by SPI during subxact abort, so we
	 * don't need to (and mustn't try to) free the eval_tuptable.
	 */
	estate->eval_tuptable = NULL;
	ResetExprContext(estate->eval_econtext);

	foreach(lc, names)
	{
		push_subxact(estate, (char *) lfirst(lc), parent_worked);
		plisql_create_econtext(estate);
		parent_worked = false;
	}
	list_free(names);
}

/*
 * A routine has failed: roll back its savepoints.  The code that catches the
 * error knows nothing of them.
 */
void
plisql_abort_savepoints(PLiSQL_execstate *estate)
{
	MemoryContext oldcontext = CurrentMemoryContext;
	PLiSQL_subxact *subxact;

	while ((subxact = own_subxact(estate)) != NULL)
	{
		abort_to_level(subxact->level);
		MemoryContextSwitchTo(oldcontext);
		leave_subxact(subxact);
		subxact_stack = subxact->next;
		pfree(subxact);
	}
}

/*
 * Commit the savepoints of a routine at its regular end.
 *
 * In Oracle they would stay, and a savepoint with the same name that was set
 * before the call would be gone.  Going back to that one would undo more than
 * the program expects, so make sure that nobody can.
 */
void
plisql_end_savepoints(PLiSQL_execstate *estate)
{
	ListCell   *lc;

	plisql_release_subxacts(estate, 0);

	foreach(lc, estate->savepoint_names)
	{
		char	   *name = (char *) lfirst(lc);

		for (PLiSQL_subxact *s = subxact_stack; s != NULL; s = s->next)
		{
			if (s->name != NULL && strcmp(s->name, name) == 0)
				s->moved = true;
		}
		ForgetSavepoint(name);
	}
}

/*
 * COMMIT and ROLLBACK end all savepoints.  If the routine is in a block with
 * exception handlers, or its caller is in a subtransaction, they will fail.
 */
void
plisql_release_savepoints(PLiSQL_execstate *estate)
{
	while (own_subxact(estate) != NULL && !subxact_stack->is_block)
		commit_top_subxact();
}

/*
 * At the end of a transaction the subtransactions are gone.
 */
void
plisql_forget_subxacts(void)
{
	subxact_stack = NULL;
}

static PLiSQL_subxact *
find_savepoint(PLiSQL_execstate *estate, const char *name)
{
	for (PLiSQL_subxact *s = own_subxact(estate);
		 s != NULL && s->estate == estate;
		 s = s->next)
	{
		if (s->name != NULL && strcmp(s->name, name) == 0)
			return s;
	}
	return NULL;
}

static void
check_not_in_trigger(PLiSQL_execstate *estate, const char *command)
{
	if (estate->trigdata != NULL || estate->evtrigdata != NULL)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_TRANSACTION_TERMINATION),
		/* translator: %s is an SQL statement name */
				 errmsg("%s is not allowed in a trigger", command)));
}

/*
 * exec_stmt_savepoint
 *
 * Set a savepoint, or move it if there is one with this name.
 */
int
plisql_exec_savepoint(PLiSQL_execstate *estate, PLiSQL_stmt_savepoint *stmt)
{
	PLiSQL_subxact *subxact;
	ListCell   *lc;
	bool		known = false;

	check_not_in_trigger(estate, "SAVEPOINT");

	subxact = find_savepoint(estate, stmt->name);
	if (subxact != NULL)
		subxact->name = NULL;

	/* Don't let the stack grow when a loop sets the same savepoint */
	while ((subxact = own_subxact(estate)) != NULL &&
		   !subxact->is_block && (subxact->name == NULL || subxact->moved))
		commit_top_subxact();

	foreach(lc, estate->savepoint_names)
		known = known || strcmp((char *) lfirst(lc), stmt->name) == 0;
	if (!known)
	{
		MemoryContext oldcontext = MemoryContextSwitchTo(estate->datum_context);

		estate->savepoint_names = lappend(estate->savepoint_names, stmt->name);
		MemoryContextSwitchTo(oldcontext);
	}

	push_subxact(estate, stmt->name,
				 TransactionIdIsValid(GetCurrentTransactionIdIfAny()));
	plisql_create_econtext(estate);

	return PLISQL_RC_OK;
}

/*
 * exec_stmt_rollback_to
 *
 * Roll back to a savepoint, which stays.
 */
int
plisql_exec_rollback_to(PLiSQL_execstate *estate, PLiSQL_stmt_savepoint *stmt)
{
	MemoryContext oldcontext = CurrentMemoryContext;
	PLiSQL_subxact *target;
	PLiSQL_subxact *subxact;
	List	   *blocks = NIL;
	ListCell   *lc;

	check_not_in_trigger(estate, "ROLLBACK TO SAVEPOINT");

	target = find_savepoint(estate, stmt->name);
	if (target == NULL)
		ereport(ERROR,
				(errcode(ERRCODE_S_E_INVALID_SPECIFICATION),
				 errmsg("savepoint \"%s\" does not exist", stmt->name),
				 errdetail("PL/iSQL can only roll back to a savepoint that was set by the same execution of the routine, and not in a block with exception handlers that has ended.")));
	if (target->moved)
		ereport(ERROR,
				(errcode(ERRCODE_S_E_INVALID_SPECIFICATION),
				 errmsg("savepoint \"%s\" is no longer valid", stmt->name),
				 errdetail("A routine that was called since has set a savepoint with the same name.")));

	/*
	 * Cursors do not close when Oracle rolls back to a savepoint.  Loops that
	 * are running need their portals and the rows they have fetched.
	 */
	HoldSubXactPortals(target->subid, target->parent_subid, target->level - 1);
	SPI_reassign_tuptables(target->subid, target->parent_subid);

	/* The savepoints after this one are gone, but we are still in the blocks */
	while (subxact_stack != target)
	{
		subxact = subxact_stack;
		subxact_stack = subxact->next;
		if (subxact->is_block)
			blocks = lcons(subxact, blocks);
		else
			pfree(subxact);
	}

	abort_to_level(target->level);
	MemoryContextSwitchTo(oldcontext);
	leave_subxact(target);
	ResetExprContext(estate->eval_econtext);

	begin_subxact(target);
	plisql_create_econtext(estate);

	foreach(lc, blocks)
	{
		subxact = (PLiSQL_subxact *) lfirst(lc);
		begin_subxact(subxact);
		subxact->parent_worked = false;
		subxact->next = subxact_stack;
		subxact_stack = subxact;
		plisql_create_econtext(estate);
	}
	list_free(blocks);

	return PLISQL_RC_OK;
}
