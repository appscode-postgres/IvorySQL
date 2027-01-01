/*-------------------------------------------------------------------------
 *
 * ora_partition.c
 *	  Oracle's partition DDL on top of PostgreSQL's declarative partitioning
 *
 * An Oracle partition is a part of its table, and its name is only known
 * within that table.  Here, a partition is a table of its own, so it needs two
 * names: the partition name, which is what all of Oracle's syntax refers to,
 * and a relation name that is unique in the schema.
 *
 * The relation name is <table>_<partition>, truncated and, if it is taken
 * already, numbered the way makeObjectName() does that for other generated
 * names.  Nothing depends on this name once the partition exists.
 *
 * The partition name is stored in pg_class.reloptions of the partition, as
 * "partition_name".  That way it stays the same if the table or the partition
 * gets renamed, and pg_dump and pg_upgrade preserve it.  A partition without
 * that option, i.e. one made with PostgreSQL's syntax, goes by its relation
 * name.
 *
 * The partition bounds are mapped like this:
 *
 * RANGE: Oracle only gives the upper bound of a partition.  The lower bound is
 * the upper bound of the partition below it, so there are never any gaps, and
 * DROP PARTITION has to hand the range on to the next partition.
 *
 * Oracle sorts NULL after all other values, so with a single key column NULL
 * belongs into the partition with the bound MAXVALUE, or nowhere if there is
 * none.  PostgreSQL has NULL in no range, but only in the default partition.
 * Hence MAXVALUE becomes the default partition, which has just the right
 * contents since there are no gaps.  That doesn't work for more than one key
 * column: with the bound (10, 20), Oracle would accept (5, NULL).  In this case
 * MAXVALUE is a regular bound, no partition accepts NULL, and inserting it
 * fails, rather than having rows end up in a different partition than in
 * Oracle.
 *
 * LIST: the same as in PostgreSQL.
 *
 * HASH: with n partitions, the i'th has modulus n and remainder i - 1.
 *
 * Portions Copyright (c) 2026, IvorySQL Global Development Team
 *
 * IDENTIFICATION
 *	  src/backend/commands/ora_partition.c
 *
 *-------------------------------------------------------------------------
 */
#include "postgres.h"

#include "access/attmap.h"
#include "access/genam.h"
#include "access/htup_details.h"
#include "access/relation.h"
#include "access/reloptions.h"
#include "access/table.h"
#include "access/tableam.h"
#include "access/tupdesc_details.h"
#include "access/xact.h"
#include "catalog/catalog.h"
#include "catalog/dependency.h"
#include "catalog/heap.h"
#include "catalog/index.h"
#include "catalog/indexing.h"
#include "catalog/namespace.h"
#include "catalog/partition.h"
#include "catalog/pg_am.h"
#include "catalog/pg_class.h"
#include "catalog/pg_collation.h"
#include "catalog/pg_constraint.h"
#include "catalog/pg_description.h"
#include "catalog/pg_inherits.h"
#include "catalog/pg_opclass.h"
#include "catalog/pg_partitioned_table.h"
#include "catalog/pg_publication_rel.h"
#include "catalog/pg_seclabel.h"
#include "catalog/pg_subscription_rel.h"
#include "catalog/pg_trigger.h"
#include "catalog/pg_type.h"
#include "commands/defrem.h"
#include "commands/event_trigger.h"
#include "commands/ora_partition.h"
#include "commands/policy.h"
#include "commands/repack.h"
#include "commands/tablecmds.h"
#include "commands/tablespace.h"
#include "commands/trigger.h"
#include "executor/executor.h"
#include "miscadmin.h"
#include "nodes/makefuncs.h"
#include "parser/parse_utilcmd.h"
#include "partitioning/partbounds.h"
#include "partitioning/partdesc.h"
#include "rewrite/rewriteManip.h"
#include "storage/lmgr.h"
#include "tcop/utility.h"
#include "utils/acl.h"
#include "utils/builtins.h"
#include "utils/catcache.h"
#include "utils/datum.h"
#include "utils/fmgroids.h"
#include "utils/guc.h"
#include "utils/inval.h"
#include "utils/lsyscache.h"
#include "utils/partcache.h"
#include "utils/rel.h"
#include "utils/rls.h"
#include "utils/snapmgr.h"
#include "utils/syscache.h"

/* What is needed to run the commands that ours consist of */
typedef struct OraPartitionContext
{
	ParseState *pstate;
	PlannedStmt *pstmt;
	const char *queryString;
	ParamListInfo params;
} OraPartitionContext;

/* An existing partition or subpartition */
typedef struct OraPartition
{
	Oid			relid;
	Oid			parentid;		/* its immediate parent */
	char	   *name;			/* its partition name */
	bool		has_option;		/* is that name stored, or the relation name? */
	PartitionBoundSpec *bound;
} OraPartition;

static void run_subcommand(OraPartitionContext *cxt, Node *stmt);
static void run_alter_table(OraPartitionContext *cxt, Oid relid,
							AlterTableCmd *cmd);
static Oid	get_relation_owner(Oid relid);
static void collect_command(OraAlterPartitionStmt *stmt, Oid relid);
static RangeVar *relation_rangevar(Oid relid);
static OraPartition *get_partition_info(Oid relid, Oid parentid);
static List *get_other_reloptions(Oid relid);
static List *get_partitions(Oid tableoid, bool subpartitions);
static OraPartition *find_partition(ParseState *pstate, Relation rel,
									OraPartitionRef *ref);
static void check_column_order(ParseState *pstate, Relation rel,
							   Relation partrel, OraPartitionRef *ref);
static Bitmapset *map_columns_to_table(Bitmapset *columns, Oid partid,
									   Oid tableoid);
static Oid	find_partition_for_values(ParseState *pstate, Relation rel,
									  OraPartitionRef *ref);
static char *choose_partition_relname(const char *tablename,
									  const char *partname, Oid namespaceid,
									  List *replaced, List *taken);
static bool name_in_list(const char *name, List *names);
static List *partition_names(List *partitions, List *except);
static void complete_names(ParseState *pstate, const char *tablename,
						   List *parts, List *existing, const char *prefix,
						   bool subpartition);
static void check_partition_list(ParseState *pstate, OraPartitionDefs *defs,
								 PartitionStrategy strategy);
static OraPartitionDefs *make_default_subpartition(PartitionSpec *subspec);
static void complete_definitions(ParseState *pstate, OraPartitionDefs *defs,
								 PartitionStrategy strategy,
								 const char *tablename,
								 List *partnames, List *subpartnames);
static List *infinite_bound(PartitionRangeDatumKind kind, int natts);
static bool is_infinite_bound(List *bound, PartitionRangeDatumKind kind);
static int	compare_range_bounds(PartitionKey key, List *a, List *b);
static PartitionBoundSpec *make_range_bound(PartitionKey key, List *lower,
											List *upper);
static PartitionBoundSpec *make_list_bound(List *values, bool is_default);
static List *transform_upper_bound(ParseState *pstate, Relation parent,
								   List *values, int location);
static List *transform_bounds(ParseState *pstate, Relation parent, List *parts,
							  List *lower, bool adding);
static void create_partitions(OraPartitionContext *cxt, Oid parentid,
							  OraPartitionDefs *defs, List *bounds);
static PartitionSpec *get_partition_spec(Oid relid);
static int	cmp_partitions(const void *a, const void *b, void *arg);
static List *sort_range_partitions(PartitionKey key, List *partitions);
static void add_partition(OraPartitionContext *cxt, Relation rel,
						  OraAlterPartitionStmt *stmt);
static void set_partition_bound(Oid partid, Oid parentid,
								PartitionBoundSpec *bound);
static void drop_partition(OraPartitionContext *cxt, Relation rel,
						   OraPartition *part, bool subpartition);
static void rename_partition(OraPartitionContext *cxt, Relation rel,
							 OraPartition *part, bool subpartition,
							 char *newname);
static void check_new_partitions(OraPartitionContext *cxt, Relation rel,
								 List *defs, List *replaced, bool subpartition);
static List *replacement_options(Oid relid, char *partname);
static void split_partition(OraPartitionContext *cxt, Relation rel,
							OraPartition *part, OraAlterPartitionStmt *stmt);
static void merge_partitions(OraPartitionContext *cxt, Relation rel,
							 List *parts, OraAlterPartitionStmt *stmt);
static void check_exchange_layout(Relation rel1, Relation rel2);
static void validate_exchanged_rows(Relation rel, const char *source);
static Oid	exchange_partition(OraPartitionContext *cxt, OraPartition *part,
							   RangeVar *table);


/* ----------------------------------------------------------------
 *		Helpers
 * ----------------------------------------------------------------
 */

/*
 * Run a utility command as a part of the current one.
 */
static void
run_subcommand(OraPartitionContext *cxt, Node *stmt)
{
	PlannedStmt *wrapper = makeNode(PlannedStmt);

	wrapper->commandType = CMD_UTILITY;
	wrapper->canSetTag = false;
	wrapper->utilityStmt = stmt;
	wrapper->stmt_location = cxt->pstmt->stmt_location;
	wrapper->stmt_len = cxt->pstmt->stmt_len;
	wrapper->planOrigin = PLAN_STMT_INTERNAL;

	ProcessUtility(wrapper, cxt->queryString, false,
				   PROCESS_UTILITY_SUBCOMMAND, cxt->params, NULL,
				   None_Receiver, NULL);
	CommandCounterIncrement();
}

static void
run_alter_table(OraPartitionContext *cxt, Oid relid, AlterTableCmd *cmd)
{
	AlterTableStmt *stmt = makeNode(AlterTableStmt);

	stmt->relation = relation_rangevar(relid);
	stmt->cmds = list_make1(cmd);
	stmt->objtype = OBJECT_TABLE;
	run_subcommand(cxt, (Node *) stmt);
}

static Oid
get_relation_owner(Oid relid)
{
	Relation	rel = relation_open(relid, NoLock);
	Oid			owner = rel->rd_rel->relowner;

	relation_close(rel, NoLock);
	return owner;
}

/* Tell event triggers about a command that doesn't consist of others */
static void
collect_command(OraAlterPartitionStmt *stmt, Oid relid)
{
	ObjectAddress address;

	ObjectAddressSet(address, RelationRelationId, relid);
	EventTriggerCollectSimpleCommand(address, InvalidObjectAddress,
									 (Node *) stmt);
}

/* Make a RangeVar for a relation that we have locked */
static RangeVar *
relation_rangevar(Oid relid)
{
	return makeRangeVar(get_namespace_name(get_rel_namespace(relid)),
						get_rel_name(relid), -1);
}

/* ----------------------------------------------------------------
 *		Looking up partitions
 * ----------------------------------------------------------------
 */

/*
 * Get the name and the bound of a partition.  Returns NULL if it is gone.
 */
static OraPartition *
get_partition_info(Oid relid, Oid parentid)
{
	OraPartition *part;
	HeapTuple	tuple;
	Datum		datum;
	bool		isnull;

	tuple = SearchSysCache1(RELOID, ObjectIdGetDatum(relid));
	if (!HeapTupleIsValid(tuple))
		return NULL;

	part = palloc0_object(OraPartition);
	part->relid = relid;
	part->parentid = parentid;

	datum = SysCacheGetAttr(RELOID, tuple, Anum_pg_class_reloptions, &isnull);
	if (!isnull)
	{
		foreach_node(DefElem, def, untransformRelOptions(datum))
		{
			if (strcmp(def->defname, ORA_PARTITION_NAME_OPTION) == 0 &&
				def->arg != NULL)
			{
				part->name = defGetString(def);
				part->has_option = true;
			}
		}
	}
	if (part->name == NULL)
		part->name = pstrdup(NameStr(((Form_pg_class) GETSTRUCT(tuple))->relname));

	datum = SysCacheGetAttr(RELOID, tuple, Anum_pg_class_relpartbound, &isnull);
	if (!isnull)
		part->bound = castNode(PartitionBoundSpec,
							   stringToNode(TextDatumGetCString(datum)));

	ReleaseSysCache(tuple);

	/* not a partition anymore? */
	return part->bound ? part : NULL;
}

