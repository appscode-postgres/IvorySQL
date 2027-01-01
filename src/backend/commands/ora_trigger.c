/*-------------------------------------------------------------------------
 *
 * ora_trigger.c
 *	  Oracle-style triggers with a PL/iSQL body.
 *
 * CREATE TRIGGER ... BEGIN ... END is implemented by a hidden PL/iSQL trigger
 * function, which holds the body, and an ordinary pg_trigger entry that calls
 * it.  The function depends internally on the trigger, so it goes away with
 * the trigger or its table, and cannot be dropped on its own; pg_dump skips
 * it for the same reason and dumps the body as part of the trigger.
 *
 * The body can also be a CALL statement.  A compound trigger is one entry in
 * pg_trigger, too; see pg_trigger.h for the representation of its sections, and
 * plisql_exec_compound_trigger for how they share their variables.
 *
 * pg_proc.probin marks such a function: no SQL command can set it for a
 * PL/iSQL function.  It holds the names that the REFERENCING clause gives to
 * the NEW and the OLD row.
 *
 * Like in Oracle, the body runs with the rights of the owner of the table,
 * and names in it are looked up in the schema of the table (PL/iSQL sets the
 * search path; see plisql_call_handler).  Therefore only a role that can
 * become the owner may create such a trigger: the TRIGGER privilege is not
 * enough.  The function follows its table to a new owner or schema.
 *
 * Portions Copyright (c) 2023-2026, IvorySQL Global Development Team
 *
 * IDENTIFICATION
 *	  src/backend/commands/ora_trigger.c
 *
 *-------------------------------------------------------------------------
 */
#include "postgres.h"

#include "access/autonomous.h"
#include "access/genam.h"
#include "access/htup_details.h"
#include "access/table.h"
#include "access/xact.h"
#include "catalog/catalog.h"
#include "catalog/dependency.h"
#include "catalog/indexing.h"
#include "catalog/namespace.h"
#include "catalog/partition.h"
#include "catalog/pg_class.h"
#include "catalog/pg_constraint.h"
#include "catalog/pg_depend.h"
#include "catalog/pg_language.h"
#include "catalog/pg_namespace.h"
#include "catalog/pg_proc.h"
#include "catalog/pg_system_trigger.h"
#include "catalog/pg_trigger.h"
#include "catalog/pg_type.h"
#include "commands/ora_system_trigger.h"
#include "commands/ora_trigger.h"
#include "commands/proclang.h"
#include "commands/trigger.h"
#include "mb/pg_wchar.h"
#include "miscadmin.h"
#include "nodes/makefuncs.h"
#include "nodes/parsenodes.h"
#include "nodes/plannodes.h"
#include "optimizer/optimizer.h"
#include "parser/parse_clause.h"
#include "parser/parse_collate.h"
#include "parser/parse_relation.h"
#include "rewrite/prs2lock.h"
#include "utils/acl.h"
#include "utils/builtins.h"
#include "utils/fmgroids.h"
#include "utils/guc.h"
#include "utils/inval.h"
#include "utils/lsyscache.h"
#include "utils/ora_compatible.h"
#include "utils/ora_errnum.h"
#include "utils/rel.h"
#include "utils/syscache.h"
#include "utils/varlena.h"

bool		check_mutating_tables = false;

/* The innermost statement that is changing rows, see CheckMutatingTables */
static ChangingStatement *changing_statement = NULL;

/* Is the innermost trigger one of a foreign key?  Its queries are exempt. */
static bool in_ri_trigger = false;

/* Passthrough data for inline_trigger_error_callback */
typedef struct InlineTriggerErrorArg
{
	const char *queryString;
	int			body_location;
} InlineTriggerErrorArg;

static void prepare_compound_trigger(CreateTrigStmt *stmt, Relation rel);
static List *get_trigger_order_names(List *names, Relation rel,
									 const char *clause);
static void check_trigger_order(Oid trigoid, Relation rel, List *names,
								bool follow);
static void get_row_names(const CreateTrigStmt *stmt, List **transitionRels,
						  char **newname, char **oldname);
static Node *transform_when_clause(const CreateTrigStmt *stmt, Relation rel,
								   const char *newname, const char *oldname,
								   const char *queryString, List **rtable);
static Oid	find_inline_function(Relation rel, const char *trigname);
static char *choose_function_name(const char *trigname, Oid nspoid);
static void update_trigger_function(Oid funcoid, const char *newname,
									Oid newowner, Oid newnsp);
static void inline_trigger_error_callback(void *arg);
static List *get_trigger_relations(const char *trigname);
static Oid	get_trigger_of_function(Oid funcoid, Oid trigclass);


/*
 * Execute CREATE TRIGGER with a PL/iSQL body.
 */
