/*-------------------------------------------------------------------------
 *
 * parse_ora_args.h
 *	  Oracle's implicit conversions of routine arguments
 *
 * Portions Copyright (c) 2023-2026, IvorySQL Global Development Team
 *
 * src/include/parser/parse_ora_args.h
 *
 *-------------------------------------------------------------------------
 */
#ifndef PARSE_ORA_ARGS_H
#define PARSE_ORA_ARGS_H

#include "catalog/namespace.h"
#include "nodes/primnodes.h"
#include "parser/parse_node.h"

/* Results of OraChooseCandidate other than the index of a candidate */
#define ORA_CANDIDATE_NONE			(-1)
#define ORA_CANDIDATE_AMBIGUOUS		(-2)

extern int	OraChooseCandidate(int nargs, const Oid *argtypes,
							   int ncandidates, Oid **declared,
							   const int *pathpos);
extern FuncCandidateList OraSelectUnknownCandidate(int nargs,
												   const Oid *argtypes,
												   FuncCandidateList candidates);
extern FuncCandidateList OraSkipBinaryCandidates(int nargs,
												 const Oid *argtypes,
												 FuncCandidateList candidates,
												 int *ncandidates);
extern FuncCandidateList OraSelectNumericCandidate(int nargs,
												   const Oid *argtypes,
												   FuncCandidateList candidates);
extern Node *OraTruncateToInt8(ParseState *pstate, Node *node);
extern void OraConvertArguments(ParseState *pstate, List *fargs,
								Oid *actual_arg_types,
								const Oid *declared_arg_types,
								bool builtin, CoercionForm cformat);

#endif							/* PARSE_ORA_ARGS_H */
