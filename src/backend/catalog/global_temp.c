/*-------------------------------------------------------------------------
 *
 * global_temp.c
 *	  Files of global temporary tables, which each session has for itself.
 *
 * A global temporary table is a permanent object: it has an entry in pg_class
 * with relpersistence 'g', and everybody with the privileges can use it.  But
 * the rows belong to the session that inserted them.  Each session has files
 * of its own, in local buffers, like those of a temporary table.
 *
 * In the relation cache the table looks like a temporary table of this
 * session: rd_rel->relpersistence is 't', and rd_globaltemp tells the
 * difference (see GlobalTempInitRelation).  So the code that reads and writes
 * pages needs no changes.  Only code that reads pg_class itself sees 'g'.
 *
 * The files are created when a session needs them for the first time, which
 * is in RelationGetSmgr().  The table and all its indexes get them together,
 * so an index has never to be built for existing rows.  The TOAST table gets
 * its files separately, as many tables never need it.
 *
 * At commit, all files of a table with ON COMMIT DELETE ROWS are dropped, and
 * so are those of tables that are still empty.  The remaining ones, of tables
 * with ON COMMIT PRESERVE ROWS, are kept until the session ends, or until
 * TRUNCATE or DISCARD.
 *
 * As long as a session has files for a table, it holds a lock that says so.
 * Nobody can change the definition of the table then, as Oracle's ORA-14452
 * demands.  It is not the lock of the relation itself, for two reasons: DDL
 * shall fail instead of waiting for the end of a session, and it must survive
 * the end and the failure of a transaction.  So it has a lock method of its
 * own.
 *
 * An autonomous transaction (see autonomous.c) has nothing to do with the rows
 * that the transaction waiting for it has in a table with ON COMMIT DELETE ROWS.
 * It gets files of its own, and the others are there again when it is over.  A
 * table with ON COMMIT PRESERVE ROWS has the same files for both, as the rows
 * that one of them commits are there for the other one.  Which rows each of them
 * sees is decided as for any other table.
 *
 * Portions Copyright (c) 2026, IvorySQL Global Development Team
 *
 * IDENTIFICATION
 *	  src/backend/catalog/global_temp.c
 *
 *-------------------------------------------------------------------------
 */
#include "postgres.h"

#include "access/amapi.h"
#include "access/autonomous.h"
#include "access/genam.h"
#include "access/htup_details.h"
#include "access/multixact.h"
#include "access/parallel.h"
#include "access/relation.h"
#include "access/table.h"
#include "access/transam.h"
#include "access/xact.h"
#include "access/xlog.h"
#include "catalog/catalog.h"
#include "catalog/global_temp.h"
#include "catalog/index.h"
#include "catalog/namespace.h"
#include "catalog/pg_depend.h"
#include "catalog/pg_class.h"
#include "catalog/storage.h"
#include "commands/tablecmds.h"
#include "miscadmin.h"
#include "storage/ipc.h"
#include "storage/lmgr.h"
#include "storage/lock.h"
#include "storage/proc.h"
#include "storage/smgr.h"
#include "utils/fmgroids.h"
#include "utils/inval.h"
#include "utils/lsyscache.h"
#include "utils/memutils.h"
#include "utils/rel.h"
#include "utils/snapmgr.h"
#include "utils/syscache.h"

/*
 * Sessions that use a table hold one mode of the "in use" lock, and DDL takes
 * the other one.  They conflict with each other, but not with themselves.
 */
#define IN_USE_LOCK		RowExclusiveLock
#define DDL_LOCK		ShareLock

/*
 * The files of a table, an index or a TOAST table in this session.
 *
 * There can be several entries for a relation if it was truncated in this
 * transaction, but only one of them has no drop_subid.  As for the entries of
 * on_commits in tablecmds.c, the subtransaction IDs are invalid if it
 * happened in an earlier transaction.
 */
