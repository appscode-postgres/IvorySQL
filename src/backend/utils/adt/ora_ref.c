/*-------------------------------------------------------------------------
 *
 * ora_ref.c
 *	  References to the rows of object tables, as in Oracle
 *
 * A reference (sys.object_ref, or the domain over it for one object type) is
 * the table and the number of the row in its ROWID.  The functions in this file
 * read and change that row with ordinary queries, so they need the privileges
 * of the user, and row-level security applies.
 *
 * In a view, the owner needs the privileges.  The functions for that have
 * another argument, which setRuleCheckAsUser() adds.  The query gets this user
 * in checkAsUser, like the query of the view.
 *
 * The names in a query for a reference must have the same meaning for everybody.
 * So the query that reads the object isn't made of a text, and the names in the
 * other ones are qualified.
 *
 * Portions Copyright (c) 2026, IvorySQL Global Development Team
 *
 * src/backend/utils/adt/ora_ref.c
 *
 *-------------------------------------------------------------------------
 */
#include "postgres.h"

#include "access/htup_details.h"
#include "access/relation.h"
#include "access/sysattr.h"
#include "access/xact.h"
#include "catalog/namespace.h"
#include "catalog/pg_class.h"
#include "catalog/pg_operator.h"
#include "catalog/pg_type.h"
#include "executor/executor.h"
#include "executor/spi.h"
#include "funcapi.h"
#include "miscadmin.h"
#include "nodes/makefuncs.h"
#include "nodes/nodeFuncs.h"
#include "parser/analyze.h"
#include "parser/parse_relation.h"
#include "rewrite/rewriteHandler.h"
#include "tcop/tcopprot.h"
#include "utils/acl.h"
#include "utils/builtins.h"
#include "utils/fmgrprotos.h"
#include "utils/lsyscache.h"
#include "utils/memutils.h"
#include "utils/plancache.h"
#include "utils/rel.h"
#include "utils/snapmgr.h"
#include "utils/syscache.h"
#include "utils/typcache.h"

/* The plan made for the last reference, which the next rows can use, too */
typedef struct RefPlan
{
	/* to read or lock the object */
	CachedPlanSource *source;
	Oid			relid;
	Oid			userid;
	bool		lock;
	TupleDesc	desc;

	/* to change it */
	char	   *sql;
	SPIPlanPtr	plan;

	MemoryContextCallback callback;
} RefPlan;

/* This gets the object from the query */
typedef struct RefReceiver
{
	DestReceiver pub;
	MemoryContext context;		/* for the object */
	bool		found;
	HeapTupleHeader object;
} RefReceiver;

static void
free_ref_plan(void *arg)
{
	RefPlan    *cache = (RefPlan *) arg;

	if (cache->source != NULL)
		DropCachedPlan(cache->source);
	cache->source = NULL;
	if (cache->plan != NULL)
		SPI_freeplan(cache->plan);
	cache->plan = NULL;
}

/* Get the plan of an earlier call.  It is empty in the first one. */
static RefPlan *
get_ref_plan(FunctionCallInfo fcinfo)
{
	RefPlan    *cache = (RefPlan *) fcinfo->flinfo->fn_extra;

	if (cache == NULL)
	{
		MemoryContext fn_mcxt = fcinfo->flinfo->fn_mcxt;

		cache = MemoryContextAllocZero(fn_mcxt, sizeof(RefPlan));
		cache->callback.func = free_ref_plan;
		cache->callback.arg = cache;
		MemoryContextRegisterResetCallback(fn_mcxt, &cache->callback);
		fcinfo->flinfo->fn_extra = cache;
	}
	return cache;
}

/*
 * Check that the first argument is a reference.  Everybody can call these
 * functions, and anyelement accepts all types.
 */
static void
check_ref_argument(FunctionCallInfo fcinfo, const char *what)
{
	Oid			reftype = get_fn_expr_argtype(fcinfo->flinfo, 0);
	Oid			basetype;

	basetype = GetSysCacheOid2(TYPENAMENSP, Anum_pg_type_oid,
							   CStringGetDatum("object_ref"),
							   ObjectIdGetDatum(get_namespace_oid("sys", false)));
	if (!OidIsValid(reftype) || !OidIsValid(basetype) ||
		getBaseType(reftype) != basetype)
		ereport(ERROR,
				(errcode(ERRCODE_DATATYPE_MISMATCH),
				 errmsg("%s requires an object reference", what)));
}

