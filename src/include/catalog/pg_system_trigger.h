/*-------------------------------------------------------------------------
 *
 * pg_system_trigger.h
 *	  definition of the "system trigger" system catalog (pg_system_trigger)
 *
 * These are Oracle's triggers ON SCHEMA and ON DATABASE, which fire for DDL
 * commands, and when a session starts or ends.  PostgreSQL's event triggers
 * are in pg_event_trigger.
 *
 * Portions Copyright (c) 2023-2026, IvorySQL Global Development Team
 *
 * src/include/catalog/pg_system_trigger.h
 *
 * NOTES
 *	  The Catalog.pm module reads this file and derives schema
 *	  information.
 *
 *-------------------------------------------------------------------------
 */
#ifndef PG_SYSTEM_TRIGGER_H
#define PG_SYSTEM_TRIGGER_H

#include "catalog/genbki.h"
#include "catalog/pg_system_trigger_d.h"	/* IWYU pragma: export */

/* ----------------
 *		pg_system_trigger definition.  cpp turns this into
 *		typedef struct FormData_pg_system_trigger
 * ----------------
 */
BEGIN_CATALOG_STRUCT

CATALOG(pg_system_trigger,9873,SystemTriggerRelationId)
{
	/* oid */
	Oid			oid;

	/* trigger name */
	NameData	stgname;

	/* schema that contains the trigger */
	Oid			stgnamespace BKI_LOOKUP(pg_namespace);

	/* trigger owner, whose rights the body has */
	Oid			stgowner BKI_LOOKUP(pg_authid);

	/* function that holds the body */
	Oid			stgfoid BKI_LOOKUP(pg_proc);

	/* schema for whose owner the trigger fires, or 0 for ON DATABASE */
	Oid			stgschema BKI_LOOKUP_OPT(pg_namespace);

	/* events, see SYSTEM_TRIGGER_xxx below */
	int32		stgevents;

	/* fires before the event, or after it? */
	bool		stgbefore;

	/* is it enabled? */
	bool		stgenabled;

#ifdef CATALOG_VARLEN
	/* WHEN condition, or NULL if there is none */
	pg_node_tree stgqual BKI_DEFAULT(_null_);
#endif
} FormData_pg_system_trigger;

END_CATALOG_STRUCT

/* ----------------
 *		Form_pg_system_trigger corresponds to a pointer to a tuple with
 *		the format of pg_system_trigger relation.
 * ----------------
 */
typedef FormData_pg_system_trigger *Form_pg_system_trigger;

DECLARE_TOAST(pg_system_trigger, 9874, 9875);

DECLARE_UNIQUE_INDEX_PKEY(pg_system_trigger_oid_index, 9876, SystemTriggerOidIndexId, pg_system_trigger, btree(oid oid_ops));
DECLARE_UNIQUE_INDEX(pg_system_trigger_name_nsp_index, 9877, SystemTriggerNameNspIndexId, pg_system_trigger, btree(stgname name_ops, stgnamespace oid_ops));

MAKE_SYSCACHE(SYSTEMTRIGGEROID, pg_system_trigger_oid_index, 8);
MAKE_SYSCACHE(SYSTEMTRIGGERNAMENSP, pg_system_trigger_name_nsp_index, 8);

#ifdef EXPOSE_TO_CLIENT_CODE

/* Bits of stgevents */
#define SYSTEM_TRIGGER_CREATE		(1 << 0)
#define SYSTEM_TRIGGER_ALTER		(1 << 1)
#define SYSTEM_TRIGGER_DROP			(1 << 2)
#define SYSTEM_TRIGGER_TRUNCATE		(1 << 3)
#define SYSTEM_TRIGGER_RENAME		(1 << 4)
#define SYSTEM_TRIGGER_COMMENT		(1 << 5)
#define SYSTEM_TRIGGER_GRANT		(1 << 6)
#define SYSTEM_TRIGGER_REVOKE		(1 << 7)
#define SYSTEM_TRIGGER_ANALYZE		(1 << 8)
#define SYSTEM_TRIGGER_DDL			(1 << 9)	/* all of the above, and
												 * other DDL */
#define SYSTEM_TRIGGER_LOGON		(1 << 10)
#define SYSTEM_TRIGGER_LOGOFF		(1 << 11)

#endif							/* EXPOSE_TO_CLIENT_CODE */

#endif							/* PG_SYSTEM_TRIGGER_H */