typedef struct GlobalTempFile
{
	Oid			relid;
	Oid			tableid;		/* the table of an index, else relid */
	Oid			toastid;		/* TOAST table of a table, if any */
	char		relkind;
	bool		delete_rows;	/* ON COMMIT DELETE ROWS? */
	bool		new_table;		/* table made in this transaction? */
	bool		session_lock;	/* do we hold the lock for the session? */
	RelFileLocator locator;
	SubTransactionId create_subid;
	SubTransactionId drop_subid;

	/* what pg_class has for other tables */
	int32		relpages;
	float4		reltuples;
	int32		relallvisible;
	int32		relallfrozen;
	TransactionId relfrozenxid;
	MultiXactId relminmxid;
} GlobalTempFile;

static List *files = NIL;

static bool exit_registered = false;
static bool locks_used = false;


/*
 * Was this file created or dropped by a transaction that waits for the current
 * one?  Then it's the business of that one, and the file isn't ours.
 */
static bool
is_suspended(GlobalTempFile *file)
{
	return SubTransactionIsSuspended(file->create_subid) ||
		SubTransactionIsSuspended(file->drop_subid);
}

/*
 * Find the current files of a relation, NULL if it has none.
 */
static GlobalTempFile *
find_file(Oid relid)
{
	foreach_ptr(GlobalTempFile, file, files)
	{
		if (file->relid == relid &&
			file->drop_subid == InvalidSubTransactionId && !is_suspended(file))
			return file;
	}
	return NULL;
}

/*
 * Tell VACUUM about the oldest transaction whose rows we might still have.
 *
 * While a transaction runs, its own ID protects what it has written.  So this
 * matters for files that survive it, and it has to be called before others
 * can see the transaction as finished.
 */
static void
publish_xids(void)
{
	TransactionId frozenxid = InvalidTransactionId;
	MultiXactId minmulti = InvalidMultiXactId;

	foreach_ptr(GlobalTempFile, file, files)
	{
		if (file->relkind == RELKIND_INDEX)
			continue;
		if (!TransactionIdIsValid(frozenxid) ||
			TransactionIdPrecedes(file->relfrozenxid, frozenxid))
			frozenxid = file->relfrozenxid;
		if (!MultiXactIdIsValid(minmulti) ||
			MultiXactIdPrecedes(file->relminmxid, minmulti))
			minmulti = file->relminmxid;
	}
	MyProc->globalTempFrozenXid = frozenxid;
	MyProc->globalTempMinMulti = minmulti;
}

/*
 * Move the horizons for pg_database back to what other sessions still have.
 *
 * The caller must have computed them before, see publish_xids().
 */
void
GlobalTempGetOldestXids(TransactionId *frozenXid, MultiXactId *minMulti)
{
	pg_memory_barrier();

	for (uint32 i = 0; i < ProcGlobal->allProcCount; i++)
	{
		volatile PGPROC *proc = GetPGProcByNumber(i);
		TransactionId xid = proc->globalTempFrozenXid;
		MultiXactId multi = proc->globalTempMinMulti;

		if (proc->databaseId != MyDatabaseId)
			continue;
		if (TransactionIdIsNormal(xid) && TransactionIdPrecedes(xid, *frozenXid))
			*frozenXid = xid;
		if (MultiXactIdIsValid(multi) && MultiXactIdPrecedes(multi, *minMulti))
			*minMulti = multi;
	}
}

static void
set_locktag(LOCKTAG *tag, Oid relid)
{
	SET_LOCKTAG_OBJECT(*tag, MyDatabaseId, RelationRelationId, relid, 0);
	tag->locktag_lockmethodid = GLOBAL_TEMP_LOCKMETHOD;
}

/*
 * Release the "in use" locks at the end of a transaction or the session.
 */
void
GlobalTempReleaseLocks(bool session)
{
	if (locks_used)
		LockReleaseAll(GLOBAL_TEMP_LOCKMETHOD, session);
}

/*
 * Forget an entry whose files are gone.
 */
static void
free_file(GlobalTempFile *file)
{
	if (file->session_lock)
	{
		LOCKTAG		tag;

		set_locktag(&tag, file->relid);
		LockRelease(&tag, IN_USE_LOCK, true);
	}
	pfree(file);
}

/*
 * Delete all files at the end of the session.
 */
