/*-------------------------------------------------------------------------
 *
 * pl_cursor_rowtype.c		- the row type of an explicit cursor,
 *							  for cursor%ROWTYPE
 *
 * The row type is that of the cursor's query.  It is determined when a
 * routine or package is compiled, by analyzing the query without running it.
 * Such a type is an anonymous record type, like that of a "TYPE ... IS
 * RECORD" declaration: RECORD with a registered typmod.
 *
 * Nothing prevents changes of the tables that the query reads.  So we keep
 * the analyzed query in the form of a CachedPlanSource, which is never
 * planned but tells whether something it depends on has changed.  If that
 * gives the query another row type, the routine or package is compiled again
 * before its next use.  In addition, the rows are compared with the row type
 * whenever the cursor is opened, since the change can come later than that.
 *
 * Portions Copyright (c) 2026, IvorySQL Global Development Team
 *
 * IDENTIFICATION
 *	  src/pl/plisql/src/pl_cursor_rowtype.c
 *
 *-------------------------------------------------------------------------
 */
#include "postgres.h"

#include "plisql.h"
#include "pl_package.h"

#include "catalog/namespace.h"
#include "catalog/pg_type.h"
#include "funcapi.h"
#include "parser/analyze.h"
#include "parser/parse_param.h"
#include "parser/parser.h"
#include "tcop/utility.h"
#include "utils/inval.h"
#include "utils/memutils.h"
#include "utils/plancache.h"
#include "utils/syscache.h"

/*
 * Counts events that could change the row type of a query.  It spares us
 * looking at all the cursors of a package, and of the packages that it refers
 * to, for every call.
 */
static uint64 catalog_changes = 1;
static bool callbacks_registered = false;

static bool is_being_compiled(PLiSQL_function *func);
static CachedPlanSource *analyze_cursor_query(PLiSQL_var *cursor,
											  MemoryContext parentcxt);
static int32 register_cursor_rowtype(PLiSQL_var *cursor, TupleDesc tupdesc);
static bool rowdesc_is_current(PLiSQL_cursor_rowdesc *rowdesc);
static void analyze_error_callback(void *arg);
static void relcache_change_callback(Datum arg, Oid relid);
static void syscache_change_callback(Datum arg, int cacheid, uint32 hashvalue);


/*
 * Get the type of cursor%ROWTYPE.
 *
 * The variable can be an explicit cursor, or a cursor variable whose type has
 * a RETURN clause.
 */
PLiSQL_type *
plisql_cursor_rowtype(PLiSQL_var *cursor)
{
	Assert(cursor->datatype->typoid == REFCURSOROID);

	if (cursor->cursor_explicit_expr == NULL)
	{
		if (cursor->datatype->cursor_rowtype == NULL)
			ereport(ERROR,
					(errcode(ERRCODE_WRONG_OBJECT_TYPE),
					 errmsg("cursor variable \"%s\" has no row type",
							cursor->refname),
					 errdetail("The type of the variable has no RETURN clause.")));
		return cursor->datatype->cursor_rowtype;
	}

	if (cursor->cursor_rowdesc == NULL)
	{
		PLiSQL_function *func = cursor->cursor_explicit_expr->func;
		bool		compiling = is_being_compiled(func);
		PLiSQL_function *owner;
		PLiSQL_cursor_rowdesc *rowdesc;
		MemoryContext oldcontext;

		/* The routine or package that is compiled as a whole keeps the list */
		if (compiling)
			owner = plisql_saved_compile[0];
		else
			owner = &((PLiSQL_package *) func->item->source)->source;

		oldcontext = MemoryContextSwitchTo(owner->fn_cxt);
		rowdesc = palloc0_object(PLiSQL_cursor_rowdesc);
		rowdesc->cursor = cursor;
		rowdesc->plansource = analyze_cursor_query(cursor, owner->fn_cxt);
		rowdesc->typmod = register_cursor_rowtype(cursor,
												  rowdesc->plansource->resultDesc);
		owner->cursor_rowdescs = lappend(owner->cursor_rowdescs, rowdesc);
		MemoryContextSwitchTo(oldcontext);

		cursor->cursor_rowdesc = rowdesc;
		if (!compiling)
			plisql_save_cursor_rowdescs(owner);
	}

	return plisql_build_datatype(RECORDOID, cursor->cursor_rowdesc->typmod,
								 InvalidOid, NULL);
}

