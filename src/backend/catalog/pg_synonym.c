/*-------------------------------------------------------------------------
 *
 * pg_synonym.c
 *	  routines to look up synonyms and the objects they stand for
 *
 * Name lookup in Oracle mode comes here only after the ordinary lookup has
 * failed, so a synonym never hides an existing object and the lookup of
 * existing objects costs nothing extra.  Private synonyms in the schemas of
 * the search path are tried first and public synonyms last.
 *
 * A synonym conveys no rights.  The caller checks the privileges on the
 * object it gets, as if the user had written the name of that object, and we
 * require USAGE on the schema of the object just as for a qualified name.
 *
 * Portions Copyright (c) 2023-2026, IvorySQL Global Development Team
 *
 *
 * IDENTIFICATION
 *	  src/backend/catalog/pg_synonym.c
 *
 *-------------------------------------------------------------------------
 */
#include "postgres.h"

#include "access/htup_details.h"
#include "access/table.h"
#include "catalog/namespace.h"
#include "catalog/pg_class.h"
#include "catalog/pg_namespace.h"
#include "catalog/pg_package.h"
#include "catalog/pg_proc.h"
#include "catalog/pg_synonym.h"
#include "catalog/pg_type.h"
#include "commands/packagecmds.h"
#include "common/hashfn.h"
#include "miscadmin.h"
#include "nodes/value.h"
#include "parser/parse_type.h"
#include "utils/acl.h"
#include "utils/builtins.h"
#include "utils/catcache.h"
#include "utils/guc.h"
#include "utils/hsearch.h"
#include "utils/inval.h"
#include "utils/lsyscache.h"
#include "utils/ora_compatible.h"
#include "utils/ora_errnum.h"
#include "utils/rel.h"
#include "utils/syscache.h"

/* See GetSynonymUseCount() and GetSynonymChangeCount() */
static uint64 synonym_use_count = 0;
static uint64 synonym_change_count = 0;

/*
 * When did we last look at a synonym?  They are identified by the hash value
 * that an invalidation message for SYNONYMOID has.
 *
 * Code that keeps the outcome of name lookups also has to know about a change
 * of the collection types it uses: CREATE OR REPLACE TYPE makes a new type of
 * that name.  They count as synonyms here, with their hash value for TYPEOID.
 */
static HTAB *synonym_uses = NULL;

static Oid	find_synonym(const char *schemaname, const char *name);
static bool find_target(const char *name, Oid namespaceId,
						SynonymTargetKind kind, Oid *objectId);
static bool routine_exists(const char *name, Oid namespaceId);
static void note_synonym_use(Oid synonymOid);
static void note_use(SysCacheIdentifier cacheid, Oid oid);
static void synonym_change_callback(Datum arg, SysCacheIdentifier cacheid,
									uint32 hashvalue);

/*
 * ResolveSynonym
 *		Find the object that a synonym stands for.
 *
 * schemaname is NULL if the name is not qualified.  Only then can it denote
 * a public synonym.
 *
 * As in Oracle, the target of a synonym is looked up in the recorded schema,
 * first as an object and then as another private synonym, and finally as a
 * public synonym of the same name.
 *
 * If the target is missing or the chain never ends we report an error, or
 * return SYNONYM_BROKEN if missing_ok.  The target is filled in for
 * SYNONYM_RESOLVED only.
 */