/* The same for the argument with an object.  Returns its type. */
static Oid
check_object_argument(FunctionCallInfo fcinfo, int argno, const char *what)
{
	Oid			objtype = get_fn_expr_argtype(fcinfo->flinfo, argno);

	if (!OidIsValid(objtype) || !get_typisobject(objtype))
		ereport(ERROR,
				(errcode(ERRCODE_WRONG_OBJECT_TYPE),
				 errmsg("%s requires an Oracle object type", what)));
	return objtype;
}

/*
 * Get the table and the number of the row from the reference in the first
 * argument.  Returns false if it is null.
 */
static bool
get_ref(FunctionCallInfo fcinfo, Oid *tableid, int64 *rowno)
{
	HeapTupleHeader ref;
	HeapTupleData tuple;
	TupleDesc	desc;
	Datum		table;
	Datum		row;
	bool		tablenull;
	bool		rownull;

	if (PG_ARGISNULL(0))
		return false;

	ref = PG_GETARG_HEAPTUPLEHEADER(0);
	desc = lookup_rowtype_tupdesc(HeapTupleHeaderGetTypeId(ref),
								  HeapTupleHeaderGetTypMod(ref));
	if (desc->natts != 2 ||
		TupleDescAttr(desc, 0)->atttypid != REGCLASSOID ||
		TupleDescAttr(desc, 1)->atttypid != INT8OID)
		ereport(ERROR,
				(errcode(ERRCODE_DATATYPE_MISMATCH),
				 errmsg("invalid object reference representation")));
	tuple.t_len = HeapTupleHeaderGetDatumLength(ref);
	tuple.t_data = ref;
	tuple.t_tableOid = InvalidOid;
	table = heap_getattr(&tuple, 1, desc, &tablenull);
	row = heap_getattr(&tuple, 2, desc, &rownull);
	ReleaseTupleDesc(desc);
	if (tablenull || rownull)
		return false;
	*tableid = DatumGetObjectId(table);
	*rowno = DatumGetInt64(row);
	return true;
}

/*
 * Open the table of the reference in the first argument and get the number of
 * the row.
 *
 * Returns NULL for a null reference, and if there is no such table of objects.
 */
static Relation
open_ref_table(FunctionCallInfo fcinfo, LOCKMODE lockmode, int64 *rowno)
{
	Oid			tableid;
	Relation	relation;

	if (!get_ref(fcinfo, &tableid, rowno))
		return NULL;
	relation = try_relation_open(tableid, lockmode);
	if (relation == NULL)
		return NULL;
	if (!OidIsValid(relation->rd_rel->reloftype) ||
		!relation->rd_rel->relhasrowid ||
		relation->rd_rel->relkind != RELKIND_RELATION)
	{
		relation_close(relation, lockmode);
		return NULL;
	}
	return relation;
}

/* The caller wants an object of this type; the reference can have any */
static void
check_object_type(Relation relation, Oid objtype)
{
	if (relation->rd_rel->reloftype != objtype)
		ereport(ERROR,
				(errcode(ERRCODE_DATATYPE_MISMATCH),
				 errmsg("the reference is to an object of type %s, not %s",
						format_type_be(relation->rd_rel->reloftype),
						format_type_be(objtype))));
}

/* The name of the table, for a query */
static const char *
ref_table_name(Relation relation)
{
	return quote_qualified_identifier(get_namespace_name(RelationGetNamespace(relation)),
									  RelationGetRelationName(relation));
}

static bool
ref_receive(TupleTableSlot *slot, DestReceiver *self)
{
	RefReceiver *receiver = (RefReceiver *) self;

	receiver->found = true;
	if (slot->tts_tupleDescriptor->natts > 0)
	{
		bool		isnull;
		Datum		object = slot_getattr(slot, 1, &isnull);

		if (!isnull)
		{
			MemoryContext oldcontext = MemoryContextSwitchTo(receiver->context);

			receiver->object = DatumGetHeapTupleHeaderCopy(object);
			MemoryContextSwitchTo(oldcontext);
		}
	}
	return true;
}