ObjectAddress
CreateInlineTrigger(const CreateTrigStmt *stmt, const char *queryString)
{
	CreateTrigStmt *trigstmt = copyObject(stmt);
	Relation	rel;
	Oid			relid;
	AclResult	aclresult;
	char	   *newname;
	char	   *oldname;
	char	   *rownames;
	Node	   *whenClause = NULL;
	List	   *whenRtable = NIL;
	Oid			funcoid;
	ObjectAddress trigaddr;
	ObjectAddress funcaddr;

	rel = table_openrv(stmt->relation, ShareRowExclusiveLock);
	relid = RelationGetRelid(rel);

	/*
	 * The body will run as the owner of the table.  Creating it takes the
	 * same rights as creating a function for that owner.
	 */
	if (!object_ownercheck(RelationRelationId, relid, GetUserId()))
	{
		if (pg_class_aclcheck(relid, GetUserId(), ACL_TRIGGER) == ACLCHECK_OK)
			ereport(ERROR,
					(errcode(ERRCODE_INSUFFICIENT_PRIVILEGE),
					 errmsg("must be owner of relation %s to create a trigger with a PL/iSQL body",
							RelationGetRelationName(rel)),
					 errdetail("The body of the trigger runs with the privileges of the owner of the table."),
					 errhint("Create the trigger with EXECUTE FUNCTION instead.")));
		aclcheck_error(ACLCHECK_NOT_OWNER,
					   get_relkind_objtype(rel->rd_rel->relkind),
					   RelationGetRelationName(rel));
	}
	check_can_set_role(GetUserId(), rel->rd_rel->relowner);

	aclresult = object_aclcheck(LanguageRelationId, LANG_PLISQL_OID,
								GetUserId(), ACL_USAGE);
	if (aclresult != ACLCHECK_OK)
		aclcheck_error(aclresult, OBJECT_LANGUAGE, "plisql");

	/* The trigger always lives in the schema of its table. */
	if (stmt->trigschema != NULL &&
		LookupExplicitNamespace(stmt->trigschema, false) != RelationGetNamespace(rel))
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_SCHEMA_NAME),
				 errmsg("trigger \"%s\" must be in the same schema as table \"%s\"",
						stmt->trigname, RelationGetRelationName(rel))));

	get_row_names(stmt, &trigstmt->transitionRels, &newname, &oldname);

	if (TRIGGER_IS_COMPOUND(stmt->bodytype))
		prepare_compound_trigger(trigstmt, rel);
	trigstmt->follows = get_trigger_order_names(stmt->follows, rel, "FOLLOWS");
	trigstmt->precedes = get_trigger_order_names(stmt->precedes, rel, "PRECEDES");

	if (stmt->whenClause != NULL)
	{
		if (!trigstmt->row)
			ereport(ERROR,
					(errcode(errnum_to_oracle_class_sqlstate(ORA_ERR_WHEN_IN_TABLE_TRIGGER)),
					 errmsg("WHEN clause cannot be used with statement-level triggers"),
					 TRIGGER_IS_COMPOUND(stmt->bodytype) ?
					 errhint("It needs a section for each row.") :
					 errhint("Add FOR EACH ROW.")));
		whenClause = transform_when_clause(trigstmt, rel, newname, oldname,
										   queryString, &whenRtable);
		CheckUsageOnTypesInExpr(whenClause, whenRtable, GetUserId());
	}

	if (OidIsValid(GetSystemTriggerOid(stmt->trigname, RelationGetNamespace(rel))))
		ereport(ERROR,
				(errcode(ERRCODE_DUPLICATE_OBJECT),
				 errmsg("trigger \"%s\" already exists in schema \"%s\"",
						stmt->trigname,
						get_namespace_name(RelationGetNamespace(rel)))));

	/* newname first; see GetInlineTriggerRowNames */
	rownames = pstrdup(quote_identifier_normal(newname));
	rownames = psprintf("%s, %s", rownames, quote_identifier_normal(oldname));

	/* Replacing a trigger keeps its function, if it has one. */
	funcoid = CreateTriggerBodyFunction(stmt->trigname,
										RelationGetNamespace(rel),
										rel->rd_rel->relowner,
										stmt->replace ?
										find_inline_function(rel, stmt->trigname) :
										InvalidOid,
										TRIGGEROID, stmt->body, rownames);
	CommandCounterIncrement();

	trigaddr = CreateTriggerFiringOn(trigstmt, queryString, relid, InvalidOid,
									 InvalidOid, InvalidOid, funcoid,
									 InvalidOid, whenClause, false, false,
									 stmt->disabled ? TRIGGER_DISABLED :
									 TRIGGER_FIRES_ON_ORIGIN);

	/* CreateTriggerFiringOn does this only for a WHEN clause it transformed. */
	if (whenRtable != NIL)
		recordDependencyOnExpr(&trigaddr, whenClause, whenRtable,
							   DEPENDENCY_NORMAL);

	ObjectAddressSet(funcaddr, ProcedureRelationId, funcoid);
	recordDependencyOn(&funcaddr, &trigaddr, DEPENDENCY_INTERNAL);
	CommandCounterIncrement();

	/*
	 * When a dump is restored, a trigger can be created before one that it
	 * has to follow.
	 */
	if (check_function_bodies)
	{
		check_trigger_order(trigaddr.objectId, rel, trigstmt->follows, true);
		check_trigger_order(trigaddr.objectId, rel, trigstmt->precedes, false);
	}
	if ((trigstmt->follows != NIL || trigstmt->precedes != NIL) &&
		!TriggerOrderIsPossible(relid))
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_OBJECT_DEFINITION),
				 errmsg("trigger \"%s\" would both follow and precede another trigger",
						stmt->trigname),
				 errdetail("There is a cycle in the FOLLOWS and PRECEDES clauses of the triggers of \"%s\".",
						   RelationGetRelationName(rel))));

	/*
	 * Only now does the compiler find the table of the trigger, which it
	 * needs to check the references to the columns of NEW and OLD.
	 */
	if (check_function_bodies)
		ValidateTriggerBodyFunction(funcoid, queryString, stmt->body_location);

	table_close(rel, NoLock);

	return trigaddr;
}

/*
 * Fill in the fields of a compound trigger that depend on its sections, and
 * check whether the table can have it.  See TRIGGER_TYPE_COMPOUND.
 */
static void
prepare_compound_trigger(CreateTrigStmt *stmt, Relation rel)
{
	int			sections = stmt->bodytype & TRIGGER_TYPE_COMPOUND;

	stmt->row = (sections & TRIGGER_TYPE_ROW_SECTIONS) != 0;
	stmt->timing = (sections & TRIGGER_TYPE_INSTEAD_EACH_ROW) != 0 ?
		TRIGGER_TYPE_INSTEAD : TRIGGER_TYPE_AFTER;

	if (stmt->timing == TRIGGER_TYPE_INSTEAD &&
		(sections & (TRIGGER_TYPE_BEFORE_EACH_ROW | TRIGGER_TYPE_AFTER_EACH_ROW)) != 0)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_OBJECT_DEFINITION),
				 errmsg("a compound trigger cannot have both an INSTEAD OF EACH ROW and a BEFORE or AFTER EACH ROW section"),
				 errdetail("The first is for views, and the others are for tables.")));
	if (TRIGGER_FOR_TRUNCATE(stmt->events))
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("compound triggers for TRUNCATE are not supported")));
	if (stmt->transitionRels != NIL)
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("compound triggers cannot have transition tables"),
				 errhint("Collect the rows in a variable of the trigger.")));
}

/*
 * Get the names in a FOLLOWS or PRECEDES clause without their schema, which
 * has to be that of the table.
 */
static List *
get_trigger_order_names(List *names, Relation rel, const char *clause)
{
	List	   *result = NIL;

	foreach_node(List, name, names)
	{
		char	   *nspname;
		char	   *trigname;

		DeconstructQualifiedName(name, &nspname, &trigname);
		if (nspname != NULL &&
			LookupExplicitNamespace(nspname, false) != RelationGetNamespace(rel))
			ereport(ERROR,
					(errcode(ERRCODE_INVALID_SCHEMA_NAME),
					 errmsg("trigger \"%s\" in the %s clause must be in the same schema as table \"%s\"",
							trigname, clause, RelationGetRelationName(rel))));
		result = list_append_unique(result, makeString(trigname));
	}
	return result;
}

/*
 * Get the points at which a trigger fires, as bits for the sections that a
 * compound trigger would have.
 */
static int
get_timing_points(int16 tgtype)
{
	if (TRIGGER_IS_COMPOUND(tgtype))
		return tgtype & TRIGGER_TYPE_COMPOUND;
	if (TRIGGER_FOR_INSTEAD(tgtype))
		return TRIGGER_TYPE_INSTEAD_EACH_ROW;
	if (TRIGGER_FOR_BEFORE(tgtype))
		return TRIGGER_FOR_ROW(tgtype) ? TRIGGER_TYPE_BEFORE_EACH_ROW :
			TRIGGER_TYPE_BEFORE_STATEMENT;
	return TRIGGER_FOR_ROW(tgtype) ? TRIGGER_TYPE_AFTER_EACH_ROW :
		TRIGGER_TYPE_AFTER_STATEMENT;
}

/*
 * Check whether a trigger can follow (or precede) the named ones.
 */