SynonymResult
ResolveSynonym(const char *schemaname, const char *name,
			   SynonymTargetKind kind, bool missing_ok, SynonymTarget *target)
{
	Oid			synonymOid;
	List	   *visited = NIL;

	if (compatible_db != ORA_PARSER)
		return SYNONYM_NOT_FOUND;

	synonymOid = find_synonym(schemaname, name);
	if (!OidIsValid(synonymOid))
		return SYNONYM_NOT_FOUND;

	for (;;)
	{
		HeapTuple	tuple;
		Form_pg_synonym form;
		char	   *synname;
		char	   *objschema;
		char	   *objname;
		Oid			namespaceId;
		Oid			objectId;

		/* A chain can be long, and an ending one may still be a big loop */
		CHECK_FOR_INTERRUPTS();

		if (list_member_oid(visited, synonymOid))
		{
			if (missing_ok)
				return SYNONYM_BROKEN;
			ereport(ERROR,
					(errcode(errnum_to_oracle_class_sqlstate(-1775)),
					 errmsg("ORA-01775: looping chain of synonyms"),
					 errdetail("Synonym \"%s\" leads back to itself.",
							   name)));
		}
		visited = lappend_oid(visited, synonymOid);
		note_synonym_use(synonymOid);

		tuple = SearchSysCache1(SYNONYMOID, ObjectIdGetDatum(synonymOid));
		if (!HeapTupleIsValid(tuple))
			elog(ERROR, "cache lookup failed for synonym %u", synonymOid);
		form = (Form_pg_synonym) GETSTRUCT(tuple);
		synname = pstrdup(NameStr(form->synname));
		objschema = pstrdup(NameStr(form->synobjschema));
		objname = pstrdup(NameStr(form->synobjname));
		ReleaseSysCache(tuple);

		synonymOid = InvalidOid;
		namespaceId = get_namespace_oid(objschema, true);
		if (OidIsValid(namespaceId))
		{
			AclResult	aclresult;

			aclresult = object_aclcheck(NamespaceRelationId, namespaceId,
										GetUserId(), ACL_USAGE);
			if (aclresult != ACLCHECK_OK)
			{
				if (missing_ok)
					return SYNONYM_BROKEN;
				aclcheck_error(aclresult, OBJECT_SCHEMA, objschema);
			}

			if (find_target(objname, namespaceId, kind, &objectId))
			{
				target->schemaname = objschema;
				target->objname = objname;
				target->objectId = objectId;
				return SYNONYM_RESOLVED;
			}

			if (SynonymNameIsUsed(objname, namespaceId))
				return SYNONYM_WRONG_KIND;

			synonymOid = GetSysCacheOid2(SYNONYMNAMENSP, Anum_pg_synonym_oid,
										 CStringGetDatum(objname),
										 ObjectIdGetDatum(namespaceId));
		}

		if (!OidIsValid(synonymOid))
			synonymOid = GetSysCacheOid2(SYNONYMNAMENSP, Anum_pg_synonym_oid,
										 CStringGetDatum(objname),
										 ObjectIdGetDatum(InvalidOid));

		if (!OidIsValid(synonymOid))
		{
			if (missing_ok)
				return SYNONYM_BROKEN;
			ereport(ERROR,
					(errcode(errnum_to_oracle_class_sqlstate(-980)),
					 errmsg("ORA-00980: synonym translation is no longer valid"),
					 errdetail("Synonym \"%s\" stands for \"%s.%s\", which does not exist.",
							   synname, objschema, objname)));
		}
	}
}

/*
 * ResolveSynonymName
 *		Like ResolveSynonym, for a possibly qualified name given as a list.
 *
 * Returns the qualified name of the target, or NIL if the name is not a
 * synonym for an object of this kind.
 */
List *
ResolveSynonymName(const List *names, SynonymTargetKind kind, bool missing_ok)
{
	char	   *schemaname;
	char	   *name;
	SynonymTarget target;

	if (compatible_db != ORA_PARSER)
		return NIL;

	DeconstructQualifiedName(names, &schemaname, &name);

	if (ResolveSynonym(schemaname, name, kind, missing_ok,
					   &target) != SYNONYM_RESOLVED)
		return NIL;

	return list_make2(makeString(pstrdup(target.schemaname)),
					  makeString(pstrdup(target.objname)));
}

/*
 * ResolveSynonymRelation
 *		Find the relation that a synonym stands for.
 *
 * Returns InvalidOid if there is no such synonym, or if missing_ok and the
 * synonym does not lead to a relation.
 */
Oid
ResolveSynonymRelation(const char *schemaname, const char *name,
					   bool missing_ok)
{
	SynonymTarget target;

	switch (ResolveSynonym(schemaname, name, SYNONYM_TARGET_RELATION,
						   missing_ok, &target))
	{
		case SYNONYM_RESOLVED:
			return target.objectId;
		case SYNONYM_WRONG_KIND:
			if (!missing_ok)
				ereport(ERROR,
						(errcode(ERRCODE_WRONG_OBJECT_TYPE),
						 errmsg("synonym \"%s\" does not stand for a table, view or sequence",
								name)));
			break;
		case SYNONYM_NOT_FOUND:
		case SYNONYM_BROKEN:
			break;
	}

	return InvalidOid;
}

