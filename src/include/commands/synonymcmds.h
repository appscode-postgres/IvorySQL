/*-------------------------------------------------------------------------
 *
 * synonymcmds.h
 *	  prototypes for synonymcmds.c
 *
 * Portions Copyright (c) 2023-2026, IvorySQL Global Development Team
 *
 * src/include/commands/synonymcmds.h
 *
 *-------------------------------------------------------------------------
 */
#ifndef SYNONYMCMDS_H
#define SYNONYMCMDS_H

#include "catalog/objectaddress.h"
#include "nodes/parsenodes.h"

extern ObjectAddress CreateSynonym(CreateSynonymStmt *stmt);

#endif							/* SYNONYMCMDS_H */