static void
remove_files_callback(int code, Datum arg)
{
	SMgrRelation *srels;
	int			nrels = 0;

	/* This leaves only files that are still there */
	AbortOutOfAnyTransaction();

	if (files == NIL)
		return;
	srels = palloc_array(SMgrRelation, list_length(files));
	foreach_ptr(GlobalTempFile, file, files)
		srels[nrels++] = smgropen(file->locator, ProcNumberForTempRelations());
	smgrdounlinkall(srels, nrels, false);
	files = NIL;

	MyProc->globalTempFrozenXid = InvalidTransactionId;
	MyProc->globalTempMinMulti = InvalidMultiXactId;
}

/*
 * Is this a global temporary table, or an index or TOAST table of one?
 *
 * Callers need no lock: false if the relation has just been dropped.
 */
bool
IsGlobalTempRelation(Oid relid)
{
	HeapTuple	tup = SearchSysCache1(RELOID, ObjectIdGetDatum(relid));
	bool		result;

	if (!HeapTupleIsValid(tup))
		return false;
	result = ((Form_pg_class) GETSTRUCT(tup))->relpersistence == RELPERSISTENCE_GLOBAL_TEMP;
	ReleaseSysCache(tup);
	return result;
}

/*
 * Make a relation cache entry with the contents of pg_class look like one for
 * a temporary table of this session.
 */
void
GlobalTempInitRelation(Relation rel)
{
	GlobalTempFile *file = find_file(RelationGetRelid(rel));

	rel->rd_globaltemp = true;
	rel->rd_rel->relpersistence = RELPERSISTENCE_TEMP;
	rel->rd_backend = ProcNumberForTempRelations();
	rel->rd_islocaltemp = true;

	if (file != NULL)
	{
		rel->rd_locator = file->locator;
		rel->rd_rel->relpages = file->relpages;
		rel->rd_rel->reltuples = file->reltuples;
		rel->rd_rel->relallvisible = file->relallvisible;
		rel->rd_rel->relallfrozen = file->relallfrozen;
		rel->rd_rel->relfrozenxid = file->relfrozenxid;
		rel->rd_rel->relminmxid = file->relminmxid;
	}
	else
	{
		rel->rd_rel->relpages = 0;
		rel->rd_rel->reltuples = -1;
		rel->rd_rel->relallvisible = 0;
		rel->rd_rel->relallfrozen = 0;
		rel->rd_rel->relfrozenxid = InvalidTransactionId;
		rel->rd_rel->relminmxid = InvalidMultiXactId;
	}
}

/*
 * Get the number of the current file, or an invalid one if there is none.
 */
RelFileNumber
GlobalTempGetFileNumber(Oid relid)
{
	GlobalTempFile *file = find_file(relid);

	return file ? file->locator.relNumber : InvalidRelFileNumber;
}

/*
 * Find the table of a TOAST table.
 */
static Oid
get_toasted_table(Oid toastid)
{
	Relation	depRel = table_open(DependRelationId, AccessShareLock);
	ScanKeyData key[2];
	SysScanDesc scan;
	HeapTuple	tup;
	Oid			result = InvalidOid;

	ScanKeyInit(&key[0], Anum_pg_depend_classid,
				BTEqualStrategyNumber, F_OIDEQ,
				ObjectIdGetDatum(RelationRelationId));
	ScanKeyInit(&key[1], Anum_pg_depend_objid,
				BTEqualStrategyNumber, F_OIDEQ, ObjectIdGetDatum(toastid));
	scan = systable_beginscan(depRel, DependDependerIndexId, true, NULL, 2, key);
	while (HeapTupleIsValid(tup = systable_getnext(scan)))
	{
		Form_pg_depend dep = (Form_pg_depend) GETSTRUCT(tup);

		if (dep->refclassid == RelationRelationId &&
			dep->deptype == DEPENDENCY_INTERNAL)
			result = dep->refobjid;
	}
	systable_endscan(scan);
	table_close(depRel, AccessShareLock);

	if (!OidIsValid(result))
		elog(ERROR, "could not find the table of TOAST table %u", toastid);
	return result;
}

/*
 * "table" is rel itself, or the table that an index or a TOAST table belongs to.
 * But tableid is only for indexes, as a TOAST table has its files separately.
 */
