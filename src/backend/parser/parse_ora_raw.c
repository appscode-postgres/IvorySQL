/*-------------------------------------------------------------------------
 *
 * parse_ora_raw.c
 *	  Oracle's implicit conversions between character strings and RAW
 *
 * When Oracle converts a character string to RAW, LONG RAW or BLOB, or RAW and
 * LONG RAW to a character string, the string has the hexadecimal digits of the
 * bytes.  Our types are domains over bytea, and everything that looks at the
 * base type only would use the input and output functions of bytea instead.
 * They take the characters of the string 'AB' for the bytes, which are 41 and
 * 42 then, so that the wrong data would be stored or found without an error.
 * So in Oracle mode these conversions are looked for before the ones of bytea.
 * bytea itself is not an Oracle type and keeps PostgreSQL's conversions, and so
 * does BLOB when it is converted to a string, which Oracle does not do.
 *
 * The functions that do the conversions are written out as calls when an
 * expression is deparsed, so that its meaning does not depend on the mode.
 *
 * Portions Copyright (c) 2023-2026, IvorySQL Global Development Team
 *
 *
 * IDENTIFICATION
 *	  src/backend/parser/parse_ora_raw.c
 *
 *-------------------------------------------------------------------------
 */
#include "postgres.h"

#include "access/htup_details.h"
#include "access/transam.h"
#include "catalog/pg_namespace.h"
#include "catalog/pg_type.h"
#include "nodes/makefuncs.h"
#include "nodes/nodeFuncs.h"
#include "parser/parse_ora_raw.h"
#include "utils/fmgroids.h"
#include "utils/guc.h"
#include "utils/lsyscache.h"
#include "utils/ora_compatible.h"
#include "utils/syscache.h"

/*
 * OraBinaryType
 *		Is this RAW, LONG RAW or BLOB, or a domain over one of them?
 *
 * Returns the OID of that type, or InvalidOid if it is something else or this
 * is not Oracle mode.
 */
Oid
OraBinaryType(Oid typid)
{
	if (compatible_db != ORA_PARSER)
		return InvalidOid;

	for (;;)
	{
		HeapTuple	tup;
		Form_pg_type typform;
		Oid			basetype = InvalidOid;

		if (typid == RAWOID || typid == LONG_RAWOID || typid == BLOBOID)
			return typid;
		if (typid < FirstNormalObjectId)
			return InvalidOid;

		tup = SearchSysCache1(TYPEOID, ObjectIdGetDatum(typid));
		if (!HeapTupleIsValid(tup))
			return InvalidOid;
		typform = (Form_pg_type) GETSTRUCT(tup);
		if (typform->typtype == TYPTYPE_DOMAIN)
			basetype = typform->typbasetype;
		ReleaseSysCache(tup);

		if (!OidIsValid(basetype))
			return InvalidOid;
		typid = basetype;
	}
}

/*
 * OraIsRawType
 *		Is this RAW or LONG RAW, which also convert to a string?
 */
bool
OraIsRawType(Oid typid)
{
	typid = OraBinaryType(typid);
	return typid == RAWOID || typid == LONG_RAWOID;
}

static bool
is_string_type(Oid typid)
{
	return typid != UNKNOWNOID &&
		TypeCategory(getBaseType(typid)) == TYPCATEGORY_STRING;
}

/*
 * OraIsHexConversion
 *		Is the conversion between these types one of those in this file?
 */
bool
OraIsHexConversion(Oid sourceTypeId, Oid targetTypeId)
{
	if (compatible_db != ORA_PARSER)
		return false;
	if (OidIsValid(OraBinaryType(targetTypeId)))
		return is_string_type(sourceTypeId);
	return OraIsRawType(sourceTypeId) && is_string_type(targetTypeId);
}

/*
 * OraCoerceHex
 *		Do the work of coerce_type for these conversions.
 *
 * Returns NULL if the conversion is another one.  Literals of unknown type are
 * up to coerce_type.
 */
Node *
OraCoerceHex(ParseState *pstate, Node *node,
			 Oid inputTypeId, Oid targetTypeId, int32 targetTypeMod,
			 CoercionContext ccontext, CoercionForm cformat, int location)
{
	FuncExpr   *fexpr;

	if (!OraIsHexConversion(inputTypeId, targetTypeId))
		return NULL;

	if (OidIsValid(OraBinaryType(targetTypeId)))
	{
		int32		baseTypeMod = targetTypeMod;
		Oid			baseTypeId = getBaseTypeAndTypmod(targetTypeId, &baseTypeMod);

		node = coerce_type(pstate, node, inputTypeId, TEXTOID, -1,
						   COERCION_EXPLICIT, COERCE_IMPLICIT_CAST, location);
		fexpr = makeFuncExpr(F_ORA_CHAR_TO_RAW, BYTEAOID, list_make1(node),
							 InvalidOid, InvalidOid, COERCE_EXPLICIT_CALL);
		fexpr->location = location;
		return coerce_to_domain((Node *) fexpr, baseTypeId, baseTypeMod,
								targetTypeId, ccontext, cformat, location,
								false);
	}

	node = coerce_type(pstate, node, inputTypeId, BYTEAOID, -1,
					   COERCION_IMPLICIT, COERCE_IMPLICIT_CAST, location);
	fexpr = makeFuncExpr(F_ORA_RAW_TO_CHAR, TEXTOID, list_make1(node),
						 InvalidOid, InvalidOid, COERCE_EXPLICIT_CALL);
	fexpr->location = location;

	/* all string types have an assignment cast from text */
	return coerce_type(pstate, (Node *) fexpr, TEXTOID,
					   targetTypeId, targetTypeMod,
					   Max(ccontext, COERCION_ASSIGNMENT), cformat, location);
}

