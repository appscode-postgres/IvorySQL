/*-------------------------------------------------------------------------
 *
 * pl_autonomous.h
 *	  Definitions for autonomous transaction support in PL/iSQL
 *
 * Portions Copyright (c) 2023-2026, IvorySQL Global Development Team
 * Portions Copyright (c) 1996-2026, PostgreSQL Global Development Group
 *
 * IDENTIFICATION
 *	  src/pl/plisql/src/pl_autonomous.h
 *
 *-------------------------------------------------------------------------
 */

#ifndef PL_AUTONOMOUS_H
#define PL_AUTONOMOUS_H

#include "plisql.h"

/* Mark the routine that is being compiled */
extern void plisql_mark_autonomous_transaction(PLiSQL_function *func,
											   int location,
											   void *yyscanner);

/* Run a routine that has the pragma */
extern Datum plisql_exec_autonomous(PLiSQL_function *func,
									FunctionCallInfo fcinfo,
									EState *simple_eval_estate,
									ResourceOwner simple_eval_resowner,
									MemoryContext resultcontext);

#endif							/* PL_AUTONOMOUS_H */
