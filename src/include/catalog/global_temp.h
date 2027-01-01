/*-------------------------------------------------------------------------
 *
 * global_temp.h
 *	  Files of global temporary tables, which each session has for itself.
 *
 * Portions Copyright (c) 2026, IvorySQL Global Development Team
 *
 * src/include/catalog/global_temp.h
 *
 *-------------------------------------------------------------------------
 */
#ifndef GLOBAL_TEMP_H
#define GLOBAL_TEMP_H

#include "nodes/primnodes.h"
#include "storage/relfilelocator.h"
#include "utils/relcache.h"

/* GlobalTempOpenStorage() is in rel.h, for RelationGetSmgr() */
extern bool IsGlobalTempRelation(Oid relid);
extern void GlobalTempInitRelation(Relation rel);
extern RelFileNumber GlobalTempGetFileNumber(Oid relid);
extern void GlobalTempDropStorage(Relation rel);
extern void GlobalTempTruncate(Relation rel);
extern void GlobalTempDiscard(void);

extern void GlobalTempCheckNotInUse(Oid relid, bool alter);
extern void GlobalTempCheckNotInUseByName(RangeVar *relation);
extern void GlobalTempReleaseLocks(bool session);

extern void GlobalTempUpdateStats(Relation rel, BlockNumber num_pages,
								  double num_tuples,
								  BlockNumber num_all_visible_pages,
								  BlockNumber num_all_frozen_pages,
								  TransactionId frozenxid,
								  MultiXactId minmulti);
extern void GlobalTempGetOldestXids(TransactionId *frozenXid,
									MultiXactId *minMulti);

extern void PreCommit_GlobalTemp(void);
extern void AtEOXact_GlobalTemp(bool isCommit);
extern void AtEOSubXact_GlobalTemp(bool isCommit, SubTransactionId mySubid,
								   SubTransactionId parentSubid);

#endif							/* GLOBAL_TEMP_H */