static GlobalTempFile *
create_file(Relation rel, Oid tableid, Relation table)
{
	ProcNumber	backend = ProcNumberForTempRelations();
	GlobalTempFile *file;
	RelFileLocator locator = rel->rd_locator;
	MemoryContext oldcxt;

	/*
	 * The number in pg_class will do, as the name of the file has the number
	 * of the backend.  The file can exist if the table was truncated in this
	 * transaction, or after a crash.
	 */
	locator.relNumber = rel->rd_rel->relfilenode;
	if (smgrexists(smgropen(locator, backend), MAIN_FORKNUM))
		locator.relNumber = GetNewRelFileNumber(rel->rd_rel->reltablespace,
												NULL, RELPERSISTENCE_TEMP);

	oldcxt = MemoryContextSwitchTo(CacheMemoryContext);
	file = palloc0_object(GlobalTempFile);
	file->relid = RelationGetRelid(rel);
	file->tableid = tableid;
	file->toastid = rel->rd_rel->reltoastrelid;
	file->relkind = rel->rd_rel->relkind;
	file->delete_rows = RelationDeletesRowsOnCommit(table);
	file->new_table = table->rd_createSubid != InvalidSubTransactionId;
	file->locator = locator;
	file->create_subid = GetCurrentSubTransactionId();
	file->drop_subid = InvalidSubTransactionId;
	file->reltuples = -1;
	if (file->relkind != RELKIND_INDEX)
	{
		file->relfrozenxid = RecentXmin;
		file->relminmxid = GetOldestMultiXactId();
	}

	/* The file is registered for abort first, so this order is safe */
	RelationCreateStorage(locator, RELPERSISTENCE_TEMP, true);
	files = lappend(files, file);
	MemoryContextSwitchTo(oldcxt);

	RelationCloseSmgr(rel);
	GlobalTempInitRelation(rel);

	return file;
}

/*
 * Let rel->rd_locator be that of this session's file, and create the files if
 * there are none.  RelationGetSmgr() calls this before it opens the file.
 */
void
GlobalTempOpenStorage(Relation rel)
{
	GlobalTempFile *file = find_file(RelationGetRelid(rel));
	Relation	table = rel;

	if (file != NULL)
	{
		rel->rd_locator = file->locator;
		return;
	}

	/*
	 * A transaction that waits for this one has emptied the table, which can
	 * still be undone.  Our rows would get lost then.
	 */
	foreach_ptr(GlobalTempFile, other, files)
	{
		if (other->relid == RelationGetRelid(rel) && !other->delete_rows &&
			is_suspended(other))
			ereport(ERROR,
					(errcode(ERRCODE_OBJECT_IN_USE),
					 errmsg("ORA-14450: attempt to access a transactional temp table already in use"),
					 errdetail("The transaction that called this autonomous transaction has truncated the global temporary table.")));
	}

	if (IsParallelWorker())
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_TRANSACTION_STATE),
				 errmsg("cannot access temporary tables during a parallel operation")));
	if (RecoveryInProgress())
		ereport(ERROR,
				(errcode(ERRCODE_READ_ONLY_SQL_TRANSACTION),
				 errmsg("cannot create temporary tables during recovery")));

	if (rel->rd_rel->relkind == RELKIND_INDEX)
	{
		/* The table creates the files of its indexes, too */
		Relation	heap = table_open(rel->rd_index->indrelid, AccessShareLock);

		if (find_file(RelationGetRelid(heap)) != NULL)
			elog(ERROR, "index \"%s\" of a global temporary table has no file",
				 RelationGetRelationName(rel));
		(void) RelationGetSmgr(heap);
		table_close(heap, NoLock);
		Assert(find_file(RelationGetRelid(rel)) != NULL);
		return;
	}

	if (!exit_registered)
	{
		before_shmem_exit(remove_files_callback, 0);
		exit_registered = true;
	}

	/*
	 * Nobody may change the definition from now on.  Usually, our lock on the
	 * table has already waited for DDL, but it doesn't conflict with all of
	 * it.  The TOAST table follows its table, which has a lock.
	 */
	if (rel->rd_rel->relkind != RELKIND_TOASTVALUE)
	{
		LOCKTAG		tag;

		locks_used = true;
		set_locktag(&tag, RelationGetRelid(rel));
		if (LockAcquire(&tag, IN_USE_LOCK, false, true) == LOCKACQUIRE_NOT_AVAIL)
		{
			(void) LockAcquire(&tag, IN_USE_LOCK, false, false);
			AcceptInvalidationMessages();
		}
	}

	if (rel->rd_rel->relkind == RELKIND_TOASTVALUE)
		table = table_open(get_toasted_table(RelationGetRelid(rel)), AccessShareLock);

	create_file(rel, RelationGetRelid(rel), table);

	foreach_oid(indexid, RelationGetIndexList(rel))
	{
		Relation	index = index_open(indexid, AccessShareLock);

		create_file(index, RelationGetRelid(rel), table);

		/* There are no rows, so the expressions of the index don't matter */
		(void) index->rd_indam->ambuild(rel, index, BuildDummyIndexInfo(index));
		index_close(index, NoLock);
	}

	if (table != rel)
		table_close(table, NoLock);
}