/*
 * The same for use by the compiler, which must be able to continue after
 * other packages have been compiled because the query refers to them.
 */
PLiSQL_type *
plisql_compile_cursor_rowtype(PLiSQL_var *cursor)
{
	PLiSQL_type *result;

	plisql_push_compile_global_proper();
	PG_TRY();
	{
		result = plisql_cursor_rowtype(cursor);
	}
	PG_FINALLY();
	{
		plisql_pop_compile_global_proper();
	}
	PG_END_TRY();

	return result;
}

/*
 * Is the compilation of func in progress, and the innermost one?  Then its
 * variables and subprograms so far are those in the compiler's own arrays.
 */
static bool
is_being_compiled(PLiSQL_function *func)
{
	bool		found = (func == plisql_curr_compile);

	for (int i = 0; !found && i < cur_compile_func_level; i++)
		found = (func == plisql_saved_compile[i]);
	if (!found)
		return false;

	/* The compiler's state is not cleared at the end of a compilation. */
	if (func->item != NULL)
	{
		PLiSQL_package *psource = (PLiSQL_package *) func->item->source;

		if (func == &psource->source)
			return !psource->finish_compile_special || psource->compiling_body;
	}
	return func->datums == NULL;
}

/*
 * Analyze the query of a cursor, with the names, schema and rights that it
 * will have when the cursor is opened.
 *
 * The result belongs to parentcxt until it is saved.
 */
static CachedPlanSource *
analyze_cursor_query(PLiSQL_var *cursor, MemoryContext parentcxt)
{
	PLiSQL_expr expr = *cursor->cursor_explicit_expr;
	PLiSQL_function *func = expr.func;
	PLiSQL_function *outermost = func;
	PLiSQL_execstate estate = {0};
	PLiSQL_execstate *save_cur_estate = func->cur_estate;
	PLiSQL_datum **save_datums = func->datums;
	int			save_ndatums = func->ndatums;
	PLiSQL_subproc_function **save_subprocfuncs = func->subprocfuncs;
	int			save_nsubprocfuncs = func->nsubprocfuncs;
	OraParamScope *save_oraparam_scope = CurrentOraParamScope;
	bool		compiling = is_being_compiled(func);
	volatile bool schema_changed = false;
	PLiSQL_package_frame frame;
	RoutineSchemaFrame schemaframe;
	ErrorContextCallback errcallback;
	MemoryContext tmpcxt;
	MemoryContext oldcontext;
	CachedPlanSource *plansource;

	memset(&frame, 0, sizeof(frame));
	while (outermost->outer != NULL)
		outermost = outermost->outer;

	tmpcxt = AllocSetContextCreate(CurrentMemoryContext,
								   "PL/iSQL cursor row type",
								   ALLOCSET_DEFAULT_SIZES);
	oldcontext = MemoryContextSwitchTo(tmpcxt);

	errcallback.callback = analyze_error_callback;
	errcallback.arg = cursor->refname;
	errcallback.previous = error_context_stack;
	error_context_stack = &errcallback;

	/* The parser hooks get the variables from there. */
	estate.func = func;
	estate.compile_only = true;
	expr.paramnos = NULL;

	PG_TRY();
	{
		RawStmt    *rawstmt;
		Query	   *query;

		if (compiling)
		{
			func->datums = plisql_Datums;
			func->ndatums = plisql_nDatums;
			func->subprocfuncs = plisql_subprocFuncs;
			func->nsubprocfuncs = plisql_nsubprocFuncs;
		}
		else if (func->item != NULL)
			plisql_enter_package(&frame, func->item->pkey);
		else if (OidIsValid(outermost->fn_schema))
		{
			EnterRoutineSchema(&schemaframe, outermost->fn_schema);
			schema_changed = true;
		}
		estate.datums = func->datums;
		estate.ndatums = func->ndatums;
		func->cur_estate = &estate;
		CurrentOraParamScope = NULL;

		rawstmt = linitial_node(RawStmt,
								raw_parser(expr.query, expr.parseMode));
		plansource = CreateCachedPlan(rawstmt, expr.query,
									  CreateCommandTag(rawstmt->stmt));
		query = parse_analyze_withcb(rawstmt, expr.query,
									 (ParserSetupHook) plisql_parser_setup,
									 &expr, NULL);
		CompleteCachedPlan(plansource, list_make1(query), NULL,
						   NULL, NULL, 0, NULL, NULL, 0, false);
		CachedPlanSetParentContext(plansource, parentcxt);
	}
	PG_FINALLY();
	{
		CurrentOraParamScope = save_oraparam_scope;
		func->cur_estate = save_cur_estate;
		func->datums = save_datums;
		func->ndatums = save_ndatums;
		func->subprocfuncs = save_subprocfuncs;
		func->nsubprocfuncs = save_nsubprocfuncs;
		if (schema_changed)
			LeaveRoutineSchema(&schemaframe);
		plisql_leave_package(&frame);
	}
	PG_END_TRY();

	error_context_stack = errcallback.previous;
	bms_free(expr.paramnos);
	MemoryContextSwitchTo(oldcontext);
	MemoryContextDelete(tmpcxt);

	return plansource;
}