static void
check_trigger_order(Oid trigoid, Relation rel, List *names, bool follow)
{
	Trigger    *trigger = NULL;
	TriggerDesc *trigdesc = rel->trigdesc;

	if (names == NIL)
		return;

	for (int i = 0; i < trigdesc->numtriggers; i++)
		if (trigdesc->triggers[i].tgoid == trigoid)
			trigger = &trigdesc->triggers[i];
	Assert(trigger != NULL);

	foreach_node(String, name, names)
	{
		int			own_points = 0;
		int			points = 0;
		bool		own_queued = false;
		bool		queued = false;
		Trigger    *other = NULL;

		if (strcmp(strVal(name), trigger->tgname) == 0)
			ereport(ERROR,
					(errcode(ERRCODE_INVALID_OBJECT_DEFINITION),
					 errmsg("trigger \"%s\" cannot %s itself",
							trigger->tgname, follow ? "follow" : "precede")));

		/* A compound trigger has one entry for each section. */
		for (int i = 0; i < trigdesc->numtriggers; i++)
		{
			Trigger    *t = &trigdesc->triggers[i];
			int			point = get_timing_points(t->tgtype);
			bool		is_queued = point == TRIGGER_TYPE_AFTER_EACH_ROW &&
				!TriggerFiresAfterEachRow(t);

			if (t->tgoid == trigoid)
			{
				own_points |= point;
				own_queued |= is_queued;
			}
			else if (!t->tgisinternal && strcmp(t->tgname, strVal(name)) == 0)
			{
				other = t;
				points |= point;
				queued |= is_queued;
			}
		}

		if (other == NULL)
			ereport(ERROR,
					(errcode(ERRCODE_UNDEFINED_OBJECT),
					 errmsg("trigger \"%s\" for table \"%s\" does not exist",
							strVal(name), RelationGetRelationName(rel))));
		if ((own_points & points) == 0)
			ereport(ERROR,
					(errcode(ERRCODE_INVALID_OBJECT_DEFINITION),
					 errmsg("trigger \"%s\" cannot %s trigger \"%s\"",
							trigger->tgname, follow ? "follow" : "precede",
							other->tgname),
					 errdetail("They have no timing point in common.")));

		/* See TriggerFiresAfterEachRow */
		if ((own_points & points & TRIGGER_TYPE_AFTER_EACH_ROW) != 0 &&
			own_queued != queued && queued == follow)
			ereport(ERROR,
					(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
					 errmsg("trigger \"%s\" cannot %s trigger \"%s\"",
							trigger->tgname, follow ? "follow" : "precede",
							other->tgname),
					 errdetail("An AFTER EACH ROW trigger that uses EXECUTE FUNCTION or a transition table only fires at the end of the statement.")));
	}
}

/*
 * Split the REFERENCING clause into the names of the NEW and OLD rows, and
 * the transition tables.
 */
static void
get_row_names(const CreateTrigStmt *stmt, List **transitionRels,
			  char **newname, char **oldname)
{
	ListCell   *lc;

	*transitionRels = NIL;
	*newname = NULL;
	*oldname = NULL;

	foreach(lc, stmt->transitionRels)
	{
		TriggerTransition *tt = lfirst_node(TriggerTransition, lc);
		char	  **name = tt->isNew ? newname : oldname;

		if (tt->isTable)
		{
			*transitionRels = lappend(*transitionRels, tt);
			continue;
		}

		if (*name != NULL)
			ereport(ERROR,
					(errcode(ERRCODE_INVALID_OBJECT_DEFINITION),
					 errmsg("%s cannot be specified multiple times in the REFERENCING clause",
							tt->isNew ? "NEW" : "OLD")));
		*name = tt->name;
	}

	if (*newname == NULL)
		*newname = pstrdup("new");
	if (*oldname == NULL)
		*oldname = pstrdup("old");

	if (strcmp(*newname, *oldname) == 0)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_OBJECT_DEFINITION),
				 errmsg("the names of the OLD and NEW rows cannot be the same")));
}

/*
 * Parser hook that explains the most likely mistake in a WHEN clause.
 */
static Node *
when_clause_param_ref(ParseState *pstate, ParamRef *pref)
{
	if (IsA(pref, OraParamRef))
		ereport(ERROR,
				(errcode(ERRCODE_SYNTAX_ERROR),
				 errmsg("bind variables are not allowed in the WHEN clause of a trigger"),
				 errhint("Write NEW and OLD without a colon in the WHEN clause."),
				 parser_errposition(pstate, ((OraParamRef *) pref)->location)));
	return NULL;
}

/*
 * Transform the WHEN clause.
 *
 * This is like the code in CreateTriggerFiringOn, but the rows can have other
 * names, and all of them can be used for every event: as in Oracle, OLD is
 * all null for INSERT, and so is NEW for DELETE (see TriggerEnabled).
 */
static Node *
transform_when_clause(const CreateTrigStmt *stmt, Relation rel,
					  const char *newname, const char *oldname,
					  const char *queryString, List **rtable)
{
	ParseState *pstate = make_parsestate(NULL);
	TupleDesc	tupdesc = RelationGetDescr(rel);
	ParseNamespaceItem *nsitem;
	Node	   *whenClause;
	ListCell   *lc;

	pstate->p_sourcetext = queryString;
	pstate->p_paramref_hook = when_clause_param_ref;

	/* OLD must have varno 1, and NEW varno 2 */
	nsitem = addRangeTableEntryForRelation(pstate, rel, AccessShareLock,
										   makeAlias(oldname, NIL),
										   false, false);
	addNSItemToQuery(pstate, nsitem, false, true, true);
	nsitem = addRangeTableEntryForRelation(pstate, rel, AccessShareLock,
										   makeAlias(newname, NIL),
										   false, false);
	addNSItemToQuery(pstate, nsitem, false, true, true);

	whenClause = transformWhereClause(pstate, copyObject(stmt->whenClause),
									  EXPR_KIND_TRIGGER_WHEN, "WHEN");
	assign_expr_collations(pstate, whenClause);

	/* Not all of the NEW row is known before the statement ran. */
	foreach(lc, (stmt->timing == TRIGGER_TYPE_BEFORE ||
				 (stmt->bodytype & TRIGGER_TYPE_BEFORE_EACH_ROW) != 0) ?
			pull_var_clause(whenClause, 0) : NIL)
	{
		Var		   *var = lfirst_node(Var, lc);

		if (var->varno != PRS2_NEW_VARNO)
			continue;
		if (var->varattno < 0)
			ereport(ERROR,
					(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
					 errmsg("BEFORE trigger's WHEN condition cannot reference NEW system columns"),
					 parser_errposition(pstate, var->location)));
		if (var->varattno == 0 ?
			(tupdesc->constr &&
			 (tupdesc->constr->has_generated_stored ||
			  tupdesc->constr->has_generated_virtual)) :
			TupleDescAttr(tupdesc, var->varattno - 1)->attgenerated != '\0')
			ereport(ERROR,
					(errcode(ERRCODE_INVALID_OBJECT_DEFINITION),
					 errmsg("BEFORE trigger's WHEN condition cannot reference NEW generated columns"),
					 parser_errposition(pstate, var->location)));
	}

	*rtable = pstate->p_rtable;
	free_parsestate(pstate);

	return whenClause;
}

/*
 * Get the function with the body of the named trigger.  Returns InvalidOid if
 * there is no such trigger on the table, or it calls an ordinary function.
 */
static Oid
find_inline_function(Relation rel, const char *trigname)
{
	Oid			result = InvalidOid;
	Oid			trigoid;
	Relation	tgrel;
	ScanKeyData key[2];
	SysScanDesc scan;
	HeapTuple	tuple;

	tgrel = table_open(TriggerRelationId, AccessShareLock);
	ScanKeyInit(&key[0],
				Anum_pg_trigger_tgrelid,
				BTEqualStrategyNumber, F_OIDEQ,
				ObjectIdGetDatum(RelationGetRelid(rel)));
	ScanKeyInit(&key[1],
				Anum_pg_trigger_tgname,
				BTEqualStrategyNumber, F_NAMEEQ,
				CStringGetDatum(trigname));
	scan = systable_beginscan(tgrel, TriggerRelidNameIndexId, true,
							  NULL, 2, key);
	tuple = systable_getnext(scan);
	if (HeapTupleIsValid(tuple))
	{
		Form_pg_trigger trigform = (Form_pg_trigger) GETSTRUCT(tuple);

		/* The trigger of a partition shares the function of its parent. */
		if (GetInlineTriggerOfFunction(trigform->tgfoid, &trigoid, NULL, NULL) &&
			trigoid == trigform->oid)
			result = trigform->tgfoid;
	}
	systable_endscan(scan);
	table_close(tgrel, AccessShareLock);

	return result;
}

