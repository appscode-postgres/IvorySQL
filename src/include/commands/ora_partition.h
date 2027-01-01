/*-------------------------------------------------------------------------
 *
 * ora_partition.h
 *	  prototypes for ora_partition.c.
 *
 *
 * Portions Copyright (c) 2026, IvorySQL Global Development Team
 *
 * src/include/commands/ora_partition.h
 *
 *-------------------------------------------------------------------------
 */
#ifndef ORA_PARTITION_H
#define ORA_PARTITION_H

#include "nodes/params.h"
#include "nodes/plannodes.h"
#include "parser/parse_node.h"
#include "utils/relcache.h"

extern void ExecOraCreatePartitions(RangeVar *table, OraPartitionDefs *defs,
									PlannedStmt *pstmt, const char *queryString,
									ParamListInfo params);
extern void ExecOraAlterPartition(OraAlterPartitionStmt *stmt,
								  PlannedStmt *pstmt, const char *queryString,
								  ParamListInfo params);
extern bool OraAddIntervalPartition(Relation rel, Datum *values, bool *isnull);
extern void OraCheckPartitionTarget(Oid tableoid, AclMode perms);
extern RTEPermissionInfo *OraTablePermissionInfo(RTEPermissionInfo *perminfo);
extern Relation OraOpenPartition(ParseState *pstate, Relation rel,
								 OraPartitionRef *ref, LOCKMODE lockmode);
extern void CheckPartitionReplaceable(Relation parent, Oid partOid,
									  List *newoptions);
extern void CopyReplacedPartitionPrivileges(Relation parent, List *replaced,
											Oid newPartOid);

#endif							/* ORA_PARTITION_H */
