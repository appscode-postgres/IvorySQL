/*-------------------------------------------------------------------------
 *
 * synonymcmds.c
 *	  CREATE SYNONYM command
 *
 * Portions Copyright (c) 2023-2026, IvorySQL Global Development Team
 *
 *
 * IDENTIFICATION
 *	  src/backend/commands/synonymcmds.c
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
#include "catalog/pg_authid.h"
#include "catalog/pg_extension.h"
#include "catalog/pg_namespace.h"
#include "catalog/pg_synonym.h"
#include "commands/extension.h"
#include "commands/synonymcmds.h"
#include "miscadmin.h"
#include "utils/acl.h"
#include "utils/builtins.h"
#include "utils/lsyscache.h"
#include "utils/rel.h"
#include "utils/syscache.h"

static Oid	get_synonym_creation_namespace(CreateSynonymStmt *stmt,
										   char **name);
static bool is_system_schema(Oid namespaceId);
static char *get_target_schema(const char *name);

/*
 * CREATE [OR REPLACE] [PUBLIC] SYNONYM
 */
ObjectAddress
CreateSynonym(CreateSynonymStmt *stmt)
{
	Relation	rel;
	HeapTuple	oldtup;
	HeapTuple	tup;
	Datum		values[Natts_pg_synonym] = {0};
	bool		nulls[Natts_pg_synonym] = {0};
	char	   *name;
	char	   *objschema;
	char	   *objname;
	Oid			namespaceId;
	Oid			synonymOid;
	Oid			ownerId;
	NameData	synname;
	NameData	synobjschema;
	NameData	synobjname;
	ObjectAddress myself;
	ObjectAddress referenced;

	namespaceId = get_synonym_creation_namespace(stmt, &name);

	/*
	 * The target is not required to exist, nor do we check any rights on it:
	 * all of that happens whenever the synonym is used.
	 */
	DeconstructQualifiedName(stmt->target, &objschema, &objname);
	if (objschema == NULL)
		objschema = get_target_schema(objname);
	if (strncmp(objschema, "pg_temp", 7) == 0)
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("synonyms for temporary objects are not supported")));

	if (!stmt->is_public)
	{
		if (SynonymNameIsUsed(name, namespaceId))
			ereport(ERROR,
					(errcode(ERRCODE_DUPLICATE_OBJECT),
					 errmsg("name \"%s\" is already used by an existing object",
							name)));
		if (strcmp(name, objname) == 0 &&
			strcmp(get_namespace_name(namespaceId), objschema) == 0)
			ereport(ERROR,
					(errcode(ERRCODE_INVALID_OBJECT_DEFINITION),
					 errmsg("cannot create a synonym with same name as object")));
	}

	namestrcpy(&synname, name);
	namestrcpy(&synobjschema, objschema);
	namestrcpy(&synobjname, objname);
	values[Anum_pg_synonym_synname - 1] = NameGetDatum(&synname);
	values[Anum_pg_synonym_synnamespace - 1] = ObjectIdGetDatum(namespaceId);
	values[Anum_pg_synonym_synobjschema - 1] = NameGetDatum(&synobjschema);
	values[Anum_pg_synonym_synobjname - 1] = NameGetDatum(&synobjname);

	rel = table_open(SynonymRelationId, RowExclusiveLock);

	oldtup = SearchSysCache2(SYNONYMNAMENSP, CStringGetDatum(name),
							 ObjectIdGetDatum(namespaceId));
	if (HeapTupleIsValid(oldtup))
	{
		bool		replaces[Natts_pg_synonym] = {0};

		if (!stmt->replace)
			ereport(ERROR,
					(errcode(ERRCODE_DUPLICATE_OBJECT),
					 stmt->is_public ?
					 errmsg("public synonym \"%s\" already exists", name) :
					 errmsg("synonym \"%s\" already exists", name)));

		synonymOid = ((Form_pg_synonym) GETSTRUCT(oldtup))->oid;
		if (!object_ownercheck(SynonymRelationId, synonymOid, GetUserId()))
			aclcheck_error(ACLCHECK_NOT_OWNER,
						   stmt->is_public ? OBJECT_PUBLIC_SYNONYM : OBJECT_SYNONYM,
						   name);

		/* The owner stays the same */
		replaces[Anum_pg_synonym_synobjschema - 1] = true;
		replaces[Anum_pg_synonym_synobjname - 1] = true;
		tup = heap_modify_tuple(oldtup, RelationGetDescr(rel), values, nulls,
								replaces);
		CatalogTupleUpdate(rel, &tup->t_self, tup);
		ReleaseSysCache(oldtup);

		ObjectAddressSet(myself, SynonymRelationId, synonymOid);

		/*
		 * Unless a script of the extension does this, a synonym that came
		 * with an extension belongs to the user from now on.  A dump doesn't
		 * have the objects of extensions, so the new target would be missing
		 * there.
		 */
		if (!creating_extension)
			deleteDependencyRecordsForClass(SynonymRelationId, synonymOid,
											ExtensionRelationId,
											DEPENDENCY_EXTENSION);
		recordDependencyOnCurrentExtension(&myself, true);
		InvokeObjectPostAlterHook(SynonymRelationId, synonymOid, 0);
	}
	else
	{
		/* This one can take precedence over others of the same name */
		SynonymCheckNewObject(name, namespaceId);

		synonymOid = GetNewOidWithIndex(rel, SynonymOidIndexId,
										Anum_pg_synonym_oid);
		values[Anum_pg_synonym_oid - 1] = ObjectIdGetDatum(synonymOid);
		ownerId = GetNewObjectOwner(namespaceId);
		values[Anum_pg_synonym_synowner - 1] = ObjectIdGetDatum(ownerId);
		tup = heap_form_tuple(RelationGetDescr(rel), values, nulls);
		CatalogTupleInsert(rel, tup);

		ObjectAddressSet(myself, SynonymRelationId, synonymOid);
		if (OidIsValid(namespaceId))
		{
			ObjectAddressSet(referenced, NamespaceRelationId, namespaceId);
			recordDependencyOn(&myself, &referenced, DEPENDENCY_NORMAL);
		}
		recordDependencyOnOwner(SynonymRelationId, synonymOid, ownerId);
		recordDependencyOnCurrentExtension(&myself, false);
		InvokeObjectPostCreateHook(SynonymRelationId, synonymOid, 0);
	}

	heap_freetuple(tup);
	table_close(rel, RowExclusiveLock);

	return myself;
}