static void
ref_receiver_startup(DestReceiver *self, int operation, TupleDesc typeinfo)
{
}

static void
ref_receiver_end(DestReceiver *self)
{
}

/*
 * Make the query
 *		SELECT VALUE(t) FROM table t WHERE t.rowid = $1 [FOR UPDATE]
 * without the SELECT list if the object isn't wanted.  If userid is valid, this
 * user needs the privileges.
 */
static Query *
make_ref_query(Relation relation, bool want_object, bool lock, Oid userid)
{
	ParseState *pstate = make_parsestate(NULL);
	Query	   *query = makeNode(Query);
	ParseNamespaceItem *nsitem;
	Var		   *row;
	Var		   *rowid;
	Param	   *param;
	Expr	   *qual;

	nsitem = addRangeTableEntryForRelation(pstate, relation,
										   lock ? RowShareLock : AccessShareLock,
										   NULL, false, true);
	addNSItemToQuery(pstate, nsitem, true, false, false);

	rowid = makeVar(nsitem->p_rtindex, RowIdAttributeNumber, ROWIDOID, -1,
					InvalidOid, 0);
	markVarForSelectPriv(pstate, rowid);
	param = makeNode(Param);
	param->paramkind = PARAM_EXTERN;
	param->paramid = 1;
	param->paramtype = ROWIDOID;
	param->paramtypmod = -1;
	param->location = -1;
	qual = make_opclause(RowIdEqualOperator, BOOLOID, false, (Expr *) rowid,
						 (Expr *) param, InvalidOid, InvalidOid);
	set_opfuncid((OpExpr *) qual);

	if (want_object)
	{
		ConvertRowtypeExpr *object = makeNode(ConvertRowtypeExpr);

		row = makeWholeRowVar(nsitem->p_rte, nsitem->p_rtindex, 0, false);
		markVarForSelectPriv(pstate, row);
		object->arg = (Expr *) row;
		object->resulttype = RelationGetForm(relation)->reloftype;
		object->convertformat = COERCE_EXPLICIT_CAST;
		object->location = -1;
		query->targetList = list_make1(makeTargetEntry((Expr *) object, 1,
													   pstrdup("value"), false));
	}

	query->commandType = CMD_SELECT;
	query->querySource = QSRC_ORIGINAL;
	query->canSetTag = true;
	query->rtable = pstate->p_rtable;
	query->rteperminfos = pstate->p_rteperminfos;
	query->jointree = makeFromExpr(pstate->p_joinlist, (Node *) qual);
	if (lock)
	{
		nsitem->p_perminfo->requiredPerms |= ACL_SELECT_FOR_UPDATE;
		applyLockingClause(query, nsitem->p_rtindex, LCS_FORUPDATE,
						   LockWaitBlock, 0, false);
	}
	nsitem->p_perminfo->checkAsUser = userid;
	free_parsestate(pstate);
	return query;
}

/*
 * Look for the row that a reference to this table means, and return whether it
 * exists.  Also return the object, if that is wanted.
 *
 * It is the current value of the row, a typed composite, not a copy cached in
 * the reference.
 */
