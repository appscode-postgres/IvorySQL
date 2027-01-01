/*-------------------------------------------------------------------------
 *
 * ora_system_trigger.c
 *	  Oracle's triggers ON SCHEMA and ON DATABASE.
 *
 * These fire for DDL commands.  They have a catalog of their own, and are
 * independent of PostgreSQL's event triggers: BEFORE triggers fire before
 * those for ddl_command_start, and AFTER triggers after those for
 * ddl_command_end.  Like for a table trigger, a hidden PL/iSQL function holds
 * the body; see ora_trigger.c.
 *
 * Whose code runs with whose rights?  The body always has the rights of the
 * owner of the trigger.
 *
 * - Only a superuser can have a trigger ON DATABASE, which fires for everybody.
 *
 * - A trigger ON SCHEMA belongs to the owner of the schema, and fires for what
 *	 this role does, in any schema.  If the schema gets another owner, the
 *	 trigger still belongs to the old one and doesn't fire any more, since the
 *	 new owner didn't write it.
 *
 * To make sure that nobody is locked out by a trigger, these never fire for
 * commands on such triggers, nor in single-user mode, and a superuser can turn
 * them off with the parameter event_triggers.
 *
 * Portions Copyright (c) 2023-2026, IvorySQL Global Development Team
 *
 * IDENTIFICATION
 *	  src/backend/commands/ora_system_trigger.c
 *
 *-------------------------------------------------------------------------
 */
#include "postgres.h"

#include "access/genam.h"
#include "access/htup_details.h"
#include "access/table.h"
#include "access/xact.h"
#include "catalog/catalog.h"
#include "catalog/dependency.h"
#include "catalog/indexing.h"
#include "catalog/namespace.h"
#include "catalog/objectaccess.h"
#include "catalog/pg_authid.h"
#include "catalog/pg_class.h"
#include "catalog/pg_database.h"
#include "catalog/pg_language.h"
#include "catalog/pg_namespace.h"
#include "catalog/pg_package.h"
#include "catalog/pg_proc.h"
#include "catalog/pg_system_trigger.h"
#include "catalog/pg_trigger.h"
#include "catalog/pg_type.h"
#include "commands/defrem.h"
#include "commands/event_trigger.h"
#include "commands/extension.h"
#include "commands/ora_system_trigger.h"
#include "commands/ora_trigger.h"
#include "commands/packagecmds.h"
#include "commands/proclang.h"
#include "commands/trigger.h"
#include "executor/executor.h"
#include "executor/spi.h"
#include "jit/jit.h"
#include "miscadmin.h"
#include "nodes/makefuncs.h"
#include "nodes/queryjumble.h"
#include "parser/parse_clause.h"
#include "parser/parse_collate.h"
#include "parser/parse_func.h"
#include "parser/parse_type.h"
#include "pgstat.h"
#include "replication/slot.h"
#include "replication/walsender.h"
#include "storage/proc.h"
#include "tcop/utility.h"
#include "utils/acl.h"
#include "utils/builtins.h"
#include "utils/catcache.h"
#include "utils/guc.h"
#include "utils/inval.h"
#include "utils/lsyscache.h"
#include "utils/memutils.h"
#include "utils/ora_compatible.h"
#include "utils/portal.h"
#include "utils/rel.h"
#include "utils/snapmgr.h"
#include "utils/syscache.h"
#include "utils/timeout.h"

/* The same limit as for recursive SQL in Oracle */
#define MAX_SYSTEM_TRIGGER_DEPTH	50

/* An entry of the list of all enabled triggers */
typedef struct SystemTriggerItem
{
	Oid			oid;
	Oid			owner;
	Oid			schema;
	int			events;
	bool		before;
} SystemTriggerItem;

/* An object that a command names */
typedef struct DDLObject
{
	ObjectType	kind;
	RangeVar   *relation;		/* for relations and what belongs to them */
	Node	   *object;			/* for others, as get_object_address() takes it */
	const char *name;
	bool		is_new;			/* does the command create it? */
	/* set by resolve_object */
	Oid			namespace;
	Oid			owner;
} DDLObject;

/* A command between its BEFORE and its AFTER triggers */
struct OraDDLEvent
{
	MemoryContext cxt;
	OraSystemEvent event;
	CommandTag	tag;
	List	   *objects;		/* DDLObject, or NIL if it has no name */
	List	   *triggers;		/* SystemTriggerItem */
};

const OraSystemEvent *ora_system_event = NULL;

static MemoryContext system_trigger_cxt = NULL;
static List *system_triggers = NIL;
static bool system_triggers_valid = false;
static int	system_trigger_depth = 0;
static Node *skipped_stmt = NULL;
static bool in_internal_sql = false;

static Oid	get_schema_owner(Oid nspoid);
static Oid	get_real_owner(Oid owner);
static void report_inactive_trigger(const char *trigname, Oid nspoid);
static const char *get_object_type_name(ObjectType objtype);
static Node *transform_when(CreateSystemTrigStmt *stmt, const char *queryString);
static void alter_system_trigger(Oid trigoid, OraTrigAction action,
								 const char *newname, Oid newowner,
								 DropBehavior behavior);
static void update_system_trigger(Oid trigoid, const char *newname,
								  Oid newowner, const bool *enabled);
static void load_system_triggers(void);
static bool trigger_matches(SystemTriggerItem *item, int event, Oid roleid);
static int	classify_command(Node *stmt, const char *text, CommandTag tag,
							 const char **sysevent, const char **objtype);
static List *get_ddl_objects(Node *stmt, const char **objtype);
static void resolve_object(DDLObject *object);
static char *get_command_text(PlannedStmt *pstmt, const char *queryString);
static bool can_contain_password(Node *stmt);
static void fire_ddl_triggers(OraDDLEvent *ddl, bool before);
static void run_system_trigger(Oid trigoid, const OraSystemEvent *event,
							   CommandTag tag, Oid roleid, bool keep_settings);


/* ----------------------------------------------------------------
 *		CREATE, ALTER and DROP TRIGGER
 * ----------------------------------------------------------------
 */

/*
 * Get the owner of a schema, or InvalidOid if it doesn't exist.
 */
static Oid
get_schema_owner(Oid nspoid)
{
	HeapTuple	tuple;
	Oid			owner;

	tuple = SearchSysCache1(NAMESPACEOID, ObjectIdGetDatum(nspoid));
	if (!HeapTupleIsValid(tuple))
		return InvalidOid;
	owner = ((Form_pg_namespace) GETSTRUCT(tuple))->nspowner;
	ReleaseSysCache(tuple);

	return get_real_owner(owner);
}

/*
 * The schema public usually belongs to pg_database_owner.  Nobody can become
 * that role, which stands for the owner of the database.
 */
static Oid
get_real_owner(Oid owner)
{
	if (owner == ROLE_PG_DATABASE_OWNER)
	{
		HeapTuple	tuple = SearchSysCache1(DATABASEOID,
											ObjectIdGetDatum(MyDatabaseId));

		if (!HeapTupleIsValid(tuple))
			elog(ERROR, "cache lookup failed for database %u", MyDatabaseId);
		owner = ((Form_pg_database) GETSTRUCT(tuple))->datdba;
		ReleaseSysCache(tuple);
	}
	return owner;
}

/*
 * Execute CREATE TRIGGER ... ON SCHEMA or ON DATABASE.
 */