/*
 * Decide where the new synonym goes and check that the user may put it there.
 *
 * A public synonym can give a meaning to a name in the session of every user,
 * whatever the search path, including names in functions that run with the
 * rights of their owner.  CREATE privilege on some schema, which is what the
 * creator of any other object needs, does not convey that much power, so
 * insist on a role that an administrator has to grant on purpose.
 */
static Oid
get_synonym_creation_namespace(CreateSynonymStmt *stmt, char **name)
{
	Oid			namespaceId;
	AclResult	aclresult;

	if (stmt->is_public)
	{
		if (list_length(stmt->synonym) != 1)
			ereport(ERROR,
					(errcode(ERRCODE_SYNTAX_ERROR),
					 errmsg("name of public synonym \"%s\" cannot be qualified",
							NameListToString(stmt->synonym))));

		if (!has_privs_of_role(GetUserId(), ROLE_PG_CREATE_PUBLIC_SYNONYM))
			ereport(ERROR,
					(errcode(ERRCODE_INSUFFICIENT_PRIVILEGE),
					 errmsg("permission denied to create public synonym"),
					 errdetail("Only roles with privileges of the \"%s\" role may create public synonyms.",
							   "pg_create_public_synonym")));

		*name = strVal(linitial(stmt->synonym));
		return InvalidOid;
	}

	namespaceId = QualifiedNameGetCreationNamespace(stmt->synonym, name);

	/* Name lookup ignores temporary schemas for synonyms */
	if (isAnyTempNamespace(namespaceId))
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("temporary synonyms are not supported")));

	aclresult = object_aclcheck(NamespaceRelationId, namespaceId, GetUserId(),
								ACL_CREATE);
	if (aclresult != ACLCHECK_OK)
		aclcheck_error(aclresult, OBJECT_SCHEMA,
					   get_namespace_name(namespaceId));

	return namespaceId;
}

/*
 * Is this one of the schemas that are always in the search path?
 */
static bool
is_system_schema(Oid namespaceId)
{
	return IsCatalogNamespace(namespaceId) || namespaceId == PG_SYS_NAMESPACE;
}

/*
 * Find the schema for a target that was given without one.
 *
 * If the search path leads to an object or a private synonym, that is what
 * the user means.  Otherwise it is an object yet to be created, or a public
 * synonym.  Oracle records the current schema then, and so do we.
 *
 * The system schemas are searched last, although they come first in the search
 * path: they have functions and types of common names, which must not take the
 * place of the user's own objects.
 */
static char *
get_target_schema(const char *name)
{
	List	   *path = fetch_search_path(true);
	Oid			namespaceId = InvalidOid;
	Oid			synonymOid;

	foreach_oid(nspoid, path)
	{
		if (!is_system_schema(nspoid) && SynonymNameIsUsed(name, nspoid))
		{
			namespaceId = nspoid;
			break;
		}
	}

	if (!OidIsValid(namespaceId) &&
		OidIsValid(synonymOid = SynnameGetSynid(name)))
	{
		HeapTuple	tuple = SearchSysCache1(SYNONYMOID,
											ObjectIdGetDatum(synonymOid));

		if (!HeapTupleIsValid(tuple))
			elog(ERROR, "cache lookup failed for synonym %u", synonymOid);
		namespaceId = ((Form_pg_synonym) GETSTRUCT(tuple))->synnamespace;
		ReleaseSysCache(tuple);
	}

	if (!OidIsValid(namespaceId))
	{
		foreach_oid(nspoid, path)
		{
			if (is_system_schema(nspoid) && SynonymNameIsUsed(name, nspoid))
			{
				namespaceId = nspoid;
				break;
			}
		}
	}
	list_free(path);

	if (!OidIsValid(namespaceId))
	{
		char	   *objname;

		namespaceId = QualifiedNameGetCreationNamespace(list_make1(makeString(pstrdup(name))),
														&objname);
	}

	return get_namespace_name(namespaceId);
}