/*
 * Get the partitions, or all subpartitions, of a table as a list of
 * OraPartition.  The caller must have a lock on the table.
 *
 * To get the subpartitions, this locks the partitions that have any, so that
 * none of the results can be dropped or detached in the meantime.
 */
static List *
get_partitions(Oid tableoid, bool subpartitions)
{
	List	   *result = NIL;

	foreach_oid(relid, find_inheritance_children(tableoid, NoLock))
	{
		if (subpartitions)
		{
			if (get_rel_relkind(relid) == RELKIND_PARTITIONED_TABLE)
			{
				LockRelationOid(relid, AccessShareLock);
				result = list_concat(result, get_partitions(relid, false));
			}
		}
		else
		{
			OraPartition *part = get_partition_info(relid, tableoid);

			if (part)
				result = lappend(result, part);
		}
	}
	return result;
}

/*
 * Find the partition that "ref" stands for.
 */
static OraPartition *
find_partition(ParseState *pstate, Relation rel, OraPartitionRef *ref)
{
	OraPartition *found = NULL;

	if (rel->rd_rel->relkind != RELKIND_PARTITIONED_TABLE)
		ereport(ERROR,
				(errcode(ERRCODE_WRONG_OBJECT_TYPE),
				 errmsg("table \"%s\" is not partitioned",
						RelationGetRelationName(rel)),
				 parser_errposition(pstate, ref->location)));

	if (ref->partname == NULL)
	{
		Oid			relid = find_partition_for_values(pstate, rel, ref);

		return get_partition_info(relid, RelationGetRelid(rel));
	}

	foreach_ptr(OraPartition, part,
				get_partitions(RelationGetRelid(rel), ref->subpartition))
	{
		if (strcmp(part->name, ref->partname) != 0)
			continue;

		/* A stored name wins over a relation name */
		if (found == NULL || (part->has_option && !found->has_option))
			found = part;
		else if (part->has_option == found->has_option)
			ereport(ERROR,
					(errcode(ERRCODE_AMBIGUOUS_PARAMETER),
					 errmsg("partition name \"%s\" of table \"%s\" is ambiguous",
							ref->partname, RelationGetRelationName(rel)),
					 errdetail("Both \"%s\" and \"%s\" have this partition name.",
							   get_rel_name(found->relid),
							   get_rel_name(part->relid)),
					 errhint("Use ALTER TABLE ... SET (%s = ...) on one of them.",
							 ORA_PARTITION_NAME_OPTION),
					 parser_errposition(pstate, ref->location)));
	}

	if (found == NULL)
		ereport(ERROR,
				(errcode(ERRCODE_UNDEFINED_OBJECT),
				 ref->subpartition ?
				 errmsg("subpartition \"%s\" of table \"%s\" does not exist",
						ref->partname, RelationGetRelationName(rel)) :
				 errmsg("partition \"%s\" of table \"%s\" does not exist",
						ref->partname, RelationGetRelationName(rel)),
				 parser_errposition(pstate, ref->location)));
	return found;
}

/*
 * Find the partition that a row with the given key values belongs to, for
 * PARTITION FOR (...).  This does the same as get_partition_for_tuple().
 */
static Oid
find_partition_for_values(ParseState *pstate, Relation rel,
						  OraPartitionRef *ref)
{
	PartitionKey key = RelationGetPartitionKey(rel);
	PartitionDesc partdesc = RelationGetPartitionDesc(rel, true);
	PartitionBoundInfo boundinfo = partdesc->boundinfo;
	Datum		values[PARTITION_MAX_KEYS];
	bool		isnull[PARTITION_MAX_KEYS];
	bool		hasnull = false;
	int			index = -1;
	int			offset;
	bool		equal;

	if (list_length(ref->values) != key->partnatts)
		ereport(ERROR,
				(errcode(ERRCODE_SYNTAX_ERROR),
				 errmsg("PARTITION FOR must specify exactly one value per partitioning column"),
				 parser_errposition(pstate, ref->location)));

	foreach_ptr(Node, value, ref->values)
	{
		int			i = foreach_current_index(value);
		Const	   *con = transformPartitionKeyValue(pstate, rel, i, value);

		values[i] = con->constvalue;
		isnull[i] = con->constisnull;
		hasnull |= con->constisnull;
	}

	if (partdesc->nparts > 0)
	{
		switch (key->strategy)
		{
			case PARTITION_STRATEGY_HASH:
				index = boundinfo->indexes[compute_partition_hash_value(key->partnatts,
																		key->partsupfunc,
																		key->partcollation,
																		values, isnull) %
										   boundinfo->nindexes];
				break;

			case PARTITION_STRATEGY_LIST:
				if (hasnull)
				{
					if (partition_bound_accepts_nulls(boundinfo))
						index = boundinfo->null_index;
				}
				else
				{
					offset = partition_list_bsearch(key->partsupfunc,
													key->partcollation,
													boundinfo, values[0],
													&equal);
					if (offset >= 0 && equal)
						index = boundinfo->indexes[offset];
				}
				break;

			case PARTITION_STRATEGY_RANGE:
				if (!hasnull)
				{
					offset = partition_range_datum_bsearch(key->partsupfunc,
														   key->partcollation,
														   boundinfo,
														   key->partnatts,
														   values, &equal);
					index = boundinfo->indexes[offset + 1];
				}
				break;
		}
		if (index < 0)
			index = boundinfo->default_index;
	}

	if (index < 0)
		ereport(ERROR,
				(errcode(ERRCODE_UNDEFINED_OBJECT),
				 errmsg("table \"%s\" has no partition for the specified key value",
						RelationGetRelationName(rel)),
				 parser_errposition(pstate, ref->location)));

	return partdesc->oids[index];
}

/*
 * Queries on "table PARTITION (...)" see the columns of the partition.  Make
 * sure that these are in the same order as in the table, which need not be the
 * case for a partition that was attached.  Otherwise, INSERT without a column
 * list would put values into the wrong columns.
 */
static void
check_column_order(ParseState *pstate, Relation rel, Relation partrel,
				   OraPartitionRef *ref)
{
	TupleDesc	desc = RelationGetDescr(rel);
	TupleDesc	partdesc = RelationGetDescr(partrel);
	int			j = 0;

	for (int i = 0; i < desc->natts; i++)
	{
		if (TupleDescAttr(desc, i)->attisdropped)
			continue;
		while (j < partdesc->natts && TupleDescAttr(partdesc, j)->attisdropped)
			j++;
		if (j >= partdesc->natts ||
			namestrcmp(&TupleDescAttr(partdesc, j)->attname,
					   NameStr(TupleDescAttr(desc, i)->attname)) != 0)
			ereport(ERROR,
					(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
					 errmsg("partition \"%s\" cannot be used in a PARTITION clause, because its columns are in a different order than those of table \"%s\"",
							RelationGetRelationName(partrel),
							RelationGetRelationName(rel)),
					 parser_errposition(pstate, ref->location)));
		j++;
	}
}

/*
 * Open a partition of a table for a query on "table PARTITION (...)".
 *
 * "rel" must be open and locked.  It gets closed, but remains locked, so the
 * partition cannot go away.
 */
Relation
OraOpenPartition(ParseState *pstate, Relation rel, OraPartitionRef *ref,
				 LOCKMODE lockmode)
{
	OraPartition *part = find_partition(pstate, rel, ref);
	Relation	partrel = table_open(part->relid, lockmode);

	check_column_order(pstate, rel, partrel, ref);
	ref->tableoid = RelationGetRelid(rel);
	table_close(rel, NoLock);
	return partrel;
}

/*
 * Check that a partition can be modified through "table PARTITION (...)".
 *
 * Only the partition is the target then, so statement-level triggers of the
 * table would not fire, although they do in Oracle.  Rather than skipping them
 * silently, refuse that.  "perms" tells what is to be done.
 */
void
OraCheckPartitionTarget(Oid tableoid, AclMode perms)
{
	Relation	rel = table_open(tableoid, AccessShareLock);
	TriggerDesc *trigdesc = rel->trigdesc;

	for (int i = 0; trigdesc != NULL && i < trigdesc->numtriggers; i++)
	{
		Trigger    *trigger = &trigdesc->triggers[i];

		if (TRIGGER_FOR_ROW(trigger->tgtype) ||
			trigger->tgenabled == TRIGGER_DISABLED)
			continue;
		if (((perms & ACL_INSERT) && TRIGGER_FOR_INSERT(trigger->tgtype)) ||
			((perms & ACL_UPDATE) && TRIGGER_FOR_UPDATE(trigger->tgtype)) ||
			((perms & ACL_DELETE) && TRIGGER_FOR_DELETE(trigger->tgtype)))
			ereport(ERROR,
					(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
					 errmsg("cannot modify table \"%s\" with a PARTITION clause, because it has statement-level trigger \"%s\"",
							RelationGetRelationName(rel), trigger->tgname),
					 errdetail("The trigger would not fire."),
					 errhint("Omit the PARTITION clause.")));
	}
	table_close(rel, NoLock);
}

/* Translate column numbers of a partition, as in RTEPermissionInfo */
static Bitmapset *
map_columns_to_table(Bitmapset *columns, Oid partid, Oid tableoid)
{
	Bitmapset  *result = NULL;
	int			col = -1;

	while ((col = bms_next_member(columns, col)) >= 0)
	{
		AttrNumber	attno = col + FirstLowInvalidHeapAttributeNumber;

		/* system columns and whole-row references stay the same */
		if (attno > 0)
			attno = get_attnum(tableoid, get_attname(partid, attno, false));
		result = bms_add_member(result,
								attno - FirstLowInvalidHeapAttributeNumber);
	}
	return result;
}

/*
 * As in Oracle, privileges on a table are sufficient to use a partition with
 * "table PARTITION (...)".  Get what to check on the table instead of the
 * partition, or NULL if only privileges on the partition count.
 *
 * That is the case if the table doesn't let its users have all of the rows, or
 * handles modifications in its own way, since none of this has any effect if
 * the partition is accessed directly.  Also, this may be a view or a prepared
 * statement, and the partition no longer belong to the table.
 */
RTEPermissionInfo *
OraTablePermissionInfo(RTEPermissionInfo *perminfo)
{
	Oid			tableoid = perminfo->oratable;
	RTEPermissionInfo *result;
	HeapTuple	tuple;
	bool		hasrules;

	if (!OidIsValid(tableoid) ||
		!get_rel_relispartition(perminfo->relid) ||
		!list_member_oid(get_partition_ancestors(perminfo->relid), tableoid))
		return NULL;

	tuple = SearchSysCache1(RELOID, ObjectIdGetDatum(tableoid));
	if (!HeapTupleIsValid(tuple))
		return NULL;
	hasrules = ((Form_pg_class) GETSTRUCT(tuple))->relhasrules;
	ReleaseSysCache(tuple);
	if (hasrules ||
		check_enable_rls(tableoid, perminfo->checkAsUser, true) == RLS_ENABLED)
		return NULL;

	result = makeNode(RTEPermissionInfo);
	result->relid = tableoid;
	result->inh = perminfo->inh;
	result->requiredPerms = perminfo->requiredPerms;
	result->checkAsUser = perminfo->checkAsUser;
	result->selectedCols = map_columns_to_table(perminfo->selectedCols,
												perminfo->relid, tableoid);
	result->insertedCols = map_columns_to_table(perminfo->insertedCols,
												perminfo->relid, tableoid);
	result->updatedCols = map_columns_to_table(perminfo->updatedCols,
											   perminfo->relid, tableoid);
	return result;
}

/* ----------------------------------------------------------------
 *		Partition names
 * ----------------------------------------------------------------
 */

/*
 * Choose the relation name for a partition: <table>_<partition>, shortened to
 * fit if necessary, and with a number appended if that name is not available.
 *
 * The relations in "replaced" are about to be dropped, so their names can be
 * used.  "taken" has names chosen before that are not in the catalog yet.
 */