static void
drop_file(GlobalTempFile *file)
{
	RelationDropStorageByLocator(file->locator, ProcNumberForTempRelations());
	file->drop_subid = GetCurrentSubTransactionId();
	RelationForgetStorage(file->relid);
}

/*
 * Drop the files of a table, its indexes and its TOAST table.  If the
 * transaction or subtransaction fails, they come back.
 */
static void
drop_files_of_table(Oid tableid)
{
	Oid			toastid = InvalidOid;

	foreach_ptr(GlobalTempFile, file, files)
	{
		if (file->tableid != tableid ||
			file->drop_subid != InvalidSubTransactionId || is_suspended(file))
			continue;
		if (OidIsValid(file->toastid))
			toastid = file->toastid;
		drop_file(file);
	}
	if (OidIsValid(toastid))
		drop_files_of_table(toastid);
}

/*
 * Drop the files of a relation that is being dropped itself.
 */
void
GlobalTempDropStorage(Relation rel)
{
	GlobalTempFile *file = find_file(RelationGetRelid(rel));

	if (file != NULL)
		drop_file(file);
}

/*
 * TRUNCATE: the next access creates new files.
 */
void
GlobalTempTruncate(Relation rel)
{
	/* The rows of a transaction that waits for this one must stay */
	if (InAutonomousTransaction() && !RelationDeletesRowsOnCommit(rel))
	{
		LOCKTAG		tag;

		SET_LOCKTAG_RELATION(tag, MyDatabaseId, RelationGetRelid(rel));
		if (LockConflictsWithMine(&tag, AccessExclusiveLock, true))
			ereport(ERROR,
					(errcode(ERRCODE_OBJECT_IN_USE),
					 errmsg("ORA-14462: cannot TRUNCATE temporary table in an autonomous transaction which is already in use by the parent transaction")));
	}

	drop_files_of_table(RelationGetRelid(rel));

	/* There can be one without files of the table */
	if (OidIsValid(rel->rd_rel->reltoastrelid))
		drop_files_of_table(rel->rd_rel->reltoastrelid);
}

/*
 * DISCARD ALL and DISCARD TEMP: remove all rows of this session.
 */
void
GlobalTempDiscard(void)
{
	foreach_ptr(GlobalTempFile, file, files)
	{
		Relation	rel;

		if (file->drop_subid != InvalidSubTransactionId)
			continue;
		rel = try_relation_open(file->tableid, AccessShareLock);
		if (rel != NULL)
		{
			CheckTableNotInUse(rel, "DISCARD");
			relation_close(rel, NoLock);
		}
		drop_file(file);
	}
}

/*
 * Raise ORA-14452, or ORA-14450 for ALTER TABLE, if this or another session has
 * rows in the table, or in the table of the index.  Otherwise, nobody can get
 * any until the end of the transaction.
 *
 * Call this before taking a lock on the table, which might have to wait for
 * the other session.
 */
