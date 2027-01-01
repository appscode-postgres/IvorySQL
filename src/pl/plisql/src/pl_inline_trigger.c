/*-------------------------------------------------------------------------
 *
 * pl_inline_trigger.c
 *	  Support for the bodies of Oracle-style triggers.
 *
 * CREATE TRIGGER ... BEGIN ... END stores the body as a hidden trigger
 * function (see commands/ora_trigger.c).  It differs from an ordinary trigger
 * function in these points:
 *
 * - The rows are :NEW and :OLD, or what the REFERENCING clause calls them,
 *   and only their columns can be used.  They are records in the outermost
 *   namespace, under the names ":new" and ":old" that no variable can have.
 * - INSERTING, UPDATING, UPDATING('column') and DELETING tell the event.
 * - There is nothing to return.
 * - It runs with the rights of the owner of the table, and looks up names in
 *   the schema of the table.
 *
 * A compound trigger is one function with a block for each of its sections.
 * See plisql_exec_compound_trigger for how it runs.
 *
 * Portions Copyright (c) 2023-2026, IvorySQL Global Development Team
 *
 * IDENTIFICATION
 *	  src/pl/plisql/src/pl_inline_trigger.c
 *
 *-------------------------------------------------------------------------
 */
#include "postgres.h"

#include "access/htup_details.h"
#include "access/sysattr.h"
#include "catalog/namespace.h"
#include "catalog/pg_attribute.h"
#include "catalog/pg_collation.h"
#include "catalog/pg_proc.h"
#include "catalog/pg_trigger.h"
#include "catalog/pg_type.h"
#include "commands/ora_trigger.h"
#include "nodes/makefuncs.h"
#include "parser/parse_expr.h"
#include "port/pg_bitutils.h"
#include "utils/array.h"
#include "utils/builtins.h"
#include "utils/formatting.h"
#include "utils/guc.h"
#include "utils/lsyscache.h"
#include "utils/ora_compatible.h"
#include "utils/ora_errnum.h"
#include "utils/rel.h"
#include "utils/syscache.h"

#include "plisql.h"

/* Names that cannot collide with a variable */
#define NEW_RECORD_NAME			":new"
#define OLD_RECORD_NAME			":old"
#define UPDATED_COLUMNS_NAME	":updated_columns"

static PLiSQL_trigrec_type new_record_type(int16 tgtype);
static PLiSQL_rec *build_row_record(const char *name, const char *nsname,
									Oid relid);
static void build_promise(const char *name, PLiSQL_promise_type promise,
						  Oid typeid, Oid collation);


/*
 * Set up the namespace of an Oracle-style trigger.
 *
 * Call this in the outermost namespace of the function being compiled.
 */
void
plisql_build_inline_trigger_vars(PLiSQL_function *function,
								 TriggerData *trigdata,
								 char *newname, char *oldname)
{
	PLiSQL_trigrefs *refs = palloc0_object(PLiSQL_trigrefs);
	PLiSQL_rec *rec;

	refs->newname = pstrdup(newname);
	refs->oldname = pstrdup(oldname);

	/*
	 * The validator has no trigger data.  At run time, use it instead of the
	 * catalogs: the trigger of a partition shares the function of the parent,
	 * but has its own row type (and compiled function).
	 */
	if (trigdata->tg_trigger != NULL &&
		!TRIGGER_IS_COMPOUND(trigdata->tg_trigger->tgtype))
	{
		refs->relid = RelationGetRelid(trigdata->tg_relation);
		refs->tgtype = trigdata->tg_trigger->tgtype;
	}
	else if (!GetInlineTriggerOfFunction(function->fn_oid, NULL,
										 &refs->relid, &refs->tgtype))
		elog(ERROR, "could not find trigger of function %u",
			 function->fn_oid);

	/*
	 * But the sections of a compound trigger share their variables, also if
	 * they run for different partitions, so these all use the row type of the
	 * parent.  It depends on the section what can be done with the rows.
	 */
	if (TRIGGER_IS_COMPOUND(refs->tgtype))
	{
		refs->sections = refs->tgtype & TRIGGER_TYPE_COMPOUND;
		refs->tgtype &= TRIGGER_TYPE_EVENT_MASK;
	}

	function->trigrefs = refs;
	function->fn_inline_trigger = true;

	rec = build_row_record(newname, NEW_RECORD_NAME, refs->relid);
	rec->trigrec = new_record_type(refs->tgtype);
	function->new_varno = rec->dno;

	rec = build_row_record(oldname, OLD_RECORD_NAME, refs->relid);
	rec->trigrec = PLISQL_TRIGREC_OLD;
	function->old_varno = rec->dno;

	build_promise("inserting", PLISQL_PROMISE_INSERTING, BOOLOID, InvalidOid);
	build_promise("updating", PLISQL_PROMISE_UPDATING, BOOLOID, InvalidOid);
	build_promise("deleting", PLISQL_PROMISE_DELETING, BOOLOID, InvalidOid);
	build_promise(UPDATED_COLUMNS_NAME, PLISQL_PROMISE_UPDATED_COLUMNS,
				  TEXTARRAYOID, function->fn_input_collation);
}

