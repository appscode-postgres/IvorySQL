/*-------------------------------------------------------------------------
 *
 * contextcmds.c
 *	  CREATE CONTEXT command
 *
 * The attributes of a context are kept by DBMS_SESSION, which lets only the
 * package or routine named here set them.  So they can be trusted in policies
 * for row-level security, provided that nobody else can create that package.
 *
 * Portions Copyright (c) 2026, IvorySQL Global Development Team
 *
 * IDENTIFICATION
 *	  src/backend/commands/contextcmds.c
 *
 *-------------------------------------------------------------------------
 */
#include "postgres.h"

#include "access/htup_details.h"
#include "access/table.h"
#include "catalog/catalog.h"
#include "catalog/dependency.h"
#include "catalog/indexing.h"
#include "catalog/namespace.h"
#include "catalog/objectaccess.h"
#include "catalog/pg_context.h"
#include "catalog/pg_database.h"
#include "commands/contextcmds.h"
#include "commands/dbcommands.h"
#include "miscadmin.h"
#include "utils/acl.h"
#include "utils/builtins.h"
#include "utils/lsyscache.h"
#include "utils/rel.h"
#include "utils/syscache.h"

/* Namespaces that SYS_CONTEXT knows already */
static const char *const builtin_contexts[] = {
	"userenv", "clientcontext", "sys_session_roles"
};

/* SYS_CONTEXT does not distinguish upper and lower case */
static char *
fold_context_name(const char *name)
{
	char	   *result = pstrdup(name);

	for (char *p = result; *p; p++)
		*p = pg_ascii_tolower((unsigned char) *p);
	return result;
}

/*
 * CREATE [OR REPLACE] CONTEXT
 */
ObjectAddress
CreateContext(CreateContextStmt *stmt)
{
	char	   *name = fold_context_name(stmt->name);
	char	   *schemaname;
	char	   *pkgname;
	Relation	rel;
	HeapTuple	oldtup;
	HeapTuple	tup;
	Datum		values[Natts_pg_context] = {0};
	bool		nulls[Natts_pg_context] = {0};
	Oid			contextOid;
	AclResult	aclresult;
	NameData	ctxname;
	NameData	ctxschema;
	NameData	ctxpackage;
	ObjectAddress myself;

	for (int i = 0; i < lengthof(builtin_contexts); i++)
	{
		if (strcmp(name, builtin_contexts[i]) == 0)
			ereport(ERROR,
					(errcode(ERRCODE_RESERVED_NAME),
					 errmsg("context name \"%s\" is reserved", name)));
	}

	/*
	 * A context is global in the database, so whoever creates it first has the
	 * say on a name that others may rely on.
	 */
	aclresult = object_aclcheck(DatabaseRelationId, MyDatabaseId, GetUserId(),
								ACL_CREATE);
	if (aclresult != ACLCHECK_OK)
		aclcheck_error(aclresult, OBJECT_DATABASE,
					   get_database_name(MyDatabaseId));

	/* The package is not required to exist */
	DeconstructQualifiedName(stmt->package, &schemaname, &pkgname);
	if (schemaname == NULL)
		schemaname = get_namespace_name(QualifiedNameGetCreationNamespace(stmt->package,
																		  &pkgname));
	if (strncmp(schemaname, "pg_temp", 7) == 0)
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("a context cannot be used by a temporary package")));

	namestrcpy(&ctxname, name);
	namestrcpy(&ctxschema, schemaname);
	namestrcpy(&ctxpackage, pkgname);
	values[Anum_pg_context_ctxname - 1] = NameGetDatum(&ctxname);
	values[Anum_pg_context_ctxschema - 1] = NameGetDatum(&ctxschema);
	values[Anum_pg_context_ctxpackage - 1] = NameGetDatum(&ctxpackage);

	rel = table_open(ContextRelationId, RowExclusiveLock);

	oldtup = SearchSysCache1(CONTEXTNAME, NameGetDatum(&ctxname));
	if (HeapTupleIsValid(oldtup))
	{
		bool		replaces[Natts_pg_context] = {0};

		if (!stmt->replace)
			ereport(ERROR,
					(errcode(ERRCODE_DUPLICATE_OBJECT),
					 errmsg("context \"%s\" already exists", name)));

		contextOid = ((Form_pg_context) GETSTRUCT(oldtup))->oid;
		if (!object_ownercheck(ContextRelationId, contextOid, GetUserId()))
			aclcheck_error(ACLCHECK_NOT_OWNER, OBJECT_CONTEXT, name);

		/* The owner stays the same */
		replaces[Anum_pg_context_ctxschema - 1] = true;
		replaces[Anum_pg_context_ctxpackage - 1] = true;
		tup = heap_modify_tuple(oldtup, RelationGetDescr(rel), values, nulls,
								replaces);
		CatalogTupleUpdate(rel, &tup->t_self, tup);
		ReleaseSysCache(oldtup);

		ObjectAddressSet(myself, ContextRelationId, contextOid);
		recordDependencyOnCurrentExtension(&myself, true);
		InvokeObjectPostAlterHook(ContextRelationId, contextOid, 0);
	}
	else
	{
		contextOid = GetNewOidWithIndex(rel, ContextOidIndexId,
										Anum_pg_context_oid);
		values[Anum_pg_context_oid - 1] = ObjectIdGetDatum(contextOid);
		values[Anum_pg_context_ctxowner - 1] = ObjectIdGetDatum(GetUserId());
		tup = heap_form_tuple(RelationGetDescr(rel), values, nulls);
		CatalogTupleInsert(rel, tup);

		ObjectAddressSet(myself, ContextRelationId, contextOid);
		recordDependencyOnOwner(ContextRelationId, contextOid, GetUserId());
		recordDependencyOnCurrentExtension(&myself, false);
		InvokeObjectPostCreateHook(ContextRelationId, contextOid, 0);
	}

	heap_freetuple(tup);
	table_close(rel, RowExclusiveLock);

	return myself;
}