void
GlobalTempCheckNotInUse(Oid relid, bool alter)
{
	bool		own = false;
	LOCKTAG		tag;

	if (get_rel_persistence(relid) != RELPERSISTENCE_GLOBAL_TEMP)
		return;
	if (get_rel_relkind(relid) == RELKIND_INDEX)
	{
		relid = IndexGetRelation(relid, true);
		if (!OidIsValid(relid))
			return;
	}
	if (get_rel_relkind(relid) != RELKIND_RELATION)
		return;

	/* including those of a transaction that waits for this one */
	foreach_ptr(GlobalTempFile, file, files)
		own = own || (file->relid == relid &&
					  (file->drop_subid == InvalidSubTransactionId ||
					   is_suspended(file)));
	locks_used = true;
	set_locktag(&tag, relid);
	if (own ||
		LockAcquire(&tag, DDL_LOCK, false, true) == LOCKACQUIRE_NOT_AVAIL)
		ereport(ERROR,
				(errcode(ERRCODE_OBJECT_IN_USE),
				 alter ?
				 errmsg("ORA-14450: attempt to access a transactional temp table already in use") :
				 errmsg("ORA-14452: attempt to create, alter or drop an index on temporary table already in use"),
				 own ?
				 errdetail("This session uses the global temporary table \"%s\".",
						   get_rel_name(relid)) :
				 errdetail("Another session uses the global temporary table \"%s\".",
						   get_rel_name(relid)),
				 own ?
				 errhint("End the transaction, or TRUNCATE the table if it keeps its rows after COMMIT.") :
				 0));
}

/*
 * The same for a name.  If it means another table when the caller has locked
 * it, GlobalTempCheckNotInUse() has to find out.
 */
void
GlobalTempCheckNotInUseByName(RangeVar *relation)
{
	Oid			relid = RangeVarGetRelid(relation, NoLock, true);

	if (OidIsValid(relid))
		GlobalTempCheckNotInUse(relid, false);
}

/*
 * Keep what VACUUM and ANALYZE write to pg_class for other tables.
 */
void
GlobalTempUpdateStats(Relation rel, BlockNumber num_pages, double num_tuples,
					  BlockNumber num_all_visible_pages,
					  BlockNumber num_all_frozen_pages,
					  TransactionId frozenxid, MultiXactId minmulti)
{
	GlobalTempFile *file = find_file(RelationGetRelid(rel));

	if (file == NULL)
		return;
	file->relpages = (int32) num_pages;
	file->reltuples = (float4) num_tuples;
	file->relallvisible = (int32) num_all_visible_pages;
	file->relallfrozen = (int32) num_all_frozen_pages;
	if (TransactionIdIsNormal(frozenxid) &&
		TransactionIdPrecedes(file->relfrozenxid, frozenxid))
		file->relfrozenxid = frozenxid;
	if (MultiXactIdIsValid(minmulti) &&
		MultiXactIdPrecedes(file->relminmxid, minmulti))
		file->relminmxid = minmulti;
	GlobalTempInitRelation(rel);
}

/*
 * Before the commit, drop all files that don't outlive the transaction.
 */
void
PreCommit_GlobalTemp(void)
{
	if (files == NIL)
		return;

	foreach_ptr(GlobalTempFile, file, files)
	{
		if (file->relkind != RELKIND_RELATION ||
			file->drop_subid != InvalidSubTransactionId || is_suspended(file))
			continue;
		if (file->delete_rows ||
			(file->create_subid != InvalidSubTransactionId &&
			 smgrnblocks(smgropen(file->locator, ProcNumberForTempRelations()),
						 MAIN_FORKNUM) == 0))
			drop_files_of_table(file->relid);
		else if (!file->session_lock)
		{
			LOCKTAG		tag;

			set_locktag(&tag, file->relid);
			(void) LockAcquire(&tag, IN_USE_LOCK, true, false);
			file->session_lock = true;
		}
	}

	/* A TOAST table can have files while its table has none */
	foreach_ptr(GlobalTempFile, toast, files)
	{
		bool		found = false;

		if (toast->relkind != RELKIND_TOASTVALUE ||
			toast->drop_subid != InvalidSubTransactionId || is_suspended(toast))
			continue;
		foreach_ptr(GlobalTempFile, file, files)
		{
			if (file->toastid == toast->relid &&
				file->drop_subid == InvalidSubTransactionId && !is_suspended(file))
				found = true;
		}
		if (!found)
			drop_files_of_table(toast->relid);
	}

	/*
	 * This includes the files that we are about to drop, as the transaction
	 * can still fail.
	 */
	publish_xids();
}

