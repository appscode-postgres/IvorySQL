/*-------------------------------------------------------------------------
 *
 * ora_sysprivs.h
 *	  prototypes for ora_sysprivs.c.
 *
 * Portions Copyright (c) 2026, IvorySQL Global Development Team
 *
 * src/include/commands/ora_sysprivs.h
 *
 *-------------------------------------------------------------------------
 */
#ifndef ORA_SYSPRIVS_H
#define ORA_SYSPRIVS_H

#include "nodes/parsenodes.h"

extern List *GrantOraSystemPrivileges(GrantRoleStmt *stmt);
extern void CheckOraDefaultRole(Oid roleid, DefElem *def);

#endif							/* ORA_SYSPRIVS_H */