ObjectAddress
CreateSystemTrigger(CreateSystemTrigStmt *stmt, const char *queryString)
{
	char	   *trigname;
	Oid			nspoid;
	Oid			schema = InvalidOid;
	Oid			owner = GetUserId();
	Oid			trigoid;
	Oid			funcoid = InvalidOid;
	AclResult	aclresult;
	Node	   *when = NULL;
	Relation	rel;
	HeapTuple	oldtuple;
	HeapTuple	tuple;
	NameData	namedata;
	Datum		values[Natts_pg_system_trigger] = {0};
	bool		nulls[Natts_pg_system_trigger] = {0};
	ObjectAddress myself;
	ObjectAddress referenced;

	/* pg_dump has no way to add it to the extension again */
	if (creating_extension)
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("triggers ON SCHEMA or ON DATABASE cannot be part of an extension")));

	nspoid = QualifiedNameGetCreationNamespace(stmt->trigname, &trigname);
	if (isAnyTempNamespace(nspoid))
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_SCHEMA_NAME),
				 errmsg("cannot create a trigger ON SCHEMA or ON DATABASE in a temporary schema")));
	aclresult = object_aclcheck(NamespaceRelationId, nspoid, GetUserId(),
								ACL_CREATE);
	if (aclresult != ACLCHECK_OK)
		aclcheck_error(aclresult, OBJECT_SCHEMA, get_namespace_name(nspoid));

	if (stmt->ondatabase)
	{
		if (!superuser())
			ereport(ERROR,
					(errcode(ERRCODE_INSUFFICIENT_PRIVILEGE),
					 errmsg("permission denied to create trigger \"%s\" ON DATABASE",
							trigname),
					 errhint("Must be superuser to create a trigger ON DATABASE.")));
	}
	else
	{
		if (stmt->schemaname != NULL)
			schema = LookupExplicitNamespace(stmt->schemaname, false);
		else
		{
			List	   *search_path = fetch_search_path(false);

			if (search_path == NIL)
				ereport(ERROR,
						(errcode(ERRCODE_UNDEFINED_SCHEMA),
						 errmsg("no schema has been selected for ON SCHEMA")));
			schema = linitial_oid(search_path);
		}
		if (isAnyTempNamespace(schema) || IsCatalogNamespace(schema) ||
			schema == PG_SYS_NAMESPACE)
			ereport(ERROR,
					(errcode(ERRCODE_INVALID_SCHEMA_NAME),
					 errmsg("cannot create a trigger on schema \"%s\"",
							get_namespace_name(schema)),
					 errdetail("System schemas and temporary schemas have no triggers.")));

		/*
		 * The body will run as the owner of the schema.  Creating it takes the
		 * same rights as creating a function for that owner.
		 */
		if (!object_ownercheck(NamespaceRelationId, schema, GetUserId()))
			aclcheck_error(ACLCHECK_NOT_OWNER, OBJECT_SCHEMA,
						   get_namespace_name(schema));
		owner = get_schema_owner(schema);
		check_can_set_role(GetUserId(), owner);
	}

	aclresult = object_aclcheck(LanguageRelationId, LANG_PLISQL_OID,
								GetUserId(), ACL_USAGE);
	if (aclresult != ACLCHECK_OK)
		aclcheck_error(aclresult, OBJECT_LANGUAGE, "plisql");

	rel = table_open(SystemTriggerRelationId, RowExclusiveLock);

	oldtuple = SearchSysCache2(SYSTEMTRIGGERNAMENSP,
							   CStringGetDatum(trigname),
							   ObjectIdGetDatum(nspoid));
	if (HeapTupleIsValid(oldtuple))
	{
		Form_pg_system_trigger form = (Form_pg_system_trigger) GETSTRUCT(oldtuple);

		if (!stmt->replace)
			ereport(ERROR,
					(errcode(ERRCODE_DUPLICATE_OBJECT),
					 errmsg("trigger \"%s\" already exists in schema \"%s\"",
							trigname, get_namespace_name(nspoid))));
		if (!object_ownercheck(SystemTriggerRelationId, form->oid, GetUserId()))
			aclcheck_error(ACLCHECK_NOT_OWNER, OBJECT_SYSTEM_TRIGGER, trigname);
		trigoid = form->oid;
		funcoid = form->stgfoid;
	}
	else
	{
		/* In Oracle, all triggers of a schema have different names */
		if (SchemaHasTableTrigger(nspoid, trigname))
			ereport(ERROR,
					(errcode(ERRCODE_DUPLICATE_OBJECT),
					 errmsg("trigger \"%s\" already exists for a table in schema \"%s\"",
							trigname, get_namespace_name(nspoid))));
		trigoid = GetNewOidWithIndex(rel, SystemTriggerOidIndexId,
									 Anum_pg_system_trigger_oid);
	}

	if (stmt->whenClause != NULL)
		when = transform_when(stmt, queryString);

	funcoid = CreateTriggerBodyFunction(trigname, nspoid, owner, funcoid,
										EVENT_TRIGGEROID, stmt->body,
										SYSTEM_TRIGGER_MARK);

	namestrcpy(&namedata, trigname);
	values[Anum_pg_system_trigger_oid - 1] = ObjectIdGetDatum(trigoid);
	values[Anum_pg_system_trigger_stgname - 1] = NameGetDatum(&namedata);
	values[Anum_pg_system_trigger_stgnamespace - 1] = ObjectIdGetDatum(nspoid);
	values[Anum_pg_system_trigger_stgowner - 1] = ObjectIdGetDatum(owner);
	values[Anum_pg_system_trigger_stgfoid - 1] = ObjectIdGetDatum(funcoid);
	values[Anum_pg_system_trigger_stgschema - 1] = ObjectIdGetDatum(schema);
	values[Anum_pg_system_trigger_stgevents - 1] = Int32GetDatum(stmt->events);
	values[Anum_pg_system_trigger_stgbefore - 1] = BoolGetDatum(stmt->before);
	values[Anum_pg_system_trigger_stgenabled - 1] = BoolGetDatum(!stmt->disabled);
	if (when != NULL)
		values[Anum_pg_system_trigger_stgqual - 1] =
			CStringGetTextDatum(nodeToString(when));
	else
		nulls[Anum_pg_system_trigger_stgqual - 1] = true;

	tuple = heap_form_tuple(RelationGetDescr(rel), values, nulls);
	if (HeapTupleIsValid(oldtuple))
	{
		CatalogTupleUpdate(rel, &oldtuple->t_self, tuple);
		ReleaseSysCache(oldtuple);
		deleteDependencyRecordsFor(SystemTriggerRelationId, trigoid, true);
		deleteSharedDependencyRecordsFor(SystemTriggerRelationId, trigoid, 0);
	}
	else
		CatalogTupleInsert(rel, tuple);

	ObjectAddressSet(myself, SystemTriggerRelationId, trigoid);
	recordDependencyOnOwner(SystemTriggerRelationId, trigoid, owner);
	ObjectAddressSet(referenced, NamespaceRelationId, nspoid);
	recordDependencyOn(&myself, &referenced, DEPENDENCY_NORMAL);
	if (OidIsValid(schema) && schema != nspoid)
	{
		/* like a trigger and its table */
		ObjectAddressSet(referenced, NamespaceRelationId, schema);
		recordDependencyOn(&myself, &referenced, DEPENDENCY_AUTO);
	}
	if (when != NULL)
		recordDependencyOnExpr(&myself, when, NIL, DEPENDENCY_NORMAL);

	ObjectAddressSet(referenced, ProcedureRelationId, funcoid);
	deleteDependencyRecordsForClass(ProcedureRelationId, funcoid,
									SystemTriggerRelationId, DEPENDENCY_INTERNAL);
	recordDependencyOn(&referenced, &myself, DEPENDENCY_INTERNAL);

	InvokeObjectPostCreateHook(SystemTriggerRelationId, trigoid, 0);
	table_close(rel, RowExclusiveLock);
	CommandCounterIncrement();

	if (check_function_bodies)
		ValidateTriggerBodyFunction(funcoid, queryString, stmt->body_location);

	return myself;
}

/*
 * TRUNCATE is an event of tables, and of schemas and databases.  The parser
 * can't know whether "AFTER TRUNCATE ON schema" means a table with that name.
 * If there is none, return the statement for a trigger ON SCHEMA or ON
 * DATABASE, else NULL.
 */
CreateSystemTrigStmt *
GetSystemTriggerForTruncate(CreateTrigStmt *stmt)
{
	CreateSystemTrigStmt *result;
	bool		ondatabase = strcmp(stmt->relation->relname, "database") == 0;

	if (stmt->body == NULL || stmt->events != TRIGGER_TYPE_TRUNCATE ||
		stmt->row || stmt->transitionRels != NIL || stmt->follows != NIL ||
		stmt->precedes != NIL || TRIGGER_IS_COMPOUND(stmt->bodytype) ||
		(stmt->timing != TRIGGER_TYPE_BEFORE && stmt->timing != TRIGGER_TYPE_AFTER) ||
		(ondatabase ? stmt->relation->schemaname != NULL :
		 strcmp(stmt->relation->relname, "schema") != 0) ||
		stmt->relation->catalogname != NULL ||
		OidIsValid(RangeVarGetRelid(stmt->relation, NoLock, true)))
		return NULL;

	result = makeNode(CreateSystemTrigStmt);
	result->replace = stmt->replace;
	result->trigname = list_make1(makeString(stmt->trigname));
	if (stmt->trigschema != NULL)
		result->trigname = lcons(makeString(stmt->trigschema), result->trigname);
	result->before = (stmt->timing == TRIGGER_TYPE_BEFORE);
	result->events = SYSTEM_TRIGGER_TRUNCATE;
	result->ondatabase = ondatabase;
	result->schemaname = stmt->relation->schemaname;
	result->whenClause = stmt->whenClause;
	result->body = stmt->body;
	result->disabled = stmt->disabled;
	result->body_location = stmt->body_location;
	return result;
}

static Node *
transform_when(CreateSystemTrigStmt *stmt, const char *queryString)
{
	ParseState *pstate = make_parsestate(NULL);
	Node	   *result;

	pstate->p_sourcetext = queryString;
	result = transformWhereClause(pstate, copyObject(stmt->whenClause),
								  EXPR_KIND_TRIGGER_WHEN, "WHEN");
	assign_expr_collations(pstate, result);
	free_parsestate(pstate);

	return result;
}

/*
 * Execute ALTER TRIGGER or DROP TRIGGER for a trigger ON SCHEMA or ON DATABASE.
 */
ObjectAddress
AlterSystemTrigger(OraTrigStmt *stmt)
{
	Oid			relid;
	Oid			trigoid;
	ObjectAddress address;

	FindOraTrigger(stmt->trigname, false, &relid, &trigoid);
	alter_system_trigger(trigoid, stmt->action, stmt->newname,
						 OidIsValid(trigoid) && stmt->newowner != NULL ?
						 get_rolespec_oid(stmt->newowner, false) : InvalidOid,
						 stmt->behavior);
	ObjectAddressSet(address, SystemTriggerRelationId, trigoid);
	return address;
}

static void
alter_system_trigger(Oid trigoid, OraTrigAction action, const char *newname,
					 Oid newowner, DropBehavior behavior)
{
	HeapTuple	tuple;
	FormData_pg_system_trigger form;
	char	   *trigname;
	bool		enabled = (action == ORA_TRIG_ENABLE);

	tuple = SearchSysCache1(SYSTEMTRIGGEROID, ObjectIdGetDatum(trigoid));
	if (!HeapTupleIsValid(tuple))
		elog(ERROR, "cache lookup failed for system trigger %u", trigoid);
	memcpy(&form, GETSTRUCT(tuple), sizeof(form));
	ReleaseSysCache(tuple);
	trigname = NameStr(form.stgname);

	/* As for other objects, the owner of the schema can drop it, too */
	if (!object_ownercheck(SystemTriggerRelationId, trigoid, GetUserId()) &&
		!(action == ORA_TRIG_DROP &&
		  object_ownercheck(NamespaceRelationId, form.stgnamespace, GetUserId())))
		aclcheck_error(ACLCHECK_NOT_OWNER, OBJECT_SYSTEM_TRIGGER, trigname);

	switch (action)
	{
		case ORA_TRIG_ENABLE:
		case ORA_TRIG_DISABLE:
			update_system_trigger(trigoid, NULL, InvalidOid, &enabled);
			break;

		case ORA_TRIG_COMPILE:
			ValidateTriggerBodyFunction(form.stgfoid, NULL, -1);
			break;

		case ORA_TRIG_RENAME:
			if (SearchSysCacheExists2(SYSTEMTRIGGERNAMENSP,
									  CStringGetDatum(newname),
									  ObjectIdGetDatum(form.stgnamespace)) ||
				SchemaHasTableTrigger(form.stgnamespace, newname))
				ereport(ERROR,
						(errcode(ERRCODE_DUPLICATE_OBJECT),
						 errmsg("trigger \"%s\" already exists in schema \"%s\"",
								newname,
								get_namespace_name(form.stgnamespace))));
			update_system_trigger(trigoid, newname, InvalidOid, NULL);
			RenameTriggerBodyFunction(form.stgfoid, newname);
			break;

		case ORA_TRIG_OWNER:
			{
				/* This is for the restoration of dumps */
				if (newowner == form.stgowner)
					break;

				/* The new owner would run code that somebody else wrote */
				if (!superuser())
					ereport(ERROR,
							(errcode(ERRCODE_INSUFFICIENT_PRIVILEGE),
							 errmsg("permission denied to change owner of trigger \"%s\"",
									trigname),
							 errhint("Must be superuser to change the owner of a trigger ON SCHEMA or ON DATABASE.")));
				if (!OidIsValid(form.stgschema) && !superuser_arg(newowner))
					ereport(ERROR,
							(errcode(ERRCODE_INSUFFICIENT_PRIVILEGE),
							 errmsg("permission denied to change owner of trigger \"%s\"",
									trigname),
							 errhint("The owner of a trigger ON DATABASE must be a superuser.")));
				update_system_trigger(trigoid, NULL, newowner, NULL);
				ChangeTriggerBodyFunctionOwner(form.stgfoid, newowner);
				if (!SystemTriggerIsActive(trigoid))
					report_inactive_trigger(trigname, form.stgschema);
				break;
			}

		case ORA_TRIG_DROP:
			{
				ObjectAddress object;

				ObjectAddressSet(object, SystemTriggerRelationId, trigoid);
				performDeletion(&object, behavior, 0);
				break;
			}
	}
}