/*
 * Can a trigger of this type change the NEW row?
 */
static PLiSQL_trigrec_type
new_record_type(int16 tgtype)
{
	if (TRIGGER_FOR_BEFORE(tgtype) &&
		(tgtype & (TRIGGER_TYPE_INSERT | TRIGGER_TYPE_UPDATE)) != 0)
		return PLISQL_TRIGREC_NEW;
	return PLISQL_TRIGREC_NEW_READONLY;
}

/*
 * Return the type of a simple trigger that fires when a section of a compound
 * trigger does, without the events.
 */
static int16
section_trigger_type(int section)
{
	switch (section)
	{
		case TRIGGER_TYPE_BEFORE_STATEMENT:
			return TRIGGER_TYPE_BEFORE;
		case TRIGGER_TYPE_BEFORE_EACH_ROW:
			return TRIGGER_TYPE_BEFORE | TRIGGER_TYPE_ROW;
		case TRIGGER_TYPE_AFTER_EACH_ROW:
			return TRIGGER_TYPE_AFTER | TRIGGER_TYPE_ROW;
		case TRIGGER_TYPE_AFTER_STATEMENT:
			return TRIGGER_TYPE_AFTER;
		case TRIGGER_TYPE_INSTEAD_EACH_ROW:
			return TRIGGER_TYPE_INSTEAD | TRIGGER_TYPE_ROW;
	}
	elog(ERROR, "unrecognized trigger section: %d", section);
	return 0;					/* keep compiler quiet */
}

/* Index of a section in PLiSQL_function.sections */
#define SECTION_INDEX(section) \
	(pg_rightmost_one_pos32(section) - pg_rightmost_one_pos32(TRIGGER_TYPE_BEFORE_STATEMENT))

static const char *
section_name(int section)
{
	static const char *const names[NUM_TRIGGER_SECTIONS] = {
		"BEFORE STATEMENT",
		"BEFORE EACH ROW",
		"AFTER EACH ROW",
		"AFTER STATEMENT",
		"INSTEAD OF EACH ROW"
	};

	return names[SECTION_INDEX(section)];
}

/*
 * Start to compile a section of a compound trigger.
 */
void
plisql_begin_trigger_section(PLiSQL_function *function, int section,
							 int location, yyscan_t yyscanner)
{
	PLiSQL_trigrefs *refs = function->trigrefs;
	int16		events = refs->tgtype & TRIGGER_TYPE_EVENT_MASK;
	PLiSQL_rec *rec;

	if (function->sections[SECTION_INDEX(section)] != NULL)
		ereport(ERROR,
				(errcode(ERRCODE_SYNTAX_ERROR),
				 errmsg("duplicate %s section", section_name(section)),
				 plisql_scanner_errposition(location, yyscanner)));

	refs->cur_section = section;
	refs->tgtype = events | section_trigger_type(section);
	rec = (PLiSQL_rec *) plisql_Datums[function->new_varno];
	rec->trigrec = new_record_type(refs->tgtype);
}