static char *
choose_partition_relname(const char *tablename, const char *partname,
						 Oid namespaceid, List *replaced, List *taken)
{
	for (int n = 0;; n++)
	{
		char		label[12];
		char	   *relname;
		Oid			relid;
		Oid			typeoid;

		CHECK_FOR_INTERRUPTS();

		snprintf(label, sizeof(label), "%d", n);
		relname = makeObjectName(tablename, partname, n > 0 ? label : NULL);

		if (name_in_list(relname, taken))
			continue;

		relid = get_relname_relid(relname, namespaceid);
		if (OidIsValid(relid))
		{
			if (list_member_oid(replaced, relid))
				return relname;
			continue;
		}

		/* The table's row type needs that name, too.  Array types give way. */
		typeoid = GetSysCacheOid2(TYPENAMENSP, Anum_pg_type_oid,
								  CStringGetDatum(relname),
								  ObjectIdGetDatum(namespaceid));
		if (OidIsValid(typeoid) && !OidIsValid(get_element_type(typeoid)))
			continue;

		return relname;
	}
}

static bool
name_in_list(const char *name, List *names)
{
	foreach_ptr(char, other, names)
	{
		if (strcmp(name, other) == 0)
			return true;
	}
	return false;
}

/* The names of all partitions in a list, except those with OIDs in "except" */
static List *
partition_names(List *partitions, List *except)
{
	List	   *result = NIL;

	foreach_ptr(OraPartition, part, partitions)
	{
		if (!list_member_oid(except, part->relid))
			result = lappend(result, part->name);
	}
	return result;
}

/*
 * Check that the names of the partitions in "parts" are unique and not in
 * "existing", and generate the missing ones, as <prefix><number>.
 */
static void
complete_names(ParseState *pstate, const char *tablename, List *parts,
			   List *existing, const char *prefix, bool subpartition)
{
	List	   *names = NIL;
	int			n = 0;

	foreach_node(OraPartitionDef, part, parts)
	{
		if (part->partname == NULL)
			continue;
		if (name_in_list(part->partname, existing))
			ereport(ERROR,
					(errcode(ERRCODE_DUPLICATE_OBJECT),
					 subpartition ?
					 errmsg("subpartition \"%s\" of table \"%s\" already exists",
							part->partname, tablename) :
					 errmsg("partition \"%s\" of table \"%s\" already exists",
							part->partname, tablename),
					 parser_errposition(pstate, part->location)));
		if (name_in_list(part->partname, names))
			ereport(ERROR,
					(errcode(ERRCODE_DUPLICATE_OBJECT),
					 subpartition ?
					 errmsg("duplicate subpartition name \"%s\"", part->partname) :
					 errmsg("duplicate partition name \"%s\"", part->partname),
					 parser_errposition(pstate, part->location)));
		names = lappend(names, part->partname);
	}

	foreach_node(OraPartitionDef, part, parts)
	{
		if (part->partname != NULL)
			continue;
		do
		{
			part->partname = psprintf("%s%d", prefix, ++n);
		} while (name_in_list(part->partname, names) ||
				 name_in_list(part->partname, existing));
	}
}

/* ----------------------------------------------------------------
 *		Partition definitions
 * ----------------------------------------------------------------
 */

/*
 * Check that a list of partitions fits the partitioning strategy, and expand
 * PARTITIONS n.
 */
static void
check_partition_list(ParseState *pstate, OraPartitionDefs *defs,
					 PartitionStrategy strategy)
{
	OraPartitionBoundKind kind = ORA_PARTBOUND_NONE;

	if (defs->parts == NIL)
	{
		if (strategy != PARTITION_STRATEGY_HASH)
			ereport(ERROR,
					(errcode(ERRCODE_INVALID_TABLE_DEFINITION),
					 errmsg("only hash partitions can be specified by their number"),
					 parser_errposition(pstate, defs->location)));
		for (int i = 0; i < defs->count; i++)
		{
			OraPartitionDef *part = makeNode(OraPartitionDef);

			part->location = -1;
			if (defs->tablespaces != NIL)
				part->tablespacename =
					strVal(list_nth(defs->tablespaces,
									i % list_length(defs->tablespaces)));
			defs->parts = lappend(defs->parts, part);
		}
		return;
	}

	if (strategy == PARTITION_STRATEGY_RANGE)
		kind = ORA_PARTBOUND_LESS_THAN;
	else if (strategy == PARTITION_STRATEGY_LIST)
		kind = ORA_PARTBOUND_VALUES;

	foreach_node(OraPartitionDef, part, defs->parts)
	{
		if (part->boundkind != kind)
			ereport(ERROR,
					(errcode(ERRCODE_INVALID_TABLE_DEFINITION),
					 kind == ORA_PARTBOUND_LESS_THAN ?
					 errmsg("range partitions must be defined with VALUES LESS THAN (...)") :
					 kind == ORA_PARTBOUND_VALUES ?
					 errmsg("list partitions must be defined with VALUES (...)") :
					 errmsg("VALUES cannot be specified for hash partitions"),
					 parser_errposition(pstate, part->location)));
	}
}

/*
 * A partition without any description of its subpartitions gets a single one
 * for all rows.
 */
static OraPartitionDefs *
make_default_subpartition(PartitionSpec *subspec)
{
	OraPartitionDefs *defs = makeNode(OraPartitionDefs);
	OraPartitionDef *part = makeNode(OraPartitionDef);

	switch (subspec->strategy)
	{
		case PARTITION_STRATEGY_HASH:
			break;
		case PARTITION_STRATEGY_LIST:
			{
				SetToDefault *def = makeNode(SetToDefault);

				def->location = -1;
				part->boundkind = ORA_PARTBOUND_VALUES;
				part->values = list_make1(def);
				break;
			}
		case PARTITION_STRATEGY_RANGE:
			part->boundkind = ORA_PARTBOUND_LESS_THAN;
			part->values = infinite_bound(PARTITION_RANGE_DATUM_MAXVALUE,
										  list_length(subspec->partParams));
			break;
	}
	part->location = -1;
	defs->parts = list_make1(part);
	defs->location = -1;
	return defs;
}

/*
 * Complete the definitions of new partitions: expand PARTITIONS n, assign
 * their subpartitions to all partitions, and generate all missing names.
 *
 * partnames and subpartnames are the names that exist in the table already.
 */
static void
complete_definitions(ParseState *pstate, OraPartitionDefs *defs,
					 PartitionStrategy strategy, const char *tablename,
					 List *partnames, List *subpartnames)
{
	List	   *allsubparts = NIL;

	check_partition_list(pstate, defs, strategy);
	complete_names(pstate, tablename, defs->parts, partnames, "sys_p", false);
	defs->tablename = pstrdup(tablename);

	foreach_node(OraPartitionDef, part, defs->parts)
	{
		if (defs->subspec == NULL)
		{
			if (part->subparts != NULL)
				ereport(ERROR,
						(errcode(ERRCODE_INVALID_TABLE_DEFINITION),
						 errmsg("cannot define subpartitions, because table \"%s\" is not partitioned by a composite method",
								tablename),
						 parser_errposition(pstate, part->subparts->location)));
			continue;
		}

		if (part->subparts == NULL && defs->subtemplate != NULL)
		{
			part->subparts = copyObject(defs->subtemplate);
			foreach_node(OraPartitionDef, sub, part->subparts->parts)
			{
				/* Names from a template are prefixed with the partition name */
				if (sub->partname != NULL)
					sub->partname = makeObjectName(part->partname,
												   sub->partname, NULL);
			}
		}
		if (part->subparts == NULL)
			part->subparts = make_default_subpartition(defs->subspec);

		check_partition_list(pstate, part->subparts, defs->subspec->strategy);
		part->subparts->tablename = pstrdup(tablename);
		allsubparts = list_concat(allsubparts, part->subparts->parts);
	}

	complete_names(pstate, tablename, allsubparts, subpartnames, "sys_subp",
				   true);
}

/* ----------------------------------------------------------------
 *		Partition bounds
 * ----------------------------------------------------------------
 */

/* Make a range bound with MINVALUE or MAXVALUE for all columns */
static List *
infinite_bound(PartitionRangeDatumKind kind, int natts)
{
	List	   *result = NIL;

	for (int i = 0; i < natts; i++)
	{
		PartitionRangeDatum *datum = makeNode(PartitionRangeDatum);

		datum->kind = kind;
		datum->location = -1;
		result = lappend(result, datum);
	}
	return result;
}

/* Is the first column of this range bound infinite, and thus all of them? */
static bool
is_infinite_bound(List *bound, PartitionRangeDatumKind kind)
{
	return linitial_node(PartitionRangeDatum, bound)->kind == kind;
}

/* Compare two transformed range bounds */
static int
compare_range_bounds(PartitionKey key, List *a, List *b)
{
	ListCell   *la,
			   *lb;
	int			i = 0;

	forboth(la, a, lb, b)
	{
		PartitionRangeDatum *da = lfirst_node(PartitionRangeDatum, la);
		PartitionRangeDatum *db = lfirst_node(PartitionRangeDatum, lb);
		int			cmp;

		/* MINVALUE, ordinary values and MAXVALUE are in the right order */
		if (da->kind != db->kind)
			return da->kind < db->kind ? -1 : 1;
		if (da->kind != PARTITION_RANGE_DATUM_VALUE)
			return 0;

		cmp = DatumGetInt32(FunctionCall2Coll(&key->partsupfunc[i],
											  key->partcollation[i],
											  castNode(Const, da->value)->constvalue,
											  castNode(Const, db->value)->constvalue));
		if (cmp != 0)
			return cmp;
		i++;
	}
	return 0;
}

/*
 * Make the partition bound for the range from "lower" to "upper".  See the
 * comments at the head of this file about MAXVALUE.
 */
static PartitionBoundSpec *
make_range_bound(PartitionKey key, List *lower, List *upper)
{
	PartitionBoundSpec *bound = makeNode(PartitionBoundSpec);

	bound->strategy = PARTITION_STRATEGY_RANGE;
	bound->location = -1;
	if (key->partnatts == 1 &&
		is_infinite_bound(upper, PARTITION_RANGE_DATUM_MAXVALUE))
		bound->is_default = true;
	else
	{
		bound->lowerdatums = lower;
		bound->upperdatums = upper;
	}
	return bound;
}

static PartitionBoundSpec *
make_list_bound(List *values, bool is_default)
{
	PartitionBoundSpec *bound = makeNode(PartitionBoundSpec);

	bound->strategy = PARTITION_STRATEGY_LIST;
	bound->is_default = is_default;
	bound->listdatums = is_default ? NIL : values;
	bound->location = -1;
	return bound;
}

/*
 * Transform the values in VALUES LESS THAN (...) or SPLIT ... AT (...).
 */
static List *
transform_upper_bound(ParseState *pstate, Relation parent, List *values,
					  int location)
{
	PartitionKey key = RelationGetPartitionKey(parent);
	PartitionBoundSpec *bound = makeNode(PartitionBoundSpec);

	if (list_length(values) != key->partnatts)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_TABLE_DEFINITION),
				 errmsg("partition bound must have exactly one value per partitioning column"),
				 parser_errposition(pstate, location)));

	bound->strategy = PARTITION_STRATEGY_RANGE;
	bound->lowerdatums = infinite_bound(PARTITION_RANGE_DATUM_MINVALUE,
										key->partnatts);
	bound->upperdatums = values;
	bound->location = location;
	bound = transformPartitionBound(pstate, parent, bound);

	foreach_node(PartitionRangeDatum, datum, bound->upperdatums)
	{
		if (datum->kind == PARTITION_RANGE_DATUM_MINVALUE)
			ereport(ERROR,
					(errcode(ERRCODE_INVALID_TABLE_DEFINITION),
					 errmsg("MINVALUE cannot be used as an upper bound"),
					 parser_errposition(pstate, datum->location)));
	}
	return bound->upperdatums;
}

