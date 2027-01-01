/*-------------------------------------------------------------------------
 *
 * nodeOraRecursion.h
 *
 * Portions Copyright (c) 2023-2026, IvorySQL Global Development Team
 *
 * src/include/executor/nodeOraRecursion.h
 *
 *-------------------------------------------------------------------------
 */
#ifndef NODEORARECURSION_H
#define NODEORARECURSION_H

#include "nodes/execnodes.h"

typedef struct OraRecursionState OraRecursionState;

extern TupleTableSlot *ExecOraRecursion(PlanState *pstate);
extern void ExecInitOraRecursion(RecursiveUnionState *node);
extern void ExecEndOraRecursion(RecursiveUnionState *node);
extern void ExecReScanOraRecursion(RecursiveUnionState *node);

#endif							/* NODEORARECURSION_H */