/*
 * REASSIGN OWNED.  A trigger ON SCHEMA stays with its owner: with another one,
 * the body would run with the rights of somebody who didn't write it.
 */
void
ReassignSystemTrigger(Oid trigoid, Oid newowner)
{
	HeapTuple	tuple;
	FormData_pg_system_trigger form;

	tuple = SearchSysCache1(SYSTEMTRIGGEROID, ObjectIdGetDatum(trigoid));
	if (!HeapTupleIsValid(tuple))
		elog(ERROR, "cache lookup failed for system trigger %u", trigoid);
	memcpy(&form, GETSTRUCT(tuple), sizeof(form));
	ReleaseSysCache(tuple);

	if (OidIsValid(form.stgschema))
		ereport(NOTICE,
				(errmsg("the owner of trigger \"%s\" was not changed",
						NameStr(form.stgname)),
				 errdetail("A trigger ON SCHEMA runs with the rights of its owner."),
				 errhint("Create it again as the new owner, or drop it with DROP OWNED.")));
	else
		alter_system_trigger(trigoid, ORA_TRIG_OWNER, NULL, newowner,
							 DROP_RESTRICT);
}

/*
 * Change the name, the owner, or whether the trigger is enabled.  Arguments
 * that are NULL or InvalidOid leave that property alone.
 */
static void
update_system_trigger(Oid trigoid, const char *newname, Oid newowner,
					  const bool *enabled)
{
	Relation	rel = table_open(SystemTriggerRelationId, RowExclusiveLock);
	HeapTuple	tuple;
	Form_pg_system_trigger form;

	tuple = SearchSysCacheCopy1(SYSTEMTRIGGEROID, ObjectIdGetDatum(trigoid));
	if (!HeapTupleIsValid(tuple))
		elog(ERROR, "cache lookup failed for system trigger %u", trigoid);
	form = (Form_pg_system_trigger) GETSTRUCT(tuple);

	if (newname != NULL)
		namestrcpy(&form->stgname, newname);
	if (enabled != NULL)
		form->stgenabled = *enabled;
	if (OidIsValid(newowner))
	{
		form->stgowner = newowner;
		changeDependencyOnOwner(SystemTriggerRelationId, trigoid, newowner);
	}
	CatalogTupleUpdate(rel, &tuple->t_self, tuple);
	InvokeObjectPostAlterHook(SystemTriggerRelationId, trigoid, 0);

	heap_freetuple(tuple);
	table_close(rel, RowExclusiveLock);
	CommandCounterIncrement();
}

/*
 * Does the trigger belong to the owner of its schema, or to a superuser if it
 * is ON DATABASE?  If not, it doesn't fire.
 */
bool
SystemTriggerIsActive(Oid trigoid)
{
	HeapTuple	tuple;
	Form_pg_system_trigger form;
	bool		result;

	tuple = SearchSysCache1(SYSTEMTRIGGEROID, ObjectIdGetDatum(trigoid));
	if (!HeapTupleIsValid(tuple))
		return false;
	form = (Form_pg_system_trigger) GETSTRUCT(tuple);
	if (OidIsValid(form->stgschema))
		result = form->stgowner == get_schema_owner(form->stgschema);
	else
		result = superuser_arg(form->stgowner);
	ReleaseSysCache(tuple);
	return result;
}

/*
 * A schema got another owner, or the database did, if nspoid is InvalidOid.
 * Tell which triggers don't fire any more.
 */
void
ReportInactiveSystemTriggers(Oid nspoid, Oid oldowner, Oid newowner)
{
	Relation	rel;
	SysScanDesc scan;
	HeapTuple	tuple;

	oldowner = get_real_owner(oldowner);
	if (oldowner == get_real_owner(newowner))
		return;

	rel = table_open(SystemTriggerRelationId, AccessShareLock);
	scan = systable_beginscan(rel, SystemTriggerNameNspIndexId, true, NULL, 0,
							  NULL);
	while (HeapTupleIsValid(tuple = systable_getnext(scan)))
	{
		Form_pg_system_trigger form = (Form_pg_system_trigger) GETSTRUCT(tuple);

		if (!OidIsValid(form->stgschema) || form->stgowner != oldowner)
			continue;
		if (OidIsValid(nspoid))
		{
			if (form->stgschema != nspoid)
				continue;
		}
		else
		{
			/* Does the schema follow the owner of the database? */
			HeapTuple	nsptup = SearchSysCache1(NAMESPACEOID,
												 ObjectIdGetDatum(form->stgschema));
			bool		follows;

			if (!HeapTupleIsValid(nsptup))
				continue;
			follows = ((Form_pg_namespace) GETSTRUCT(nsptup))->nspowner ==
				ROLE_PG_DATABASE_OWNER;
			ReleaseSysCache(nsptup);
			if (!follows)
				continue;
		}
		report_inactive_trigger(NameStr(form->stgname), form->stgschema);
	}
	systable_endscan(scan);
	table_close(rel, AccessShareLock);
}

static void
report_inactive_trigger(const char *trigname, Oid nspoid)
{
	ereport(NOTICE,
			(errmsg("trigger \"%s\" is inactive and will not fire", trigname),
			 errdetail("It does not belong to the owner of schema \"%s\".",
					   get_namespace_name(nspoid)),
			 errhint("Create it again to make it a trigger of the new owner.")));
}

/*
 * Find a trigger ON SCHEMA or ON DATABASE by its name and schema.  Returns
 * InvalidOid if there is none.
 */
Oid
GetSystemTriggerOid(const char *trigname, Oid nspoid)
{
	return GetSysCacheOid2(SYSTEMTRIGGERNAMENSP, Anum_pg_system_trigger_oid,
						   CStringGetDatum(trigname),
						   ObjectIdGetDatum(nspoid));
}

/*
 * Get the name of a trigger and of its schema, or NULL if there is none.
 */
char *
GetSystemTriggerName(Oid trigoid, char **nspname)
{
	HeapTuple	tuple;
	char	   *result;

	tuple = SearchSysCache1(SYSTEMTRIGGEROID, ObjectIdGetDatum(trigoid));
	if (!HeapTupleIsValid(tuple))
		return NULL;
	result = pstrdup(NameStr(((Form_pg_system_trigger) GETSTRUCT(tuple))->stgname));
	*nspname = get_namespace_name(((Form_pg_system_trigger) GETSTRUCT(tuple))->stgnamespace);
	ReleaseSysCache(tuple);
	return result;
}


/* ----------------------------------------------------------------
 *		Which triggers fire?
 * ----------------------------------------------------------------
 */

static void
invalidate_system_triggers(Datum arg, SysCacheIdentifier cacheid,
						   uint32 hashvalue)
{
	system_triggers_valid = false;
}

/*
 * Make the list of all enabled triggers, in the order of their names.
 *
 * Nothing that runs later may keep a pointer into it.
 */
static void
load_system_triggers(void)
{
	static bool registered = false;
	Relation	rel;
	Relation	index;
	SysScanDesc scan;
	HeapTuple	tuple;
	List	   *items = NIL;
	MemoryContext oldcxt;

	if (!registered)
	{
		if (CacheMemoryContext == NULL)
			CreateCacheMemoryContext();
		system_trigger_cxt = AllocSetContextCreate(CacheMemoryContext,
												   "system triggers",
												   ALLOCSET_SMALL_SIZES);
		CacheRegisterSyscacheCallback(SYSTEMTRIGGEROID,
									  invalidate_system_triggers, (Datum) 0);
		registered = true;
	}

	/*
	 * An invalidation while we read the catalog makes the list stale, which
	 * doesn't matter for this time, as for the cache of event triggers.
	 */
	system_triggers_valid = true;
	PG_TRY();
	{
		rel = table_open(SystemTriggerRelationId, AccessShareLock);
		index = index_open(SystemTriggerNameNspIndexId, AccessShareLock);
		scan = systable_beginscan_ordered(rel, index, NULL, 0, NULL);
		while (HeapTupleIsValid(tuple = systable_getnext_ordered(scan, ForwardScanDirection)))
		{
			Form_pg_system_trigger form = (Form_pg_system_trigger) GETSTRUCT(tuple);
			SystemTriggerItem *item;

			if (!form->stgenabled)
				continue;
			item = palloc_object(SystemTriggerItem);
			item->oid = form->oid;
			item->owner = form->stgowner;
			item->schema = form->stgschema;
			item->events = form->stgevents;
			item->before = form->stgbefore;
			items = lappend(items, item);
		}
		systable_endscan_ordered(scan);
		index_close(index, AccessShareLock);
		table_close(rel, AccessShareLock);
	}
	PG_CATCH();
	{
		system_triggers_valid = false;
		PG_RE_THROW();
	}
	PG_END_TRY();

	MemoryContextReset(system_trigger_cxt);
	oldcxt = MemoryContextSwitchTo(system_trigger_cxt);
	system_triggers = NIL;
	foreach_ptr(SystemTriggerItem, item, items)
	{
		SystemTriggerItem *copy = palloc_object(SystemTriggerItem);

		*copy = *item;
		system_triggers = lappend(system_triggers, copy);
	}
	MemoryContextSwitchTo(oldcxt);
	list_free_deep(items);
}

/*
 * Does the trigger fire for this event, if the role causes it?
 */
static bool
trigger_matches(SystemTriggerItem *item, int event, Oid roleid)
{
	if ((item->events & event) == 0)
		return false;
	if (!OidIsValid(item->schema))
		return superuser_arg(item->owner);
	return item->owner == roleid && get_schema_owner(item->schema) == roleid;
}


/* ----------------------------------------------------------------
 *		Commands and their objects
 * ----------------------------------------------------------------
 */

/*
 * Is this a command on a trigger ON SCHEMA or ON DATABASE?
 */