/*
 * Create the function that holds the body, or replace oldfuncoid if valid.
 */
Oid
CreateTriggerBodyFunction(const char *trigname, Oid nspoid, Oid owner,
						  Oid oldfuncoid, Oid rettype, const char *body,
						  const char *mark)
{
	char	   *funcname;
	ArrayType  *config = NULL;
	ObjectAddress address;

	if (OidIsValid(oldfuncoid))
		funcname = get_func_name(oldfuncoid);
	else
		funcname = choose_function_name(trigname, nspoid);

	/*
	 * PL/iSQL looks up names in the schema of the table, but a temporary
	 * table cannot be in the same schema as the objects that the body uses.
	 * Use the current search path for it instead.
	 */
	if (isAnyTempNamespace(nspoid))
		config = GUCArrayAdd(NULL, "search_path",
							 GetConfigOption("search_path", false, false));

	address = ProcedureCreate(funcname,
							  nspoid,
							  OidIsValid(oldfuncoid),	/* replace */
							  false,	/* returns set */
							  rettype,
							  owner,
							  LANG_PLISQL_OID,
							  InvalidOid,	/* validated by our caller */
							  body,
							  mark, /* probin */
							  NULL, /* prosqlbody */
							  PROKIND_FUNCTION,
							  true, /* security_definer */
							  false,	/* leakproof */
							  false,	/* isStrict */
							  PROVOLATILE_VOLATILE,
							  PROPARALLEL_UNSAFE,
							  buildoidvector(NULL, 0),
							  PointerGetDatum(NULL),	/* allParameterTypes */
							  PointerGetDatum(NULL),	/* parameterModes */
							  PointerGetDatum(NULL),	/* parameterNames */
							  NIL,	/* parameterDefaults */
							  PointerGetDatum(NULL),	/* trftypes */
							  NIL,	/* trfoids */
							  PointerGetDatum(config),
							  InvalidOid,	/* prosupport */
							  100,	/* procost */
							  0,	/* prorows */
							  PointerGetDatum(NULL),	/* parametertypeNames */
							  NULL);	/* rettypeName */
	CommandCounterIncrement();

	/* Set the privileges, and forget what default privileges added. */
	update_trigger_function(address.objectId, NULL, owner, InvalidOid);

	return address.objectId;
}

/*
 * Choose a name that no function without arguments has in the schema.
 */
static char *
choose_function_name(const char *trigname, Oid nspoid)
{
	oidvector  *noargs = buildoidvector(NULL, 0);
	char	   *result;
	char		suffix[32] = "$trigger";

	for (int n = 1;; n++)
	{
		int			len = pg_mbcliplen(trigname, strlen(trigname),
									   NAMEDATALEN - 1 - strlen(suffix));

		result = psprintf("%.*s%s", len, trigname, suffix);
		if (!SearchSysCacheExists3(PROCNAMEARGSNSP,
								   CStringGetDatum(result),
								   PointerGetDatum(noargs),
								   ObjectIdGetDatum(nspoid)))
			return result;
		snprintf(suffix, sizeof(suffix), "$trigger%d", n);
	}
}

/*
 * Change the name, the owner or the schema of the function of a trigger.
 * Arguments that are NULL or InvalidOid leave that property alone.
 */
static void
update_trigger_function(Oid funcoid, const char *newname, Oid newowner,
						Oid newnsp)
{
	Relation	procrel;
	HeapTuple	tuple;
	HeapTuple	newtuple;
	Form_pg_proc procform;
	Oid			oldnsp;
	NameData	namedata;
	Datum		values[Natts_pg_proc] = {0};
	bool		nulls[Natts_pg_proc] = {0};
	bool		replaces[Natts_pg_proc] = {0};

	procrel = table_open(ProcedureRelationId, RowExclusiveLock);
	tuple = SearchSysCacheCopy1(PROCOID, ObjectIdGetDatum(funcoid));
	if (!HeapTupleIsValid(tuple))
		elog(ERROR, "cache lookup failed for function %u", funcoid);
	procform = (Form_pg_proc) GETSTRUCT(tuple);
	oldnsp = procform->pronamespace;

	if (newname != NULL)
	{
		namestrcpy(&namedata, newname);
		values[Anum_pg_proc_proname - 1] = NameGetDatum(&namedata);
		replaces[Anum_pg_proc_proname - 1] = true;
	}
	if (OidIsValid(newowner))
	{
		AclItem		aclitem;

		/* Nobody else needs to call it; triggers do not check at run time. */
		aclitem.ai_grantee = newowner;
		aclitem.ai_grantor = newowner;
		ACLITEM_SET_PRIVS_GOPTIONS(aclitem, ACL_EXECUTE, ACL_NO_RIGHTS);

		values[Anum_pg_proc_proowner - 1] = ObjectIdGetDatum(newowner);
		replaces[Anum_pg_proc_proowner - 1] = true;
		values[Anum_pg_proc_proacl - 1] =
			PointerGetDatum(aclupdate(make_empty_acl(), &aclitem,
									  ACL_MODECHG_ADD, newowner,
									  DROP_RESTRICT));
		replaces[Anum_pg_proc_proacl - 1] = true;
	}
	if (OidIsValid(newnsp))
	{
		values[Anum_pg_proc_pronamespace - 1] = ObjectIdGetDatum(newnsp);
		replaces[Anum_pg_proc_pronamespace - 1] = true;
	}

	newtuple = heap_modify_tuple(tuple, RelationGetDescr(procrel),
								 values, nulls, replaces);
	CatalogTupleUpdate(procrel, &newtuple->t_self, newtuple);

	/*
	 * The dependency of the table (or the trigger ON SCHEMA or ON DATABASE) on
	 * its owner covers the function as well.
	 * With one of its own, DROP OWNED would try to drop the function and fail
	 * because the trigger needs it.
	 */
	if (OidIsValid(newowner))
		deleteSharedDependencyRecordsFor(ProcedureRelationId, funcoid, 0);

	if (OidIsValid(newnsp) && newnsp != oldnsp &&
		changeDependencyFor(ProcedureRelationId, funcoid,
							NamespaceRelationId, oldnsp, newnsp) != 1)
		elog(ERROR, "could not change schema dependency for function %u",
			 funcoid);

	table_close(procrel, RowExclusiveLock);
	CommandCounterIncrement();
}

/*
 * Compile the body, and report errors with a position in the command, if it
 * contains the body.
 */