/*
 * ResolveSynonymPackage
 *		Find the package for a dotted name that begins with a synonym for it.
 *
 * The caller has not found a package under that name.  The name can still be
 * something else, for example column "a.b" of table "a", so we are quiet
 * about anything that does not work out, and don't look at a synonym that
 * has the name of an existing schema, relation or type.
 *
 * *nused is set to the number of names that denote the package.
 */
bool
ResolveSynonymPackage(const List *names, SynonymTarget *target, int *nused)
{
	const char *first;

	if (compatible_db != ORA_PARSER || list_length(names) < 2)
		return false;

	first = strVal(linitial(names));
	if (ResolveSynonym(NULL, first, SYNONYM_TARGET_PACKAGE, true,
					   target) == SYNONYM_RESOLVED &&
		!OidIsValid(get_namespace_oid(first, true)) &&
		!OidIsValid(RelnameGetRelid(first)) &&
		!OidIsValid(TypenameGetTypid(first)))
	{
		*nused = 1;
		return true;
	}

	if (list_length(names) >= 3 &&
		ResolveSynonym(first, strVal(lsecond(names)), SYNONYM_TARGET_PACKAGE,
					   true, target) == SYNONYM_RESOLVED)
	{
		*nused = 2;
		return true;
	}

	return false;
}

/*
 * ResolveSynonymCall
 *		Translate the name in a call that matched no routine.
 *
 * The name can be a synonym for a routine, or that of a routine in a package
 * for which there is a synonym.  Returns NIL if there is nothing to
 * translate.  That includes a name that does denote routines, just not with
 * these arguments: the caller should complain about those.
 */
List *
ResolveSynonymCall(const List *names)
{
	int			nnames = list_length(names);
	const char *first = strVal(linitial(names));
	SynonymTarget target;

	if (compatible_db != ORA_PARSER || nnames > 3)
		return NIL;

	if (nnames <= 2)
	{
		List	   *result;
		int			fgc_flags;

		if (FuncnameGetCandidates((List *) names, -1, NIL, false, false, true,
								  true, &fgc_flags) != NULL)
			return NIL;

		result = ResolveSynonymName(names, SYNONYM_TARGET_ROUTINE, false);
		if (result != NIL || nnames == 1)
			return result;

		/*
		 * package.routine, unless it is schema.routine: a synonym must not be
		 * able to take over what is written as a name in some schema.
		 */
		if (OidIsValid(PkgnameGetPkgid(first)) ||
			OidIsValid(get_namespace_oid(first, true)) ||
			ResolveSynonym(NULL, first, SYNONYM_TARGET_PACKAGE, false,
						   &target) != SYNONYM_RESOLVED)
			return NIL;
	}
	else
	{
		/* schema.package.routine */
		if (ResolveSynonym(first, strVal(lsecond(names)),
						   SYNONYM_TARGET_PACKAGE, false,
						   &target) != SYNONYM_RESOLVED)
			return NIL;
	}

	return list_make3(makeString(pstrdup(target.schemaname)),
					  makeString(pstrdup(target.objname)),
					  copyObject(llast(names)));
}

/*
 * RejectSynonym
 *		Refuse a synonym where only the name of the object itself will do.
 *
 * Returns true if the name does not denote an object of this kind but there
 * is a synonym of that name, or it is the built-in alias of a type.  Reports
 * an error in that case, unless missing_ok.
 */