bool
IsSystemTriggerCommand(Node *stmt)
{
	Oid			relid;
	Oid			trigoid;

	switch (nodeTag(stmt))
	{
		case T_CreateSystemTrigStmt:
			return true;
		case T_CreateTrigStmt:
			return GetSystemTriggerForTruncate((CreateTrigStmt *) stmt) != NULL;
		case T_OraTrigStmt:
			FindOraTrigger(((OraTrigStmt *) stmt)->trigname, true,
						   &relid, &trigoid);
			return OidIsValid(trigoid);
		default:
			return false;
	}
}

/*
 * Get the bits of the events that a command causes, its name, and the type of
 * the object, or 0 if it is no DDL command.
 *
 * Most names follow from the command tag.  What Oracle has no name for gets the
 * first word of the tag, and only triggers for DDL fire then.
 */
static int
classify_command(Node *stmt, const char *text, CommandTag tag,
				 const char **sysevent, const char **objtype)
{
	static const struct
	{
		const char *name;
		int			event;
	}			events[] = {
		{"CREATE", SYSTEM_TRIGGER_CREATE},
		{"ALTER", SYSTEM_TRIGGER_ALTER},
		{"DROP", SYSTEM_TRIGGER_DROP},
		{"TRUNCATE", SYSTEM_TRIGGER_TRUNCATE},
		{"RENAME", SYSTEM_TRIGGER_RENAME},
		{"COMMENT", SYSTEM_TRIGGER_COMMENT},
		{"GRANT", SYSTEM_TRIGGER_GRANT},
		{"REVOKE", SYSTEM_TRIGGER_REVOKE},
		{"ANALYZE", SYSTEM_TRIGGER_ANALYZE},
	};
	char	   *name = pstrdup(GetCommandTagName(tag));
	char	   *type = strchr(name, ' ');

	if (type != NULL)
		*type++ = '\0';

	switch (nodeTag(stmt))
	{
		case T_TruncateStmt:
			break;
		case T_ReindexStmt:
			name = "ALTER";
			type = (((ReindexStmt *) stmt)->kind == REINDEX_OBJECT_TABLE) ?
				"TABLE" : "INDEX";
			break;
		case T_OraAlterIndexRebuildStmt:
		case T_OraAlterIndexUnusableStmt:
			name = "ALTER";
			type = "INDEX";
			break;
		case T_VacuumStmt:
			if (((VacuumStmt *) stmt)->is_vacuumcmd)
				return 0;
			type = "TABLE";
			break;
		case T_RenameStmt:
			/* Is it Oracle's RENAME name TO name? */
			if (text != NULL && pg_strncasecmp(text, "rename", 6) == 0)
				name = "RENAME";
			break;
		case T_CreateTableAsStmt:
			name = "CREATE";
			type = (((CreateTableAsStmt *) stmt)->objtype == OBJECT_MATVIEW) ?
				"MATERIALIZED VIEW" : "TABLE";
			break;
		case T_RepackStmt:
			type = "TABLE";
			break;
		case T_CreateTypeBodyStmt:
			type = "TYPE BODY";
			break;
		case T_CreateRoleStmt:
			type = (((CreateRoleStmt *) stmt)->stmt_type == ROLESTMT_USER) ?
				"USER" : "ROLE";
			break;

			/* These depend on another statement, which comes here as well */
		case T_ExplainStmt:
		case T_ExecuteStmt:
		case T_PrepareStmt:
			/* These don't change the definition of an object */
		case T_AlterSystemStmt:
		case T_RefreshMatViewStmt:
			return 0;
		default:
			if (GetCommandLogLevel(stmt) != LOGSTMT_DDL)
				return 0;
			break;
	}

	*sysevent = name;
	*objtype = type;
	for (int i = 0; i < lengthof(events); i++)
		if (strcmp(name, events[i].name) == 0)
			return events[i].event | SYSTEM_TRIGGER_DDL;
	return SYSTEM_TRIGGER_DDL;
}

/*
 * Oracle's name for a type of object, or NULL if it has none.
 */
static const char *
get_object_type_name(ObjectType objtype)
{
	switch (objtype)
	{
		case OBJECT_TABLE:
			return "TABLE";
		case OBJECT_COLUMN:
			return "COLUMN";
		case OBJECT_VIEW:
			return "VIEW";
		case OBJECT_MATVIEW:
			return "MATERIALIZED VIEW";
		case OBJECT_INDEX:
			return "INDEX";
		case OBJECT_SEQUENCE:
			return "SEQUENCE";
		case OBJECT_FUNCTION:
			return "FUNCTION";
		case OBJECT_PROCEDURE:
			return "PROCEDURE";
		case OBJECT_PACKAGE:
			return "PACKAGE";
		case OBJECT_TYPE:
			return "TYPE";
		case OBJECT_TRIGGER:
			return "TRIGGER";
		case OBJECT_SYNONYM:
		case OBJECT_PUBLIC_SYNONYM:
			return "SYNONYM";
		case OBJECT_ROLE:
			return "ROLE";
		case OBJECT_SCHEMA:
			return "SCHEMA";
		case OBJECT_DATABASE:
			return "DATABASE";
		case OBJECT_TABLESPACE:
			return "TABLESPACE";
		default:
			return NULL;
	}
}

static List *
add_relation(List *objects, RangeVar *relation, const char *name, bool is_new)
{
	DDLObject  *object = palloc0_object(DDLObject);

	object->kind = OBJECT_TABLE;
	object->relation = relation;
	object->name = name ? name : relation->relname;
	object->is_new = is_new;
	return lappend(objects, object);
}

static List *
add_object(List *objects, ObjectType kind, Node *node, bool is_new)
{
	DDLObject  *object = palloc0_object(DDLObject);

	object->kind = kind;
	object->object = node;
	object->is_new = is_new;
	if (node == NULL)
		return objects;
	switch (nodeTag(node))
	{
		case T_String:
			object->name = strVal(node);
			break;
		case T_ObjectWithArgs:
			object->name = strVal(llast(((ObjectWithArgs *) node)->objname));
			break;
		case T_TypeName:
			if (((TypeName *) node)->names == NIL)
				return objects;
			object->name = strVal(llast(((TypeName *) node)->names));
			break;
		case T_RoleSpec:
			/* DROP USER IF EXISTS can name one that doesn't exist */
			if (((RoleSpec *) node)->roletype == ROLESPEC_CSTRING)
				object->name = ((RoleSpec *) node)->rolename;
			else if (((RoleSpec *) node)->roletype == ROLESPEC_PUBLIC)
				object->name = "public";
			else
				object->name = get_rolespec_name((RoleSpec *) node);
			break;
		case T_List:
			if (!IsA(llast((List *) node), String))
				return objects;
			object->name = strVal(llast((List *) node));
			break;
		default:
			return objects;
	}
	return lappend(objects, object);
}

static List *
add_name(List *objects, ObjectType kind, char *name, bool is_new)
{
	return name == NULL ? objects :
		add_object(objects, kind, (Node *) makeString(name), is_new);
}

/*
 * Add an object of a kind that DROP, COMMENT or ALTER ... RENAME have.
 */
static List *
add_any_object(List *objects, ObjectType kind, RangeVar *relation, Node *node)
{
	if (relation != NULL)
		return add_relation(objects, relation, NULL, false);
	switch (kind)
	{
		case OBJECT_TABLE:
		case OBJECT_INDEX:
		case OBJECT_SEQUENCE:
		case OBJECT_VIEW:
		case OBJECT_MATVIEW:
		case OBJECT_FOREIGN_TABLE:
			return add_relation(objects,
								makeRangeVarFromNameList(castNode(List, node)),
								NULL, false);
		case OBJECT_COLUMN:
			{
				List	   *names = castNode(List, node);
				RangeVar   *table;

				table = makeRangeVarFromNameList(list_copy_head(names,
																   list_length(names) - 1));
				return add_relation(objects, table,
									psprintf("%s.%s", table->relname,
											 strVal(llast(names))), false);
			}
		case OBJECT_TRIGGER:
		case OBJECT_RULE:
		case OBJECT_POLICY:
			{
				List	   *names = castNode(List, node);

				if (list_length(names) < 2)
					return add_object(objects, kind, node, false);
				return add_relation(objects,
									makeRangeVarFromNameList(list_copy_head(names,
																			list_length(names) - 1)),
									strVal(llast(names)), false);
			}
		default:
			return add_object(objects, kind, node, false);
	}
}

/*
 * Get the objects of a command.  They can be changed by a BEFORE trigger, so
 * this takes only the names from the parse tree.  Adjusts the type for some
 * commands, as the tag doesn't always have it.
 */