void
ValidateTriggerBodyFunction(Oid funcoid, const char *queryString,
							int body_location)
{
	HeapTuple	langtup;
	Oid			validator;
	InlineTriggerErrorArg arg;
	ErrorContextCallback errcallback;

	langtup = SearchSysCache1(LANGOID, ObjectIdGetDatum(LANG_PLISQL_OID));
	if (!HeapTupleIsValid(langtup))
		elog(ERROR, "cache lookup failed for language %u", LANG_PLISQL_OID);
	validator = ((Form_pg_language) GETSTRUCT(langtup))->lanvalidator;
	ReleaseSysCache(langtup);

	arg.queryString = queryString;
	arg.body_location = body_location;
	errcallback.callback = inline_trigger_error_callback;
	errcallback.arg = &arg;
	errcallback.previous = error_context_stack;
	error_context_stack = &errcallback;

	OidFunctionCall1(validator, ObjectIdGetDatum(funcoid));

	error_context_stack = errcallback.previous;
}

/*
 * The compiler reports positions in the body as an internal query.  As the
 * body is a verbatim part of the command, turn them into real positions.
 */
static void
inline_trigger_error_callback(void *arg)
{
	InlineTriggerErrorArg *info = (InlineTriggerErrorArg *) arg;
	int			pos = getinternalerrposition();

	if (pos <= 0 || info->queryString == NULL || info->body_location < 0)
		return;

	/* The compiler doesn't see CALL alone, see INLINE_TRIGGER_CALL_PREFIX. */
	if (pg_strncasecmp(info->queryString + info->body_location, "call", 4) == 0)
		pos -= strlen(INLINE_TRIGGER_CALL_PREFIX);

	errposition(pos + pg_mbstrlen_with_len(info->queryString,
										   info->body_location));
	internalerrposition(0);
	internalerrquery(NULL);
}

/*
 * Does the function hold the body of a trigger of any kind?
 */
bool
IsTriggerBodyFunction(HeapTuple proctup)
{
	Form_pg_proc procform = (Form_pg_proc) GETSTRUCT(proctup);

	return (procform->prorettype == TRIGGEROID ||
			procform->prorettype == EVENT_TRIGGEROID) &&
		procform->prolang == LANG_PLISQL_OID &&
		!heap_attisnull(proctup, Anum_pg_proc_probin, NULL);
}

/*
 * If the function holds the body of a trigger, return true and the names that
 * NEW and OLD have in it.  A trigger ON SCHEMA or ON DATABASE has no rows.
 */
bool
GetInlineTriggerRowNames(HeapTuple proctup, char **newname, char **oldname)
{
	Form_pg_proc procform = (Form_pg_proc) GETSTRUCT(proctup);
	Datum		datum;
	bool		isnull;
	List	   *names;

	if (procform->prorettype != TRIGGEROID ||
		procform->prolang != LANG_PLISQL_OID)
		return false;
	datum = SysCacheGetAttr(PROCOID, proctup, Anum_pg_proc_probin, &isnull);
	if (isnull)
		return false;

	/* Unlike SplitIdentifierString, this leaves the case of the names alone. */
	if (!SplitGUCList(TextDatumGetCString(datum), ',', &names) ||
		list_length(names) != 2)
		elog(ERROR, "invalid probin for trigger function %u", procform->oid);
	if (newname != NULL)
		*newname = (char *) linitial(names);
	if (oldname != NULL)
		*oldname = (char *) lsecond(names);
	return true;
}

/* ----------------------------------------------------------------
 *		ORA-04091: tables that a running statement changes
 *
 * In Oracle, the code that a statement causes to run, in triggers for each row
 * and in functions, can't use the table whose rows the statement changes, since
 * the result would depend on the order of the rows.  PostgreSQL has no such
 * rule: the code sees the rows that have been changed so far.  Applications
 * can rely on either, so this is only checked with
 * ivorysql.check_mutating_tables.
 *
 * As in Oracle, these can use the table:
 *	- triggers of the statement itself that don't fire for each row
 *	- INSERT with VALUES for a single row, until the row has been inserted
 *	- autonomous transactions, which don't see the changes anyway
 *
 * The statements are remembered even if the parameter is off, as it can change
 * while they run.
 * ----------------------------------------------------------------
 */

/*
 * The caller must call EndChangingStatement even if there is an error.
 */
void
BeginChangingStatement(ChangingStatement *stmt, List *perminfos, bool single_row)
{
	stmt->perminfos = perminfos;
	stmt->single_row = single_row;
	stmt->active = !single_row;
	stmt->save_in_ri_trigger = in_ri_trigger;
	stmt->outer = changing_statement;
	in_ri_trigger = false;
	changing_statement = stmt;
}

void
EndChangingStatement(ChangingStatement *stmt)
{
	changing_statement = stmt->outer;
	in_ri_trigger = stmt->save_in_ri_trigger;
}

/*
 * INSERT ... VALUES with more rows has a plan node for them.
 */
bool
IsSingleRowInsert(PlannedStmt *pstmt)
{
	Plan	   *plan = pstmt->planTree;

	return pstmt->commandType == CMD_INSERT && !pstmt->hasModifyingCTE &&
		IsA(plan, ModifyTable) &&
		IsA(outerPlan(plan), Result) && outerPlan(outerPlan(plan)) == NULL;
}

/*
 * Called around each trigger.  It belongs to the innermost statement, if there
 * is one: a deferred trigger can fire at the end of the transaction.
 */
void
BeginTriggerOfStatement(TriggerData *trigdata, ChangingStatementState *state)
{
	ChangingStatement *stmt = changing_statement;

	state->in_ri_trigger = in_ri_trigger;
	in_ri_trigger =
		RI_FKey_trigger_type(trigdata->tg_trigger->tgfoid) != RI_TRIGGER_NONE;

	if (stmt == NULL)
		return;
	state->active = stmt->active;
	if (!TRIGGER_FIRED_FOR_ROW(trigdata->tg_event))
		stmt->active = false;
	else
		stmt->active = !stmt->single_row ||
			TRIGGER_FIRED_AFTER(trigdata->tg_event);
}

void
EndTriggerOfStatement(ChangingStatementState *state)
{
	in_ri_trigger = state->in_ri_trigger;
	if (changing_statement != NULL)
		changing_statement->active = state->active;
}

/* For rows, a partition is the same as its table */
static Oid
get_partition_root(Oid relid)
{
	if (get_rel_relispartition(relid))
	{
		List	   *ancestors = get_partition_ancestors(relid);

		if (ancestors != NIL)
			relid = llast_oid(ancestors);
	}
	return relid;
}

/*
 * Does the statement change rows of the table, or can it do so by way of
 * foreign keys?  *visited are the tables that were looked at already.
 */