static bool
read_object(FunctionCallInfo fcinfo, Relation relation, int64 rowno,
			bool lock, Oid userid, HeapTupleHeader *object)
{
	RefPlan    *cache = get_ref_plan(fcinfo);
	Oid			paramtype = ROWIDOID;
	RefReceiver receiver = {{ref_receive, ref_receiver_startup,
	ref_receiver_end, ref_receiver_end, DestNone}};
	ParamListInfo params;
	CachedPlan *plan;
	QueryDesc  *querydesc;
	bool		pushed = false;

	if (cache->source == NULL || cache->relid != RelationGetRelid(relation) ||
		cache->userid != userid || cache->lock != lock ||
		!equalTupleDescs(cache->desc, RelationGetDescr(relation)))
	{
		Query	   *query = make_ref_query(relation, object != NULL, lock, userid);
		CachedPlanSource *source;
		MemoryContext oldcontext;

		free_ref_plan(cache);
		source = CreateCachedPlanForQuery(query, "object of a reference",
										  CMDTAG_SELECT);
		AcquireRewriteLocks(query, true, false);
		CompleteCachedPlan(source, pg_rewrite_query(query), NULL,
						   &paramtype, NULL, 1, NULL, NULL,
						   CURSOR_OPT_GENERIC_PLAN, true);
		SaveCachedPlan(source);
		cache->source = source;
		cache->relid = RelationGetRelid(relation);
		cache->userid = userid;
		cache->lock = lock;
		if (cache->desc != NULL)
			FreeTupleDesc(cache->desc);
		cache->desc = NULL;
		oldcontext = MemoryContextSwitchTo(fcinfo->flinfo->fn_mcxt);
		cache->desc = CreateTupleDescCopyConstr(RelationGetDescr(relation));
		MemoryContextSwitchTo(oldcontext);
	}

	params = makeParamList(1);
	params->params[0].value = DirectFunctionCall2(make_stored_rowid,
												  ObjectIdGetDatum(RelationGetRelid(relation)),
												  Int64GetDatum(rowno));
	params->params[0].isnull = false;
	params->params[0].pflags = PARAM_FLAG_CONST;
	params->params[0].ptype = ROWIDOID;

	/* A lock is for the newest version, which the snapshot has to show */
	if (lock)
		CommandCounterIncrement();
	if (lock || !ActiveSnapshotSet())
	{
		PushActiveSnapshot(GetTransactionSnapshot());
		pushed = true;
	}

	receiver.context = CurrentMemoryContext;
	plan = GetCachedPlan(cache->source, params, CurrentResourceOwner, NULL);
	querydesc = CreateQueryDesc(linitial_node(PlannedStmt, plan->stmt_list),
								cache->source->query_string,
								GetActiveSnapshot(), InvalidSnapshot,
								(DestReceiver *) &receiver, params, NULL, 0);
	ExecutorStart(querydesc, 0);
	ExecutorRun(querydesc, ForwardScanDirection, 0);
	ExecutorFinish(querydesc);
	ExecutorEnd(querydesc);
	FreeQueryDesc(querydesc);
	ReleaseCachedPlan(plan, CurrentResourceOwner);
	if (pushed)
		PopActiveSnapshot();

	if (object != NULL)
		*object = receiver.object;
	return receiver.found;
}

/*
 * Execute a command that changes the row with the number rowno.  $1 is its
 * ROWID, and $2 is the object in the second argument of the function, if objtype
 * is valid.  Returns false if there is no such row.
 */
static bool
change_object(FunctionCallInfo fcinfo, Relation relation, int64 rowno,
			  const char *sql, Oid objtype, int expected)
{
	RefPlan    *cache = get_ref_plan(fcinfo);
	Oid			argtypes[2] = {ROWIDOID, objtype};
	Datum		values[2];
	int			nargs = 1;
	bool		found;

	values[0] = DirectFunctionCall2(make_stored_rowid,
									ObjectIdGetDatum(RelationGetRelid(relation)),
									Int64GetDatum(rowno));
	if (OidIsValid(objtype))
		values[nargs++] = PG_GETARG_DATUM(1);

	if (SPI_connect() != SPI_OK_CONNECT)
		elog(ERROR, "SPI_connect failed for an object reference");
	if (cache->plan == NULL || strcmp(cache->sql, sql) != 0)
	{
		SPIPlanPtr	plan = SPI_prepare(sql, nargs, argtypes);

		if (plan == NULL || SPI_keepplan(plan) != 0)
			elog(ERROR, "could not prepare the query for an object reference");
		free_ref_plan(cache);
		if (cache->sql != NULL)
			pfree(cache->sql);
		cache->sql = NULL;
		cache->plan = plan;
		cache->sql = MemoryContextStrdup(fcinfo->flinfo->fn_mcxt, sql);
	}
	if (SPI_execute_plan(cache->plan, values, NULL, false, 0) != expected)
		elog(ERROR, "could not execute the query for an object reference");
	found = SPI_processed > 0;
	SPI_finish();
	return found;
}

/*
 * Get the object that the first argument refers to.  Returns NULL if there is
 * none.
 */
