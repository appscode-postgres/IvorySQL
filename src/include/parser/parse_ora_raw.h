/*-------------------------------------------------------------------------
 *
 * parse_ora_raw.h
 *	  Oracle's implicit conversions between character strings and RAW
 *
 * Portions Copyright (c) 2023-2026, IvorySQL Global Development Team
 *
 * src/include/parser/parse_ora_raw.h
 *
 *-------------------------------------------------------------------------
 */
#ifndef PARSE_ORA_RAW_H
#define PARSE_ORA_RAW_H

#include "parser/parse_coerce.h"
#include "parser/parse_node.h"

extern Oid	OraBinaryType(Oid typid);
extern bool OraIsRawType(Oid typid);
extern bool OraIsHexConversion(Oid sourceTypeId, Oid targetTypeId);
extern Node *OraCoerceHex(ParseState *pstate, Node *node,
						  Oid inputTypeId, Oid targetTypeId,
						  int32 targetTypeMod, CoercionContext ccontext,
						  CoercionForm cformat, int location);
extern bool OraConvertRawOperands(ParseState *pstate, List *opname,
								  Node **ltree, Node **rtree);
extern Node *OraConvertRawArray(ParseState *pstate, Oid scalartype,
								Node *array);
extern Oid	OraSelectRawType(int ntypes, const Oid *typeids);
extern bool OraConvertRawArguments(ParseState *pstate, List *funcname,
								   Oid funcid, List *fargs, int nargs,
								   const Oid *declared_arg_types);
extern Node *OraLabelRaw(Node *node, Oid rawtype);

#endif							/* PARSE_ORA_RAW_H */