/*
 * Transform the bounds of new partitions.
 *
 * All expressions are evaluated just once, here, so that the lower bound of a
 * range partition is sure to be the same as the upper bound of the one before.
 *
 * For range partitions, "lower" is the lower bound of the first one.  "adding"
 * tells whether that comes from an existing partition.
 */
static List *
transform_bounds(ParseState *pstate, Relation parent, List *parts, List *lower,
				 bool adding)
{
	PartitionKey key = RelationGetPartitionKey(parent);
	List	   *bounds = NIL;
	OraPartitionDef *prev = NULL;

	foreach_node(OraPartitionDef, part, parts)
	{
		PartitionBoundSpec *bound = NULL;

		switch (key->strategy)
		{
			case PARTITION_STRATEGY_HASH:
				bound = makeNode(PartitionBoundSpec);
				bound->strategy = PARTITION_STRATEGY_HASH;
				bound->modulus = list_length(parts);
				bound->remainder = foreach_current_index(part);
				bound->location = -1;
				break;

			case PARTITION_STRATEGY_LIST:
				{
					bool		is_default = IsA(linitial(part->values), SetToDefault);

					if (is_default && list_length(part->values) > 1)
						ereport(ERROR,
								(errcode(ERRCODE_INVALID_TABLE_DEFINITION),
								 errmsg("DEFAULT cannot be combined with other values"),
								 parser_errposition(pstate, part->location)));
					if (is_default && part != llast(parts))
						ereport(ERROR,
								(errcode(ERRCODE_INVALID_TABLE_DEFINITION),
								 errmsg("DEFAULT partition must be last partition specified"),
								 parser_errposition(pstate, part->location)));
					bound = make_list_bound(part->values, is_default);
					bound = transformPartitionBound(pstate, parent, bound);
					break;
				}

			case PARTITION_STRATEGY_RANGE:
				{
					List	   *upper = transform_upper_bound(pstate, parent,
															  part->values,
															  part->location);

					if (compare_range_bounds(key, lower, upper) >= 0)
					{
						if (prev == NULL && adding)
							ereport(ERROR,
									(errcode(ERRCODE_INVALID_TABLE_DEFINITION),
									 errmsg("partition bound must collate higher than that of the last partition"),
									 parser_errposition(pstate, part->location)));
						Assert(prev != NULL);
						ereport(ERROR,
								(errcode(ERRCODE_INVALID_TABLE_DEFINITION),
								 errmsg("partition bound of partition \"%s\" is too high",
										prev->partname),
								 errdetail("It must be lower than the bound of the next partition, \"%s\".",
										   part->partname),
								 parser_errposition(pstate, part->location)));
					}
					bound = make_range_bound(key, lower, upper);
					lower = upper;
					break;
				}
		}
		bounds = lappend(bounds, bound);
		prev = part;
	}
	return bounds;
}

/* ----------------------------------------------------------------
 *		CREATE TABLE
 * ----------------------------------------------------------------
 */

/*
 * Create partitions from complete definitions and transformed bounds.
 */
static void
create_partitions(OraPartitionContext *cxt, Oid parentid,
				  OraPartitionDefs *defs, List *bounds)
{
	Oid			namespaceid = get_rel_namespace(parentid);
	Oid			owner = get_relation_owner(parentid);
	ListCell   *lp,
			   *lb;

	forboth(lp, defs->parts, lb, bounds)
	{
		OraPartitionDef *part = lfirst_node(OraPartitionDef, lp);
		CreateStmt *stmt = makeNode(CreateStmt);
		char	   *relname;

		relname = choose_partition_relname(defs->tablename, part->partname,
										   namespaceid, NIL, NIL);
		stmt->relation = makeRangeVar(get_namespace_name(namespaceid),
									  relname, -1);
		stmt->inhRelations = list_make1(relation_rangevar(parentid));
		stmt->partbound = lfirst_node(PartitionBoundSpec, lb);
		stmt->options = list_make1(makeDefElem(ORA_PARTITION_NAME_OPTION,
											   (Node *) makeString(part->partname),
											   -1));
		stmt->tablespacename = part->tablespacename;
		stmt->oncommit = ONCOMMIT_NOOP;
		if (defs->subspec)
		{
			/* This makes the subpartitions get created, recursively */
			stmt->partspec = copyObject(defs->subspec);
			stmt->partspec->oraparts = part->subparts;
		}
		run_subcommand(cxt, (Node *) stmt);

		/*
		 * In ALTER TABLE, the current user need not be the very owner of the
		 * table, but the partitions belong to that one.
		 */
		if (owner != GetUserId())
		{
			Oid			partid = get_relname_relid(relname, namespaceid);

			foreach_oid(relid, find_all_inheritors(partid, AccessExclusiveLock,
												   NULL))
				ATExecChangeOwner(relid, owner, true, AccessExclusiveLock);
			CommandCounterIncrement();
		}
	}
}

/*
 * Create the partitions given in CREATE TABLE, after the table was created.
 */
void
ExecOraCreatePartitions(RangeVar *table, OraPartitionDefs *defs,
						PlannedStmt *pstmt, const char *queryString,
						ParamListInfo params)
{
	OraPartitionContext cxt = {0};
	Relation	rel;
	Oid			relid;
	List	   *bounds;
	PartitionKey key;

	cxt.pstate = make_parsestate(NULL);
	cxt.pstate->p_sourcetext = queryString;
	cxt.pstmt = pstmt;
	cxt.queryString = queryString;
	cxt.params = params;

	/* The table was just created, so nobody else can see it */
	rel = table_openrv(table, NoLock);
	relid = RelationGetRelid(rel);
	key = RelationGetPartitionKey(rel);

	if (rel->rd_rel->relpersistence == RELPERSISTENCE_TEMP)
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("temporary tables cannot be created with a list of partitions"),
				 parser_errposition(cxt.pstate, defs->location)));

	/* For subpartitions, this was done already, along with the partitions */
	if (defs->tablename == NULL)
		complete_definitions(cxt.pstate, defs, key->strategy,
							 RelationGetRelationName(rel), NIL, NIL);

	bounds = transform_bounds(cxt.pstate, rel, defs->parts,
							  infinite_bound(PARTITION_RANGE_DATUM_MINVALUE,
											 key->partnatts),
							  false);
	table_close(rel, NoLock);

	create_partitions(&cxt, relid, defs, bounds);

	free_parsestate(cxt.pstate);
}

/* ----------------------------------------------------------------
 *		ALTER TABLE
 * ----------------------------------------------------------------
 */

/*
 * Get the partition key of a table in the form that the grammar produces.
 */
static PartitionSpec *
get_partition_spec(Oid relid)
{
	Relation	rel = table_open(relid, AccessShareLock);
	PartitionKey key = RelationGetPartitionKey(rel);
	PartitionSpec *spec = makeNode(PartitionSpec);

	spec->strategy = key->strategy;
	spec->location = -1;
	for (int i = 0; i < key->partnatts; i++)
	{
		PartitionElem *elem = makeNode(PartitionElem);
		HeapTuple	tuple;
		Form_pg_opclass opclass;

		if (key->partattrs[i] == 0)
			ereport(ERROR,
					(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
					 errmsg("cannot add a partition if the subpartition key contains expressions")));
		elem->name = get_attname(relid, key->partattrs[i], false);
		elem->location = -1;

		if (OidIsValid(key->partcollation[i]))
		{
			tuple = SearchSysCache1(COLLOID, ObjectIdGetDatum(key->partcollation[i]));
			if (!HeapTupleIsValid(tuple))
				elog(ERROR, "cache lookup failed for collation %u",
					 key->partcollation[i]);
			elem->collation =
				list_make2(makeString(get_namespace_name(((Form_pg_collation) GETSTRUCT(tuple))->collnamespace)),
						   makeString(pstrdup(NameStr(((Form_pg_collation) GETSTRUCT(tuple))->collname))));
			ReleaseSysCache(tuple);
		}

		/*
		 * The partition key doesn't have the operator class itself, but
		 * pg_partitioned_table does.
		 */
		tuple = SearchSysCache1(PARTRELID, ObjectIdGetDatum(relid));
		if (!HeapTupleIsValid(tuple))
			elog(ERROR, "cache lookup failed for partition key of relation %u",
				 relid);
		else
		{
			oidvector  *classes = (oidvector *)
				DatumGetPointer(SysCacheGetAttrNotNull(PARTRELID, tuple,
													   Anum_pg_partitioned_table_partclass));
			Oid			classoid = classes->values[i];

			ReleaseSysCache(tuple);
			tuple = SearchSysCache1(CLAOID, ObjectIdGetDatum(classoid));
			if (!HeapTupleIsValid(tuple))
				elog(ERROR, "cache lookup failed for operator class %u", classoid);
			opclass = (Form_pg_opclass) GETSTRUCT(tuple);
			elem->opclass = list_make2(makeString(get_namespace_name(opclass->opcnamespace)),
									   makeString(pstrdup(NameStr(opclass->opcname))));
			ReleaseSysCache(tuple);
		}
		spec->partParams = lappend(spec->partParams, elem);
	}
	table_close(rel, NoLock);
	return spec;
}

/* qsort_arg comparator for range partitions, by bound */
static int
cmp_partitions(const void *a, const void *b, void *arg)
{
	const OraPartition *pa = *(OraPartition *const *) a;
	const OraPartition *pb = *(OraPartition *const *) b;

	/* The default partition is the one for MAXVALUE */
	if (pa->bound->is_default || pb->bound->is_default)
		return (int) pa->bound->is_default - (int) pb->bound->is_default;
	return compare_range_bounds((PartitionKey) arg, pa->bound->upperdatums,
								pb->bound->upperdatums);
}

static List *
sort_range_partitions(PartitionKey key, List *partitions)
{
	int			n = list_length(partitions);
	OraPartition **array = palloc_array(OraPartition *, Max(n, 1));
	List	   *result = NIL;

	foreach_ptr(OraPartition, part, partitions)
		array[foreach_current_index(part)] = part;
	qsort_arg(array, n, sizeof(OraPartition *), cmp_partitions, key);
	for (int i = 0; i < n; i++)
		result = lappend(result, array[i]);
	return result;
}

/*
 * ALTER TABLE ... ADD PARTITION
 */