static List *
get_ddl_objects(Node *stmt, const char **objtype)
{
	List	   *result = NIL;

	switch (nodeTag(stmt))
	{
		case T_CreateStmt:
			return add_relation(NIL, ((CreateStmt *) stmt)->relation, NULL, true);
		case T_CreateForeignTableStmt:
			return add_relation(NIL, ((CreateForeignTableStmt *) stmt)->base.relation,
								NULL, true);
		case T_CreateTableAsStmt:
			return add_relation(NIL, ((CreateTableAsStmt *) stmt)->into->rel,
								NULL, true);
		case T_ViewStmt:
			return add_relation(NIL, ((ViewStmt *) stmt)->view, NULL, true);
		case T_CreateSeqStmt:
			return add_relation(NIL, ((CreateSeqStmt *) stmt)->sequence, NULL, true);
		case T_AlterSeqStmt:
			return add_relation(NIL, ((AlterSeqStmt *) stmt)->sequence, NULL, false);
		case T_IndexStmt:
			{
				IndexStmt  *n = (IndexStmt *) stmt;
				RangeVar   *index;

				/* An index is in the schema of its table */
				if (n->idxname == NULL || n->relation == NULL)
					return NIL;
				index = copyObject(n->relation);
				return add_relation(NIL, index, n->idxname, true);
			}
		case T_CreateTrigStmt:
			return add_relation(NIL, ((CreateTrigStmt *) stmt)->relation,
								((CreateTrigStmt *) stmt)->trigname, true);
		case T_OraTrigStmt:
			return add_object(NIL, OBJECT_TRIGGER,
							  (Node *) ((OraTrigStmt *) stmt)->trigname, false);
		case T_RuleStmt:
			return add_relation(NIL, ((RuleStmt *) stmt)->relation,
								((RuleStmt *) stmt)->rulename, true);
		case T_AlterTableStmt:
			return add_relation(NIL, ((AlterTableStmt *) stmt)->relation, NULL,
								false);
		case T_OraAlterPartitionStmt:
			return add_relation(NIL, ((OraAlterPartitionStmt *) stmt)->relation,
								NULL, false);
		case T_RepackStmt:
			if (((RepackStmt *) stmt)->relation == NULL ||
				((RepackStmt *) stmt)->relation->relation == NULL)
				return NIL;
			return add_relation(NIL, ((RepackStmt *) stmt)->relation->relation,
								NULL, false);
		case T_CreatePolicyStmt:
			return add_relation(NIL, ((CreatePolicyStmt *) stmt)->table,
								((CreatePolicyStmt *) stmt)->policy_name, true);
		case T_AlterPolicyStmt:
			return add_relation(NIL, ((AlterPolicyStmt *) stmt)->table,
								((AlterPolicyStmt *) stmt)->policy_name, false);
		case T_CreateStatsStmt:
			return add_object(NIL, OBJECT_STATISTIC_EXT,
							  (Node *) ((CreateStatsStmt *) stmt)->defnames, true);
		case T_AlterStatsStmt:
			return add_object(NIL, OBJECT_STATISTIC_EXT,
							  (Node *) ((AlterStatsStmt *) stmt)->defnames, false);
		case T_CreateConversionStmt:
			return add_object(NIL, OBJECT_CONVERSION,
							  (Node *) ((CreateConversionStmt *) stmt)->conversion_name,
							  true);
		case T_CreateOpClassStmt:
			return add_object(NIL, OBJECT_OPCLASS,
							  (Node *) ((CreateOpClassStmt *) stmt)->opclassname, true);
		case T_CreateOpFamilyStmt:
			return add_object(NIL, OBJECT_OPFAMILY,
							  (Node *) ((CreateOpFamilyStmt *) stmt)->opfamilyname, true);
		case T_AlterOpFamilyStmt:
			return add_object(NIL, OBJECT_OPFAMILY,
							  (Node *) ((AlterOpFamilyStmt *) stmt)->opfamilyname, false);
		case T_AlterOperatorStmt:
			return add_object(NIL, OBJECT_OPERATOR,
							  (Node *) ((AlterOperatorStmt *) stmt)->opername, false);
		case T_AlterCollationStmt:
			return add_object(NIL, OBJECT_COLLATION,
							  (Node *) ((AlterCollationStmt *) stmt)->collname, false);
		case T_AlterTSDictionaryStmt:
			return add_object(NIL, OBJECT_TSDICTIONARY,
							  (Node *) ((AlterTSDictionaryStmt *) stmt)->dictname, false);
		case T_AlterTSConfigurationStmt:
			return add_object(NIL, OBJECT_TSCONFIGURATION,
							  (Node *) ((AlterTSConfigurationStmt *) stmt)->cfgname, false);
		case T_CreateFunctionStmt:
			return add_object(NIL, OBJECT_FUNCTION,
							  (Node *) ((CreateFunctionStmt *) stmt)->funcname, true);
		case T_AlterFunctionStmt:
			return add_object(NIL, ((AlterFunctionStmt *) stmt)->objtype,
							  (Node *) ((AlterFunctionStmt *) stmt)->func, false);
		case T_CompileFunctionStmt:
			return add_object(NIL, ((CompileFunctionStmt *) stmt)->objtype,
							  (Node *) ((CompileFunctionStmt *) stmt)->func, false);
		case T_CreatePackageStmt:
			return add_object(NIL, OBJECT_PACKAGE,
							  (Node *) ((CreatePackageStmt *) stmt)->pkgname, true);
		case T_CreatePackageBodyStmt:
			return add_object(NIL, OBJECT_PACKAGE,
							  (Node *) ((CreatePackageBodyStmt *) stmt)->pkgname, true);
		case T_AlterPackageStmt:
			return add_object(NIL, OBJECT_PACKAGE,
							  (Node *) ((AlterPackageStmt *) stmt)->pkgname, false);
		case T_CompositeTypeStmt:
		case T_CreateCollectionTypeStmt:
			{
				RangeVar   *n = IsA(stmt, CompositeTypeStmt) ?
					((CompositeTypeStmt *) stmt)->typevar :
					((CreateCollectionTypeStmt *) stmt)->typevar;

				return add_object(NIL, OBJECT_TYPE,
								  (Node *) (n->schemaname ?
											list_make2(makeString(n->schemaname),
													   makeString(n->relname)) :
											list_make1(makeString(n->relname))),
								  true);
			}
		case T_CreateEnumStmt:
			return add_object(NIL, OBJECT_TYPE,
							  (Node *) ((CreateEnumStmt *) stmt)->typeName, true);
		case T_CreateRangeStmt:
			return add_object(NIL, OBJECT_TYPE,
							  (Node *) ((CreateRangeStmt *) stmt)->typeName, true);
		case T_CreateTypeBodyStmt:
			return add_object(NIL, OBJECT_TYPE,
							  (Node *) ((CreateTypeBodyStmt *) stmt)->typeName, true);
		case T_CreateDomainStmt:
			return add_object(NIL, OBJECT_TYPE,
							  (Node *) ((CreateDomainStmt *) stmt)->domainname, true);
		case T_AlterEnumStmt:
			return add_object(NIL, OBJECT_TYPE,
							  (Node *) makeTypeNameFromNameList(((AlterEnumStmt *) stmt)->typeName),
							  false);
		case T_AlterDomainStmt:
			return add_object(NIL, OBJECT_TYPE,
							  (Node *) makeTypeNameFromNameList(((AlterDomainStmt *) stmt)->typeName),
							  false);
		case T_AlterTypeStmt:
			return add_object(NIL, OBJECT_TYPE,
							  (Node *) makeTypeNameFromNameList(((AlterTypeStmt *) stmt)->typeName),
							  false);
		case T_DefineStmt:
			return add_object(NIL, ((DefineStmt *) stmt)->kind,
							  (Node *) ((DefineStmt *) stmt)->defnames, true);
		case T_CreateSynonymStmt:
			return add_object(NIL, ((CreateSynonymStmt *) stmt)->is_public ?
							  OBJECT_PUBLIC_SYNONYM : OBJECT_SYNONYM,
							  (Node *) ((CreateSynonymStmt *) stmt)->synonym, true);
		case T_CreateContextStmt:
			return add_name(NIL, OBJECT_CONTEXT,
							((CreateContextStmt *) stmt)->name, true);
		case T_CreateSchemaStmt:
			return add_name(NIL, OBJECT_SCHEMA,
							((CreateSchemaStmt *) stmt)->schemaname, true);
		case T_CreatedbStmt:
			return add_name(NIL, OBJECT_DATABASE,
							((CreatedbStmt *) stmt)->dbname, true);
		case T_DropdbStmt:
			return add_name(NIL, OBJECT_DATABASE,
							((DropdbStmt *) stmt)->dbname, false);
		case T_AlterDatabaseRefreshCollStmt:
			return add_name(NIL, OBJECT_DATABASE,
							((AlterDatabaseRefreshCollStmt *) stmt)->dbname, false);
		case T_AlterDatabaseStmt:
			return add_name(NIL, OBJECT_DATABASE,
							((AlterDatabaseStmt *) stmt)->dbname, false);
		case T_AlterDatabaseSetStmt:
			return add_name(NIL, OBJECT_DATABASE,
							((AlterDatabaseSetStmt *) stmt)->dbname, false);
		case T_CreateTableSpaceStmt:
			return add_name(NIL, OBJECT_TABLESPACE,
							((CreateTableSpaceStmt *) stmt)->tablespacename, true);
		case T_DropTableSpaceStmt:
			return add_name(NIL, OBJECT_TABLESPACE,
							((DropTableSpaceStmt *) stmt)->tablespacename, false);
		case T_AlterTableSpaceOptionsStmt:
			return add_name(NIL, OBJECT_TABLESPACE,
							((AlterTableSpaceOptionsStmt *) stmt)->tablespacename,
							false);
		case T_CreateExtensionStmt:
			return add_name(NIL, OBJECT_EXTENSION,
							((CreateExtensionStmt *) stmt)->extname, true);
		case T_AlterExtensionStmt:
			return add_name(NIL, OBJECT_EXTENSION,
							((AlterExtensionStmt *) stmt)->extname, false);
		case T_AlterExtensionContentsStmt:
			return add_name(NIL, OBJECT_EXTENSION,
							((AlterExtensionContentsStmt *) stmt)->extname, false);
		case T_CreateEventTrigStmt:
			return add_name(NIL, OBJECT_EVENT_TRIGGER,
							((CreateEventTrigStmt *) stmt)->trigname, true);
		case T_AlterEventTrigStmt:
			return add_name(NIL, OBJECT_EVENT_TRIGGER,
							((AlterEventTrigStmt *) stmt)->trigname, false);
		case T_CreateFdwStmt:
			return add_name(NIL, OBJECT_FDW,
							((CreateFdwStmt *) stmt)->fdwname, true);
		case T_AlterFdwStmt:
			return add_name(NIL, OBJECT_FDW,
							((AlterFdwStmt *) stmt)->fdwname, false);
		case T_CreatePLangStmt:
			return add_name(NIL, OBJECT_LANGUAGE,
							((CreatePLangStmt *) stmt)->plname, true);
		case T_CreateAmStmt:
			return add_name(NIL, OBJECT_ACCESS_METHOD,
							((CreateAmStmt *) stmt)->amname, true);
		case T_CreateForeignServerStmt:
			return add_name(NIL, OBJECT_FOREIGN_SERVER,
							((CreateForeignServerStmt *) stmt)->servername, true);
		case T_AlterForeignServerStmt:
			return add_name(NIL, OBJECT_FOREIGN_SERVER,
							((AlterForeignServerStmt *) stmt)->servername, false);
		case T_CreateUserMappingStmt:
			return add_name(NIL, OBJECT_USER_MAPPING,
							((CreateUserMappingStmt *) stmt)->servername, true);
		case T_AlterUserMappingStmt:
			return add_name(NIL, OBJECT_USER_MAPPING,
							((AlterUserMappingStmt *) stmt)->servername, false);
		case T_DropUserMappingStmt:
			return add_name(NIL, OBJECT_USER_MAPPING,
							((DropUserMappingStmt *) stmt)->servername, false);
		case T_CreateSubscriptionStmt:
			return add_name(NIL, OBJECT_SUBSCRIPTION,
							((CreateSubscriptionStmt *) stmt)->subname, true);
		case T_AlterSubscriptionStmt:
			return add_name(NIL, OBJECT_SUBSCRIPTION,
							((AlterSubscriptionStmt *) stmt)->subname, false);
		case T_DropSubscriptionStmt:
			return add_name(NIL, OBJECT_SUBSCRIPTION,
							((DropSubscriptionStmt *) stmt)->subname, false);
		case T_CreatePublicationStmt:
			return add_name(NIL, OBJECT_PUBLICATION,
							((CreatePublicationStmt *) stmt)->pubname, true);
		case T_AlterPublicationStmt:
			return add_name(NIL, OBJECT_PUBLICATION,
							((AlterPublicationStmt *) stmt)->pubname, false);

		case T_CreateRoleStmt:
			return add_name(NIL, OBJECT_ROLE, ((CreateRoleStmt *) stmt)->role, true);
		case T_AlterRoleStmt:
			return add_object(NIL, OBJECT_ROLE,
							  (Node *) ((AlterRoleStmt *) stmt)->role, false);
		case T_AlterRoleSetStmt:
			return add_object(NIL, OBJECT_ROLE,
							  (Node *) ((AlterRoleSetStmt *) stmt)->role, false);
		case T_DropRoleStmt:
			foreach_ptr(Node, role, ((DropRoleStmt *) stmt)->roles)
				result = add_object(result, OBJECT_ROLE, role, false);
			return result;
		case T_GrantRoleStmt:
			*objtype = "ROLE PRIVILEGE";
			foreach_node(AccessPriv, priv, ((GrantRoleStmt *) stmt)->granted_roles)
				result = add_name(result, OBJECT_ROLE, priv->priv_name, false);
			return result;

		case T_GrantStmt:
			{
				GrantStmt  *n = (GrantStmt *) stmt;

				*objtype = "OBJECT PRIVILEGE";
				if (n->targtype != ACL_TARGET_OBJECT)
					return NIL;
				foreach_ptr(Node, object, n->objects)
				{
					if (IsA(object, RangeVar))
						result = add_relation(result, (RangeVar *) object, NULL,
											  false);
					else
						result = add_object(result, n->objtype, object, false);
				}
				return result;
			}

		case T_TruncateStmt:
			*objtype = "TABLE";
			foreach_node(RangeVar, relation, ((TruncateStmt *) stmt)->relations)
				result = add_relation(result, relation, NULL, false);
			return result;
		case T_VacuumStmt:
			foreach_node(VacuumRelation, n, ((VacuumStmt *) stmt)->rels)
				if (n->relation != NULL)
					result = add_relation(result, n->relation, NULL, false);
			return result;
		case T_OraAlterIndexRebuildStmt:
			return add_relation(NIL, ((OraAlterIndexRebuildStmt *) stmt)->relation,
								NULL, false);
		case T_OraAlterIndexUnusableStmt:
			return add_relation(NIL, ((OraAlterIndexUnusableStmt *) stmt)->relation,
								NULL, false);
		case T_ReindexStmt:
			if (((ReindexStmt *) stmt)->relation == NULL)
				return NIL;
			return add_relation(NIL, ((ReindexStmt *) stmt)->relation, NULL, false);

		case T_DropStmt:
			foreach_ptr(Node, object, ((DropStmt *) stmt)->objects)
				result = add_any_object(result, ((DropStmt *) stmt)->removeType,
										NULL, object);
			return result;
		case T_CommentStmt:
			{
				CommentStmt *n = (CommentStmt *) stmt;

				*objtype = get_object_type_name(n->objtype);
				return add_any_object(NIL, n->objtype, NULL, n->object);
			}
		case T_RenameStmt:
			{
				RenameStmt *n = (RenameStmt *) stmt;

				if (*objtype == NULL)
					*objtype = "TABLE";
				if (n->relation != NULL && n->subname != NULL &&
					(n->renameType == OBJECT_TRIGGER ||
					 n->renameType == OBJECT_RULE ||
					 n->renameType == OBJECT_POLICY))
					return add_relation(NIL, n->relation, n->subname, false);
				if (n->relation == NULL && n->object == NULL)
					return add_name(NIL, n->renameType, n->subname, false);
				return add_any_object(NIL, n->renameType, n->relation, n->object);
			}
		case T_SecLabelStmt:
			*objtype = get_object_type_name(((SecLabelStmt *) stmt)->objtype);
			return add_any_object(NIL, ((SecLabelStmt *) stmt)->objtype, NULL,
								  ((SecLabelStmt *) stmt)->object);
		case T_AlterObjectDependsStmt:
			return add_any_object(NIL, ((AlterObjectDependsStmt *) stmt)->objectType,
								  ((AlterObjectDependsStmt *) stmt)->relation,
								  ((AlterObjectDependsStmt *) stmt)->object);
		case T_AlterObjectSchemaStmt:
			return add_any_object(NIL, ((AlterObjectSchemaStmt *) stmt)->objectType,
								  ((AlterObjectSchemaStmt *) stmt)->relation,
								  ((AlterObjectSchemaStmt *) stmt)->object);
		case T_AlterOwnerStmt:
			return add_any_object(NIL, ((AlterOwnerStmt *) stmt)->objectType,
								  ((AlterOwnerStmt *) stmt)->relation,
								  ((AlterOwnerStmt *) stmt)->object);
		default:
			return NIL;
	}
}