/*
 * Register the row type of a cursor and return its typmod.
 */
static int32
register_cursor_rowtype(PLiSQL_var *cursor, TupleDesc tupdesc)
{
	TupleDesc	rowtype;
	int32		typmod;

	if (tupdesc == NULL)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_CURSOR_DEFINITION),
				 errmsg("query of cursor \"%s\" does not return rows",
						cursor->refname)));

	/* Each field of a record must have a name of its own. */
	for (int i = 0; i < tupdesc->natts; i++)
	{
		char	   *name = NameStr(TupleDescAttr(tupdesc, i)->attname);

		if (strcmp(name, "?column?") == 0)
			ereport(ERROR,
					(errcode(ERRCODE_INVALID_COLUMN_DEFINITION),
					 errmsg("column %d of cursor \"%s\" has no name",
							i + 1, cursor->refname),
					 errhint("Give the expression an alias in the SELECT list of the cursor.")));
		for (int j = 0; j < i; j++)
		{
			if (strcmp(name, NameStr(TupleDescAttr(tupdesc, j)->attname)) == 0)
				ereport(ERROR,
						(errcode(ERRCODE_DUPLICATE_COLUMN),
						 errmsg("cursor \"%s\" has more than one column with the name \"%s\"",
								cursor->refname, name),
						 errhint("Give the columns different aliases in the SELECT list of the cursor.")));
		}
	}

	rowtype = BlessTupleDesc(CreateTupleDescCopy(tupdesc));
	typmod = rowtype->tdtypmod;
	FreeTupleDesc(rowtype);

	return typmod;
}

/*
 * Start to watch for changes, when func has been compiled successfully and
 * will be kept.
 */
void
plisql_save_cursor_rowdescs(PLiSQL_function *func)
{
	ListCell   *lc;

	if (func->cursor_rowdescs == NIL)
		return;

	if (!callbacks_registered)
	{
		CacheRegisterRelcacheCallback(relcache_change_callback, (Datum) 0);
		CacheRegisterSyscacheCallback(PROCOID, syscache_change_callback, (Datum) 0);
		CacheRegisterSyscacheCallback(TYPEOID, syscache_change_callback, (Datum) 0);
		CacheRegisterSyscacheCallback(OPEROID, syscache_change_callback, (Datum) 0);
		CacheRegisterSyscacheCallback(NAMESPACEOID, syscache_change_callback, (Datum) 0);
		callbacks_registered = true;
	}

	foreach(lc, func->cursor_rowdescs)
	{
		PLiSQL_cursor_rowdesc *rowdesc = lfirst(lc);

		if (!rowdesc->plansource->is_saved)
			SaveCachedPlan(rowdesc->plansource);
	}
}

/*
 * Release what plisql_save_cursor_rowdescs() has put into long-lived memory.
 */
void
plisql_free_cursor_rowdescs(PLiSQL_function *func)
{
	ListCell   *lc;

	foreach(lc, func->cursor_rowdescs)
		DropCachedPlan(((PLiSQL_cursor_rowdesc *) lfirst(lc))->plansource);
	func->cursor_rowdescs = NIL;
}

/*
 * Do the cursors whose row types func has been compiled with still have them?
 *
 * This includes the cursors of the packages that func refers to.  If one of
 * those has changed, its package is marked for recompilation, too.
 */
