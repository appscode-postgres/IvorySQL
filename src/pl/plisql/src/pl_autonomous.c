/*-------------------------------------------------------------------------
 *
 * pl_autonomous.c
 *	  PRAGMA AUTONOMOUS_TRANSACTION
 *
 * A routine with this pragma runs in a transaction of its own, while the one of
 * its caller waits, see src/backend/access/transam/autonomous.c.  COMMIT and
 * ROLLBACK are allowed in it, whoever has called it.
 *
 * As in Oracle, it must end its transaction itself.  If there are changes left
 * at the end, they are rolled back, and that's an error.  But CREATE and the
 * like commit in Oracle, so that after one of these there's nothing left to
 * commit.
 *
 * Portions Copyright (c) 2025-2027, IvorySQL Global Development Team
 *
 * IDENTIFICATION
 *	  src/pl/plisql/src/pl_autonomous.c
 *
 *-------------------------------------------------------------------------
 */
#include "postgres.h"

#include "access/autonomous.h"
#include "access/htup_details.h"
#include "access/xact.h"
#include "commands/event_trigger.h"
#include "commands/trigger.h"
#include "executor/spi.h"
#include "utils/memutils.h"
#include "utils/ora_errnum.h"
#include "utils/plancache.h"
#include "utils/portal.h"
#include "utils/resowner.h"
#include "utils/typcache.h"

#include "plisql.h"
#include "pl_package.h"
#include "pl_autonomous.h"

/*
 * Mark the routine that is being compiled.
 */
void
plisql_mark_autonomous_transaction(PLiSQL_function *func, int location,
								   void *yyscanner)
{
	/* A package has no body that could run, only its routines have */
	if (func == NULL || plisql_is_package_body(func) ||
		(func->fn_is_trigger == PLISQL_EVENT_TRIGGER && !func->fn_inline_trigger))
		ereport(ERROR,
				(errcode(ERRCODE_SYNTAX_ERROR),
				 errmsg("PRAGMA AUTONOMOUS_TRANSACTION cannot be specified here"),
				 errdetail("It is allowed in functions, procedures, triggers and anonymous blocks."),
				 plisql_scanner_errposition(location, yyscanner)));

	if (func->trigrefs != NULL && func->trigrefs->sections != 0)
		ereport(ERROR,
				(errcode(ERRCODE_SYNTAX_ERROR),
				 errmsg("PRAGMA AUTONOMOUS_TRANSACTION is not supported in a compound trigger"),
				 errhint("Call a procedure with this pragma from the trigger."),
				 plisql_scanner_errposition(location, yyscanner)));

	if (func->fn_has_declarations)
		ereport(ERROR,
				(errcode(ERRCODE_SYNTAX_ERROR),
				 errmsg("PRAGMA AUTONOMOUS_TRANSACTION cannot be specified here"),
				 errdetail("It belongs to the declarations of the routine, and not to those of a nested block."),
				 plisql_scanner_errposition(location, yyscanner)));

	if (func->fn_is_autonomous)
		ereport(ERROR,
				(errcode(ERRCODE_SYNTAX_ERROR),
				 errmsg("duplicate PRAGMA AUTONOMOUS_TRANSACTION"),
				 plisql_scanner_errposition(location, yyscanner)));

	func->fn_is_autonomous = true;
}

/*
 * As in Oracle, the routine can use the cursors that it gets as arguments.  They
 * are read before, because their query belongs to the other transaction.
 */
static void
lend_cursors(PLiSQL_function *func, FunctionCallInfo fcinfo)
{
	bool		found = false;

	if (CALLED_AS_TRIGGER(fcinfo) || CALLED_AS_EVENT_TRIGGER(fcinfo))
		return;
	for (int i = 0; i < func->fn_nargs; i++)
	{
		PLiSQL_datum *datum = func->datums[func->fn_argvarnos[i]];

		if (datum->dtype == PLISQL_DTYPE_VAR && !fcinfo->args[i].isnull &&
			((PLiSQL_var *) datum)->datatype->typoid == REFCURSOROID)
		{
			plisql_keep_cursor(fcinfo->args[i].value);
			found = true;
		}
	}
	if (found)
		HoldMarkedPortals();
}

/*
 * The other way round: the caller gets the cursors that the routine returns.
 */
