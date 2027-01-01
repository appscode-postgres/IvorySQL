/*-------------------------------------------------------------------------
 *
 * nodeConnectBy.h
 *	  prototypes for nodeConnectBy.c
 *
 *
 * Portions Copyright (c) 2023-2026, IvorySQL Global Development Team
 *
 * src/include/executor/nodeConnectBy.h
 *
 *-------------------------------------------------------------------------
 */
#ifndef NODECONNECTBY_H
#define NODECONNECTBY_H

#include "nodes/execnodes.h"

extern ConnectByState *ExecInitConnectBy(ConnectBy *node, EState *estate, int eflags);
extern void ExecEndConnectBy(ConnectByState *node);
extern void ExecReScanConnectBy(ConnectByState *node);

#endif							/* NODECONNECTBY_H */