bool
RejectSynonym(const char *schemaname, const char *name,
			  SynonymTargetKind kind, bool missing_ok)
{
	Oid			synonymOid;
	HeapTuple	tuple;
	Form_pg_synonym form;
	Oid			objectId;
	Oid			aliasOid = InvalidOid;

	if (compatible_db != ORA_PARSER)
		return false;

	if (kind == SYNONYM_TARGET_TYPE)
		aliasOid = get_type_alias(schemaname, name);

	if (schemaname != NULL)
	{
		Oid			namespaceId = get_namespace_oid(schemaname, true);

		if (OidIsValid(namespaceId) &&
			find_target(name, namespaceId, kind, &objectId))
			return false;
	}
	else if (kind == SYNONYM_TARGET_TYPE)
	{
		if (OidIsValid(TypenameGetTypidExtended(name, !OidIsValid(aliasOid))))
			return false;
	}
	else
	{
		Assert(kind == SYNONYM_TARGET_RELATION);
		if (OidIsValid(RelnameGetRelid(name)))
			return false;
	}

	synonymOid = find_synonym(schemaname, name);
	if (!OidIsValid(synonymOid) && !OidIsValid(aliasOid))
		return false;
	if (missing_ok)
		return true;
	if (!OidIsValid(synonymOid))
		ereport(ERROR,
				(errcode(ERRCODE_WRONG_OBJECT_TYPE),
				 errmsg("\"%s\" is only another name of the type %s",
						name, format_type_be(aliasOid))));

	tuple = SearchSysCache1(SYNONYMOID, ObjectIdGetDatum(synonymOid));
	if (!HeapTupleIsValid(tuple))
		elog(ERROR, "cache lookup failed for synonym %u", synonymOid);
	form = (Form_pg_synonym) GETSTRUCT(tuple);
	ereport(ERROR,
			(errcode(ERRCODE_WRONG_OBJECT_TYPE),
			 errmsg("\"%s\" is a synonym", name),
			 errdetail("This operation is not supported for synonyms."),
			 errhint("Use the name of the object it stands for, \"%s.%s\".",
					 NameStr(form->synobjschema),
					 NameStr(form->synobjname))));
	return true;				/* keep compiler quiet */
}

/*
 * RejectTypeSynonym
 *		RejectSynonym for the name of a type that a command wants to change.
 */
void
RejectTypeSynonym(const List *names)
{
	char	   *schemaname;
	char	   *name;

	if (compatible_db != ORA_PARSER)
		return;

	DeconstructQualifiedName(names, &schemaname, &name);
	RejectSynonym(schemaname, name, SYNONYM_TARGET_TYPE, false);
}

/*
 * SynonymCheckNewObject
 *		Called when an object, or a synonym, gets this name in this schema.
 *
 * Synonyms share their namespace with tables, views, sequences, routines,
 * packages and types, so refuse the name of a private synonym in the schema.
 * That goes for PostgreSQL mode as well, for else a dump of the database could
 * not be restored.
 *
 * The new object also takes precedence over synonyms elsewhere.  Plans and
 * functions that were built using such a synonym have to be made anew, so
 * send an invalidation for it.
 */
void
SynonymCheckNewObject(const char *name, Oid namespaceId)
{
	CatCList   *synonyms;
	Relation	rel;

	if (IsBootstrapProcessingMode())
		return;

	synonyms = SearchSysCacheList1(SYNONYMNAMENSP, CStringGetDatum(name));
	if (synonyms->n_members == 0)
	{
		ReleaseSysCacheList(synonyms);
		return;
	}

	rel = table_open(SynonymRelationId, AccessShareLock);
	for (int i = 0; i < synonyms->n_members; i++)
	{
		HeapTuple	tuple = &synonyms->members[i]->tuple;
		Form_pg_synonym form = (Form_pg_synonym) GETSTRUCT(tuple);

		if (form->synnamespace == namespaceId)
			ereport(ERROR,
					(errcode(ERRCODE_DUPLICATE_OBJECT),
					 errmsg("name \"%s\" is already used by an existing object",
							name),
					 errdetail("There is a synonym of this name in schema \"%s\".",
							   get_namespace_name(namespaceId))));

		CacheInvalidateHeapTuple(rel, tuple, NULL);
	}
	table_close(rel, AccessShareLock);
	ReleaseSysCacheList(synonyms);
}

/*
 * SynonymExists
 *		Does this unqualified name denote a synonym, valid or not?
 */
bool
SynonymExists(const char *name)
{
	return OidIsValid(find_synonym(NULL, name));
}

/*
 * SynonymNameIsUsed
 *		Is there any object in the schema that a synonym could stand for, or
 *		that prevents the creation of a synonym of this name?
 */
