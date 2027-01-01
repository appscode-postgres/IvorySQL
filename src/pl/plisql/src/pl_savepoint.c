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
 * In a block with exception handlers, an error undoes only the statement that
 * failed, and not what the block has done before.  So after each statement,
 * plisql_keep_statement() hands over its work to the transaction around the
 * block, or to the last savepoint, and the subtransaction has nothing but the
 * statement that is running.  See KeepSubTransactionWork().  This also means
 * that COMMIT and ROLLBACK can end the subtransactions, and begin them again in
 * the next transaction.
 *
 * What is a statement?  A procedure or function that PL/iSQL calls is not one,
 * but each of the statements in it.  Everything that SQL calls is a part of the
 * SQL statement, and is undone with it.  The chain_level of a routine tells
 * where that boundary is.
 *
 * If plisql.statement_rollback is off for a routine, its blocks are undone
 * completely, as in PL/pgSQL.
 *
 * All the subtransactions that routines are in are kept in one stack.  For
 * example, if a procedure P sets a savepoint, and its caller has a block with
 * handlers: the block of the caller, the savepoint, the statement level of P.
 *
 * Portions Copyright (c) 2026-2027, IvorySQL Global Development Team
 *
 * IDENTIFICATION
 *	  src/pl/plisql/src/pl_savepoint.c
 *
 *-------------------------------------------------------------------------
 */
#include "postgres.h"

#include "access/autonomous.h"
#include "access/htup_details.h"
#include "access/transam.h"
#include "access/xact.h"
#include "catalog/pg_proc.h"
#include "executor/executor.h"
#include "executor/spi.h"
#include "miscadmin.h"
#include "utils/array.h"
#include "utils/builtins.h"
#include "utils/guc_tables.h"
#include "utils/memutils.h"
#include "utils/portal.h"
#include "utils/resowner.h"
#include "utils/syscache.h"

#include "plisql.h"

typedef enum PLiSQL_subxact_kind
{
	SUBXACT_BLOCK,				/* body of a block with exception handlers */
	SUBXACT_HANDLER,			/* the same while a handler is running, if there
								 * are savepoints that were set in the body */
	SUBXACT_SAVEPOINT,
	SUBXACT_STATEMENT,			/* for a statement after a savepoint, in a block
								 * with exception handlers */
} PLiSQL_subxact_kind;

/*
 * A subtransaction of a routine.
 *
 * Those of blocks and handlers live as long as the block, in the memory of the
 * routine, because COMMIT ends the subtransaction but not the block.  The
 * others are in TopTransactionContext, like the subtransactions themselves.
 */
struct PLiSQL_subxact
{
	PLiSQL_subxact *next;		/* the one that this one is in */
	PLiSQL_execstate *estate;	/* the execution of a routine it belongs to */
	PLiSQL_subxact_kind kind;
	const char *name;			/* name of the savepoint, or NULL if it was
								 * used again since */
	bool		moved;			/* was the name used by a called routine? */
	bool		parent_worked;	/* had the enclosing subtransaction done
								 * anything when this one began? */
	int			level;			/* nesting level, or 0 if it has ended */
	int			base;			/* level that gets the work of a statement when
								 * it is done, or 0 if that stays here */
	SubTransactionId subid;
	SubTransactionId parent_subid;
	Oid			userid;			/* who to be after an error */
	int			sec_context;

	/* what to go back to when it ends */
	ResourceOwner oldowner;
	ExprContext *old_econtext;
};

/* GUC */
bool		plisql_statement_rollback = true;

static PLiSQL_subxact *subxact_stack = NULL;

/* The blocks to begin again after COMMIT or ROLLBACK, outermost first */
static PLiSQL_subxact *ended_blocks = NULL;

/* Level of the subtransaction in which a cursor was opened last, or 0 */
static int	opened_cursor_level = 0;

static void begin_subxact(PLiSQL_subxact *subxact);
static PLiSQL_subxact *push_subxact(PLiSQL_execstate *estate,
									PLiSQL_subxact_kind kind,
									const char *name, bool parent_worked);