/*
 * The section ends.  Check whether the words after its END are right.
 */
void
plisql_end_trigger_section(PLiSQL_function *function, PLiSQL_stmt_block *block,
						   int section, int location, yyscan_t yyscanner)
{
	PLiSQL_trigrefs *refs = function->trigrefs;

	if (section != refs->cur_section)
		ereport(ERROR,
				(errcode(ERRCODE_SYNTAX_ERROR),
				 errmsg("END %s does not match %s", section_name(section),
						section_name(refs->cur_section)),
				 plisql_scanner_errposition(location, yyscanner)));

	function->sections[SECTION_INDEX(section)] = block;
	refs->cur_section = 0;
	refs->tgtype &= TRIGGER_TYPE_EVENT_MASK;
}

/*
 * The whole compound trigger is compiled.  Check whether the catalog agrees on
 * the sections that it has, since this decides which of them fire.
 */
void
plisql_check_trigger_sections(PLiSQL_function *function)
{
	for (int i = 0; i < NUM_TRIGGER_SECTIONS; i++)
	{
		int			section = TRIGGER_TYPE_BEFORE_STATEMENT << i;

		if (((function->trigrefs->sections & section) != 0) !=
			(function->sections[i] != NULL))
			elog(ERROR, "sections of trigger function %u do not match its trigger",
				 function->fn_oid);
	}
}

/*
 * Get the section that runs for an event, or NULL if there is none.
 */
PLiSQL_stmt_block *
plisql_get_trigger_section(PLiSQL_function *function, TriggerEvent event)
{
	int			section;

	if (TRIGGER_FIRED_INSTEAD(event))
		section = TRIGGER_TYPE_INSTEAD_EACH_ROW;
	else if (TRIGGER_FIRED_BEFORE(event))
		section = TRIGGER_FIRED_FOR_ROW(event) ? TRIGGER_TYPE_BEFORE_EACH_ROW :
			TRIGGER_TYPE_BEFORE_STATEMENT;
	else
		section = TRIGGER_FIRED_FOR_ROW(event) ? TRIGGER_TYPE_AFTER_EACH_ROW :
			TRIGGER_TYPE_AFTER_STATEMENT;

	return function->sections[SECTION_INDEX(section)];
}

/*
 * Build the record for one of the rows.  Messages show its name without the
 * colon, like those of Oracle.
 */
static PLiSQL_rec *
build_row_record(const char *name, const char *nsname, Oid relid)
{
	Oid			rowtype = get_rel_type_id(relid);
	PLiSQL_rec *rec;

	rec = plisql_build_record(name, 0,
							  plisql_build_datatype(rowtype, -1, InvalidOid,
													NULL),
							  rowtype, false);
	plisql_ns_additem(PLISQL_NSTYPE_REC, rec->dno, nsname);

	return rec;
}

static void
build_promise(const char *name, PLiSQL_promise_type promise, Oid typeid,
			  Oid collation)
{
	PLiSQL_variable *var;

	var = plisql_build_variable(name, 0,
								plisql_build_datatype(typeid, -1, collation,
													  NULL),
								true);
	Assert(var->dtype == PLISQL_DTYPE_VAR);
	var->dtype = PLISQL_DTYPE_PROMISE;
	((PLiSQL_var *) var)->promise = promise;
}

/*
 * Translate a bind variable to the name of the record that it stands for.
 * Returns NULL if it is not one of the rows of the trigger.
 */
const char *
plisql_trigger_record_name(PLiSQL_function *function, const char *bindname)
{
	PLiSQL_trigrefs *refs = function->trigrefs;
	const char *name;

	if (refs == NULL || bindname[0] != ':')
		return NULL;

	/* The case of bind variables does not matter, unless it has to. */
	name = bindname + 1;
	if (strcmp(name, refs->newname) == 0)
		return NEW_RECORD_NAME;
	if (strcmp(name, refs->oldname) == 0)
		return OLD_RECORD_NAME;
	if (pg_strcasecmp(name, refs->newname) == 0)
		return NEW_RECORD_NAME;
	if (pg_strcasecmp(name, refs->oldname) == 0)
		return OLD_RECORD_NAME;

	return NULL;
}