bool
SynonymNameIsUsed(const char *name, Oid namespaceId)
{
	Oid			objectId;

	return find_target(name, namespaceId, SYNONYM_TARGET_RELATION, &objectId) ||
		find_target(name, namespaceId, SYNONYM_TARGET_TYPE, &objectId) ||
		find_target(name, namespaceId, SYNONYM_TARGET_PACKAGE, &objectId) ||
		find_target(name, namespaceId, SYNONYM_TARGET_ROUTINE, &objectId);
}

/*
 * get_synonym_oid
 *		Look up a synonym by its own name, for a command on the synonym.
 */
Oid
get_synonym_oid(const List *names, bool is_public, bool missing_ok)
{
	char	   *schemaname;
	char	   *name;
	Oid			synonymOid = InvalidOid;

	DeconstructQualifiedName(names, &schemaname, &name);

	if (is_public)
	{
		if (schemaname != NULL)
			ereport(ERROR,
					(errcode(ERRCODE_SYNTAX_ERROR),
					 errmsg("name of public synonym \"%s\" cannot be qualified",
							NameListToString(names))));
		synonymOid = GetSysCacheOid2(SYNONYMNAMENSP, Anum_pg_synonym_oid,
									 CStringGetDatum(name),
									 ObjectIdGetDatum(InvalidOid));
	}
	else if (schemaname != NULL)
	{
		Oid			namespaceId;

		namespaceId = LookupExplicitNamespace(schemaname, missing_ok);
		if (OidIsValid(namespaceId))
			synonymOid = GetSysCacheOid2(SYNONYMNAMENSP, Anum_pg_synonym_oid,
										 CStringGetDatum(name),
										 ObjectIdGetDatum(namespaceId));
	}
	else
		synonymOid = SynnameGetSynid(name);

	if (!OidIsValid(synonymOid) && !missing_ok)
		ereport(ERROR,
				(errcode(ERRCODE_UNDEFINED_OBJECT),
				 is_public ?
				 errmsg("public synonym \"%s\" does not exist",
						NameListToString(names)) :
				 errmsg("synonym \"%s\" does not exist",
						NameListToString(names))));

	return synonymOid;
}

/*
 * GetSynonymUseCount
 *		Number of times this session followed a synonym.
 *
 * A caller that keeps the outcome of name lookups can tell from this whether
 * any of them depends on a synonym.
 */
uint64
GetSynonymUseCount(void)
{
	return synonym_use_count;
}

/*
 * Get the objects that have this name, in any schema, as a palloc'd array of
 * hash values.  This looks for the kinds that share a namespace with synonyms.
 */
static uint32 *
objects_with_name(const char *name, int *nobjects)
{
	static const struct
	{
		SysCacheIdentifier cacheid;
		AttrNumber	oid_attno;
		AttrNumber	nsp_attno;
	}			catalogs[] =
	{
		{SYNONYMNAMENSP, Anum_pg_synonym_oid, Anum_pg_synonym_synnamespace},
		{RELNAMENSP, Anum_pg_class_oid, Anum_pg_class_relnamespace},
		{TYPENAMENSP, Anum_pg_type_oid, Anum_pg_type_typnamespace},
		{PROCNAMEARGSNSP, Anum_pg_proc_oid, Anum_pg_proc_pronamespace},
		{PKGNAMEARGSNSP, Anum_pg_package_oid, Anum_pg_package_pkgnamespace}
	};
	uint32	   *objects = NULL;

	*nobjects = 0;
	for (int i = 0; i < lengthof(catalogs); i++)
	{
		CatCList   *list = SearchSysCacheList1(catalogs[i].cacheid,
											   CStringGetDatum(name));

		if (list->n_members > 0)
		{
			objects = objects == NULL ?
				palloc_array(uint32, list->n_members) :
				repalloc_array(objects, uint32, *nobjects + list->n_members);
			for (int j = 0; j < list->n_members; j++)
			{
				HeapTuple	tuple = &list->members[j]->tuple;
				Oid			oid = DatumGetObjectId(SysCacheGetAttrNotNull(catalogs[i].cacheid,
																		  tuple,
																		  catalogs[i].oid_attno));
				Oid			nsp = DatumGetObjectId(SysCacheGetAttrNotNull(catalogs[i].cacheid,
																		  tuple,
																		  catalogs[i].nsp_attno));

				objects[(*nobjects)++] =
					hash_combine(hash_combine(murmurhash32(oid),
											  murmurhash32(nsp)), i);
			}
		}
		ReleaseSysCacheList(list);
	}

	return objects;
}