static void abort_to_level(int level);
static void leave_subxact(PLiSQL_subxact *subxact);
static void pop_subxact(void);
static void commit_top_subxact(void);
static void abort_top_subxact(void);
static PLiSQL_subxact *own_subxact(PLiSQL_execstate *estate);
static void release_subxacts(PLiSQL_execstate *estate);
static bool has_usable_name(PLiSQL_subxact *subxact);
static bool in_statement_block(PLiSQL_execstate *estate);
static void begin_statement_level(PLiSQL_execstate *estate);
static bool undo_block(PLiSQL_execstate *estate, PLiSQL_subxact *block);
static PLiSQL_subxact *find_savepoint(PLiSQL_execstate *estate,
									  const char *name);
static void check_not_in_trigger(PLiSQL_execstate *estate,
								 const char *command);

/*
 * Does the routine have its own setting, from ALTER ... SET?
 *
 * The line "#statement_rollback" in the source has precedence.
 */
PLiSQL_statement_rollback
plisql_statement_rollback_of_config(HeapTuple procTup)
{
	PLiSQL_statement_rollback result = PLISQL_STATEMENT_ROLLBACK_DEFAULT;
	bool		isnull;
	Datum		config = SysCacheGetAttr(PROCOID, procTup,
										 Anum_pg_proc_proconfig, &isnull);
	List	   *names;
	List	   *values;
	ListCell   *name;
	ListCell   *value;

	if (isnull)
		return result;

	TransformGUCArray(DatumGetArrayTypeP(config), &names, &values);
	forboth(name, names, value, values)
	{
		bool		on;

		if (pg_strcasecmp(lfirst(name), "plisql.statement_rollback") == 0 &&
			parse_bool(lfirst(value), &on))
			result = on ? PLISQL_STATEMENT_ROLLBACK_ON : PLISQL_STATEMENT_ROLLBACK_OFF;
	}
	return result;
}

/*
 * Does an error with a handler undo only the statement that failed?
 *
 * That depends on the routine that has the handler, and never on its caller.
 * So if it has no own setting, take that of the session, and not what the SET
 * clause of a function has put in its place while that function is running.
 */
bool
plisql_rolls_back_statements(PLiSQL_function *func)
{
	static struct config_generic *parameter = NULL;
	bool		result = plisql_statement_rollback;

	if (func->statement_rollback != PLISQL_STATEMENT_ROLLBACK_DEFAULT)
		return func->statement_rollback == PLISQL_STATEMENT_ROLLBACK_ON;

	if (parameter == NULL)
		parameter = find_option("plisql.statement_rollback", false, false, ERROR);
	for (GucStack *stack = parameter->stack; stack != NULL; stack = stack->prev)
	{
		if (stack->state == GUC_SAVE)
			result = stack->prior.val.boolval;
	}
	return result;
}

/*
 * Begin the subtransaction of an entry, which is not in the stack yet.  The
 * caller has to create an expression context for it.
 */
static void
begin_subxact(PLiSQL_subxact *subxact)
{
	MemoryContext oldcontext = CurrentMemoryContext;
	PLiSQL_subxact *outer = subxact_stack;

	subxact->oldowner = CurrentResourceOwner;
	subxact->old_econtext = subxact->estate->eval_econtext;
	subxact->parent_subid = GetCurrentSubTransactionId();
	GetUserIdAndSecContext(&subxact->userid, &subxact->sec_context);

	BeginInternalSubTransaction(NULL);
	/* Want to run statements inside function's memory context */
	MemoryContextSwitchTo(oldcontext);

	subxact->subid = GetCurrentSubTransactionId();
	subxact->level = GetCurrentTransactionNestLevel();
	subxact->base = 0;
	if (subxact->kind == SUBXACT_SAVEPOINT || !subxact->estate->statement_rollback)
		return;

	/*
	 * Statements that are done belong to the subtransaction around this one.
	 * But if that is a block or statement as well, we are in one of its
	 * statements, and it is not that statement which is done: go on outwards,
	 * unless there is SQL between them.
	 */
	if (outer != NULL && outer->base > 0 && outer->level == subxact->level - 1 &&
		outer->level > subxact->estate->chain_level)
		subxact->base = outer->base;
	else
		subxact->base = subxact->level - 1;
	SetSubTransactionWorkLevel(subxact->base);
}

/*
 * A statement is done.  If we are in a block with exception handlers, an error
 * of a later statement must not undo it.
 *
 * The block can be one of a calling routine.  But if it was SQL that called us,
 * this is only a part of that SQL statement.
 */