bool
plisql_cursor_rowdescs_current(PLiSQL_function *func)
{
	bool		result = true;
	ListCell   *lc;

	if (!callbacks_registered)
		return true;

	/* Without a fixed schema, the tables depend on the caller's search_path */
	if (func->cursor_rowdescs != NIL && func->item == NULL &&
		!OidIsValid(func->fn_schema))
	{
		foreach(lc, func->cursor_rowdescs)
		{
			PLiSQL_cursor_rowdesc *rowdesc = lfirst(lc);

			if (!SearchPathMatchesCurrentEnvironment(rowdesc->plansource->search_path))
				return false;
		}
	}

	if (func->cursor_rowdescs_checked == catalog_changes)
		return true;

	/* Set this first, since packages can refer to each other. */
	func->cursor_rowdescs_checked = catalog_changes;

	PG_TRY();
	{
		foreach(lc, func->cursor_rowdescs)
		{
			if (!rowdesc_is_current(lfirst(lc)))
			{
				result = false;
				break;
			}
		}

		foreach(lc, func->pkgcachelist)
		{
			PackageCacheItem *item = (PackageCacheItem *) lfirst(lc);

			/* one that is to be recompiled anyway is dealt with elsewhere */
			if (!PACKAGE_SPECIFICATION_IS_UPDATED(item->cachestatus) &&
				!PACKAGE_BODY_IS_UPDATED(item->cachestatus) &&
				!plisql_package_is_current(item))
				result = false;
		}
	}
	PG_CATCH();
	{
		func->cursor_rowdescs_checked = 0;
		PG_RE_THROW();
	}
	PG_END_TRY();

	if (!result)
		func->cursor_rowdescs_checked = 0;
	return result;
}

/*
 * The same for a package.  If the answer is no, it is marked for
 * recompilation.
 */
bool
plisql_package_is_current(PackageCacheItem *item)
{
	if (plisql_cursor_rowdescs_current(&((PLiSQL_package *) item->source)->source))
		return true;

	item->cachestatus = PACKAGE_SET_SPECIFICATION_UPDATE_FLAG(item->cachestatus);
	item->cachestatus = PACKAGE_SET_BODY_UPDATE_FLAG(item->cachestatus);
	return false;
}

/*
 * Check one cursor.  Most events leave the row type as it is, for example
 * VACUUM.  Recompiling a package would lose the values of its variables, so
 * make sure that it is necessary.
 */
static bool
rowdesc_is_current(PLiSQL_cursor_rowdesc *rowdesc)
{
	CachedPlanSource *plansource;

	if (rowdesc->changed)
		return false;
	if (!rowdesc->plansource->is_saved || rowdesc->plansource->is_valid)
		return true;

	plansource = analyze_cursor_query(rowdesc->cursor, CurrentMemoryContext);
	if (plansource->resultDesc == NULL ||
		!equalRowTypes(plansource->resultDesc, rowdesc->plansource->resultDesc))
	{
		DropCachedPlan(plansource);
		rowdesc->changed = true;
		return false;
	}

	SaveCachedPlan(plansource);
	DropCachedPlan(rowdesc->plansource);
	rowdesc->plansource = plansource;
	return true;
}

/*
 * A cursor has been opened.  Make sure that its rows have the type that the
 * code has been compiled with.
 */
void
plisql_check_cursor_rowdesc(PLiSQL_var *cursor, TupleDesc tupdesc)
{
	PLiSQL_cursor_rowdesc *rowdesc = cursor->cursor_rowdesc;

	if (rowdesc == NULL ||
		equalRowTypes(rowdesc->plansource->resultDesc, tupdesc))
		return;

	/* have it compiled again before the next use */
	rowdesc->changed = true;
	catalog_changes++;

	ereport(ERROR,
			(errcode(ERRCODE_OBJECT_NOT_IN_PREREQUISITE_STATE),
			 errmsg("row type of cursor \"%s\" has changed since it was compiled",
					cursor->refname),
			 errdetail("The code uses %s%%ROWTYPE.", cursor->refname),
			 errhint("Try again, the next call will use the new row type.")));
}

/*
 * An error position refers to the text of the query, and would be taken for
 * one in the source of the function.  So have the line number of the
 * declaration that uses %ROWTYPE instead, and say what it is about.
 */
static void
analyze_error_callback(void *arg)
{
	errposition(0);
	errcontext("row type of cursor \"%s\"", (char *) arg);
}

static void
relcache_change_callback(Datum arg, Oid relid)
{
	catalog_changes++;
}

static void
syscache_change_callback(Datum arg, int cacheid, uint32 hashvalue)
{
	catalog_changes++;
}