/*
 * GetSynonymsUsedSince
 *		Which synonyms were followed since GetSynonymUseCount() returned this?
 *
 * Returns a palloc'd array, or NULL if there are none.  A change of any other
 * synonym has no effect on the outcome of those lookups.  In particular, one
 * that takes precedence over a synonym in here has the same name, and
 * SynonymCheckNewObject() then sends an invalidation for the old one, too.
 */
SynonymUse *
GetSynonymsUsedSince(uint64 use_count, int *nuses)
{
	HASH_SEQ_STATUS status;
	SynonymUse *entry;
	SynonymUse *result;

	*nuses = 0;
	if (synonym_use_count == use_count)
		return NULL;

	result = palloc_array(SynonymUse, hash_get_num_entries(synonym_uses));
	hash_seq_init(&status, synonym_uses);
	while ((entry = (SynonymUse *) hash_seq_search(&status)) != NULL)
	{
		if (entry->use_count > use_count)
			result[(*nuses)++] = *entry;
	}

	for (int i = 0; i < *nuses; i++)
	{
		SynonymUse *use = &result[i];
		HeapTuple	tuple;

		if (use->cacheid != SYNONYMOID)
			continue;
		tuple = SearchSysCache1(SYNONYMOID, ObjectIdGetDatum(use->oid));
		if (!HeapTupleIsValid(tuple))
			continue;			/* SynonymUseIsCurrent() will notice */
		use->objects = objects_with_name(NameStr(((Form_pg_synonym) GETSTRUCT(tuple))->synname),
										 &use->nobjects);
		ReleaseSysCache(tuple);
	}

	return result;
}

/*
 * SynonymUseIsCurrent
 *		Is the outcome of the name lookups still the same?
 *
 * This is for the case that invalidation messages got lost, and has to find the
 * changes that send one: a change of the row, or an object that can take
 * precedence over a synonym.
 */
bool
SynonymUseIsCurrent(const SynonymUse *use)
{
	HeapTuple	tuple = SearchSysCache1(use->cacheid, ObjectIdGetDatum(use->oid));
	bool		result;
	uint32	   *objects;
	int			nobjects;

	if (!HeapTupleIsValid(tuple))
		return false;

	result = HeapTupleHeaderGetRawXmin(tuple->t_data) == use->xmin;
	if (result && use->cacheid == SYNONYMOID)
	{
		objects = objects_with_name(NameStr(((Form_pg_synonym) GETSTRUCT(tuple))->synname),
									&nobjects);
		for (int i = 0; i < nobjects && result; i++)
		{
			result = false;
			for (int j = 0; j < use->nobjects && !result; j++)
				result = objects[i] == use->objects[j];
		}
		if (objects != NULL)
			pfree(objects);
	}
	ReleaseSysCache(tuple);

	return result;
}

/*
 * GetSynonymChangeCount
 *		Changes whenever a synonym may have been created, changed or dropped.
 *
 * This only starts to work with the first use of a synonym in the session,
 * which is early enough for those who depend on one.
 */
uint64
GetSynonymChangeCount(void)
{
	return synonym_change_count;
}

/*
 * Look up a synonym in name resolution.
 *
 * This is quiet about a schema that is missing or not accessible; the
 * ordinary lookup complains about that.
 */
static Oid
find_synonym(const char *schemaname, const char *name)
{
	Oid			synonymOid;

	if (schemaname != NULL)
	{
		Oid			namespaceId = get_namespace_oid(schemaname, true);

		if (!OidIsValid(namespaceId) ||
			object_aclcheck(NamespaceRelationId, namespaceId, GetUserId(),
							ACL_USAGE) != ACLCHECK_OK)
			return InvalidOid;

		return GetSysCacheOid2(SYNONYMNAMENSP, Anum_pg_synonym_oid,
							   CStringGetDatum(name),
							   ObjectIdGetDatum(namespaceId));
	}

	synonymOid = SynnameGetSynid(name);
	if (!OidIsValid(synonymOid))
		synonymOid = GetSysCacheOid2(SYNONYMNAMENSP, Anum_pg_synonym_oid,
									 CStringGetDatum(name),
									 ObjectIdGetDatum(InvalidOid));
	return synonymOid;
}