/*
 * Find out the schema and the owner of an object.  A BEFORE trigger can still
 * drop it, so don't lock it, and accept that it doesn't exist.  The command
 * will look again.
 */
static void
resolve_object(DDLObject *object)
{
	Oid			oid = InvalidOid;
	HeapTuple	tuple = NULL;

	object->namespace = InvalidOid;
	object->owner = GetUserId();

	if (object->relation != NULL)
	{
		/* Is it in the schema of another relation, like an index? */
		bool		belongs = strcmp(object->name, object->relation->relname) != 0;
		char	   *nspname = object->relation->schemaname;

		if (!object->is_new || belongs)
			oid = RangeVarGetRelid(object->relation, NoLock, true);
		if (OidIsValid(oid))
			tuple = SearchSysCache1(RELOID, ObjectIdGetDatum(oid));
		if (HeapTupleIsValid(tuple))
		{
			object->namespace = ((Form_pg_class) GETSTRUCT(tuple))->relnamespace;
			object->owner = ((Form_pg_class) GETSTRUCT(tuple))->relowner;
			ReleaseSysCache(tuple);
		}
		else if (nspname != NULL)
			object->namespace = get_namespace_oid(nspname, true);
		else if (object->relation->relpersistence != RELPERSISTENCE_TEMP)
		{
			List	   *search_path = fetch_search_path(false);

			if (search_path != NIL)
				object->namespace = linitial_oid(search_path);
		}

		/* Is it there already, or will a new one get another owner? */
		if (!OidIsValid(oid) && OidIsValid(object->namespace))
		{
			oid = get_relname_relid(object->name, object->namespace);
			tuple = SearchSysCache1(RELOID, ObjectIdGetDatum(oid));
			if (HeapTupleIsValid(tuple))
			{
				object->owner = ((Form_pg_class) GETSTRUCT(tuple))->relowner;
				ReleaseSysCache(tuple);
			}
			else
				object->owner = GetNewObjectOwner(object->namespace);
		}
		return;
	}

	switch (object->kind)
	{
		case OBJECT_FUNCTION:
		case OBJECT_PROCEDURE:
		case OBJECT_ROUTINE:
		case OBJECT_AGGREGATE:
			if (object->is_new || !IsA(object->object, ObjectWithArgs))
				break;
			oid = LookupFuncWithArgs(object->kind,
									 (ObjectWithArgs *) object->object, true);
			tuple = SearchSysCache1(PROCOID, ObjectIdGetDatum(oid));
			if (HeapTupleIsValid(tuple))
			{
				object->namespace = ((Form_pg_proc) GETSTRUCT(tuple))->pronamespace;
				object->owner = ((Form_pg_proc) GETSTRUCT(tuple))->proowner;
				ReleaseSysCache(tuple);
				return;
			}
			break;
		case OBJECT_TYPE:
		case OBJECT_DOMAIN:
			if (object->is_new || !IsA(object->object, TypeName))
				break;
			oid = LookupTypeNameOid(NULL, (TypeName *) object->object, true);
			tuple = SearchSysCache1(TYPEOID, ObjectIdGetDatum(oid));
			if (HeapTupleIsValid(tuple))
			{
				object->namespace = ((Form_pg_type) GETSTRUCT(tuple))->typnamespace;
				object->owner = ((Form_pg_type) GETSTRUCT(tuple))->typowner;
				ReleaseSysCache(tuple);
				return;
			}
			break;
		case OBJECT_PACKAGE:
		case OBJECT_PACKAGE_BODY:
			if (!IsA(object->object, List))
				break;
			oid = LookupPackageByNames((List *) object->object, true);
			tuple = SearchSysCache1(PKGOID, ObjectIdGetDatum(oid));
			if (HeapTupleIsValid(tuple))
			{
				object->namespace = ((Form_pg_package) GETSTRUCT(tuple))->pkgnamespace;
				object->owner = ((Form_pg_package) GETSTRUCT(tuple))->pkgowner;
				ReleaseSysCache(tuple);
				return;
			}
			break;
		case OBJECT_SCHEMA:
			oid = get_namespace_oid(object->name, true);
			if (OidIsValid(oid))
				object->owner = get_schema_owner(oid);
			return;
		case OBJECT_TRIGGER:
			{
				Oid			trigoid;

				if (object->is_new || !IsA(object->object, List))
					break;
				FindOraTrigger((List *) object->object, true, &oid, &trigoid);
				tuple = SearchSysCache1(RELOID, ObjectIdGetDatum(oid));
				if (HeapTupleIsValid(tuple))
				{
					object->namespace = ((Form_pg_class) GETSTRUCT(tuple))->relnamespace;
					object->owner = ((Form_pg_class) GETSTRUCT(tuple))->relowner;
					ReleaseSysCache(tuple);
					return;
				}
				break;
			}
		case OBJECT_SYNONYM:
		case OBJECT_COLLATION:
		case OBJECT_CONVERSION:
		case OBJECT_OPERATOR:
		case OBJECT_OPCLASS:
		case OBJECT_OPFAMILY:
		case OBJECT_STATISTIC_EXT:
		case OBJECT_TSCONFIGURATION:
		case OBJECT_TSDICTIONARY:
		case OBJECT_TSPARSER:
		case OBJECT_TSTEMPLATE:
			break;
		default:
			/* not in a schema */
			return;
	}

	/* A new object, or we don't know better */
	{
		List	   *names = NIL;

		if (IsA(object->object, List))
			names = (List *) object->object;
		else if (IsA(object->object, ObjectWithArgs))
			names = ((ObjectWithArgs *) object->object)->objname;
		else if (IsA(object->object, TypeName))
			names = ((TypeName *) object->object)->names;
		if (list_length(names) > 1)
			object->namespace = get_namespace_oid(strVal(list_nth(names, list_length(names) - 2)),
												  true);
		else
		{
			List	   *search_path = fetch_search_path(false);

			if (search_path != NIL)
				object->namespace = linitial_oid(search_path);
		}
		if (OidIsValid(object->namespace))
			object->owner = GetNewObjectOwner(object->namespace);
	}
}

