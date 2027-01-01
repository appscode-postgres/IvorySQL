/*-------------------------------------------------------------------------
 *
 * oraWindowAgg.h
 *	  Aggregates over a whole window partition
 *
 * Portions Copyright (c) 1996-2026, PostgreSQL Global Development Group
 *
 * src/include/executor/oraWindowAgg.h
 *
 *-------------------------------------------------------------------------
 */
#ifndef ORAWINDOWAGG_H
#define ORAWINDOWAGG_H

#include "nodes/execnodes.h"
#include "utils/tuplestore.h"

typedef struct OraWindowAggState OraWindowAggState;

extern OraWindowAggState *OraInitWindowAgg(WindowFunc *wfunc, List *input,
										   EState *estate, int eflags);
extern Datum OraEvalWindowAgg(OraWindowAggState *state, Tuplestorestate *store,
							  int readptr, MemoryContext partcontext,
							  bool *isnull);
extern bool OraWindowAggNeedsInput(OraWindowAggState *state);
extern void OraResetWindowAgg(OraWindowAggState *state);
extern void OraReScanWindowAgg(OraWindowAggState *state, Bitmapset *chgParam);
extern void OraEndWindowAgg(OraWindowAggState *state);

#endif							/* ORAWINDOWAGG_H */