static HeapTupleHeader
fetch_object(FunctionCallInfo fcinfo, Oid objtype, bool lock, Oid userid)
{
	LOCKMODE	lockmode = lock ? RowShareLock : AccessShareLock;
	Relation	relation;
	int64		rowno;
	HeapTupleHeader object;

	relation = open_ref_table(fcinfo, lockmode, &rowno);
	if (relation == NULL)
		return NULL;
	check_object_type(relation, objtype);
	(void) read_object(fcinfo, relation, rowno, lock, userid, &object);
	relation_close(relation, lock ? NoLock : lockmode);
	return object;
}

static void
null_object_error(void)
{
	ereport(ERROR,
			(errcode(ERRCODE_NULL_VALUE_NOT_ALLOWED),
			 errmsg("ORA-22805: cannot insert NULL object into object tables or nested tables")));
}

/*
 * INSERT or UPDATE stores an object as a row of an object table.  Return it if
 * it isn't null.  Its attributes can all be null.
 */
Datum
ora_row_object(PG_FUNCTION_ARGS)
{
	if (PG_ARGISNULL(0))
		null_object_error();
	PG_RETURN_DATUM(PG_GETARG_DATUM(0));
}

/*
 * UTL_REF can't read the object, because the reference is null or dangling.
 * Oracle has different errors for that.
 */
static void
object_not_found(FunctionCallInfo fcinfo)
{
	if (PG_ARGISNULL(0))
		ereport(ERROR,
				(errcode(ERRCODE_NO_DATA_FOUND),
				 errmsg("no data found"),
				 errdetail("The object reference is null.")));
	ereport(ERROR,
			(errcode(ERRCODE_OBJECT_NOT_IN_PREREQUISITE_STATE),
			 errmsg("ORA-21700: object does not exist or is marked for delete")));
}

/*
 * DEREF(reference), with a null of the type of the object
 */
Datum
ora_deref_internal(PG_FUNCTION_ARGS)
{
	HeapTupleHeader object;
	Oid			objtype;
	Oid			userid = InvalidOid;

	check_ref_argument(fcinfo, "DEREF");
	objtype = check_object_argument(fcinfo, 1, "DEREF");
	if (PG_NARGS() > 2)
		userid = DatumGetObjectId(PG_GETARG_DATUM(2));
	object = fetch_object(fcinfo, objtype, false, userid);
	if (object == NULL)
		PG_RETURN_NULL();
	PG_RETURN_HEAPTUPLEHEADER(object);
}

/*
 * reference IS DANGLING
 *
 * This is true if the object doesn't exist or if the user must not read it, and
 * null for a null reference.
 */
Datum
ora_ref_is_dangling(PG_FUNCTION_ARGS)
{
	Oid			userid = InvalidOid;
	Relation	relation;
	int64		rowno;
	bool		found = false;

	check_ref_argument(fcinfo, "IS DANGLING");
	if (PG_ARGISNULL(0))
		PG_RETURN_NULL();
	if (PG_NARGS() > 1)
		userid = DatumGetObjectId(PG_GETARG_DATUM(1));
	relation = open_ref_table(fcinfo, AccessShareLock, &rowno);
	if (relation == NULL)
		PG_RETURN_BOOL(true);
	if (pg_class_aclcheck(RelationGetRelid(relation),
						  OidIsValid(userid) ? userid : GetUserId(),
						  ACL_SELECT) == ACLCHECK_OK)
		found = read_object(fcinfo, relation, rowno, false, userid, NULL);
	relation_close(relation, AccessShareLock);
	PG_RETURN_BOOL(!found);
}

/*
 * Does the reference point to this table?  This is the CHECK constraint for
 * SCOPE.
 */
Datum
ora_ref_in_scope(PG_FUNCTION_ARGS)
{
	Oid			tableid;
	int64		rowno;

	check_ref_argument(fcinfo, "SCOPE");
	if (!get_ref(fcinfo, &tableid, &rowno))
		PG_RETURN_NULL();
	PG_RETURN_BOOL(tableid == PG_GETARG_OID(1));
}

/*
 * UTL_REF.SELECT_OBJECT, and LOCK_OBJECT with an object if the third argument
 * is true
 */