static bool
statement_changes_table(ChangingStatement *stmt, Oid relid, AclMode perms,
						List **visited)
{
	Relation	conrel;
	ScanKeyData key;
	SysScanDesc scan;
	HeapTuple	tuple;
	List	   *parents = NIL;
	List	   *parent_perms = NIL;
	ListCell   *lc1,
			   *lc2;

	foreach_node(RTEPermissionInfo, perminfo, stmt->perminfos)
	{
		if ((perminfo->requiredPerms & perms) != 0 &&
			get_rel_relkind(perminfo->relid) != RELKIND_VIEW &&
			get_partition_root(perminfo->relid) == relid)
			return true;
	}

	/* ON DELETE CASCADE, ON UPDATE CASCADE and so on of this table */
	if (list_member_oid(*visited, relid))
		return false;
	*visited = lappend_oid(*visited, relid);

	conrel = table_open(ConstraintRelationId, AccessShareLock);
	ScanKeyInit(&key,
				Anum_pg_constraint_conrelid,
				BTEqualStrategyNumber, F_OIDEQ,
				ObjectIdGetDatum(relid));
	scan = systable_beginscan(conrel, ConstraintRelidTypidNameIndexId, true,
							  NULL, 1, &key);
	while (HeapTupleIsValid(tuple = systable_getnext(scan)))
	{
		Form_pg_constraint con = (Form_pg_constraint) GETSTRUCT(tuple);
		AclMode		by = 0;

		if (con->contype != CONSTRAINT_FOREIGN)
			continue;
		if (con->confdeltype != FKCONSTR_ACTION_NOACTION &&
			con->confdeltype != FKCONSTR_ACTION_RESTRICT)
			by |= ACL_DELETE;
		if (con->confupdtype != FKCONSTR_ACTION_NOACTION &&
			con->confupdtype != FKCONSTR_ACTION_RESTRICT)
			by |= ACL_UPDATE;
		if (by != 0)
		{
			parents = lappend_oid(parents, get_partition_root(con->confrelid));
			parent_perms = lappend_int(parent_perms, (int) by);
		}
	}
	systable_endscan(scan);
	table_close(conrel, AccessShareLock);

	forboth(lc1, parents, lc2, parent_perms)
	{
		if (statement_changes_table(stmt, lfirst_oid(lc1),
									(AclMode) lfirst_int(lc2), visited))
			return true;
	}
	return false;
}

/*
 * Raise an error if a query uses a table that a statement is changing that
 * has caused the query.
 */
void
CheckMutatingTables(List *perminfos)
{
	if (changing_statement == NULL || in_ri_trigger)
		return;

	foreach_node(RTEPermissionInfo, perminfo, perminfos)
	{
		Oid			relid;

		if (IsCatalogRelationOid(perminfo->relid))
			continue;
		relid = get_partition_root(perminfo->relid);

		for (ChangingStatement *stmt = changing_statement;
			 stmt != NULL; stmt = stmt->outer)
		{
			List	   *visited = NIL;

			if (stmt->active &&
				statement_changes_table(stmt, relid,
										ACL_INSERT | ACL_UPDATE | ACL_DELETE,
										&visited))
				ereport(ERROR,
						(errcode(ERRCODE_TRIGGERED_DATA_CHANGE_VIOLATION),
						 errmsg("ORA-04091: table %s is mutating, trigger/function may not see it",
								quote_qualified_identifier(get_namespace_name(get_rel_namespace(relid)),
														   get_rel_name(relid))),
						 errdetail("The statement that has caused this query is still changing rows of the table."),
						 errhint("Use a trigger for the whole statement, or a compound trigger, or turn off \"ivorysql.check_mutating_tables\".")));
		}
	}
}

/* An autonomous transaction can use the tables */
void
AtSuspend_ChangingStatement(void)
{
	SET_ASIDE(changing_statement);
	SET_ASIDE(in_ri_trigger);
}

/*
 * Get the trigger in the given catalog whose body the function holds, or
 * InvalidOid if there is none.
 */
static Oid
get_trigger_of_function(Oid funcoid, Oid trigclass)
{
	Oid			result = InvalidOid;
	HeapTuple	proctup;
	Relation	rel;
	ScanKeyData key[2];
	SysScanDesc scan;
	HeapTuple	tuple;

	/* Checking for the mark first avoids a scan for all other functions. */
	proctup = SearchSysCache1(PROCOID, ObjectIdGetDatum(funcoid));
	if (!HeapTupleIsValid(proctup))
		return InvalidOid;
	if (!IsTriggerBodyFunction(proctup))
	{
		ReleaseSysCache(proctup);
		return InvalidOid;
	}
	ReleaseSysCache(proctup);

	rel = table_open(DependRelationId, AccessShareLock);
	ScanKeyInit(&key[0],
				Anum_pg_depend_classid,
				BTEqualStrategyNumber, F_OIDEQ,
				ObjectIdGetDatum(ProcedureRelationId));
	ScanKeyInit(&key[1],
				Anum_pg_depend_objid,
				BTEqualStrategyNumber, F_OIDEQ,
				ObjectIdGetDatum(funcoid));
	scan = systable_beginscan(rel, DependDependerIndexId, true,
							  NULL, 2, key);
	while (HeapTupleIsValid(tuple = systable_getnext(scan)))
	{
		Form_pg_depend depform = (Form_pg_depend) GETSTRUCT(tuple);

		if (depform->refclassid == trigclass &&
			depform->deptype == DEPENDENCY_INTERNAL)
		{
			result = depform->refobjid;
			break;
		}
	}
	systable_endscan(scan);
	table_close(rel, AccessShareLock);

	return result;
}

/*
 * If the function holds the body of a trigger ON SCHEMA or ON DATABASE, return
 * that trigger, else InvalidOid.
 */
Oid
GetSystemTriggerOfFunction(Oid funcoid)
{
	return get_trigger_of_function(funcoid, SystemTriggerRelationId);
}

/*
 * If the function holds the body of a table trigger, return true and that
 * trigger.
 */
bool
GetInlineTriggerOfFunction(Oid funcoid, Oid *trigoid, Oid *relid,
						   int16 *tgtype)
{
	Oid			result = get_trigger_of_function(funcoid, TriggerRelationId);

	if (!OidIsValid(result))
		return false;
	if (trigoid != NULL)
		*trigoid = result;

	if (relid != NULL || tgtype != NULL)
	{
		Relation	rel;
		ScanKeyData key[1];
		SysScanDesc scan;
		HeapTuple	tuple;

		rel = table_open(TriggerRelationId, AccessShareLock);
		ScanKeyInit(&key[0],
					Anum_pg_trigger_oid,
					BTEqualStrategyNumber, F_OIDEQ,
					ObjectIdGetDatum(result));
		scan = systable_beginscan(rel, TriggerOidIndexId, true,
								  NULL, 1, key);
		tuple = systable_getnext(scan);
		if (!HeapTupleIsValid(tuple))
			elog(ERROR, "could not find tuple for trigger %u", result);
		if (relid != NULL)
			*relid = ((Form_pg_trigger) GETSTRUCT(tuple))->tgrelid;
		if (tgtype != NULL)
			*tgtype = ((Form_pg_trigger) GETSTRUCT(tuple))->tgtype;
		systable_endscan(scan);
		table_close(rel, AccessShareLock);
	}

	return true;
}

/*
 * Complain if the function holds the body of a trigger.
 *
 * Changes to the function alone would be lost in a dump, and another trigger
 * that calls it would run code of its owner on data that somebody else chose.
 */
void
CheckNotInlineTriggerFunction(Oid funcoid)
{
	Oid			trigclass = TriggerRelationId;
	Oid			trigoid;

	if (!GetInlineTriggerOfFunction(funcoid, &trigoid, NULL, NULL))
	{
		trigclass = SystemTriggerRelationId;
		trigoid = GetSystemTriggerOfFunction(funcoid);
	}

	if (OidIsValid(trigoid))
	{
		ObjectAddress address;

		ObjectAddressSet(address, trigclass, trigoid);
		ereport(ERROR,
				(errcode(ERRCODE_WRONG_OBJECT_TYPE),
				 errmsg("function \"%s\" is the body of a trigger",
						get_func_name(funcoid)),
				 errdetail("It belongs to %s.",
						   getObjectDescription(&address, false)),
				 errhint("Use CREATE OR REPLACE TRIGGER to change the trigger.")));
	}
}