void
plisql_keep_statement(PLiSQL_execstate *estate)
{
	int			level;

	if (subxact_stack == NULL || subxact_stack->base == 0)
		return;
	level = subxact_stack->level;
	if (level <= estate->chain_level || level != GetCurrentTransactionNestLevel())
		return;

	if ((SubTransactionHasWork() || opened_cursor_level >= level) &&
		!IsInParallelMode())
	{
		KeepSubTransactionWork();
		opened_cursor_level = Min(opened_cursor_level, subxact_stack->base);
	}
}

/*
 * A cursor has been opened that outlives the statement.  Oracle doesn't close
 * it when there is an error later.
 */
void
plisql_remember_cursor(void)
{
	opened_cursor_level = GetCurrentTransactionNestLevel();
}

static PLiSQL_subxact *
push_subxact(PLiSQL_execstate *estate, PLiSQL_subxact_kind kind,
			 const char *name, bool parent_worked)
{
	PLiSQL_subxact *subxact;

	subxact = (PLiSQL_subxact *)
		MemoryContextAllocZero(kind == SUBXACT_BLOCK ?
							   estate->datum_context : TopTransactionContext,
							   sizeof(PLiSQL_subxact));
	subxact->estate = estate;
	subxact->kind = kind;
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

/*
 * Remove the top entry of the stack.  The memory of a block's entry belongs to
 * the block, if that is still running.
 */
static void
pop_subxact(void)
{
	PLiSQL_subxact *subxact = subxact_stack;

	subxact_stack = subxact->next;
	subxact->level = 0;
	if (subxact->kind == SUBXACT_SAVEPOINT || subxact->kind == SUBXACT_STATEMENT)
		pfree(subxact);
}

static void
commit_top_subxact(void)
{
	MemoryContext oldcontext = CurrentMemoryContext;

	Assert(subxact_stack->level == GetCurrentTransactionNestLevel());

	ReleaseCurrentSubTransaction();
	MemoryContextSwitchTo(oldcontext);
	leave_subxact(subxact_stack);
	pop_subxact();
}

static void
abort_top_subxact(void)
{
	MemoryContext oldcontext = CurrentMemoryContext;

	abort_to_level(subxact_stack->level);
	MemoryContextSwitchTo(oldcontext);
	leave_subxact(subxact_stack);
	pop_subxact();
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
 * Commit all subtransactions of this execution.
 *
 * This moves the work that was done after savepoints to the level outside, which
 * can be that of a statement.  It's done, so hand it over as well.
 */
static void
release_subxacts(PLiSQL_execstate *estate)
{
	while (own_subxact(estate) != NULL)
		commit_top_subxact();
	plisql_keep_statement(estate);
}

static bool
has_usable_name(PLiSQL_subxact *subxact)
{
	return subxact->kind == SUBXACT_SAVEPOINT &&
		subxact->name != NULL && !subxact->moved;
}

/*
 * Is there a block around the current statement, here or in a routine that
 * called us, whose handlers see what was done before the statement?
 */
static bool
in_statement_block(PLiSQL_execstate *estate)
{
	int			level = subxact_stack ? subxact_stack->level : 0;

	for (PLiSQL_subxact *s = subxact_stack; s != NULL; s = s->next)
	{
		/* SQL, or a subtransaction of something else, is between them */
		if (s->level != level || level <= estate->chain_level)
			break;
		if (s->kind == SUBXACT_BLOCK)
			return s->base > 0;
		level--;
	}
	return false;
}

/*
 * After a savepoint: if an error must undo only the statement, that needs a
 * subtransaction inside the one of the savepoint.
 */
static void
begin_statement_level(PLiSQL_execstate *estate)
{
	if (subxact_stack->base == 0 && in_statement_block(estate))
	{
		push_subxact(estate, SUBXACT_STATEMENT, NULL, false);
		plisql_create_econtext(estate);
	}
}

/*
 * Begin the subtransaction for the body of a block with exception handlers.
 * The caller has to create an expression context for it.
 */
PLiSQL_subxact *
plisql_begin_block(PLiSQL_execstate *estate)
{
	return push_subxact(estate, SUBXACT_BLOCK, NULL,
						TransactionIdIsValid(GetCurrentTransactionIdIfAny()));
}

/*
 * The body of a block is done, but its handlers are to run without undoing
 * it.  Returns true if there are savepoints in it.  Then its subtransaction
 * stays, so that the handlers can use them, until plisql_release_block().
 */
bool
plisql_keep_block(PLiSQL_execstate *estate, PLiSQL_subxact *block)
{
	if (subxact_stack == block)
		return false;

	block->kind = SUBXACT_HANDLER;
	return true;
}

/*
 * Commit the subtransaction of a block, and those of the savepoints that were
 * set in it.
 */
void
plisql_release_block(PLiSQL_execstate *estate, PLiSQL_subxact *block)
{
	/* COMMIT or ROLLBACK in the handler can have ended it */
	while (block->level > 0)
		commit_top_subxact();
	pfree(block);
	plisql_keep_statement(estate);
}

/*
 * There was an error in the body of a block: roll back the statement that
 * failed, or the whole body if the routine wants that.
 *
 * Returns true if the subtransaction of the block stays, because there are
 * savepoints in it that the handler can use.  Then the caller has to call
 * plisql_release_block() after the handler.
 */
bool
plisql_abort_block(PLiSQL_execstate *estate, PLiSQL_subxact *block)
{
	bool		stays = false;

	Assert(own_subxact(estate) != NULL);

	if (block->base == 0)
		return undo_block(estate, block);

	/* What has been done is not in this one any more. */
	abort_top_subxact();

	if (block->level > 0)
	{
		/* These are of no use, such as blocks that were left by the error. */
		while (subxact_stack != block && !has_usable_name(subxact_stack))
			commit_top_subxact();

		if (subxact_stack == block)
			commit_top_subxact();
		else
		{
			block->kind = SUBXACT_HANDLER;
			stays = true;
		}
	}

	/* See undo_block() */
	estate->eval_tuptable = NULL;
	ResetExprContext(estate->eval_econtext);

	if (stays)
		begin_statement_level(estate);
	else
	{
		pfree(block);
		plisql_keep_statement(estate);	/* see release_subxacts() */
	}
	return stays;
}

/*
 * Roll back the body of a block.
 *
 * In Oracle, the handler sees what the body did, and can roll back to a
 * savepoint to get rid of it.  If nothing was changed in the block before the
 * savepoint, the savepoint is the state that we are in now, so set it again for
 * the handler.  Else that state is lost, and so is the savepoint.
 */
static bool
undo_block(PLiSQL_execstate *estate, PLiSQL_subxact *block)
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
		push_subxact(estate, SUBXACT_SAVEPOINT, (char *) lfirst(lc),
					 parent_worked);
		plisql_create_econtext(estate);
		parent_worked = false;
	}
	list_free(names);
	return false;
}