static void
add_partition(OraPartitionContext *cxt, Relation rel,
			  OraAlterPartitionStmt *stmt)
{
	Oid			relid = RelationGetRelid(rel);
	PartitionKey key = RelationGetPartitionKey(rel);
	List	   *partitions = get_partitions(relid, false);
	OraPartitionDefs *defs = makeNode(OraPartitionDefs);
	List	   *lower = infinite_bound(PARTITION_RANGE_DATUM_MINVALUE,
									   key->partnatts);
	List	   *bounds;

	if (key->strategy == PARTITION_STRATEGY_HASH)
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("cannot add a partition to hash-partitioned table \"%s\"",
						RelationGetRelationName(rel)),
				 errdetail("The number of hash partitions is fixed when the table is created.")));

	defs->parts = stmt->defs;
	defs->location = stmt->location;

	if (partitions != NIL)
	{
		OraPartition *last;

		if (key->strategy == PARTITION_STRATEGY_RANGE)
			partitions = sort_range_partitions(key, partitions);
		last = llast(partitions);

		foreach_ptr(OraPartition, part, partitions)
		{
			if (!part->bound->is_default)
				continue;
			if (key->strategy == PARTITION_STRATEGY_LIST)
				ereport(ERROR,
						(errcode(ERRCODE_INVALID_TABLE_DEFINITION),
						 errmsg("cannot add a partition when the DEFAULT partition \"%s\" exists",
								part->name),
						 errhint("Use ALTER TABLE ... SPLIT PARTITION on the DEFAULT partition.")));
			ereport(ERROR,
					(errcode(ERRCODE_INVALID_TABLE_DEFINITION),
					 errmsg("partition bound must collate higher than that of the last partition"),
					 errdetail("The last partition, \"%s\", has the bound MAXVALUE.",
							   part->name),
					 errhint("Use ALTER TABLE ... SPLIT PARTITION on the last partition.")));
		}
		if (key->strategy == PARTITION_STRATEGY_RANGE)
			lower = last->bound->upperdatums;

		/*
		 * The new partition is subpartitioned like the others.  A subpartition
		 * template is not stored, so we'd rather not guess what was meant if
		 * the subpartitions are missing.
		 */
		if (get_rel_relkind(last->relid) == RELKIND_PARTITIONED_TABLE)
		{
			defs->subspec = get_partition_spec(last->relid);
			foreach_node(OraPartitionDef, part, defs->parts)
			{
				if (part->subparts == NULL)
					ereport(ERROR,
							(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
							 errmsg("subpartitions must be specified for a new partition of composite-partitioned table \"%s\"",
									RelationGetRelationName(rel)),
							 errdetail("The subpartition template of the table is not stored."),
							 parser_errposition(cxt->pstate, part->location)));
			}
		}
	}

	foreach_node(OraPartitionDef, part, defs->parts)
	{
		if (part->boundkind == ORA_PARTBOUND_NONE)
			ereport(ERROR,
					(errcode(ERRCODE_SYNTAX_ERROR),
					 errmsg("the VALUES clause of the new partition is missing"),
					 errhint("To add a column named \"partition\", use ADD COLUMN."),
					 parser_errposition(cxt->pstate, part->location)));
	}

	complete_definitions(cxt->pstate, defs, key->strategy,
						 RelationGetRelationName(rel),
						 partition_names(partitions, NIL),
						 partition_names(get_partitions(relid, true), NIL));
	bounds = transform_bounds(cxt->pstate, rel, defs->parts, lower,
							  partitions != NIL);
	table_close(rel, NoLock);

	create_partitions(cxt, relid, defs, bounds);
}

/*
 * Replace the bound of a partition.  The new one must include the old one, as
 * the rows are not checked.
 */
static void
set_partition_bound(Oid partid, Oid parentid, PartitionBoundSpec *bound)
{
	Relation	pg_class;
	HeapTuple	tuple,
				newtuple;
	Datum		values[Natts_pg_class] = {0};
	bool		nulls[Natts_pg_class] = {0};
	bool		replaces[Natts_pg_class] = {0};

	/*
	 * The partition constraint applies to subpartitions as well.  Lock and
	 * invalidate them all.
	 */
	LockRelationOid(partid, AccessExclusiveLock);
	foreach_oid(relid, find_all_inheritors(partid, AccessExclusiveLock, NULL))
		CacheInvalidateRelcacheByRelid(relid);
	CacheInvalidateRelcacheByRelid(parentid);

	pg_class = table_open(RelationRelationId, RowExclusiveLock);
	tuple = SearchSysCacheCopy1(RELOID, ObjectIdGetDatum(partid));
	if (!HeapTupleIsValid(tuple))
		elog(ERROR, "cache lookup failed for relation %u", partid);
	values[Anum_pg_class_relpartbound - 1] =
		CStringGetTextDatum(nodeToString(bound));
	replaces[Anum_pg_class_relpartbound - 1] = true;
	newtuple = heap_modify_tuple(tuple, RelationGetDescr(pg_class),
								 values, nulls, replaces);
	CatalogTupleUpdate(pg_class, &newtuple->t_self, newtuple);
	heap_freetuple(newtuple);
	table_close(pg_class, RowExclusiveLock);

	CommandCounterIncrement();
}

/*
 * ALTER TABLE ... DROP PARTITION
 *
 * The range of a dropped range partition becomes a part of the next one.
 */
static void
drop_partition(OraPartitionContext *cxt, Relation rel, OraPartition *part,
			   bool subpartition)
{
	Relation	parent = table_open(part->parentid, AccessExclusiveLock);
	PartitionKey key = RelationGetPartitionKey(parent);
	List	   *partitions = get_partitions(part->parentid, false);
	OraPartition *next = NULL;
	AlterTableCmd *cmd;
	PartitionCmd *partcmd;
	ObjectAddress object;

	if (key->strategy == PARTITION_STRATEGY_HASH)
		ereport(ERROR,
				(errcode(ERRCODE_WRONG_OBJECT_TYPE),
				 errmsg("cannot drop partition \"%s\", because it is a hash partition",
						part->name),
				 errdetail("Only range and list partitions can be dropped.")));
	if (list_length(partitions) == 1)
		ereport(ERROR,
				(errcode(ERRCODE_OBJECT_NOT_IN_PREREQUISITE_STATE),
				 subpartition ?
				 errmsg("cannot drop the only subpartition of a partition") :
				 errmsg("cannot drop the only partition of a partitioned table"),
				 errhint("Use DROP TABLE to drop the table.")));

	/*
	 * If the next partition is the default partition, that takes over the
	 * range without further ado.
	 */
	if (key->strategy == PARTITION_STRATEGY_RANGE && !part->bound->is_default)
	{
		foreach_ptr(OraPartition, other, partitions)
		{
			if (other->relid != part->relid && !other->bound->is_default &&
				compare_range_bounds(key, other->bound->lowerdatums,
									 part->bound->upperdatums) == 0)
				next = other;
		}
	}
	table_close(parent, NoLock);
	table_close(rel, NoLock);

	/*
	 * Detach the partition before dropping it.  This makes sure that no rows
	 * in it are referenced by foreign keys.
	 */
	partcmd = makeNode(PartitionCmd);
	partcmd->name = relation_rangevar(part->relid);
	cmd = makeNode(AlterTableCmd);
	cmd->subtype = AT_DetachPartition;
	cmd->def = (Node *) partcmd;
	run_alter_table(cxt, part->parentid, cmd);

	ObjectAddressSet(object, RelationRelationId, part->relid);
	performDeletion(&object, DROP_RESTRICT, 0);
	CommandCounterIncrement();

	if (next != NULL)
	{
		PartitionBoundSpec *bound = copyObject(next->bound);

		bound->lowerdatums = part->bound->lowerdatums;
		set_partition_bound(next->relid, part->parentid, bound);
	}
}

/*
 * ALTER TABLE ... RENAME PARTITION
 */
static void
rename_partition(OraPartitionContext *cxt, Relation rel, OraPartition *part,
				 bool subpartition, char *newname)
{
	char	   *tablename = pstrdup(RelationGetRelationName(rel));
	List	   *others;
	AlterTableCmd *cmd;

	others = partition_names(get_partitions(RelationGetRelid(rel), subpartition),
							 list_make1_oid(part->relid));
	table_close(rel, NoLock);

	if (strcmp(part->name, newname) == 0 || name_in_list(newname, others))
		ereport(ERROR,
				(errcode(ERRCODE_DUPLICATE_OBJECT),
				 subpartition ?
				 errmsg("subpartition \"%s\" of table \"%s\" already exists",
						newname, tablename) :
				 errmsg("partition \"%s\" of table \"%s\" already exists",
						newname, tablename)));

	cmd = makeNode(AlterTableCmd);
	cmd->subtype = AT_SetRelOptions;
	cmd->def = (Node *) list_make1(makeDefElem(ORA_PARTITION_NAME_OPTION,
											   (Node *) makeString(newname),
											   -1));
	run_alter_table(cxt, part->relid, cmd);

	/* If the relation name is still the one we gave it, have it follow */
	if (strcmp(get_rel_name(part->relid),
			   makeObjectName(tablename, part->name, NULL)) == 0)
	{
		RenameStmt *rename = makeNode(RenameStmt);

		rename->renameType = OBJECT_TABLE;
		rename->relation = relation_rangevar(part->relid);
		rename->newname =
			choose_partition_relname(tablename, newname,
									 get_rel_namespace(part->relid),
									 list_make1_oid(part->relid), NIL);
		if (strcmp(rename->newname, rename->relation->relname) != 0)
			run_subcommand(cxt, (Node *) rename);
	}
}

/*
 * Check and complete the definitions of the partitions that replace others in
 * SPLIT and MERGE.
 */
static void
check_new_partitions(OraPartitionContext *cxt, Relation rel, List *defs,
					 List *replaced, bool subpartition)
{
	List	   *existing;

	foreach_node(OraPartitionDef, def, defs)
	{
		if (def->boundkind != ORA_PARTBOUND_NONE)
			ereport(ERROR,
					(errcode(ERRCODE_SYNTAX_ERROR),
					 errmsg("bounds cannot be specified for the resulting partitions"),
					 parser_errposition(cxt->pstate, def->location)));
		if (def->subparts != NULL)
			ereport(ERROR,
					(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
					 errmsg("subpartitions cannot be specified for the resulting partitions"),
					 parser_errposition(cxt->pstate, def->location)));
	}
	foreach_oid(relid, replaced)
	{
		if (get_rel_relkind(relid) == RELKIND_PARTITIONED_TABLE)
			ereport(ERROR,
					(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
					 errmsg("cannot split or merge partition \"%s\", because it has subpartitions",
							get_partition_info(relid, InvalidOid)->name)));
	}

	existing = partition_names(get_partitions(RelationGetRelid(rel),
											  subpartition),
							   replaced);
	complete_names(cxt->pstate, RelationGetRelationName(rel), defs, existing,
				   subpartition ? "sys_subp" : "sys_p", subpartition);
}

/*
 * The reloptions for a partition that replaces another: the same as before,
 * but with a different partition name.
 */
static List *
replacement_options(Oid relid, char *partname)
{
	return lappend(get_other_reloptions(relid),
				   makeDefElem(ORA_PARTITION_NAME_OPTION,
									   (Node *) makeString(partname), -1));
}

/*
 * Get the privileges on a table, or NULL if it has the default ones.
 */
static Acl *
get_relation_acl(Oid relid)
{
	HeapTuple	tuple;
	Datum		datum;
	bool		isnull;
	Acl		   *result = NULL;

	tuple = SearchSysCache1(RELOID, ObjectIdGetDatum(relid));
	if (!HeapTupleIsValid(tuple))
		elog(ERROR, "cache lookup failed for relation %u", relid);
	datum = SysCacheGetAttr(RELOID, tuple, Anum_pg_class_relacl, &isnull);
	if (!isnull)
		result = DatumGetAclPCopy(datum);
	ReleaseSysCache(tuple);

	return result;
}

/*
 * Does a catalog with the columns (objoid, classoid, ...) have a row for this
 * relation or one of its columns?
 */
static bool
relation_has_annotation(Oid catalog, Oid index, AttrNumber objoid,
						AttrNumber classoid, Oid relid)
{
	Relation	rel = table_open(catalog, AccessShareLock);
	ScanKeyData key[2];
	SysScanDesc scan;
	bool		found;

	ScanKeyInit(&key[0], objoid,
				BTEqualStrategyNumber, F_OIDEQ, ObjectIdGetDatum(relid));
	ScanKeyInit(&key[1], classoid,
				BTEqualStrategyNumber, F_OIDEQ,
				ObjectIdGetDatum(RelationRelationId));
	scan = systable_beginscan(rel, index, true, NULL, 2, key);
	found = HeapTupleIsValid(systable_getnext(scan));
	systable_endscan(scan);
	table_close(rel, AccessShareLock);

	return found;
}

/*
 * Does a partition have constraints that its table doesn't have?  Those with
 * an index are left to the check of the indexes.
 */
static bool
has_own_constraints(Oid partOid)
{
	Relation	conrel = table_open(ConstraintRelationId, AccessShareLock);
	ScanKeyData key;
	SysScanDesc scan;
	HeapTuple	tuple;
	bool		found = false;

	ScanKeyInit(&key, Anum_pg_constraint_conrelid,
				BTEqualStrategyNumber, F_OIDEQ, ObjectIdGetDatum(partOid));
	scan = systable_beginscan(conrel, ConstraintRelidTypidNameIndexId, true,
							  NULL, 1, &key);
	while (!found && HeapTupleIsValid(tuple = systable_getnext(scan)))
	{
		Form_pg_constraint con = (Form_pg_constraint) GETSTRUCT(tuple);

		if (con->contype == CONSTRAINT_CHECK ||
			con->contype == CONSTRAINT_NOTNULL)
			found = con->coninhcount == 0;
		else if (con->contype == CONSTRAINT_FOREIGN)
			found = !OidIsValid(con->conparentid);
	}
	systable_endscan(scan);
	table_close(conrel, AccessShareLock);

	return found;
}