/*
 * Check a bind variable that the scanner found in the body.  colname is the
 * name that follows it after a dot, or NULL if there is none.
 *
 * Returns the name of the record that it stands for.
 */
const char *
plisql_check_trigger_bind(PLiSQL_function *function, const char *bindname,
						  const char *colname, int location,
						  yyscan_t yyscanner)
{
	PLiSQL_trigrefs *refs = function->trigrefs;
	const char *result = plisql_trigger_record_name(function, bindname);
	AttrNumber	attnum;

	if (result == NULL)
		ereport(ERROR,
				(errcode(ERRCODE_UNDEFINED_PARAMETER),
				 errmsg("bad bind variable \"%s\"", bindname + 1),
				 errdetail("The bind variables of this trigger are \":%s\" and \":%s\".",
						   refs->newname, refs->oldname),
				 plisql_scanner_errposition(location, yyscanner)));

	if (!TRIGGER_FOR_ROW(refs->tgtype))
		ereport(ERROR,
				(errcode(errnum_to_oracle_class_sqlstate(ORA_ERR_ROW_REF_IN_TABLE_TRIGGER)),
				 errmsg("NEW or OLD references not allowed in table level triggers"),
				 refs->sections != 0 ?
				 errhint("Only the sections for each row can use them.") :
				 errhint("Add FOR EACH ROW."),
				 plisql_scanner_errposition(location, yyscanner)));

	if (colname == NULL)
		ereport(ERROR,
				(errcode(ERRCODE_SYNTAX_ERROR),
				 errmsg("bad bind variable \"%s\"", bindname + 1),
				 errdetail("Only the columns of the row can be used, not the row as a whole."),
				 plisql_scanner_errposition(location, yyscanner)));

	attnum = get_attnum(refs->relid, colname);
	if (attnum == InvalidAttrNumber)
		ereport(ERROR,
				(errcode(ERRCODE_UNDEFINED_COLUMN),
				 errmsg("bad bind variable \"%s.%s\"", bindname + 1, colname),
				 errdetail("Relation \"%s\" has no column \"%s\".",
						   get_rel_name(refs->relid), colname),
				 plisql_scanner_errposition(location, yyscanner)));

	/* The rows that triggers get never contain their values. */
	if (attnum > 0 &&
		get_attgenerated(refs->relid, attnum) == ATTRIBUTE_GENERATED_VIRTUAL)
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("virtual generated column \"%s\" cannot be used in a trigger",
						colname),
				 plisql_scanner_errposition(location, yyscanner)));

	return result;
}

/*
 * Parser hook that translates the name of a bind variable.
 */
char *
plisql_trigger_bindname_hook(ParseState *pstate, const char *bindname)
{
	PLiSQL_expr *expr = (PLiSQL_expr *) pstate->p_ref_hook_state;
	const char *result = plisql_trigger_record_name(expr->func, bindname);

	return result ? pstrdup(result) : NULL;
}

/*
 * Parser hook that implements UPDATING('column').
 *
 * The argument need not be a constant, and its case does not matter.
 */
Node *
plisql_trigger_funccall_hook(ParseState *pstate, FuncCall *fn)
{
	TypeCast   *cast;
	Node	   *arg;
	ColumnRef  *cref;

	if (list_length(fn->funcname) != 1 ||
		strcmp(strVal(linitial(fn->funcname)), "updating") != 0 ||
		list_length(fn->args) != 1 ||
		IsA(linitial(fn->args), NamedArgExpr))
		return NULL;

	cast = makeNode(TypeCast);
	cast->arg = linitial(fn->args);
	cast->typeName = SystemTypeName("text");
	cast->location = -1;
	arg = (Node *) makeFuncCall(SystemFuncName("upper"), list_make1(cast),
								COERCE_EXPLICIT_CALL, fn->location);
	cref = makeNode(ColumnRef);
	cref->fields = list_make1(makeString(UPDATED_COLUMNS_NAME));
	cref->location = fn->location;

	return transformExpr(pstate,
						 (Node *) makeA_Expr(AEXPR_OP_ANY,
											 SystemFuncName("="),
											 arg, (Node *) cref,
											 fn->location),
						 pstate->p_expr_kind);
}