/*
 * OraLabelRaw
 *		Give a bytea expression one of our types, without any conversion.
 */
Node *
OraLabelRaw(Node *node, Oid rawtype)
{
	return coerce_to_domain(node, BYTEAOID, -1, rawtype,
							COERCION_IMPLICIT, COERCE_IMPLICIT_CAST,
							exprLocation(node), false);
}

/* Convert an operand to RAW if it is a literal, parameter or string */
static Node *
operand_to_raw(ParseState *pstate, Node *node, Oid rawtype)
{
	Oid			type = exprType(node);

	if (type == UNKNOWNOID)
	{
		if (!IsA(node, Const) && !IsA(node, Param))
			return node;
	}
	else if (!is_string_type(type))
		return node;

	node = coerce_type(pstate, node, type, rawtype, -1,
					   COERCION_IMPLICIT, COERCE_IMPLICIT_CAST, -1);

	/* the operators are the ones of bytea, so the label would only be noise */
	if (IsA(node, CoerceToDomain))
		node = (Node *) ((CoerceToDomain *) node)->arg;
	return node;
}

/*
 * Convert an operand to a string.  The type is text rather than VARCHAR2,
 * which would get a maximum length when a deparsed expression is read again.
 */
static Node *
operand_to_string(ParseState *pstate, Node *node)
{
	return coerce_type(pstate, node, exprType(node), TEXTOID, -1,
					   COERCION_IMPLICIT, COERCE_IMPLICIT_CAST, -1);
}

/*
 * OraConvertRawOperands
 *		Convert the operands of a binary operator if one of them is RAW.
 *
 * A string that is compared with RAW is converted to RAW.  Oracle does the
 * same, which is why it can use an index on the column.  Concatenation and
 * LIKE work on strings instead, unless RAW is concatenated with RAW.
 *
 * Returns true if the result should be RAW.
 */
bool
OraConvertRawOperands(ParseState *pstate, List *opname,
					  Node **ltree, Node **rtree)
{
	const char *name = strVal(llast(opname));
	Oid			ltype = exprType(*ltree);
	Oid			rtype = exprType(*rtree);
	Oid			lbinary = OraBinaryType(ltype);
	Oid			rbinary = OraBinaryType(rtype);
	bool		lraw,
				rraw;

	if (!OidIsValid(lbinary) && !OidIsValid(rbinary))
		return false;

	if (strcmp(name, "=") == 0 || strcmp(name, "<>") == 0 ||
		strcmp(name, "<") == 0 || strcmp(name, "<=") == 0 ||
		strcmp(name, ">") == 0 || strcmp(name, ">=") == 0)
	{
		if (OidIsValid(lbinary) && !OidIsValid(rbinary))
			*rtree = operand_to_raw(pstate, *rtree, lbinary);
		else if (OidIsValid(rbinary) && !OidIsValid(lbinary))
			*ltree = operand_to_raw(pstate, *ltree, rbinary);
		return false;
	}

	lraw = (lbinary == RAWOID || lbinary == LONG_RAWOID);
	rraw = (rbinary == RAWOID || rbinary == LONG_RAWOID);

	if (strcmp(name, "||") == 0)
	{
		if (lraw && rraw)
			return true;

		if (OidIsValid(lbinary) && OidIsValid(rbinary))
			return false;

		/* an array or something else that isn't Oracle's concatenation */
		if (getBaseType(ltype) == BYTEAOID && getBaseType(rtype) == BYTEAOID)
			return false;
		if (OidIsValid(get_element_type(ltype)) ||
			OidIsValid(get_element_type(rtype)))
			return false;

		if (lraw)
			*ltree = operand_to_string(pstate, *ltree);
		else if (rraw)
			*rtree = operand_to_string(pstate, *rtree);
		else if (OidIsValid(lbinary))
			*rtree = operand_to_raw(pstate, *rtree, lbinary);
		else
			*ltree = operand_to_raw(pstate, *ltree, rbinary);
		return false;
	}

	if (strcmp(name, "~~") == 0 || strcmp(name, "!~~") == 0 ||
		strcmp(name, "~~*") == 0 || strcmp(name, "!~~*") == 0 ||
		strcmp(name, "~") == 0 || strcmp(name, "!~") == 0 ||
		strcmp(name, "~*") == 0 || strcmp(name, "!~*") == 0)
	{
		/* leave LIKE alone if the pattern is a bytea */
		if ((!lraw && getBaseType(ltype) == BYTEAOID) ||
			(!rraw && getBaseType(rtype) == BYTEAOID))
			return false;

		if (lraw)
			*ltree = operand_to_string(pstate, *ltree);
		if (rraw)
			*rtree = operand_to_string(pstate, *rtree);
	}

	return false;
}

