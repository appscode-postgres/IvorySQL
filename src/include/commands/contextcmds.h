/*-------------------------------------------------------------------------
 *
 * contextcmds.h
 *	  CREATE CONTEXT command
 *
 * Portions Copyright (c) 2026, IvorySQL Global Development Team
 *
 * src/include/commands/contextcmds.h
 *
 *-------------------------------------------------------------------------
 */
#ifndef CONTEXTCMDS_H
#define CONTEXTCMDS_H

#include "catalog/objectaddress.h"
#include "nodes/parsenodes.h"

extern ObjectAddress CreateContext(CreateContextStmt *stmt);
extern bool get_context_package(const char *name, char **schema, char **package);
extern Oid	get_context_oid(const char *name, bool missing_ok);
extern char *get_context_name(Oid contextOid, bool missing_ok);

#endif							/* CONTEXTCMDS_H */