/*
 * Get the text of one command out of the string that the client sent.
 */
static char *
get_command_text(PlannedStmt *pstmt, const char *queryString)
{
	int			location = pstmt->stmt_location;
	int			len = pstmt->stmt_len;
	const char *text;

	/* Don't show other commands if we don't know which one it is */
	if (queryString == NULL || location < 0)
		return NULL;
	text = CleanQuerytext(queryString, &location, &len);

	/* The semicolon after the last END [name] belongs to the body */
	switch (nodeTag(pstmt->utilityStmt))
	{
		case T_CreateFunctionStmt:
		case T_CreatePackageStmt:
		case T_CreatePackageBodyStmt:
		case T_CreateTypeBodyStmt:
		case T_CreateTrigStmt:
			if (compatible_db == ORA_PARSER && len > 0 && text[len] == ';' &&
				text[len - 1] != ')' && text[len - 1] != '\'' &&
				text[len - 1] != '$')
				len++;
			break;
		default:
			break;
	}
	return pnstrdup(text, len);
}

/*
 * Does the command change something that an error afterwards could not undo:
 * directories, or slots on another server?  There are no AFTER triggers for
 * these.
 */
static bool
cannot_be_undone(Node *stmt)
{
	switch (nodeTag(stmt))
	{
		case T_CreatedbStmt:
		case T_DropdbStmt:
		case T_CreateTableSpaceStmt:
		case T_DropTableSpaceStmt:
		case T_CreateSubscriptionStmt:
		case T_AlterSubscriptionStmt:
		case T_DropSubscriptionStmt:
			return true;
		case T_AlterDatabaseStmt:
			/* SET TABLESPACE, which has no other options beside it */
			foreach_node(DefElem, option, ((AlterDatabaseStmt *) stmt)->options)
			{
				if (strcmp(option->defname, "tablespace") == 0)
					return true;
			}
			return false;
		default:
			return false;
	}
}

/*
 * Can the text contain a password?
 */
static bool
can_contain_password(Node *stmt)
{
	switch (nodeTag(stmt))
	{
		case T_CreateRoleStmt:
		case T_AlterRoleStmt:
		case T_AlterRoleSetStmt:
		case T_AlterDatabaseSetStmt:
		case T_CreateUserMappingStmt:
		case T_AlterUserMappingStmt:
		case T_CreateForeignServerStmt:
		case T_AlterForeignServerStmt:
		case T_CreateFdwStmt:
		case T_AlterFdwStmt:
		case T_CreateSubscriptionStmt:
		case T_AlterSubscriptionStmt:
			return true;
		default:
			return false;
	}
}


/* ----------------------------------------------------------------
 *		Firing
 * ----------------------------------------------------------------
 */

/*
 * Don't fire triggers for this statement, as it is executed as a part of
 * another one.
 */
void
SkipDDLEvent(Node *stmt)
{
	skipped_stmt = stmt;
}

/*
 * EXPLAIN ANALYZE of a CREATE TABLE AS creates the table.  Returns the
 * statement that changes something.
 */
static Node *
get_executed_statement(Node *stmt)
{
	ExplainStmt *explain = (ExplainStmt *) stmt;
	bool		analyze = false;
	Query	   *query;

	if (!IsA(stmt, ExplainStmt) || !IsA(explain->query, Query))
		return stmt;
	query = (Query *) explain->query;
	if (query->commandType != CMD_UTILITY ||
		!IsA(query->utilityStmt, CreateTableAsStmt))
		return stmt;
	foreach_node(DefElem, opt, explain->options)
		if (strcmp(opt->defname, "analyze") == 0)
			analyze = defGetBoolean(opt);
	return analyze ? query->utilityStmt : stmt;
}

/*
 * Is the body of a trigger ON SCHEMA or ON DATABASE running?
 */
bool
InSystemTrigger(void)
{
	return system_trigger_depth > 0;
}

/*
 * Execute a utility command by SPI as a part of another command, without firing
 * triggers for it.  Returns what SPI_execute() does.
 */
int
ExecInternalUtility(const char *sql)
{
	bool		save_internal = in_internal_sql;
	int			result;

	in_internal_sql = true;
	PG_TRY();
	{
		result = SPI_execute(sql, false, 0);
	}
	PG_FINALLY();
	{
		in_internal_sql = save_internal;
	}
	PG_END_TRY();

	return result;
}

/*
 * Called before each utility command.  If it is DDL and there are triggers for
 * it, fire the BEFORE triggers, and return what EndDDLEvent() needs.
 */
OraDDLEvent *
BeginDDLEvent(PlannedStmt *pstmt, const char *queryString,
			  ProcessUtilityContext context)
{
	Node	   *stmt = pstmt->utilityStmt;
	bool		skip = (stmt == skipped_stmt);
	OraDDLEvent *ddl;
	List	   *triggers = NIL;
	CommandTag	tag;
	const char *sysevent;
	const char *objtype;
	char	   *text;
	int			event;
	MemoryContext cxt;
	MemoryContext oldcxt;

	skipped_stmt = NULL;

	if (database_mode != DB_ORACLE || skip || in_internal_sql ||
		context == PROCESS_UTILITY_SUBCOMMAND ||
		!IsUnderPostmaster || IsBinaryUpgrade || !event_triggers ||
		creating_extension)
		return NULL;

	/* Most commands end here.  Without a transaction, it isn't DDL. */
	if (system_triggers_valid && system_triggers == NIL)
		return NULL;
	if (!IsTransactionState())
		return NULL;

	/* Without a catalog access, as it can be a command of any kind */
	stmt = get_executed_statement(stmt);
	tag = CreateCommandTag(stmt);
	event = classify_command(stmt, NULL, tag, &sysevent, &objtype);
	if (event == 0)
		return NULL;

	if (!system_triggers_valid)
		load_system_triggers();
	if (system_triggers == NIL || IsSystemTriggerCommand(stmt))
		return NULL;

	/*
	 * Some commands use several transactions, so this has to be in the same
	 * context as the command itself.
	 */
	cxt = AllocSetContextCreate((context == PROCESS_UTILITY_TOPLEVEL &&
								 PortalContext != NULL) ?
								PortalContext : CurrentMemoryContext,
								"DDL event", ALLOCSET_SMALL_SIZES);
	oldcxt = MemoryContextSwitchTo(cxt);

	text = get_command_text(pstmt, queryString);
	event = classify_command(stmt, text, tag, &sysevent, &objtype);

	/* A trigger that the command creates must not fire for it */
	foreach_ptr(SystemTriggerItem, item, system_triggers)
	{
		if ((item->before || !cannot_be_undone(stmt)) &&
			trigger_matches(item, event, GetUserId()))
		{
			SystemTriggerItem *copy = palloc_object(SystemTriggerItem);

			*copy = *item;
			triggers = lappend(triggers, copy);
		}
	}
	if (triggers == NIL)
	{
		MemoryContextSwitchTo(oldcxt);
		MemoryContextDelete(cxt);
		return NULL;
	}

	/* The command can change its parse tree */
	stmt = copyObject(stmt);

	ddl = palloc0_object(OraDDLEvent);
	ddl->cxt = cxt;
	ddl->tag = tag;
	ddl->triggers = triggers;
	ddl->event.sysevent = sysevent;
	ddl->event.stmt = stmt;
	ddl->objects = get_ddl_objects(stmt, &objtype);
	if (IsA(stmt, AlterRoleStmt) || IsA(stmt, AlterRoleSetStmt) ||
		IsA(stmt, DropRoleStmt))
	{
		/* Oracle knows from the command whether it is a user */
		DDLObject  *role = ddl->objects ? linitial(ddl->objects) : NULL;
		HeapTuple	tuple = role ?
			SearchSysCache1(AUTHNAME, CStringGetDatum(role->name)) : NULL;

		objtype = "ROLE";
		if (HeapTupleIsValid(tuple))
		{
			if (((Form_pg_authid) GETSTRUCT(tuple))->rolcanlogin)
				objtype = "USER";
			ReleaseSysCache(tuple);
		}
	}
	ddl->event.objtype = objtype;
	if (can_contain_password(stmt))
		text = psprintf("%s %s %s ***", sysevent, objtype ? objtype : "",
						ddl->objects ?
						quote_identifier(((DDLObject *) linitial(ddl->objects))->name) : "");
	ddl->event.sqltext = text;
	MemoryContextSwitchTo(oldcxt);

	fire_ddl_triggers(ddl, true);

	/* The command can drop or rename them */
	oldcxt = MemoryContextSwitchTo(cxt);
	foreach_ptr(DDLObject, object, ddl->objects)
		resolve_object(object);
	MemoryContextSwitchTo(oldcxt);

	return ddl;
}

/*
 * Called after the command: fire the AFTER triggers.
 */
void
EndDDLEvent(OraDDLEvent *ddl)
{
	CommandCounterIncrement();
	fire_ddl_triggers(ddl, false);
	MemoryContextDelete(ddl->cxt);
}

/*
 * Fire the triggers for each object of a command.
 */
static void
fire_ddl_triggers(OraDDLEvent *ddl, bool before)
{
	int			nobjects = Max(list_length(ddl->objects), 1);

	for (int i = 0; i < nobjects; i++)
	{
		DDLObject  *object = ddl->objects ? list_nth(ddl->objects, i) : NULL;

		foreach_ptr(SystemTriggerItem, item, ddl->triggers)
		{
			if (item->before != before)
				continue;
			if (object != NULL)
			{
				if (before)
				{
					/* The trigger before this one can have changed it */
					MemoryContext oldcxt = MemoryContextSwitchTo(ddl->cxt);

					resolve_object(object);
					MemoryContextSwitchTo(oldcxt);
				}
				ddl->event.objname = object->name;
				ddl->event.objnamespace = object->namespace;
				ddl->event.objowner = object->owner;
			}
			run_system_trigger(item->oid, &ddl->event, ddl->tag, GetUserId(),
							   false);
		}
	}
}

/*
 * Run the body of a trigger, unless the trigger is gone, or its WHEN condition
 * is false.
 *
 * The body can't change the user or the settings of the caller.  This is also
 * necessary if the owner of the trigger is the current user: that can be a
 * superuser after SET ROLE, who must not become a superuser again there.
 */