/*
 * After the end of a transaction, forget the files that are gone.
 */
void
AtEOXact_GlobalTemp(bool isCommit)
{
	if (files == NIL)
		return;

	foreach_ptr(GlobalTempFile, file, files)
	{
		SubTransactionId gone = isCommit ? file->drop_subid : file->create_subid;
		SubTransactionId back = isCommit ? InvalidSubTransactionId : file->drop_subid;
		Oid			relid = file->relid;

		if (is_suspended(file))
			continue;
		if (gone != InvalidSubTransactionId)
		{
			files = foreach_delete_current(files, file);
			free_file(file);
		}
		else
			file->create_subid = file->drop_subid = InvalidSubTransactionId;
		if (gone != InvalidSubTransactionId || back != InvalidSubTransactionId)
			RelationForgetStorage(relid);
	}
	publish_xids();
}

/*
 * The same for a subtransaction.
 */
void
AtEOSubXact_GlobalTemp(bool isCommit, SubTransactionId mySubid,
					   SubTransactionId parentSubid)
{
	foreach_ptr(GlobalTempFile, file, files)
	{
		Oid			relid = file->relid;

		if (!isCommit && file->create_subid == mySubid)
		{
			files = foreach_delete_current(files, file);
			free_file(file);
			RelationForgetStorage(relid);
			continue;
		}
		if (file->create_subid == mySubid)
			file->create_subid = parentSubid;
		if (file->drop_subid == mySubid)
		{
			file->drop_subid = isCommit ? parentSubid : InvalidSubTransactionId;
			if (!isCommit)
				RelationForgetStorage(relid);
		}
	}
}

/*
 * Close all files that belong to the current transaction only, and let the
 * relation cache ask which ones to open.
 */
static void
forget_files_of_transaction(void)
{
	foreach_ptr(GlobalTempFile, file, files)
	{
		if (file->create_subid != InvalidSubTransactionId ||
			file->drop_subid != InvalidSubTransactionId)
			RelationForgetStorage(file->relid);
	}
}

/*
 * An autonomous transaction begins, and the current one will wait for it.
 */
void
AtSuspend_GlobalTemp(void)
{
	bool		changed = false;

	/*
	 * Rows that the autonomous transaction commits into a table with ON COMMIT
	 * PRESERVE ROWS must survive even if this transaction fails.  So the files
	 * stay from now on, with dead rows if it does.  This isn't possible for
	 * files that replace others, see GlobalTempOpenStorage(), and not necessary
	 * for a table that the other one can't see.
	 */
	foreach_ptr(GlobalTempFile, file, files)
	{
		bool		replaced = false;

		if (file->delete_rows || file->new_table || is_suspended(file) ||
			file->create_subid == InvalidSubTransactionId ||
			file->drop_subid != InvalidSubTransactionId)
			continue;
		foreach_ptr(GlobalTempFile, other, files)
			replaced = replaced || (other != file && other->relid == file->relid);
		if (replaced)
			continue;

		if (file->relkind == RELKIND_RELATION && !file->session_lock)
		{
			LOCKTAG		tag;

			set_locktag(&tag, file->relid);
			(void) LockAcquire(&tag, IN_USE_LOCK, true, false);
			file->session_lock = true;
		}
		RelationPreserveStorage(file->locator, false);
		file->create_subid = InvalidSubTransactionId;
		changed = true;
	}
	if (changed)
		publish_xids();

	/*
	 * For the other tables, the autonomous transaction shall open its own
	 * files.  The relation cache doesn't ask for them as long as one is open.
	 */
	forget_files_of_transaction();
}

/*
 * The transaction that waited goes on, and uses its own files again.
 */
void
AtResume_GlobalTemp(void)
{
	forget_files_of_transaction();
}