/*
 * Give the functions of all triggers of a table a new owner or schema.
 */
void
AlterInlineTriggerFunctions(Oid relid, Oid newowner, Oid newnsp)
{
	List	   *funcoids = NIL;
	Relation	tgrel;
	ScanKeyData key;
	SysScanDesc scan;
	HeapTuple	tuple;
	ListCell   *lc;

	tgrel = table_open(TriggerRelationId, AccessShareLock);
	ScanKeyInit(&key,
				Anum_pg_trigger_tgrelid,
				BTEqualStrategyNumber, F_OIDEQ,
				ObjectIdGetDatum(relid));
	scan = systable_beginscan(tgrel, TriggerRelidNameIndexId, true,
							  NULL, 1, &key);
	while (HeapTupleIsValid(tuple = systable_getnext(scan)))
	{
		Form_pg_trigger trigform = (Form_pg_trigger) GETSTRUCT(tuple);
		Oid			trigoid;

		/* The function of a partition's trigger belongs to the parent. */
		if (GetInlineTriggerOfFunction(trigform->tgfoid, &trigoid, NULL, NULL) &&
			trigoid == trigform->oid)
			funcoids = lappend_oid(funcoids, trigform->tgfoid);
	}
	systable_endscan(scan);
	table_close(tgrel, AccessShareLock);

	foreach(lc, funcoids)
	{
		Oid			funcoid = lfirst_oid(lc);
		char	   *newname = NULL;

		if (OidIsValid(newnsp))
		{
			char	   *funcname = get_func_name(funcoid);

			/* Its name may be taken in the new schema. */
			if (newnsp == get_func_namespace(funcoid))
				continue;
			if (SearchSysCacheExists3(PROCNAMEARGSNSP,
									  CStringGetDatum(funcname),
									  PointerGetDatum(buildoidvector(NULL, 0)),
									  ObjectIdGetDatum(newnsp)))
				newname = choose_function_name(funcname, newnsp);
		}
		update_trigger_function(funcoid, newname, newowner, newnsp);
	}
}

/*
 * Rename the function of a trigger after the trigger was renamed, so that
 * error messages from the body show the new name.
 */
void
RenameInlineTriggerFunction(Oid funcoid, Oid trigoid, const char *newtrigname)
{
	Oid			owntrigoid;

	if (GetInlineTriggerOfFunction(funcoid, &owntrigoid, NULL, NULL) &&
		owntrigoid == trigoid)
		RenameTriggerBodyFunction(funcoid, newtrigname);
}

void
RenameTriggerBodyFunction(Oid funcoid, const char *newtrigname)
{
	update_trigger_function(funcoid,
							choose_function_name(newtrigname,
												 get_func_namespace(funcoid)),
							InvalidOid, InvalidOid);
}

void
ChangeTriggerBodyFunctionOwner(Oid funcoid, Oid newowner)
{
	update_trigger_function(funcoid, NULL, newowner, InvalidOid);
}

/*
 * Drop the function that held the body of a trigger, after the trigger was
 * replaced by one that calls another function.
 */
void
DropReplacedInlineTriggerFunction(Oid funcoid, Oid trigoid)
{
	Oid			owntrigoid;
	ObjectAddress address;

	if (!GetInlineTriggerOfFunction(funcoid, &owntrigoid, NULL, NULL) ||
		owntrigoid != trigoid)
		return;

	deleteDependencyRecordsForClass(ProcedureRelationId, funcoid,
									TriggerRelationId, DEPENDENCY_INTERNAL);
	/* make the new dependencies of the trigger visible, too */
	CommandCounterIncrement();

	ObjectAddressSet(address, ProcedureRelationId, funcoid);
	performDeletion(&address, DROP_RESTRICT, PERFORM_DELETION_INTERNAL);
}

/*
 * Execute ALTER TRIGGER or DROP TRIGGER without a table name.
 *
 * Find the table, and execute the equivalent command that names it.  That
 * command does all the permission checks.  The caller has looked for triggers
 * ON SCHEMA and ON DATABASE, see IsSystemTriggerCommand.
 */
void
ExecOraTrigStmt(OraTrigStmt *stmt, PlannedStmt *pstmt, const char *queryString,
				ProcessUtilityContext context, ParamListInfo params,
				QueryEnvironment *queryEnv, DestReceiver *dest)
{
	Oid			relid;
	Oid			systrigoid;
	char	   *nspname;
	char	   *relname;
	char	   *trigname = strVal(llast(stmt->trigname));
	Node	   *newstmt = NULL;
	PlannedStmt *wrapper;

	FindOraTrigger(stmt->trigname, stmt->missing_ok, &relid, &systrigoid);
	if (!OidIsValid(relid))
	{
		ereport(NOTICE,
				(errmsg("trigger \"%s\" does not exist, skipping",
						NameListToString(stmt->trigname))));
		return;
	}
	nspname = get_namespace_name(get_rel_namespace(relid));
	relname = get_rel_name(relid);
	if (nspname == NULL || relname == NULL)
		elog(ERROR, "cache lookup failed for relation %u", relid);

	switch (stmt->action)
	{
		case ORA_TRIG_COMPILE:
			{
				Relation	rel;
				Oid			funcoid;

				if (!object_ownercheck(RelationRelationId, relid, GetUserId()))
					aclcheck_error(ACLCHECK_NOT_OWNER,
								   get_relkind_objtype(get_rel_relkind(relid)),
								   relname);

				/* There is nothing to do for the EXECUTE FUNCTION form. */
				rel = table_open(relid, AccessShareLock);
				funcoid = find_inline_function(rel, trigname);
				if (OidIsValid(funcoid))
					ValidateTriggerBodyFunction(funcoid, NULL, -1);
				table_close(rel, NoLock);
				return;
			}
		case ORA_TRIG_ENABLE:
		case ORA_TRIG_DISABLE:
			{
				AlterTableStmt *n = makeNode(AlterTableStmt);
				AlterTableCmd *cmd = makeNode(AlterTableCmd);

				cmd->subtype = (stmt->action == ORA_TRIG_ENABLE) ?
					AT_EnableTrig : AT_DisableTrig;
				cmd->name = trigname;
				n->relation = makeRangeVar(nspname, relname, -1);
				n->cmds = list_make1(cmd);
				n->objtype = OBJECT_TABLE;
				newstmt = (Node *) n;
				break;
			}
		case ORA_TRIG_RENAME:
			{
				RenameStmt *n = makeNode(RenameStmt);

				n->renameType = OBJECT_TRIGGER;
				n->relation = makeRangeVar(nspname, relname, -1);
				n->subname = trigname;
				n->newname = stmt->newname;
				newstmt = (Node *) n;
				break;
			}
		case ORA_TRIG_OWNER:
			ereport(ERROR,
					(errcode(ERRCODE_WRONG_OBJECT_TYPE),
					 errmsg("cannot change the owner of trigger \"%s\"", trigname),
					 errdetail("It belongs to the owner of table \"%s\".", relname)));
			break;
		case ORA_TRIG_DROP:
			{
				DropStmt   *n = makeNode(DropStmt);

				n->removeType = OBJECT_TRIGGER;
				n->objects = list_make1(list_make3(makeString(nspname),
												   makeString(relname),
												   makeString(trigname)));
				n->behavior = stmt->behavior;
				n->missing_ok = stmt->missing_ok;
				newstmt = (Node *) n;
				break;
			}
	}

	wrapper = makeNode(PlannedStmt);
	wrapper->commandType = CMD_UTILITY;
	wrapper->canSetTag = false;
	wrapper->utilityStmt = newstmt;
	wrapper->stmt_location = pstmt->stmt_location;
	wrapper->stmt_len = pstmt->stmt_len;

	/* The DDL triggers fire for the command that the user gave */
	SkipDDLEvent(newstmt);

	ProcessUtility(wrapper, queryString, false, context, params, queryEnv,
				   dest, NULL);
}

