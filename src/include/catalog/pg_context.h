/*-------------------------------------------------------------------------
 *
 * pg_context.h
 *	  definition of the "application context" system catalog (pg_context)
 *
 * An application context, as in Oracle, is a namespace for attributes of a
 * session that only one package or routine can set.  That one is recorded by
 * name and not by OID, because it need not exist when the context is created
 * and may be dropped and re-created afterwards.
 *
 * Portions Copyright (c) 2026, IvorySQL Global Development Team
 *
 * src/include/catalog/pg_context.h
 *
 * NOTES
 *	  The Catalog.pm module reads this file and derives schema
 *	  information.
 *
 *-------------------------------------------------------------------------
 */
#ifndef PG_CONTEXT_H
#define PG_CONTEXT_H

#include "catalog/genbki.h"
#include "catalog/pg_context_d.h"	/* IWYU pragma: export */

/* ----------------
 *		pg_context definition.  cpp turns this into
 *		typedef struct FormData_pg_context
 * ----------------
 */
BEGIN_CATALOG_STRUCT

CATALOG(pg_context,9865,ContextRelationId)
{
	/* oid */
	Oid			oid;

	/* name of the namespace, always in lower case */
	NameData	ctxname;

	/* context owner */
	Oid			ctxowner BKI_LOOKUP(pg_authid);

	/* schema and name of the package or routine that may set attributes */
	NameData	ctxschema;
	NameData	ctxpackage;
} FormData_pg_context;

END_CATALOG_STRUCT

/* ----------------
 *		Form_pg_context corresponds to a pointer to a tuple with
 *		the format of pg_context relation.
 * ----------------
 */
typedef FormData_pg_context *Form_pg_context;

DECLARE_UNIQUE_INDEX_PKEY(pg_context_oid_index, 9866, ContextOidIndexId, pg_context, btree(oid oid_ops));
DECLARE_UNIQUE_INDEX(pg_context_name_index, 9867, ContextNameIndexId, pg_context, btree(ctxname name_ops));

MAKE_SYSCACHE(CONTEXTOID, pg_context_oid_index, 8);
MAKE_SYSCACHE(CONTEXTNAME, pg_context_name_index, 8);

#endif							/* PG_CONTEXT_H */