/*
 * Is there an object of this kind?  Sets *objectId to its OID, except for a
 * routine, as several can have the same name.
 */
static bool
find_target(const char *name, Oid namespaceId, SynonymTargetKind kind,
			Oid *objectId)
{
	*objectId = InvalidOid;

	switch (kind)
	{
		case SYNONYM_TARGET_RELATION:
			*objectId = get_relname_relid(name, namespaceId);
			break;
		case SYNONYM_TARGET_ROUTINE:
			return routine_exists(name, namespaceId);
		case SYNONYM_TARGET_PACKAGE:
			*objectId = get_package_pkgid(name, namespaceId);
			break;
		case SYNONYM_TARGET_TYPE:
			*objectId = GetSysCacheOid2(TYPENAMENSP, Anum_pg_type_oid,
										CStringGetDatum(name),
										ObjectIdGetDatum(namespaceId));
			break;
	}

	return OidIsValid(*objectId);
}

static bool
routine_exists(const char *name, Oid namespaceId)
{
	CatCList   *routines;
	bool		found = false;

	routines = SearchSysCacheList1(PROCNAMEARGSNSP, CStringGetDatum(name));
	for (int i = 0; i < routines->n_members && !found; i++)
	{
		HeapTuple	tuple = &routines->members[i]->tuple;

		found = ((Form_pg_proc) GETSTRUCT(tuple))->pronamespace == namespaceId;
	}
	ReleaseSysCacheList(routines);

	return found;
}

static void
note_synonym_use(Oid synonymOid)
{
	note_use(SYNONYMOID, synonymOid);
}

/*
 * NoteCollectionTypeUse
 *		Called when a collection type gets into something that is kept and
 *		that depends on its definition.
 */
void
NoteCollectionTypeUse(Oid typeOid)
{
	note_use(TYPEOID, typeOid);
}

/*
 * NoteObjectTypeUse
 *		The same for an object type, given the relation that has its attributes.
 *
 * Unlike the entry in pg_type, the one in pg_class isn't changed by a GRANT,
 * which must not discard the state of packages.
 */
void
NoteObjectTypeUse(Oid relationOid)
{
	note_use(RELOID, relationOid);
}

static void
note_use(SysCacheIdentifier cacheid, Oid oid)
{
	uint32		hashvalue = GetSysCacheHashValue1(cacheid, ObjectIdGetDatum(oid));
	HeapTuple	tuple = SearchSysCache1(cacheid, ObjectIdGetDatum(oid));
	SynonymUse *entry;

	if (synonym_uses == NULL)
	{
		HASHCTL		ctl;

		ctl.keysize = sizeof(uint32);
		ctl.entrysize = sizeof(SynonymUse);
		synonym_uses = hash_create("Synonyms used", 64, &ctl,
								   HASH_ELEM | HASH_BLOBS);
		CacheRegisterSyscacheCallback(SYNONYMOID, synonym_change_callback,
									  (Datum) 0);
		CacheRegisterSyscacheCallback(TYPEOID, synonym_change_callback,
									  (Datum) 0);
		CacheRegisterSyscacheCallback(RELOID, synonym_change_callback,
									  (Datum) 0);
	}

	entry = (SynonymUse *) hash_search(synonym_uses, &hashvalue, HASH_ENTER,
									   NULL);
	entry->cacheid = cacheid;
	entry->oid = oid;
	entry->xmin = HeapTupleIsValid(tuple) ?
		HeapTupleHeaderGetRawXmin(tuple->t_data) : InvalidTransactionId;
	entry->use_count = ++synonym_use_count;
	entry->nobjects = 0;
	entry->objects = NULL;
	if (HeapTupleIsValid(tuple))
		ReleaseSysCache(tuple);
}

static void
synonym_change_callback(Datum arg, SysCacheIdentifier cacheid, uint32 hashvalue)
{
	/* Types and relations change all the time, think of temporary tables */
	if ((cacheid == TYPEOID || cacheid == RELOID) && hashvalue != 0 &&
		hash_search(synonym_uses, &hashvalue, HASH_FIND, NULL) == NULL)
		return;
	synonym_change_count++;
}