static void
return_cursors(PLiSQL_function *func, FunctionCallInfo fcinfo, Datum result)
{
	HeapTupleHeader row;
	HeapTupleData tuple;
	TupleDesc	tupdesc;

	if (fcinfo->isnull || result == (Datum) 0 || func->fn_retset)
		return;
	if (func->fn_rettype == REFCURSOROID)
		plisql_keep_cursor(result);
	if (!func->fn_retistuple)
		return;

	/* OUT parameters */
	row = DatumGetHeapTupleHeader(result);
	tuple.t_len = HeapTupleHeaderGetDatumLength(row);
	ItemPointerSetInvalid(&tuple.t_self);
	tuple.t_tableOid = InvalidOid;
	tuple.t_data = row;
	tupdesc = lookup_rowtype_tupdesc(HeapTupleHeaderGetTypeId(row),
									 HeapTupleHeaderGetTypMod(row));
	for (int i = 0; i < tupdesc->natts; i++)
	{
		bool		isnull;
		Datum		value;

		if (TupleDescAttr(tupdesc, i)->atttypid != REFCURSOROID)
			continue;
		value = heap_getattr(&tuple, i + 1, tupdesc, &isnull);
		if (!isnull)
			plisql_keep_cursor(value);
	}
	ReleaseTupleDesc(tupdesc);
}

/*
 * Run a routine in an autonomous transaction.
 *
 * resultcontext is where the caller of the routine expects its result: the
 * memory of the autonomous transaction goes away.
 */
Datum
plisql_exec_autonomous(PLiSQL_function *func, FunctionCallInfo fcinfo,
					   EState *simple_eval_estate,
					   ResourceOwner simple_eval_resowner,
					   MemoryContext resultcontext)
{
	MemoryContext oldcontext = CurrentMemoryContext;
	volatile ResourceOwner resowner = NULL;
	volatile Datum result = (Datum) 0;
	SuspendedTransaction *suspended;

	lend_cursors(func, fcinfo);
	suspended = BeginAutonomousTransaction();

	PG_TRY();
	{
		int			rc;

		/* SPI_finish() and the like go back to this context. */
		MemoryContextSwitchTo(resultcontext);
		SPI_connect_ext(SPI_OPT_NONATOMIC);
		SPI_remember_func(func);

		/* Keep the description of the call: the arguments can be LOBs. */
		plisql_routine_state.autonomous_call = !plisql_called_by_sql();
		plisql_routine_state.estate = NULL;

		/* The one of the caller belongs to the other transaction. */
		if (simple_eval_resowner == NULL && func->requires_procedure_resowner)
			resowner = ResourceOwnerCreate(NULL, "PL/iSQL procedure resources");

		if (CALLED_AS_TRIGGER(fcinfo))
			result = PointerGetDatum(plisql_exec_trigger(func,
														 (TriggerData *) fcinfo->context));
		else if (CALLED_AS_EVENT_TRIGGER(fcinfo))
			plisql_exec_event_trigger(func,
									  (EventTriggerData *) fcinfo->context);
		else
			result = plisql_exec_function(func, fcinfo,
										  simple_eval_estate,
										  simple_eval_resowner,
										  resowner ? resowner : simple_eval_resowner,
										  false);
		if (!CALLED_AS_TRIGGER(fcinfo) && !CALLED_AS_EVENT_TRIGGER(fcinfo))
			return_cursors(func, fcinfo, result);

		if ((rc = SPI_finish()) != SPI_OK_FINISH)
			elog(ERROR, "SPI_finish failed: %s", SPI_result_code_string(rc));

		if (AutonomousTransactionHasChanges())
			ereport(ERROR,
					(ora_errcode(6519),
					 errmsg("active autonomous transaction detected and rolled back"),
					 errhint("End the autonomous routine with COMMIT or ROLLBACK.")));
		CommitAutonomousTransaction();
	}
	PG_CATCH();
	{
		ErrorData  *edata;

		MemoryContextSwitchTo(oldcontext);
		edata = CopyErrorData();
		FlushErrorState();

		AbortAutonomousTransaction(suspended);
		if (resowner != NULL)
		{
			ReleaseAllPlanCacheRefsInOwner(resowner);
			ResourceOwnerDelete(resowner);
		}
		MemoryContextSwitchTo(oldcontext);
		ReThrowError(edata);
	}
	PG_END_TRY();

	if (resowner != NULL)
	{
		ReleaseAllPlanCacheRefsInOwner(resowner);
		ResourceOwnerDelete(resowner);
	}
	MemoryContextSwitchTo(oldcontext);

	/* It can't see the caller's cursors, those of packages it has replaced. */
	plisql_close_unused_package_cursors();
	return result;
}