/*
 * Does a partition have indexes that aren't part of an index of its table?
 * The one for ROWID doesn't count, as the new partitions have their own.
 */
static bool
has_own_indexes(Relation part)
{
	Oid			rowidindex = getRowIdIndex(RelationGetRelid(part));

	foreach_oid(indexoid, RelationGetIndexList(part))
	{
		if (!get_rel_relispartition(indexoid) && indexoid != rowidindex)
			return true;
	}
	return false;
}

/*
 * Does a partition have triggers that its table doesn't have, or has it
 * enabled or disabled any of those that it got from there?
 */
static bool
has_own_triggers(Relation parent, Relation part)
{
	TriggerDesc *partdesc = part->trigdesc;
	TriggerDesc *parentdesc = parent->trigdesc;

	for (int i = 0; partdesc && i < partdesc->numtriggers; i++)
	{
		Trigger    *trigger = &partdesc->triggers[i];
		bool		found = false;

		if (trigger->tgisinternal)
			continue;
		if (!trigger->tgisclone)
			return true;
		for (int j = 0; parentdesc && j < parentdesc->numtriggers; j++)
		{
			if (strcmp(parentdesc->triggers[j].tgname, trigger->tgname) == 0)
				found = parentdesc->triggers[j].tgenabled == trigger->tgenabled;
		}
		if (!found)
			return true;
	}
	return false;
}

/*
 * Are the columns of a partition defined in a different way than those of its
 * table?  Returns a description of the difference, or NULL.
 */
static const char *
column_difference(Relation parent, Relation part)
{
	TupleDesc	parentdesc = RelationGetDescr(parent);
	TupleDesc	partdesc = RelationGetDescr(part);
	AttrMap    *map = build_attrmap_by_name(parentdesc, partdesc, false);
	const char *result = NULL;

	for (int i = 0; result == NULL && i < partdesc->natts; i++)
	{
		Form_pg_attribute att = TupleDescAttr(partdesc, i);
		Form_pg_attribute parentatt;
		HeapTuple	tuple;
		Datum		options;
		Node	   *expr;
		bool		found_whole_row;
		bool		isnull;

		if (att->attisdropped)
			continue;
		parentatt = TupleDescAttr(parentdesc, map->attnums[i] - 1);

		expr = TupleDescGetDefault(partdesc, i + 1);
		if (expr != NULL)
		{
			expr = map_variable_attnos(expr, 1, 0, map, InvalidOid,
									   &found_whole_row);
			if (found_whole_row ||
				!equal(expr, TupleDescGetDefault(parentdesc, map->attnums[i])))
				result = att->attgenerated ?
					gettext_noop("It has generated columns with other expressions than its table, which would be lost.") :
					gettext_noop("It has other column defaults than its table, which would be lost.");
		}
		if (att->attstorage != parentatt->attstorage ||
			att->attcompression != parentatt->attcompression)
			result = gettext_noop("It has other storage options for its columns than its table, which would be lost.");

		tuple = SearchSysCache2(ATTNUM,
								ObjectIdGetDatum(RelationGetRelid(part)),
								Int16GetDatum(i + 1));
		if (!HeapTupleIsValid(tuple))
			elog(ERROR, "cache lookup failed for attribute %d of relation %u",
				 i + 1, RelationGetRelid(part));
		(void) SysCacheGetAttr(ATTNUM, tuple, Anum_pg_attribute_attacl, &isnull);
		if (!isnull)
			result = gettext_noop("It has privileges on columns, which would be lost.");
		(void) SysCacheGetAttr(ATTNUM, tuple, Anum_pg_attribute_attstattarget,
							   &isnull);
		if (!isnull)
			result = gettext_noop("It has statistics targets for its columns, which would be lost.");
		options = SysCacheGetAttr(ATTNUM, tuple, Anum_pg_attribute_attoptions,
								  &isnull);
		if (!isnull)
		{
			/* The version of the attribute is stored there, too */
			foreach_node(DefElem, def, untransformRelOptions(options))
			{
				if (strcmp(def->defname, ATTRIBUTE_VERSION_ATTOPTION) != 0)
					result = gettext_noop("It has options for its columns, which would be lost.");
			}
		}
		ReleaseSysCache(tuple);
	}
	free_attrmap(map);

	return result;
}

/*
 * Get the reloptions of a relation, except for the partition name.
 */
static List *
get_other_reloptions(Oid relid)
{
	HeapTuple	tuple;
	Datum		datum;
	bool		isnull;
	List	   *result = NIL;

	tuple = SearchSysCache1(RELOID, ObjectIdGetDatum(relid));
	if (!HeapTupleIsValid(tuple))
		elog(ERROR, "cache lookup failed for relation %u", relid);
	datum = SysCacheGetAttr(RELOID, tuple, Anum_pg_class_reloptions, &isnull);
	if (!isnull)
	{
		foreach_node(DefElem, def, untransformRelOptions(datum))
		{
			if (strcmp(def->defname, ORA_PARTITION_NAME_OPTION) != 0)
				result = lappend(result, def);
		}
	}
	ReleaseSysCache(tuple);

	return result;
}

/*
 * Check if the only reloptions of a partition are ones that are in newoptions,
 * which are those of its replacement.
 */
static bool
reloptions_are_kept(Oid partOid, List *newoptions)
{
	foreach_node(DefElem, def, get_other_reloptions(partOid))
	{
		bool		found = false;

		foreach_node(DefElem, newdef, newoptions)
		{
			if (strcmp(def->defname, newdef->defname) == 0 &&
				strcmp(defGetString(def), defGetString(newdef)) == 0)
				found = true;
		}
		if (!found)
			return false;
	}
	return true;
}

/*
 * CheckPartitionReplaceable
 *		Check that SPLIT PARTITION and MERGE PARTITIONS can replace a partition.
 *
 * These make new partitions just like the table would have got them from
 * ALTER TABLE ... ADD PARTITION, and drop the old ones.  In Oracle, this loses
 * nothing, as all but the storage belongs to the table.  Here, a partition is
 * a table with properties of its own.  If one has any, raise an error, rather
 * than silently losing e.g. a security policy.
 *
 * newoptions are the reloptions that the new partition gets.  The caller must
 * have locked the partition.
 */
void
CheckPartitionReplaceable(Relation parent, Oid partOid, List *newoptions)
{
	Relation	part = table_open(partOid, NoLock);
	Form_pg_class form = part->rd_rel;
	Acl		   *acl = get_relation_acl(partOid);
	const char *detail = NULL;
	CatCList   *list;
	int			npublications;
	int			nsubscriptions;

	list = SearchSysCacheList1(PUBLICATIONRELMAP, ObjectIdGetDatum(partOid));
	npublications = list->n_members;
	ReleaseSysCacheList(list);
	list = SearchSysCacheList1(SUBSCRIPTIONRELMAP, ObjectIdGetDatum(partOid));
	nsubscriptions = list->n_members;
	ReleaseSysCacheList(list);

	if (form->relrowsecurity || form->relforcerowsecurity ||
		relation_has_policies(part))
		detail = gettext_noop("It has row-level security of its own, which would be lost.");
	else if (acl != NULL &&
			 !aclequal(acl, get_relation_acl(RelationGetRelid(parent))) &&
			 !aclequal(acl, acldefault(OBJECT_TABLE, form->relowner)) &&
			 !aclequal(acl, get_user_default_acl(OBJECT_TABLE, form->relowner,
												 form->relnamespace)))
		detail = gettext_noop("It has other privileges than its table, which would be lost.");
	else if (has_own_triggers(parent, part))
		detail = gettext_noop("It has triggers of its own, which would be lost.");
	else if (has_own_indexes(part))
		detail = gettext_noop("It has indexes of its own, which would be lost.");
	else if (has_own_constraints(partOid))
		detail = gettext_noop("It has constraints of its own, which would be lost.");
	else if (npublications > 0)
		detail = gettext_noop("It is in a publication, which the new partitions would not be.");
	else if (nsubscriptions > 0)
		detail = gettext_noop("It is in a subscription, which the new partitions would not be.");
	else if (part->rd_rules != NULL && part->rd_rules->numLocks > 0)
		detail = gettext_noop("It has rules, which would be lost.");
	else if (RelationGetStatExtList(part) != NIL)
		detail = gettext_noop("It has extended statistics of its own, which would be lost.");
	else if (form->relreplident != REPLICA_IDENTITY_DEFAULT)
		detail = gettext_noop("It has a replica identity of its own, which would be lost.");
	else if (form->relam != (OidIsValid(parent->rd_rel->relam) ?
							 parent->rd_rel->relam : HEAP_TABLE_AM_OID))
		detail = gettext_noop("It has another access method than its table.");
	else if (!reloptions_are_kept(partOid, newoptions) ||
			 (OidIsValid(form->reltoastrelid) &&
			  get_other_reloptions(form->reltoastrelid) != NIL))
		detail = gettext_noop("It has storage parameters, which would be lost.");
	else if (relation_has_annotation(DescriptionRelationId,
									 DescriptionObjIndexId,
									 Anum_pg_description_objoid,
									 Anum_pg_description_classoid, partOid))
		detail = gettext_noop("It has comments, which would be lost.");
	else if (relation_has_annotation(SecLabelRelationId,
									 SecLabelObjectIndexId,
									 Anum_pg_seclabel_objoid,
									 Anum_pg_seclabel_classoid, partOid))
		detail = gettext_noop("It has security labels, which would be lost.");
	else
		detail = column_difference(parent, part);

	if (detail != NULL)
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("cannot split or merge partition \"%s\"",
						get_partition_info(partOid, InvalidOid)->name),
				 errdetail_internal("%s", _(detail))));

	table_close(part, NoLock);
}

/*
 * CopyReplacedPartitionPrivileges
 *		Give a new partition the privileges that the replaced ones had.
 *
 * CheckPartitionReplaceable() allows two kinds: the default ones, which the new
 * partition has already, and those of the table.
 */
void
CopyReplacedPartitionPrivileges(Relation parent, List *replaced, Oid newPartOid)
{
	Acl		   *acl = get_relation_acl(RelationGetRelid(parent));
	bool		copy = false;
	Relation	classrel;
	HeapTuple	tuple;
	HeapTuple	newtuple;
	Datum		values[Natts_pg_class] = {0};
	bool		nulls[Natts_pg_class] = {0};
	bool		replaces[Natts_pg_class] = {0};
	Acl		   *oldacl;
	Oid		   *oldmembers;
	Oid		   *newmembers;
	int			noldmembers;
	int			nnewmembers;

	if (acl == NULL)
		return;
	foreach_oid(partOid, replaced)
	{
		Acl		   *partacl = get_relation_acl(partOid);

		if (partacl != NULL && aclequal(partacl, acl))
			copy = true;
	}
	if (!copy)
		return;

	oldacl = get_relation_acl(newPartOid);
	noldmembers = oldacl ? aclmembers(oldacl, &oldmembers) : 0;
	if (oldacl == NULL)
		oldmembers = NULL;
	nnewmembers = aclmembers(acl, &newmembers);

	classrel = table_open(RelationRelationId, RowExclusiveLock);
	tuple = SearchSysCacheCopy1(RELOID, ObjectIdGetDatum(newPartOid));
	if (!HeapTupleIsValid(tuple))
		elog(ERROR, "cache lookup failed for relation %u", newPartOid);
	values[Anum_pg_class_relacl - 1] = PointerGetDatum(acl);
	replaces[Anum_pg_class_relacl - 1] = true;
	newtuple = heap_modify_tuple(tuple, RelationGetDescr(classrel),
								 values, nulls, replaces);
	CatalogTupleUpdate(classrel, &newtuple->t_self, newtuple);
	updateAclDependencies(RelationRelationId, newPartOid, 0,
						  ((Form_pg_class) GETSTRUCT(tuple))->relowner,
						  noldmembers, oldmembers,
						  nnewmembers, newmembers);
	heap_freetuple(tuple);
	heap_freetuple(newtuple);
	table_close(classrel, RowExclusiveLock);
	CommandCounterIncrement();
}