/*
 * A routine has failed: end its savepoints.  The code that catches the error
 * knows nothing of them.
 *
 * If that is a block that wants only the statement undone, the other ones have
 * to stay.
 */
void
plisql_abort_savepoints(PLiSQL_execstate *estate)
{
	if (own_subxact(estate) != NULL && in_statement_block(estate))
	{
		Assert(subxact_stack->base > 0);
		abort_top_subxact();
		release_subxacts(estate);
		return;
	}

	while (own_subxact(estate) != NULL)
		abort_top_subxact();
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

	release_subxacts(estate);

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
 * COMMIT and ROLLBACK end all savepoints.
 *
 * If blocks are to be undone by errors, this ends only those of the routine,
 * and it will fail if the routine is in a block with exception handlers, or its
 * caller is in a subtransaction.  Else SPI does it with the functions below.
 */
void
plisql_release_savepoints(PLiSQL_execstate *estate)
{
	if (estate->statement_rollback)
		return;
	while (own_subxact(estate) != NULL && subxact_stack->kind != SUBXACT_BLOCK)
		commit_top_subxact();
}

/*
 * At the end of a transaction the subtransactions are gone.
 */
void
plisql_forget_subxacts(void)
{
	subxact_stack = NULL;
	opened_cursor_level = 0;
}

/*
 * COMMIT and ROLLBACK in a block with exception handlers.  The subtransactions
 * have nothing but the statement that is running, which is the COMMIT.  So they
 * can end before it, and those of blocks begin again in the next transaction.
 *
 * It's different for blocks that are to be undone by errors, and for
 * subtransactions of others.
 */
static bool
can_renew_subxacts(void)
{
	int			level = GetCurrentTransactionNestLevel();

	for (PLiSQL_subxact *s = subxact_stack; s != NULL; s = s->next)
	{
		if (s->level != level || !s->estate->statement_rollback)
			return false;
		level--;
	}
	return level == 1;
}

static void
end_subxacts(void)
{
	PLiSQL_subxact *next;

	ended_blocks = NULL;
	for (PLiSQL_subxact *s = subxact_stack; s != NULL; s = next)
	{
		next = s->next;
		if (s->kind == SUBXACT_BLOCK)
		{
			s->next = ended_blocks;
			ended_blocks = s;
		}
		else if (s->kind == SUBXACT_HANDLER)
		{
			/* It was there only for the savepoints, which are gone */
			s->level = 0;
		}
	}
	subxact_stack = NULL;

	while (GetCurrentTransactionNestLevel() > 1)
		ReleaseCurrentSubTransaction();
}

static void
renew_subxacts(void)
{
	PLiSQL_execstate *estate = NULL;
	SubTransactionId *oldids;
	SubTransactionId *newids;
	Oid			save_userid;
	int			save_sec_context;
	int			n = 0;

	for (PLiSQL_subxact *s = ended_blocks; s != NULL; s = s->next)
		n++;
	oldids = palloc_array(SubTransactionId, n);
	newids = palloc_array(SubTransactionId, n);
	GetUserIdAndSecContext(&save_userid, &save_sec_context);

	n = 0;
	while (ended_blocks != NULL)
	{
		PLiSQL_subxact *subxact = ended_blocks;

		ended_blocks = subxact->next;
		if (subxact->estate != estate)
		{
			/* The simple-expression infrastructure of the routine is gone */
			estate = subxact->estate;
			estate->simple_eval_estate = NULL;
			estate->simple_eval_resowner = NULL;
			plisql_create_econtext(estate);
		}

		/*
		 * An error makes us the user that began the subtransaction.  The
		 * transaction was started as the outer user, see exec_transaction().
		 */
		SetUserIdAndSecContext(subxact->userid, subxact->sec_context);

		oldids[n] = subxact->subid;
		begin_subxact(subxact);
		newids[n++] = subxact->subid;
		subxact->parent_worked = false;
		subxact->next = subxact_stack;
		subxact_stack = subxact;
		plisql_create_econtext(estate);
	}

	SetUserIdAndSecContext(save_userid, save_sec_context);
	SPI_renew_subids(n, oldids, newids);
	pfree(oldids);
	pfree(newids);
}

const SPIRenewSubXacts plisql_renew_subxacts = {
	.allowed = can_renew_subxacts,
	.end = end_subxacts,
	.begin = renew_subxacts,
};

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
	if ((estate->trigdata != NULL || estate->evtrigdata != NULL) &&
		!estate->func->fn_is_autonomous)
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
		   subxact->kind != SUBXACT_BLOCK && !has_usable_name(subxact) &&
		   !(subxact->kind == SUBXACT_HANDLER && estate->statement_rollback))
		commit_top_subxact();

	foreach(lc, estate->savepoint_names)
		known = known || strcmp((char *) lfirst(lc), stmt->name) == 0;
	if (!known)
	{
		MemoryContext oldcontext = MemoryContextSwitchTo(estate->datum_context);

		estate->savepoint_names = lappend(estate->savepoint_names, stmt->name);
		MemoryContextSwitchTo(oldcontext);
	}

	push_subxact(estate, SUBXACT_SAVEPOINT, stmt->name,
				 TransactionIdIsValid(GetCurrentTransactionIdIfAny()));
	plisql_create_econtext(estate);
	begin_statement_level(estate);
	plisql_sql_rowcount = 0;
	if (InAutonomousTransaction())
		AutonomousTransactionNeedsEnd();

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
		if (subxact->kind == SUBXACT_BLOCK ||
			(subxact->kind == SUBXACT_HANDLER && estate->statement_rollback))
			blocks = lcons(subxact, blocks);
		pop_subxact();
	}

	abort_to_level(target->level);
	MemoryContextSwitchTo(oldcontext);
	leave_subxact(target);
	ResetExprContext(estate->eval_econtext);

	begin_subxact(target);
	plisql_create_econtext(estate);

	/*
	 * This one comes before the blocks, as it was when they began: when they
	 * have ended, an error must not undo the savepoint.
	 */
	begin_statement_level(estate);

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
	plisql_sql_rowcount = 0;

	return PLISQL_RC_OK;
}

/*
 * An autonomous transaction starts
 */
void
plisql_suspend_subxacts(void)
{
	SET_ASIDE(subxact_stack);
	SET_ASIDE(ended_blocks);
	SET_ASIDE(opened_cursor_level);
}