static void
run_system_trigger(Oid trigoid, const OraSystemEvent *event, CommandTag tag,
				   Oid roleid, bool keep_settings)
{
	HeapTuple	tuple;
	Form_pg_system_trigger form;
	Oid			funcoid;
	Oid			owner;
	Datum		datum;
	bool		isnull;
	char	   *qual = NULL;
	Oid			save_userid;
	int			save_sec_context;
	int			save_nestlevel;
	const OraSystemEvent *save_event = ora_system_event;
	MemoryContext cxt;
	MemoryContext oldcxt;

	check_stack_depth();
	if (system_trigger_depth >= MAX_SYSTEM_TRIGGER_DEPTH)
		ereport(ERROR,
				(errcode(ERRCODE_STATEMENT_TOO_COMPLEX),
				 errmsg("triggers ON SCHEMA or ON DATABASE call each other more than %d times",
						MAX_SYSTEM_TRIGGER_DEPTH),
				 errhint("The body of such a trigger should not cause the event for which it fires.")));

	/* The command itself or another trigger may have dropped it */
	tuple = SearchSysCache1(SYSTEMTRIGGEROID, ObjectIdGetDatum(trigoid));
	if (!HeapTupleIsValid(tuple))
		return;
	form = (Form_pg_system_trigger) GETSTRUCT(tuple);
	funcoid = form->stgfoid;
	owner = form->stgowner;

	/* Somebody else could have changed the owner meanwhile */
	if (OidIsValid(form->stgschema) && owner != roleid)
	{
		ReleaseSysCache(tuple);
		return;
	}

	cxt = AllocSetContextCreate(CurrentMemoryContext, "system trigger",
								ALLOCSET_DEFAULT_SIZES);
	oldcxt = MemoryContextSwitchTo(cxt);

	datum = SysCacheGetAttr(SYSTEMTRIGGEROID, tuple,
							Anum_pg_system_trigger_stgqual, &isnull);
	if (!isnull)
		qual = TextDatumGetCString(datum);
	ReleaseSysCache(tuple);

	GetUserIdAndSecContext(&save_userid, &save_sec_context);
	SetUserIdAndSecContext(owner,
						   save_sec_context | SECURITY_LOCAL_USERID_CHANGE);
	save_nestlevel = NewGUCNestLevel();
	PushActiveSnapshot(GetTransactionSnapshot());
	ora_system_event = event;
	system_trigger_depth++;

	PG_TRY();
	{
		bool		fires = true;

		if (qual != NULL)
		{
			EState	   *estate = CreateExecutorState();
			ExprContext *econtext = GetPerTupleExprContext(estate);
			ExprState  *exprstate;
			Datum		result;
			int			nestlevel;

			/* WHEN finds names as the body does */
			nestlevel = BeginTriggerBody(funcoid);
			exprstate = ExecPrepareExpr((Expr *) stringToNode(qual), estate);
			result = ExecEvalExprSwitchContext(exprstate, econtext, &isnull);
			fires = !isnull && DatumGetBool(result);
			FreeExecutorState(estate);

			/* A function there can't change settings, not even for LOGON */
			AtEOXact_GUC(false, nestlevel);
		}

		if (fires)
		{
			LOCAL_FCINFO(fcinfo, 0);
			FmgrInfo	flinfo;
			PgStat_FunctionCallUsage fcusage;
			EventTriggerData trigdata = {0};

			trigdata.type = T_EventTriggerData;
			trigdata.event = event->sysevent;
			trigdata.parsetree = event->stmt;
			trigdata.tag = tag;

			fmgr_info(funcoid, &flinfo);
			InitFunctionCallInfoData(*fcinfo, &flinfo, 0, InvalidOid,
									 (Node *) &trigdata, NULL);
			pgstat_init_function_usage(fcinfo, &fcusage);
			FunctionCallInvoke(fcinfo);
			pgstat_end_function_usage(&fcusage, true);
		}
	}
	PG_FINALLY();
	{
		ora_system_event = save_event;
		system_trigger_depth--;
	}
	PG_END_TRY();

	PopActiveSnapshot();
	AtEOXact_GUC(keep_settings, save_nestlevel);
	SetUserIdAndSecContext(save_userid, save_sec_context);
	MemoryContextSwitchTo(oldcxt);
	MemoryContextDelete(cxt);

	/* The next trigger and the command see what this one did */
	CommandCounterIncrement();
}

/*
 * Run one trigger for LOGON or LOGOFF in a transaction of its own.
 */
static void
run_session_trigger(SystemTriggerItem *item, const char *name, bool logon,
					Oid roleid)
{
	OraSystemEvent event = {0};

	event.sysevent = logon ? "LOGON" : "LOGOFF";
	pgstat_report_activity(STATE_RUNNING,
						   psprintf("%s trigger %s", event.sysevent, name));

	/* The body can ask for the time */
	SetCurrentStatementStartTimestamp();
	StartTransactionCommand();
	if (StatementTimeout > 0 &&
		(StatementTimeout < TransactionTimeout || TransactionTimeout == 0))
		enable_timeout_after(STATEMENT_TIMEOUT, StatementTimeout);

	run_system_trigger(item->oid, &event, CMDTAG_LOGIN, roleid, logon);

	if (get_timeout_active(STATEMENT_TIMEOUT))
		disable_timeout(STATEMENT_TIMEOUT, false);
	CommitTransactionCommand();
}

/*
 * After an error in a trigger for LOGON or LOGOFF: clean up like the main loop
 * of the backend, and report it as a warning.
 */
static void
recover_from_error(MemoryContext cxt, const char *name, bool logon)
{
	ErrorData  *edata;

	/* No other error should interrupt this */
	HOLD_INTERRUPTS();
	disable_all_timeouts(false);
	QueryCancelPending = false;

	MemoryContextSwitchTo(cxt);
	edata = CopyErrorData();
	FlushErrorState();

	AbortOutOfAnyTransaction();
	PortalErrorCleanup();
	if (MyReplicationSlot != NULL)
		ReplicationSlotRelease();
	ReplicationSlotCleanup(false);
	jit_reset_after_error();
	MemoryContextSwitchTo(cxt);
	RESUME_INTERRUPTS();

	ereport(WARNING,
			(errcode(edata->sqlerrcode),
			 name ?
			 errmsg("%s trigger %s failed: %s", logon ? "LOGON" : "LOGOFF", name,
					edata->message) :
			 errmsg("could not find the triggers for %s: %s",
					logon ? "LOGON" : "LOGOFF", edata->message),
			 edata->detail ? errdetail_internal("%s", edata->detail) : 0,
			 logon ? errhint("This error prevents the login of everybody but superusers.") : 0,
			 edata->context ? errcontext("%s", edata->context) : 0));
}

/*
 * Fire the triggers for LOGON or LOGOFF of this session.
 *
 * What counts is the user who has logged in, and not one that was set since.
 */
static void
fire_session_triggers(bool logon)
{
	int			event = logon ? SYSTEM_TRIGGER_LOGON : SYSTEM_TRIGGER_LOGOFF;
	Oid			roleid;
	bool		tolerant;
	List	   *volatile triggers = NIL;
	List	   *volatile names = NIL;
	MemoryContext cxt;
	MemoryContext oldcxt;
	volatile int next = 0;
	volatile bool done = false;

	/*
	 * Only for sessions of clients, and like event triggers not in single-user
	 * mode.  pg_upgrade must not run anybody's code.
	 */
	if (database_mode != DB_ORACLE || !AmRegularBackendProcess() ||
		am_walsender || IsBinaryUpgrade || !event_triggers ||
		!OidIsValid(MyDatabaseId))
		return;

	cxt = AllocSetContextCreate(TopMemoryContext, "session triggers",
								ALLOCSET_SMALL_SIZES);
	oldcxt = MemoryContextSwitchTo(cxt);
	roleid = GetAuthenticatedUserId();

	SetCurrentStatementStartTimestamp();
	StartTransactionCommand();
	MemoryContextSwitchTo(cxt);

	/*
	 * An error keeps the user out, but not a superuser, who has to repair it.
	 * At the end of a session nobody is there who could do something.
	 */
	tolerant = !logon || superuser_arg(roleid);

	/* After each error, go on with the next trigger */
	while (!done)
	{
		PG_TRY();
		{
			if (IsTransactionState())
			{
				if (!system_triggers_valid)
					load_system_triggers();
				foreach_ptr(SystemTriggerItem, item, system_triggers)
				{
					SystemTriggerItem *copy;
					char	   *name;
					char	   *nspname;

					if (!trigger_matches(item, event, roleid))
						continue;
					name = GetSystemTriggerName(item->oid, &nspname);
					if (name == NULL)
						continue;
					copy = palloc_object(SystemTriggerItem);
					*copy = *item;
					triggers = lappend(triggers, copy);
					names = lappend(names, quote_qualified_identifier(nspname, name));
				}
				CommitTransactionCommand();
				MemoryContextSwitchTo(cxt);
			}

			while (next < list_length(triggers))
			{
				int			i = next++;

				run_session_trigger(list_nth(triggers, i), list_nth(names, i),
									logon, roleid);
				MemoryContextSwitchTo(cxt);
			}
			done = true;
		}
		PG_CATCH();
		{
			if (!tolerant)
				PG_RE_THROW();
			recover_from_error(cxt, next > 0 ? list_nth(names, next - 1) : NULL,
							   logon);
			if (next == 0)
				done = true;
		}
		PG_END_TRY();
	}

	MemoryContextSwitchTo(oldcxt);
	MemoryContextDelete(cxt);
}

/*
 * Called when a client has connected, before its first command.  An error ends
 * the session, as there is no handler for it yet.
 *
 * Settings that the triggers change stay, because that is the main purpose of
 * such triggers.
 */
void
FireLogonTriggers(void)
{
	fire_session_triggers(true);
}

/*
 * Called when the client has ended the session or is gone.
 *
 * This isn't a callback of proc_exit(), since it has to run transactions.  So
 * the triggers don't fire if the server ends the session, with FATAL, by
 * pg_terminate_backend() or a shutdown.  They can still be terminated.
 */
void
FireLogoffTriggers(void)
{
	static bool called = false;

	/* If something goes wrong, the main loop gets here again */
	if (called)
		return;
	called = true;

	/* The client has left without a commit */
	AbortOutOfAnyTransaction();

	/* Nobody needs to be told that the client is gone */
	disable_all_timeouts(false);
	CheckClientConnectionPending = false;
	ClientConnectionLost = false;
	QueryCancelPending = false;

	fire_session_triggers(false);
}