/*
 * ALTER TABLE ... SPLIT PARTITION
 *
 * This works out the bounds and names of both parts, and leaves the rest to
 * PostgreSQL's command of the same name.
 */
static void
split_partition(OraPartitionContext *cxt, Relation rel, OraPartition *part,
				OraAlterPartitionStmt *stmt)
{
	OraPartitionRef *ref = linitial_node(OraPartitionRef, stmt->targets);
	Relation	parent = table_open(part->parentid, AccessExclusiveLock);
	PartitionKey key = RelationGetPartitionKey(parent);
	PartitionBoundSpec *bounds[2];
	List	   *defs = stmt->defs;
	List	   *taken = NIL;
	Oid			tablespace;
	AlterTableCmd *cmd;
	PartitionCmd *partcmd;

	if (key->strategy == PARTITION_STRATEGY_HASH)
		ereport(ERROR,
				(errcode(ERRCODE_WRONG_OBJECT_TYPE),
				 errmsg("cannot split partition \"%s\", because it is a hash partition",
						part->name)));
	if (key->strategy == PARTITION_STRATEGY_RANGE &&
		stmt->splitkind != ORA_PARTBOUND_LESS_THAN)
		ereport(ERROR,
				(errcode(ERRCODE_SYNTAX_ERROR),
				 errmsg("a range partition must be split with SPLIT PARTITION ... AT (...)"),
				 parser_errposition(cxt->pstate, stmt->location)));
	if (key->strategy == PARTITION_STRATEGY_LIST &&
		stmt->splitkind != ORA_PARTBOUND_VALUES)
		ereport(ERROR,
				(errcode(ERRCODE_SYNTAX_ERROR),
				 errmsg("a list partition must be split with SPLIT PARTITION ... VALUES (...)"),
				 parser_errposition(cxt->pstate, stmt->location)));

	if (defs == NIL)
	{
		for (int i = 0; i < 2; i++)
		{
			OraPartitionDef *def = makeNode(OraPartitionDef);

			def->location = -1;
			defs = lappend(defs, def);
		}
	}
	if (list_length(defs) != 2)
		ereport(ERROR,
				(errcode(ERRCODE_SYNTAX_ERROR),
				 errmsg("a partition must be split into exactly two partitions"),
				 parser_errposition(cxt->pstate, stmt->location)));
	check_new_partitions(cxt, rel, defs, list_make1_oid(part->relid),
						 ref->subpartition);

	if (key->strategy == PARTITION_STRATEGY_RANGE)
	{
		List	   *at = transform_upper_bound(cxt->pstate, parent,
											   stmt->splitvalues,
											   stmt->location);
		List	   *lower;
		List	   *upper;

		if (part->bound->is_default)
		{
			/* The range starts where that of the partition before it ends */
			lower = infinite_bound(PARTITION_RANGE_DATUM_MINVALUE,
								   key->partnatts);
			foreach_ptr(OraPartition, other, get_partitions(part->parentid, false))
			{
				if (!other->bound->is_default &&
					compare_range_bounds(key, other->bound->upperdatums, lower) > 0)
					lower = other->bound->upperdatums;
			}
			upper = infinite_bound(PARTITION_RANGE_DATUM_MAXVALUE,
								   key->partnatts);
		}
		else
		{
			lower = part->bound->lowerdatums;
			upper = part->bound->upperdatums;
		}

		if (compare_range_bounds(key, at, lower) <= 0 ||
			compare_range_bounds(key, at, upper) >= 0)
			ereport(ERROR,
					(errcode(ERRCODE_INVALID_OBJECT_DEFINITION),
					 errmsg("partition \"%s\" cannot be split along the specified bound",
							part->name),
					 errdetail("The bound must be inside of the range of the partition."),
					 parser_errposition(cxt->pstate, stmt->location)));

		bounds[0] = make_range_bound(key, lower, at);
		bounds[1] = make_range_bound(key, at, upper);
	}
	else
	{
		List	   *rest = NIL;
		int			nfound = 0;

		bounds[0] = transformPartitionBound(cxt->pstate, parent,
											make_list_bound(stmt->splitvalues, false));

		foreach_node(Const, value, part->bound->listdatums)
		{
			bool		found = false;

			foreach_node(Const, split, bounds[0]->listdatums)
			{
				if (value->constisnull || split->constisnull)
					found = value->constisnull && split->constisnull;
				else
					found = DatumGetInt32(FunctionCall2Coll(&key->partsupfunc[0],
															key->partcollation[0],
															value->constvalue,
															split->constvalue)) == 0;
				if (found)
					break;
			}
			if (found)
				nfound++;
			else
				rest = lappend(rest, value);
		}

		if (!part->bound->is_default)
		{
			if (nfound < list_length(bounds[0]->listdatums))
				ereport(ERROR,
						(errcode(ERRCODE_INVALID_OBJECT_DEFINITION),
						 errmsg("a specified value does not belong to partition \"%s\"",
								part->name),
						 parser_errposition(cxt->pstate, stmt->location)));
			if (rest == NIL)
				ereport(ERROR,
						(errcode(ERRCODE_INVALID_OBJECT_DEFINITION),
						 errmsg("cannot split partition \"%s\" by all of its values",
								part->name),
						 parser_errposition(cxt->pstate, stmt->location)));
		}
		bounds[1] = make_list_bound(rest, part->bound->is_default);
	}

	tablespace = get_rel_tablespace(part->relid);
	if (!OidIsValid(tablespace))
		tablespace = MyDatabaseTableSpace;

	partcmd = makeNode(PartitionCmd);
	partcmd->name = relation_rangevar(part->relid);
	foreach_node(OraPartitionDef, def, defs)
	{
		SinglePartitionSpec *sps = makeNode(SinglePartitionSpec);

		sps->name = makeRangeVar(partcmd->name->schemaname,
								 choose_partition_relname(RelationGetRelationName(rel),
														  def->partname,
														  get_rel_namespace(part->relid),
														  list_make1_oid(part->relid),
														  taken),
								 -1);
		taken = lappend(taken, sps->name->relname);
		sps->bound = bounds[foreach_current_index(def)];
		sps->options = replacement_options(part->relid, def->partname);

		/* What isn't specified is taken from the partition that is split */
		sps->tablespacename = def->tablespacename;
		if (sps->tablespacename == NULL)
			sps->tablespacename = get_tablespace_name(tablespace);
		partcmd->partlist = lappend(partcmd->partlist, sps);
	}
	table_close(parent, NoLock);
	table_close(rel, NoLock);

	cmd = makeNode(AlterTableCmd);
	cmd->subtype = AT_SplitPartition;
	cmd->def = (Node *) partcmd;
	run_alter_table(cxt, part->parentid, cmd);
}

/*
 * ALTER TABLE ... MERGE PARTITIONS
 */
static void
merge_partitions(OraPartitionContext *cxt, Relation rel, List *parts,
				 OraAlterPartitionStmt *stmt)
{
	bool		subpartition = linitial_node(OraPartitionRef, stmt->targets)->subpartition;
	OraPartitionDef *def = linitial_node(OraPartitionDef, stmt->defs);
	OraPartition *first = linitial(parts);
	Relation	parent = table_open(first->parentid, AccessExclusiveLock);
	PartitionKey key = RelationGetPartitionKey(parent);
	List	   *relids = NIL;
	AlterTableCmd *cmd;
	PartitionCmd *partcmd;

	foreach_ptr(OraPartition, part, parts)
	{
		if (part->parentid != first->parentid)
			ereport(ERROR,
					(errcode(ERRCODE_INVALID_OBJECT_DEFINITION),
					 errmsg("cannot merge subpartitions of different partitions")));
		if (list_member_oid(relids, part->relid))
			ereport(ERROR,
					(errcode(ERRCODE_DUPLICATE_OBJECT),
					 errmsg("cannot merge partition \"%s\" with itself",
							part->name)));
		relids = lappend_oid(relids, part->relid);
	}

	if (key->strategy == PARTITION_STRATEGY_HASH)
		ereport(ERROR,
				(errcode(ERRCODE_WRONG_OBJECT_TYPE),
				 errmsg("cannot merge partition \"%s\", because it is a hash partition",
						first->name)));

	check_new_partitions(cxt, rel, list_make1(def), relids, subpartition);

	/*
	 * PostgreSQL would check this as well, except if the default partition is
	 * involved, which is our partition for MAXVALUE.
	 */
	if (key->strategy == PARTITION_STRATEGY_RANGE)
	{
		int			nfound = 0;

		foreach_ptr(OraPartition, part,
					sort_range_partitions(key, get_partitions(first->parentid, false)))
		{
			if (list_member_oid(relids, part->relid))
				nfound++;
			else if (nfound > 0 && nfound < list_length(relids))
				ereport(ERROR,
						(errcode(ERRCODE_INVALID_OBJECT_DEFINITION),
						 errmsg("partitions being merged are not adjacent"),
						 errdetail("Partition \"%s\" is between them.",
								   part->name)));
		}
	}

	partcmd = makeNode(PartitionCmd);
	foreach_oid(relid, relids)
		partcmd->partlist = lappend(partcmd->partlist, relation_rangevar(relid));
	partcmd->name =
		makeRangeVar(get_namespace_name(get_rel_namespace(first->relid)),
					 choose_partition_relname(RelationGetRelationName(rel),
											  def->partname,
											  get_rel_namespace(first->relid),
											  relids, NIL),
					 -1);
	partcmd->options = replacement_options(first->relid, def->partname);
	partcmd->tablespacename = def->tablespacename;
	table_close(parent, NoLock);
	table_close(rel, NoLock);

	cmd = makeNode(AlterTableCmd);
	cmd->subtype = AT_MergePartitions;
	cmd->def = (Node *) partcmd;
	run_alter_table(cxt, first->parentid, cmd);
}

/*
 * Check that the storage of either table can be that of the other: the rows
 * must have the same physical layout and mean the same.
 */