/*
 * get_context_oid - find a context by name, in upper or lower case.
 */
Oid
get_context_oid(const char *name, bool missing_ok)
{
	Oid			oid = GetSysCacheOid1(CONTEXTNAME, Anum_pg_context_oid,
									  CStringGetDatum(fold_context_name(name)));

	if (!OidIsValid(oid) && !missing_ok)
		ereport(ERROR,
				(errcode(ERRCODE_UNDEFINED_OBJECT),
				 errmsg("context \"%s\" does not exist", name)));
	return oid;
}

/*
 * get_context_name - get the name of a context, or NULL if it doesn't exist.
 */
char *
get_context_name(Oid contextOid, bool missing_ok)
{
	HeapTuple	tup = SearchSysCache1(CONTEXTOID, ObjectIdGetDatum(contextOid));
	char	   *name;

	if (!HeapTupleIsValid(tup))
	{
		if (!missing_ok)
			elog(ERROR, "cache lookup failed for context %u", contextOid);
		return NULL;
	}
	name = pstrdup(NameStr(((Form_pg_context) GETSTRUCT(tup))->ctxname));
	ReleaseSysCache(tup);
	return name;
}

/*
 * get_context_package - get what may set the attributes of a context.
 *
 * Returns false if there is no such context.
 */
bool
get_context_package(const char *name, char **schema, char **package)
{
	HeapTuple	tup = SearchSysCache1(CONTEXTNAME, CStringGetDatum(fold_context_name(name)));
	Form_pg_context context;

	if (!HeapTupleIsValid(tup))
		return false;
	context = (Form_pg_context) GETSTRUCT(tup);
	*schema = pstrdup(NameStr(context->ctxschema));
	*package = pstrdup(NameStr(context->ctxpackage));
	ReleaseSysCache(tup);
	return true;
}