/*
 * Tell whether the record is a row of a trigger that cannot be changed.
 */
bool
plisql_trigger_rec_is_readonly(PLiSQL_rec *rec)
{
	return rec->trigrec == PLISQL_TRIGREC_NEW_READONLY ||
		rec->trigrec == PLISQL_TRIGREC_OLD;
}

/* Auxiliary function for ereport, after plisql_trigger_rec_is_readonly */
int
plisql_trigger_rec_errmsg(PLiSQL_rec *rec)
{
	if (rec->trigrec == PLISQL_TRIGREC_OLD)
	{
		errcode(errnum_to_oracle_class_sqlstate(ORA_ERR_CANNOT_CHANGE_OLD));
		errmsg("cannot change the value of an OLD reference variable");
	}
	else
	{
		errcode(errnum_to_oracle_class_sqlstate(ORA_ERR_CANNOT_CHANGE_NEW));
		errmsg("cannot change NEW values for this trigger type");
		errdetail("NEW values can only be changed in BEFORE ... FOR EACH ROW triggers, for INSERT and UPDATE.");
	}
	return 0;					/* return value does not matter */
}

/*
 * Upper-case names of the columns that an UPDATE sets.
 */
Datum
plisql_trigger_updated_columns(TriggerData *trigdata)
{
	TupleDesc	tupdesc = RelationGetDescr(trigdata->tg_relation);
	ArrayBuildState *astate = initArrayResult(TEXTOID, CurrentMemoryContext,
											  false);

	if (TRIGGER_FIRED_BY_UPDATE(trigdata->tg_event))
	{
		int			i = -1;

		while ((i = bms_next_member(trigdata->tg_updatedcols, i)) >= 0)
		{
			AttrNumber	attnum = i + FirstLowInvalidHeapAttributeNumber;
			char	   *name;

			if (attnum <= 0)
				continue;
			name = NameStr(TupleDescAttr(tupdesc, attnum - 1)->attname);
			name = str_toupper(name, strlen(name), DEFAULT_COLLATION_OID);
			astate = accumArrayResult(astate, CStringGetTextDatum(name),
									  false, TEXTOID, CurrentMemoryContext);
		}
	}

	return makeArrayResult(astate, CurrentMemoryContext);
}

/*
 * Prepare the session for running the body of an Oracle-style trigger.
 *
 * The body runs with the rights of the owner of the table, so the caller must
 * not be able to choose which objects the names in it refer to: look them up
 * in the schema of the table (and pg_catalog and sys), and in the temporary
 * schema only as a last resort.  A trigger ON SCHEMA or ON DATABASE looks them
 * up in its own schema, and not in the schema public, where others can perhaps
 * create objects: everybody who uses the database can make it fire.  Also, the body is in Oracle syntax, even if
 * the session that fires the trigger is in PostgreSQL mode.
 *
 * Returns the GUC nesting level to undo this with, or -1 if the function is
 * not the body of a trigger.
 */
int
plisql_begin_inline_trigger(Oid funcoid)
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

/*
 * Tell whether the variable is INSERTING, UPDATING or DELETING.
 */
bool
plisql_is_trigger_predicate(PLiSQL_datum *datum)
{
	if (datum->dtype != PLISQL_DTYPE_PROMISE)
		return false;

	switch (((PLiSQL_var *) datum)->promise)
	{
		case PLISQL_PROMISE_INSERTING:
		case PLISQL_PROMISE_UPDATING:
		case PLISQL_PROMISE_DELETING:
			return true;
		default:
			return false;
	}
}