/*
 * Get the tables that have a trigger with this name.
 */
static List *
get_trigger_relations(const char *trigname)
{
	List	   *relids = NIL;
	Relation	tgrel;
	ScanKeyData key;
	SysScanDesc scan;
	HeapTuple	tuple;

	/* No index has the name first, but pg_trigger is seldom large. */
	tgrel = table_open(TriggerRelationId, AccessShareLock);
	ScanKeyInit(&key,
				Anum_pg_trigger_tgname,
				BTEqualStrategyNumber, F_NAMEEQ,
				CStringGetDatum(trigname));
	scan = systable_beginscan(tgrel, InvalidOid, false, NULL, 1, &key);
	while (HeapTupleIsValid(tuple = systable_getnext(scan)))
	{
		Form_pg_trigger trigform = (Form_pg_trigger) GETSTRUCT(tuple);

		/* The triggers of partitions follow the one of their parent. */
		if (!trigform->tgisinternal && !OidIsValid(trigform->tgparentid))
			relids = lappend_oid(relids, trigform->tgrelid);
	}
	systable_endscan(scan);
	table_close(tgrel, AccessShareLock);

	return relids;
}

/*
 * Does a table in the schema have a trigger with this name?
 */
bool
SchemaHasTableTrigger(Oid nspoid, const char *trigname)
{
	foreach_oid(relid, get_trigger_relations(trigname))
	{
		if (get_rel_namespace(relid) == nspoid)
			return true;
	}
	return false;
}

/*
 * Find a trigger from its possibly schema-qualified name.  This returns either
 * its table, or the OID of a trigger ON SCHEMA or ON DATABASE.  The other one
 * is InvalidOid, and both are if there is no such trigger.
 *
 * Without a schema, the first one in the search path that has such a trigger
 * counts, as for the names of other objects.
 */
void
FindOraTrigger(List *names, bool missing_ok, Oid *relid, Oid *systrigoid)
{
	char	   *nspname;
	char	   *trigname;
	List	   *schemas;
	List	   *relids;

	*relid = InvalidOid;
	*systrigoid = InvalidOid;

	switch (list_length(names))
	{
		case 1:
			nspname = NULL;
			trigname = strVal(linitial(names));
			break;
		case 2:
			nspname = strVal(linitial(names));
			trigname = strVal(lsecond(names));
			break;
		default:
			ereport(ERROR,
					(errcode(ERRCODE_SYNTAX_ERROR),
					 errmsg("improper qualified name (too many dotted names): %s",
							NameListToString(names))));
	}

	if (nspname != NULL)
	{
		Oid			nspoid = LookupExplicitNamespace(nspname, missing_ok);

		schemas = OidIsValid(nspoid) ? list_make1_oid(nspoid) : NIL;
	}
	else
		schemas = fetch_search_path(true);

	relids = get_trigger_relations(trigname);

	foreach_oid(nspoid, schemas)
	{
		*systrigoid = GetSystemTriggerOid(trigname, nspoid);

		foreach_oid(id, relids)
		{
			if (get_rel_namespace(id) != nspoid)
				continue;
			if (OidIsValid(*relid))
				ereport(ERROR,
						(errcode(ERRCODE_AMBIGUOUS_ALIAS),
						 errmsg("trigger name \"%s\" is not unique",
								NameListToString(names)),
						 errdetail("More than one table in schema \"%s\" has a trigger with this name.",
								   get_namespace_name(nspoid)),
						 errhint("Specify the table with ON table_name.")));
			*relid = id;
		}

		/* Only CREATE TRIGGER with EXECUTE FUNCTION allows this */
		if (OidIsValid(*relid) && OidIsValid(*systrigoid))
			ereport(ERROR,
					(errcode(ERRCODE_AMBIGUOUS_ALIAS),
					 errmsg("trigger name \"%s\" is not unique",
							NameListToString(names)),
					 errdetail("Schema \"%s\" has a trigger ON SCHEMA or ON DATABASE and a table with a trigger of this name.",
							   get_namespace_name(nspoid)),
					 errhint("Rename the trigger of the table with ALTER TRIGGER ... ON table_name.")));
		if (OidIsValid(*relid) || OidIsValid(*systrigoid))
			return;
	}

	if (!missing_ok)
		ereport(ERROR,
				(errcode(ERRCODE_UNDEFINED_OBJECT),
				 errmsg("trigger \"%s\" does not exist",
						NameListToString(names))));
}

/*
 * Prepare the session for running the body of an Oracle-style trigger, or for
 * its WHEN clause if that runs with the same rights.
 *
 * The body runs with the rights of the owner of the table, so the caller must
 * not be able to choose which objects the names in it refer to: look them up
 * in the schema of the table (and pg_catalog and sys), and in the temporary
 * schema only as a last resort.  A trigger ON SCHEMA or ON DATABASE looks them
 * up in its own schema, and not in the schema public, where others can perhaps
 * create objects: everybody who uses the database can make it fire.  Also, the
 * body is in Oracle syntax, even if the session that fires the trigger is in
 * PostgreSQL mode.
 *
 * Returns the GUC nesting level to undo this with, or -1 if the function is
 * not the body of a trigger.
 */
int
BeginTriggerBody(Oid funcoid)
{
	HeapTuple	proctup;
	bool		isnull;
	Oid			nspoid;
	int			nestlevel;

	proctup = SearchSysCache1(PROCOID, ObjectIdGetDatum(funcoid));
	if (!HeapTupleIsValid(proctup))
		elog(ERROR, "cache lookup failed for function %u", funcoid);
	if (!IsTriggerBodyFunction(proctup))
	{
		ReleaseSysCache(proctup);
		return -1;
	}
	nspoid = ((Form_pg_proc) GETSTRUCT(proctup))->pronamespace;

	nestlevel = NewGUCNestLevel();

	/* The trigger of a temporary table has its search path in proconfig. */
	(void) SysCacheGetAttr(PROCOID, proctup, Anum_pg_proc_proconfig, &isnull);
	if (isnull)
	{
		char	   *nspname = get_namespace_name(nspoid);
		bool		table_trigger = GetInlineTriggerRowNames(proctup, NULL, NULL);

		if (nspname == NULL)
			elog(ERROR, "cache lookup failed for schema %u", nspoid);
		(void) set_config_option("search_path",
								 psprintf(table_trigger ?
										  "%s, public, pg_temp" : "%s, pg_temp",
										  quote_identifier_normal(nspname)),
								 PGC_USERSET, PGC_S_SESSION,
								 GUC_ACTION_SAVE, true, 0, false);
	}
	ReleaseSysCache(proctup);

	if (compatible_db != ORA_PARSER)
		(void) set_config_option("ivorysql.compatible_mode", "oracle",
								 PGC_USERSET, PGC_S_SESSION,
								 GUC_ACTION_SAVE, true, 0, false);

	return nestlevel;
}