static void
check_exchange_layout(Relation rel1, Relation rel2)
{
	TupleDesc	desc1 = RelationGetDescr(rel1);
	TupleDesc	desc2 = RelationGetDescr(rel2);

	if (rel1->rd_rel->relam != rel2->rd_rel->relam)
		ereport(ERROR,
				(errcode(ERRCODE_WRONG_OBJECT_TYPE),
				 errmsg("tables in EXCHANGE PARTITION must have the same access method")));

	if (desc1->natts != desc2->natts)
		ereport(ERROR,
				(errcode(ERRCODE_DATATYPE_MISMATCH),
				 errmsg("tables in EXCHANGE PARTITION must have the same number of columns"),
				 errdetail("Columns that were dropped count, too.")));

	for (int i = 0; i < desc1->natts; i++)
	{
		Form_pg_attribute att1 = TupleDescAttr(desc1, i);
		Form_pg_attribute att2 = TupleDescAttr(desc2, i);
		bool		same_missing;

		if (att1->attisdropped != att2->attisdropped ||
			att1->attlen != att2->attlen ||
			att1->attalign != att2->attalign ||
			att1->attbyval != att2->attbyval ||
			(!att1->attisdropped &&
			 (att1->atttypid != att2->atttypid ||
			  att1->atttypmod != att2->atttypmod ||
			  att1->attcollation != att2->attcollation)))
			ereport(ERROR,
					(errcode(ERRCODE_DATATYPE_MISMATCH),
					 errmsg("column type or size mismatch in EXCHANGE PARTITION"),
					 errdetail("Column %d of table \"%s\" differs from that of table \"%s\".",
							   i + 1, RelationGetRelationName(rel1),
							   RelationGetRelationName(rel2))));

		if (att1->attisdropped)
			continue;

		if (att1->attgenerated != att2->attgenerated ||
			(att1->attgenerated &&
			 !equal(TupleDescGetDefault(desc1, i + 1),
					TupleDescGetDefault(desc2, i + 1))))
			ereport(ERROR,
					(errcode(ERRCODE_DATATYPE_MISMATCH),
					 errmsg("generated column mismatch in EXCHANGE PARTITION"),
					 errdetail("Column %d of table \"%s\" differs from that of table \"%s\".",
							   i + 1, RelationGetRelationName(rel1),
							   RelationGetRelationName(rel2))));

		/*
		 * The value of a column that was added later may only be in the
		 * catalog, and not in the rows.
		 */
		same_missing = att1->atthasmissing == att2->atthasmissing;
		if (same_missing && att1->atthasmissing)
		{
			AttrMissing *miss1 = &desc1->constr->missing[i];
			AttrMissing *miss2 = &desc2->constr->missing[i];

			same_missing = miss1->am_present == miss2->am_present &&
				(!miss1->am_present ||
				 datumIsEqual(miss1->am_value, miss2->am_value,
							  att1->attbyval, att1->attlen));
		}
		if (!same_missing)
			ereport(ERROR,
					(errcode(ERRCODE_OBJECT_NOT_IN_PREREQUISITE_STATE),
					 errmsg("cannot exchange tables \"%s\" and \"%s\" in their current state",
							RelationGetRelationName(rel1),
							RelationGetRelationName(rel2)),
					 errdetail("Column %d was added with a default value that differs between the tables and is not stored in older rows.",
							   i + 1),
					 errhint("Run VACUUM FULL on both of them first.")));
	}
}

/*
 * Check that the rows that a table has got in an exchange satisfy all of its
 * constraints, including the partition constraint.
 */
static void
validate_exchanged_rows(Relation rel, const char *source)
{
	EState	   *estate = CreateExecutorState();
	ResultRelInfo *rri = makeNode(ResultRelInfo);
	Snapshot	snapshot = RegisterSnapshot(GetLatestSnapshot());
	TupleTableSlot *slot = table_slot_create(rel, NULL);
	TableScanDesc scan;

	InitResultRelInfo(rri, rel, 0, NULL, 0);
	scan = table_beginscan(rel, snapshot, 0, NULL, SO_NONE);
	while (table_scan_getnextslot(scan, ForwardScanDirection, slot))
	{
		CHECK_FOR_INTERRUPTS();

		if (rel->rd_rel->relispartition &&
			!ExecPartitionCheck(rri, slot, estate, false))
			ereport(ERROR,
					(errcode(ERRCODE_CHECK_VIOLATION),
					 errmsg("all rows in table \"%s\" must qualify for the specified partition",
							source),
					 errtable(rel)));
		if (rel->rd_att->constr)
			ExecConstraints(rri, slot, estate);
		ResetPerTupleExprContext(estate);
	}
	table_endscan(scan);
	ExecDropSingleTupleTableSlot(slot);
	UnregisterSnapshot(snapshot);
	FreeExecutorState(estate);
}

/*
 * ALTER TABLE ... EXCHANGE PARTITION
 *
 * As in Oracle, the partition and the table exchange their storage.  Everything
 * else, like privileges, triggers, constraints and views, stays where it is.
 * All indexes are rebuilt, no matter if INCLUDING INDEXES is given.  WITHOUT
 * VALIDATION is ignored: with rows that are in the wrong partition, queries
 * would give wrong results.
 *
 * If one of the tables is WITH ROWID, both are rewritten.  The ROWIDs contain
 * the table, so a ROWID from before the exchange would find another row, if the
 * rows kept their numbers.  Like this, it finds none.
 */
static Oid
exchange_partition(OraPartitionContext *cxt, OraPartition *part,
				   RangeVar *table)
{
	Oid			relids[2];
	Relation	rels[2];
	char	   *names[2];
	Oid			owner;
	Oid			save_userid;
	int			save_sec_context;
	int			save_nestlevel;
	bool		hasrowid[2];

	relids[0] = part->relid;
	relids[1] = RangeVarGetRelidExtended(table, AccessExclusiveLock, 0,
										 RangeVarCallbackOwnsRelation, NULL);

	for (int i = 0; i < 2; i++)
	{
		rels[i] = table_open(relids[i], AccessExclusiveLock);
		names[i] = pstrdup(RelationGetRelationName(rels[i]));
		hasrowid[i] = rels[i]->rd_rel->relhasrowid;

		if (rels[i]->rd_rel->relkind == RELKIND_PARTITIONED_TABLE && i == 0)
			ereport(ERROR,
					(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
					 errmsg("cannot exchange partition \"%s\", because it has subpartitions",
							part->name)));
		if (rels[i]->rd_rel->relkind != RELKIND_RELATION)
			ereport(ERROR,
					(errcode(ERRCODE_WRONG_OBJECT_TYPE),
					 errmsg("\"%s\" is not an ordinary table", names[i])));
		CheckTableNotInUse(rels[i], "EXCHANGE PARTITION");
	}

	if (rels[1]->rd_rel->relispartition || has_subclass(relids[1]) ||
		has_superclass(relids[1]))
		ereport(ERROR,
				(errcode(ERRCODE_WRONG_OBJECT_TYPE),
				 errmsg("table \"%s\" in EXCHANGE PARTITION must not be a partition or part of an inheritance tree",
						names[1])));
	if (rels[0]->rd_rel->relpersistence != rels[1]->rd_rel->relpersistence)
		ereport(ERROR,
				(errcode(ERRCODE_WRONG_OBJECT_TYPE),
				 errmsg("tables in EXCHANGE PARTITION must have the same persistence")));

	/*
	 * The storage includes the TOAST table, which has an owner.  Also, with
	 * two owners, one could get hold of data of the other.
	 */
	owner = rels[0]->rd_rel->relowner;
	if (owner != rels[1]->rd_rel->relowner)
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("tables in EXCHANGE PARTITION must have the same owner")));

	check_exchange_layout(rels[0], rels[1]);

	for (int i = 0; i < 2; i++)
	{
		if (heap_truncate_find_FKs(list_make1_oid(relids[i])) != NIL)
			ereport(ERROR,
					(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
					 errmsg("cannot exchange table \"%s\", because it is referenced in a foreign key constraint",
							names[i])));
		table_close(rels[i], NoLock);
	}

	exchange_table_storage(relids[0], relids[1]);

	for (int i = 0; i < 2; i++)
	{
		ReindexParams reindex_params = {0};

		/* The statistics describe the rows that are in the other table now */
		RemoveStatistics(relids[i], 0);
		if (hasrowid[0] || hasrowid[1])
		{
			AlterTableCmd *cmd = makeNode(AlterTableCmd);

			/* This also rebuilds the indexes */
			CommandCounterIncrement();
			cmd->subtype = hasrowid[i] ? AT_AddRowids : AT_DropRowids;
			cmd->def = (Node *) makeBoolean(true);

			/* The event triggers get the whole command, not this part of it */
			EventTriggerInhibitCommandCollection();
			PG_TRY();
			{
				AlterTableInternal(relids[i], list_make1(cmd), false);
			}
			PG_FINALLY();
			{
				EventTriggerUndoInhibitCommandCollection();
			}
			PG_END_TRY();
		}
		else
			reindex_relation(NULL, relids[i],
							 REINDEX_REL_SUPPRESS_INDEX_USE |
							 REINDEX_REL_CHECK_CONSTRAINTS,
							 &reindex_params);
		CommandCounterIncrement();
	}

	/*
	 * Check the constraints as the owner of the tables, as they can call
	 * functions of that user.
	 */
	GetUserIdAndSecContext(&save_userid, &save_sec_context);
	SetUserIdAndSecContext(owner,
						   save_sec_context | SECURITY_RESTRICTED_OPERATION);
	save_nestlevel = NewGUCNestLevel();
	RestrictSearchPath();

	for (int i = 0; i < 2; i++)
	{
		Relation	rel = table_open(relids[i], NoLock);

		validate_exchanged_rows(rel, names[1 - i]);
		ValidateRelationForeignKeys(rel);
		table_close(rel, NoLock);
	}

	AtEOXact_GUC(false, save_nestlevel);
	SetUserIdAndSecContext(save_userid, save_sec_context);

	return relids[1];
}

/*
 * Execute one of Oracle's partition maintenance commands.
 */
void
ExecOraAlterPartition(OraAlterPartitionStmt *stmt, PlannedStmt *pstmt,
					  const char *queryString, ParamListInfo params)
{
	OraPartitionContext cxt = {0};
	LOCKMODE	lockmode = AccessExclusiveLock;
	Oid			relid;
	Relation	rel;
	List	   *parts = NIL;
	OraPartition *part = NULL;
	bool		subpartition = false;

	cxt.pstate = make_parsestate(NULL);
	cxt.pstate->p_sourcetext = queryString;
	cxt.pstmt = pstmt;
	cxt.queryString = queryString;
	cxt.params = params;

	/*
	 * Queries on other partitions can go on if just one is affected, as with
	 * PostgreSQL's commands.
	 */
	if (stmt->action == ORA_PART_ADD || stmt->action == ORA_PART_TRUNCATE ||
		stmt->action == ORA_PART_RENAME)
		lockmode = ShareUpdateExclusiveLock;

	/* You have to be the owner of the table for any of this */
	relid = RangeVarGetRelidExtended(stmt->relation, lockmode,
									 stmt->missing_ok ? RVR_MISSING_OK : 0,
									 RangeVarCallbackOwnsRelation, NULL);
	if (!OidIsValid(relid))
	{
		ereport(NOTICE,
				(errmsg("relation \"%s\" does not exist, skipping",
						stmt->relation->relname)));
		return;
	}

	rel = relation_open(relid, NoLock);
	if (rel->rd_rel->relkind != RELKIND_PARTITIONED_TABLE)
		ereport(ERROR,
				(errcode(ERRCODE_WRONG_OBJECT_TYPE),
				 errmsg("table \"%s\" is not partitioned",
						RelationGetRelationName(rel)),
				 stmt->action == ORA_PART_ADD ?
				 errhint("To add a column named \"partition\", use ADD COLUMN.") : 0));
	if (rel->rd_rel->relpersistence == RELPERSISTENCE_TEMP)
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("this command is not supported for temporary table \"%s\"",
						RelationGetRelationName(rel)),
				 errhint("Use PostgreSQL's commands for partitioned tables.")));

	foreach_node(OraPartitionRef, ref, stmt->targets)
	{
		parts = lappend(parts, find_partition(cxt.pstate, rel, ref));
		subpartition = ref->subpartition;
	}
	if (parts != NIL)
		part = linitial(parts);

	/* These all close rel */
	switch (stmt->action)
	{
		case ORA_PART_ADD:
			add_partition(&cxt, rel, stmt);
			break;

		case ORA_PART_DROP:
			drop_partition(&cxt, rel, part, subpartition);
			break;

		case ORA_PART_TRUNCATE:
			{
				TruncateStmt *truncate = makeNode(TruncateStmt);

				relation_close(rel, NoLock);
				truncate->relations = list_make1(relation_rangevar(part->relid));
				truncate->behavior = DROP_RESTRICT;
				run_subcommand(&cxt, (Node *) truncate);
				collect_command(stmt, part->relid);
				break;
			}

		case ORA_PART_RENAME:
			rename_partition(&cxt, rel, part, subpartition, stmt->newname);
			break;

		case ORA_PART_SPLIT:
			split_partition(&cxt, rel, part, stmt);
			break;

		case ORA_PART_MERGE:
			merge_partitions(&cxt, rel, parts, stmt);
			break;

		case ORA_PART_EXCHANGE:
			relation_close(rel, NoLock);
			collect_command(stmt, part->relid);
			collect_command(stmt, exchange_partition(&cxt, part,
													 stmt->exchange));
			break;
	}

	free_parsestate(cxt.pstate);
}