Datum
ora_ref_select(PG_FUNCTION_ARGS)
{
	HeapTupleHeader object;
	Oid			objtype;

	check_ref_argument(fcinfo, "UTL_REF");
	objtype = check_object_argument(fcinfo, 1, "UTL_REF");
	object = fetch_object(fcinfo, objtype, PG_GETARG_BOOL(2), InvalidOid);
	if (object == NULL)
		object_not_found(fcinfo);
	PG_RETURN_HEAPTUPLEHEADER(object);
}

/*
 * UTL_REF.LOCK_OBJECT
 */
Datum
ora_ref_lock(PG_FUNCTION_ARGS)
{
	Relation	relation;
	int64		rowno;

	check_ref_argument(fcinfo, "UTL_REF");
	relation = open_ref_table(fcinfo, RowShareLock, &rowno);
	if (relation == NULL)
		object_not_found(fcinfo);
	if (!read_object(fcinfo, relation, rowno, true, InvalidOid, NULL))
		object_not_found(fcinfo);
	relation_close(relation, NoLock);
	PG_RETURN_VOID();
}

/*
 * UTL_REF.UPDATE_OBJECT, which does nothing for a null reference
 */
Datum
ora_ref_update(PG_FUNCTION_ARGS)
{
	Relation	relation;
	TupleDesc	desc;
	Oid			objtype;
	int64		rowno;
	StringInfoData sql;
	const char *sep = "";

	check_ref_argument(fcinfo, "UTL_REF");
	objtype = check_object_argument(fcinfo, 1, "UTL_REF");
	if (PG_ARGISNULL(0))
		PG_RETURN_VOID();
	if (PG_ARGISNULL(1))
		null_object_error();
	relation = open_ref_table(fcinfo, RowExclusiveLock, &rowno);
	if (relation == NULL)
		ereport(ERROR,
				(errcode(ERRCODE_OBJECT_NOT_IN_PREREQUISITE_STATE),
				 errmsg("ORA-22884: object modification failed")));
	check_object_type(relation, objtype);

	initStringInfo(&sql);
	appendStringInfo(&sql, "UPDATE %s AS t SET ", ref_table_name(relation));
	desc = RelationGetDescr(relation);
	for (int i = 0; i < desc->natts; i++)
	{
		Form_pg_attribute att = TupleDescAttr(desc, i);
		const char *name = quote_identifier(NameStr(att->attname));

		if (att->attisdropped)
			continue;
		appendStringInfo(&sql, "%s%s = ($2).%s", sep, name, name);
		sep = ", ";
	}
	appendStringInfoString(&sql, " WHERE t.rowid OPERATOR(pg_catalog.=) $1");
	if (!change_object(fcinfo, relation, rowno, sql.data, objtype, SPI_OK_UPDATE))
		ereport(ERROR,
				(errcode(ERRCODE_OBJECT_NOT_IN_PREREQUISITE_STATE),
				 errmsg("ORA-22884: object modification failed")));
	relation_close(relation, NoLock);
	PG_RETURN_VOID();
}

/*
 * UTL_REF.DELETE_OBJECT, which does nothing for a null reference
 */
Datum
ora_ref_delete(PG_FUNCTION_ARGS)
{
	Relation	relation;
	int64		rowno;
	char	   *sql;

	check_ref_argument(fcinfo, "UTL_REF");
	if (PG_ARGISNULL(0))
		PG_RETURN_VOID();
	relation = open_ref_table(fcinfo, RowExclusiveLock, &rowno);
	if (relation == NULL)
		ereport(ERROR,
				(errcode(ERRCODE_OBJECT_NOT_IN_PREREQUISITE_STATE),
				 errmsg("ORA-22883: object deletion failed")));
	sql = psprintf("DELETE FROM %s AS t WHERE t.rowid OPERATOR(pg_catalog.=) $1",
				   ref_table_name(relation));
	if (!change_object(fcinfo, relation, rowno, sql, InvalidOid, SPI_OK_DELETE))
		ereport(ERROR,
				(errcode(ERRCODE_OBJECT_NOT_IN_PREREQUISITE_STATE),
				 errmsg("ORA-22883: object deletion failed")));
	relation_close(relation, NoLock);
	PG_RETURN_VOID();
}