/*
 * OraConvertRawArray
 *		Convert the array in "raw op ANY (array of strings)".
 */
Node *
OraConvertRawArray(ParseState *pstate, Oid scalartype, Node *array)
{
	Oid			rawtype = OraBinaryType(scalartype);
	Oid			arraytype = exprType(array);
	Oid			elemtype;
	Node	   *result;

	if (!OidIsValid(rawtype) || arraytype == UNKNOWNOID)
		return array;
	elemtype = get_base_element_type(arraytype);
	if (!OidIsValid(elemtype) || !is_string_type(elemtype))
		return array;

	result = coerce_to_target_type(pstate, array, arraytype,
								   get_array_type(rawtype), -1,
								   COERCION_EXPLICIT, COERCE_EXPLICIT_CAST,
								   -1);
	return result ? result : array;
}

/*
 * OraSelectRawType
 *		Choose the common type of some expressions if one of them is RAW.
 *
 * The ordinary rules smash domains to their base types, and literals would
 * become bytea then.  If there are both, or only expressions of our types,
 * the result is the first of our types.  Returns InvalidOid if the ordinary
 * rules should decide.
 */
Oid
OraSelectRawType(int ntypes, const Oid *typeids)
{
	Oid			result = InvalidOid;
	bool		has_unknown = false;
	bool		has_bytea = false;

	if (compatible_db != ORA_PARSER)
		return InvalidOid;

	for (int i = 0; i < ntypes; i++)
	{
		Oid			rawtype;

		if (typeids[i] == UNKNOWNOID)
			has_unknown = true;
		else if (typeids[i] == BYTEAOID)
			has_bytea = true;
		else if (OidIsValid(rawtype = OraBinaryType(typeids[i])))
		{
			if (!OidIsValid(result))
				result = rawtype;
		}
		else
			return InvalidOid;
	}

	if (has_bytea && !has_unknown)
		return InvalidOid;
	return result;
}

/*
 * OraConvertRawArguments
 *		Convert RAW arguments of a character function to strings.
 *
 * PostgreSQL has variants of some of these functions for bytea, which count
 * or select bytes.  In Oracle the functions only take strings, hence LENGTH
 * returns the number of hexadecimal digits.
 *
 * funcid is the function that the ordinary rules have chosen.  If it is one of
 * those variants, this changes the list of arguments and returns true, and the
 * caller must look for the function again.
 *
 * The grammar makes a call of pg_catalog.string_agg of LISTAGG, which is such
 * a function, too.  string_agg without the schema is left alone.
 */
bool
OraConvertRawArguments(ParseState *pstate, List *funcname, Oid funcid,
					   List *fargs, int nargs, const Oid *declared_arg_types)
{
	static const char *const names[] = {
		"length", "lengthb", "substr", "trim", "btrim", "ltrim", "rtrim"
	};
	ListCell   *lc;
	bool		found = false;
	int			i = 0;
	Oid			namespace;
	char	   *name;

	if (compatible_db != ORA_PARSER)
		return false;

	foreach(lc, fargs)
	{
		if (i >= nargs)
			break;
		if (declared_arg_types[i++] == BYTEAOID &&
			OraIsRawType(exprType(lfirst(lc))))
			found = true;
	}
	if (!found)
		return false;

	if (funcid == F_STRING_AGG_BYTEA_BYTEA)
	{
		if (list_length(funcname) != 2 ||
			!OraIsRawType(exprType(linitial(fargs))) ||
			getBaseType(exprType(lsecond(fargs))) == BYTEAOID)
			return false;
		linitial(fargs) = operand_to_string(pstate, linitial(fargs));
		return true;
	}

	namespace = get_func_namespace(funcid);
	if (namespace != PG_CATALOG_NAMESPACE && namespace != PG_SYS_NAMESPACE)
		return false;

	name = get_func_name(funcid);
	found = false;
	for (i = 0; i < lengthof(names) && !found; i++)
		found = (strcmp(name, names[i]) == 0);
	if (!found)
		return false;

	foreach(lc, fargs)
	{
		if (OraIsRawType(exprType(lfirst(lc))))
			lfirst(lc) = operand_to_string(pstate, lfirst(lc));
	}
	return true;
}
