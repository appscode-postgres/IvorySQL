/*-------------------------------------------------------------------------
 *
 * pg_synonym.h
 *	  definition of the "synonym" system catalog (pg_synonym)
 *
 * A synonym is an alternative name for another object, as in Oracle.  The
 * target is recorded by name and not by OID, because it need not exist when
 * the synonym is created and may be dropped and re-created afterwards.
 *
 * Portions Copyright (c) 2023-2026, IvorySQL Global Development Team
 *
 * src/include/catalog/pg_synonym.h
 *
 * NOTES
 *	  The Catalog.pm module reads this file and derives schema
 *	  information.
 *
 *-------------------------------------------------------------------------
 */
#ifndef PG_SYNONYM_H
#define PG_SYNONYM_H

#include "catalog/genbki.h"
#include "catalog/pg_synonym_d.h"	/* IWYU pragma: export */
#include "nodes/pg_list.h"

/* ----------------
 *		pg_synonym definition.  cpp turns this into
 *		typedef struct FormData_pg_synonym
 * ----------------
 */
BEGIN_CATALOG_STRUCT

CATALOG(pg_synonym,9860,SynonymRelationId)
{
	/* oid */
	Oid			oid;

	/* synonym name */
	NameData	synname;

	/* OID of the schema containing it, or zero for a public synonym */
	Oid			synnamespace BKI_LOOKUP_OPT(pg_namespace);

	/* synonym owner */
	Oid			synowner BKI_LOOKUP(pg_authid);

	/* schema and name of the target */
	NameData	synobjschema;
	NameData	synobjname;
} FormData_pg_synonym;

END_CATALOG_STRUCT

/* ----------------
 *		Form_pg_synonym corresponds to a pointer to a tuple with
 *		the format of pg_synonym relation.
 * ----------------
 */
typedef FormData_pg_synonym *Form_pg_synonym;

DECLARE_UNIQUE_INDEX_PKEY(pg_synonym_oid_index, 9861, SynonymOidIndexId, pg_synonym, btree(oid oid_ops));
DECLARE_UNIQUE_INDEX(pg_synonym_name_nsp_index, 9862, SynonymNameNspIndexId, pg_synonym, btree(synname name_ops, synnamespace oid_ops));

MAKE_SYSCACHE(SYNONYMOID, pg_synonym_oid_index, 8);
MAKE_SYSCACHE(SYNONYMNAMENSP, pg_synonym_name_nsp_index, 32);

/* What the caller of ResolveSynonym() wants the synonym to stand for */
typedef enum SynonymTargetKind
{
	SYNONYM_TARGET_RELATION,	/* anything in pg_class */
	SYNONYM_TARGET_ROUTINE,		/* function or procedure */
	SYNONYM_TARGET_PACKAGE,
	SYNONYM_TARGET_TYPE,
} SynonymTargetKind;

typedef enum SynonymResult
{
	SYNONYM_NOT_FOUND,			/* there is no synonym of this name */
	SYNONYM_RESOLVED,			/* found a target of the wanted kind */
	SYNONYM_WRONG_KIND,			/* the target is some other kind of object */
	SYNONYM_BROKEN,				/* missing target or looping chain */
} SynonymResult;

/* The object a synonym stands for */
typedef struct SynonymTarget
{
	const char *schemaname;
	const char *objname;
	Oid			objectId;		/* InvalidOid for a routine */
} SynonymTarget;

extern SynonymResult ResolveSynonym(const char *schemaname, const char *name,
									SynonymTargetKind kind, bool missing_ok,
									SynonymTarget *target);
extern List *ResolveSynonymName(const List *names, SynonymTargetKind kind,
								bool missing_ok);
extern Oid	ResolveSynonymRelation(const char *schemaname, const char *name,
								   bool missing_ok);
extern List *ResolveSynonymCall(const List *names);
extern bool ResolveSynonymPackage(const List *names, SynonymTarget *target,
								  int *nused);

extern bool RejectSynonym(const char *schemaname, const char *name,
						  SynonymTargetKind kind, bool missing_ok);
extern void RejectTypeSynonym(const List *names);

extern void SynonymCheckNewObject(const char *name, Oid namespaceId);
extern bool SynonymExists(const char *name);
extern bool SynonymNameIsUsed(const char *name, Oid namespaceId);
extern Oid	get_synonym_oid(const List *names, bool is_public,
							bool missing_ok);

/*
 * Something that the outcome of name lookups depends on: a synonym that was
 * followed, or a collection or object type.  See GetSynonymsUsedSince().
 */
typedef struct SynonymUse
{
	uint32		hashvalue;		/* that of invalidation messages for it */
	int			cacheid;		/* SYNONYMOID, TYPEOID or RELOID */
	Oid			oid;
	TransactionId xmin;			/* of the row in the catalog */
	uint64		use_count;		/* when it was last used */
	int			nobjects;		/* the objects with the name of a synonym */
	uint32	   *objects;
} SynonymUse;

extern void NoteCollectionTypeUse(Oid typeOid);
extern void NoteObjectTypeUse(Oid relationOid);
extern uint64 GetSynonymUseCount(void);
extern SynonymUse *GetSynonymsUsedSince(uint64 use_count, int *nuses);
extern bool SynonymUseIsCurrent(const SynonymUse *use);
extern uint64 GetSynonymChangeCount(void);

#endif							/* PG_SYNONYM_H */
