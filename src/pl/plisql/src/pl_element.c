/*-------------------------------------------------------------------------
 *
 * pl_element.c
 *		Paths to elements of collections and to fields of records
 *
 * "coll(i)(j)", "rec.coll(i).field" and "pkg.coll(i).coll.COUNT" can be part
 * of an expression, or be what a statement changes.  The SQL parser knows
 * nothing of this; for it, "coll(i)" is a function call.  The parser hooks in
 * this file translate a path in an expression into calls of the functions in
 * pl_collection.c.
 *
 * For a statement, the PL/iSQL grammar makes a PLiSQL_path.  pl_exec.c has the
 * code that follows it.
 *
 * All of this is based on the declared types, so that a path is only
 * recognized if these are known.
 *
 * Portions Copyright (c) 2026, IvorySQL Global Development Team
 *
 * IDENTIFICATION
 *	  src/pl/plisql/src/pl_element.c
 *
 *-------------------------------------------------------------------------
 */

#include "postgres.h"

#include "access/htup_details.h"
#include "catalog/pg_type.h"
#include "funcapi.h"
#include "nodes/makefuncs.h"
#include "nodes/nodeFuncs.h"
#include "parser/parse_coerce.h"
#include "parser/parse_expr.h"
#include "utils/builtins.h"
#include "utils/fmgroids.h"
#include "utils/lsyscache.h"
#include "utils/typcache.h"

#include "plisql.h"
#include "pl_package.h"

/* The part of a path that is translated so far */
typedef struct PathExpr
{
	Node	   *node;
	PLiSQL_type *type;
	bool		internal;		/* is node of type plisql_collection? */

	/* if node is an element of a collection that is a collection, too */
	Node	   *outer;
	Node	   *subscript;
}			PathExpr;

static PLiSQL_type *
tupdesc_field_type(TupleDesc tupdesc, const char *fieldname)
{
	for (int i = 0; i < tupdesc->natts; i++)
	{
		Form_pg_attribute attr = TupleDescAttr(tupdesc, i);

		if (!attr->attisdropped &&
			strcmp(NameStr(attr->attname), fieldname) == 0)
			return plisql_build_datatype(attr->atttypid, attr->atttypmod,
										 attr->attcollation, NULL);
	}

	return NULL;
}

/*
 * The declared type of a field of a record type, or NULL if it has no such
 * field or the fields are not known.
 */
PLiSQL_type *
plisql_field_type(PLiSQL_type *type, const char *fieldname)
{
	TupleDesc	tupdesc;
	PLiSQL_type *result;

	if (type->rectype != NULL)
	{
		PLiSQL_row *rectype = type->rectype;

		for (int i = 0; i < rectype->nfields; i++)
		{
			if (strcmp(rectype->fieldnames[i], fieldname) == 0)
				return rectype->fieldtypes[i];
		}
		return NULL;
	}

	if (!type_is_rowtype(type->typoid))
		return NULL;
	tupdesc = lookup_rowtype_tupdesc_noerror(type->typoid, type->atttypmod, true);
	if (tupdesc == NULL)
		return NULL;
	result = tupdesc_field_type(tupdesc, fieldname);
	ReleaseTupleDesc(tupdesc);

	return result;
}

/*
 * The same for a record variable
 */
PLiSQL_type *
plisql_record_field_type(PLiSQL_rec *rec, const char *fieldname)
{
	PLiSQL_type *type = rec->datatype;

	Assert(rec->dtype == PLISQL_DTYPE_REC);
	if (type != NULL && (type->typoid != RECORDOID || type->rectype != NULL))
		return plisql_field_type(type, fieldname);

	/* the record of a loop has the type of the current row */
	return rec->erh != NULL ?
		tupdesc_field_type(expanded_record_get_tupdesc(rec->erh), fieldname) :
		NULL;
}

/*
 * The declared type of the elements of a collection
 */
PLiSQL_type *
plisql_element_type(PLiSQL_tbl_type *tbltype)
{
	if (tbltype->elemtype != NULL)
		return tbltype->elemtype;
	return plisql_build_datatype(tbltype->elemtypoid, tbltype->elemtypmod,
								 tbltype->elemcollation, NULL);
}

/*
 * The declared type of a variable or of a field of a record, or NULL if it has
 * none.  datums is the array that the numbers in datum refer to.
 */
PLiSQL_type *
plisql_datum_type(PLiSQL_datum *datum, PLiSQL_datum **datums)
{
	if (datum->dtype == PLISQL_DTYPE_PACKAGE_DATUM)
	{
		PLiSQL_pkg_datum *pkg_datum = (PLiSQL_pkg_datum *) datum;

		datum = pkg_datum->pkgvar;
		datums = ((PLiSQL_package *) pkg_datum->item->source)->source.datums;
	}

	switch (datum->dtype)
	{
		case PLISQL_DTYPE_VAR:
			return ((PLiSQL_var *) datum)->datatype;
		case PLISQL_DTYPE_REC:
			return ((PLiSQL_rec *) datum)->datatype;
		case PLISQL_DTYPE_RECFIELD:
			{
				PLiSQL_recfield *field = (PLiSQL_recfield *) datum;
				PLiSQL_datum *rec = datums[field->recparentno];

				if (rec->dtype == PLISQL_DTYPE_PACKAGE_DATUM)
					rec = ((PLiSQL_pkg_datum *) rec)->pkgvar;
				return plisql_record_field_type((PLiSQL_rec *) rec,
												field->fieldname);
			}
		default:
			return NULL;
	}
}

/*
 * Find the variable, or field of a record variable, that a list of names
 * starts with.  Returns the number of names that it takes, or 0.
 */
int
plisql_lookup_path_base(PLiSQL_nsitem *ns, PLiSQL_datum **datums, List *names,
						int *dno)
{
	int			nnames = list_length(names);

	for (int n = Min(nnames, 4); n > 0; n--)
	{
		PLiSQL_nsitem *nse = NULL;
		int			nused = 0;

		if (n <= 3)
			nse = plisql_ns_lookup(ns, false, strVal(linitial(names)),
								   n > 1 ? strVal(lsecond(names)) : NULL,
								   n > 2 ? strVal(lthird(names)) : NULL,
								   &nused);
		if (nse != NULL && nse->itemtype == PLISQL_NSTYPE_VAR && nused == n)
		{
			*dno = nse->itemno;
			return n;
		}
		if (nse != NULL && nse->itemtype == PLISQL_NSTYPE_REC)
		{
			PLiSQL_rec *rec = (PLiSQL_rec *) datums[nse->itemno];

			if (nused >= nnames || rec->dtype != PLISQL_DTYPE_REC)
				return 0;
			for (int i = rec->firstfield; i >= 0;)
			{
				PLiSQL_recfield *field = (PLiSQL_recfield *) datums[i];

				if (strcmp(field->fieldname, strVal(list_nth(names, nused))) == 0)
				{
					*dno = i;
					return nused + 1;
				}
				i = field->nextfield;
			}
			return 0;
		}

		/* a variable of a package has a name with dots */
		if (n > 1)
		{
			List	   *prefix = list_copy_head(names, n);
			char	   *refname = NameListToString(prefix);

			nse = plisql_ns_lookup(ns, false, refname, NULL, NULL, NULL);
			pfree(refname);
			list_free(prefix);
			if (nse != NULL && nse->itemtype == PLISQL_NSTYPE_VAR)
			{
				*dno = nse->itemno;
				return n;
			}
		}
	}

	return 0;
}

/*
 * Turn an array into a value of type plisql_collection, for a collection of
 * this type.
 */
Node *
plisql_make_collection_expr(Node *array, const PLiSQL_tbl_type *tbltype)
{
	List	   *args;

	args = list_make5(array,
					  makeConst(CHAROID, -1, InvalidOid, 1,
								CharGetDatum(tbltype->tbl_kind), false, true),
					  makeConst(INT4OID, -1, InvalidOid, sizeof(int32),
								Int32GetDatum(tbltype->varray_limit), false, true),
					  makeConst(INT4OID, -1, InvalidOid, sizeof(int32),
								Int32GetDatum(tbltype->elemtypmod), false, true),
					  makeConst(OIDOID, -1, InvalidOid, sizeof(Oid),
								ObjectIdGetDatum(tbltype->elemcollation), false,
								true));
	return (Node *) makeFuncExpr(F_PLISQL_COLL_FROM_ARRAY_INTERNAL,
								 PLISQL_COLLECTIONOID, args, InvalidOid,
								 InvalidOid, COERCE_EXPLICIT_CALL);
}

/*
 * The collection at the end of the path
 */
static Node *
path_collection(PathExpr *path)
{
	return path->internal ? path->node :
		plisql_make_collection_expr(path->node, path->type->tbltype);
}

/*
 * The call of an adapter that returns an ordinary element.
 *
 * With the collection typed plisql_collection there is no polymorphic argument
 * to infer the result type from, hence the typed NULL.  The subscript comes
 * first, so that it has been evaluated, with whatever it does to the
 * collection, before the collection is read.
 */
static Node *
make_element_call(Node *subscript, Node *coll, const PLiSQL_tbl_type *tbltype,
				  int location)
{
	Const	   *anchor = makeNullConst(tbltype->elemtypoid, tbltype->elemtypmod,
									   tbltype->elemcollation);
	FuncExpr   *result;
	RelabelType *relabel;

	result = makeFuncExpr(tbltype->tbl_kind == PLISQL_TBL_ASSOC_STRING ?
						  F_PLISQL_COLL_GET_STRING_INTERNAL :
						  F_PLISQL_COLL_GET_INTERNAL,
						  tbltype->elemtypoid,
						  list_make3(subscript, coll, anchor),
						  InvalidOid, InvalidOid, COERCE_EXPLICIT_CALL);
	result->location = location;

	/*
	 * For a record the type modifier tells what the fields are, but a FuncExpr
	 * has none.
	 */
	if (tbltype->elemtypoid != RECORDOID || tbltype->elemtypmod < 0)
		return (Node *) result;
	relabel = makeRelabelType((Expr *) result, RECORDOID, tbltype->elemtypmod,
							  InvalidOid, COERCE_IMPLICIT_CAST);
	relabel->location = location;
	return (Node *) relabel;
}

/*
 * The whole path as an ordinary SQL value
 */
static Node *
finish_path(ParseState *pstate, PathExpr *path, int location)
{
	PLiSQL_tbl_type *tbltype = path->type->tbltype;
	FuncExpr   *result;
	Const	   *anchor;

	if (tbltype == NULL)
		return path->node;

	/* remember its declaration, for pl_colltype.c */
	plisql_note_collection_element(pstate, tbltype, location);
	if (!path->internal)
	{
		Node	   *relabel;

		relabel = (Node *) makeRelabelType((Expr *) path->node,
										   exprType(path->node),
										   exprTypmod(path->node),
										   exprCollation(path->node),
										   COERCE_EXPLICIT_CAST);
		((RelabelType *) relabel)->location = location;
		return relabel;
	}

	anchor = makeNullConst(path->type->typoid, path->type->atttypmod,
						   path->type->collation);
	if (OidIsValid(tbltype->schematypoid))
		result = makeFuncExpr(exprType(path->subscript) == TEXTOID ?
							  F_PLISQL_COLL_GET_STRING_INTERNAL :
							  F_PLISQL_COLL_GET_INTERNAL,
							  path->type->typoid,
							  list_make3(path->subscript, path->outer, anchor),
							  InvalidOid, InvalidOid, COERCE_EXPLICIT_CALL);
	else
		result = makeFuncExpr(F_PLISQL_COLL_TO_ARRAY_INTERNAL,
							  path->type->typoid,
							  list_make2(path->node, anchor),
							  InvalidOid, InvalidOid, COERCE_EXPLICIT_CALL);
	result->location = location;

	return (Node *) result;
}

/*
 * Transform a subscript, or the argument of a method that takes one, to the
 * type that the functions in pl_collection.c expect.
 *
 * It is converted the way an assignment to an integer variable would, which is
 * also how statements evaluate theirs: a NUMBER is rounded, as Oracle does it.
 */
static Node *
transform_subscript(ParseState *pstate, PathExpr *path, FuncCall *call)
{
	PLiSQL_expr *expr = (PLiSQL_expr *) pstate->p_ref_hook_state;
	bool		strings = (path->type->tbltype->tbl_kind == PLISQL_TBL_ASSOC_STRING);
	Node	   *arg;
	Node	   *result;
	Oid			argtype;

	expr->subscript_level++;
	arg = transformExpr(pstate, (Node *) linitial(call->args),
						pstate->p_expr_kind);
	expr->subscript_level--;
	argtype = exprType(arg);
	result = coerce_to_target_type(pstate, arg, argtype,
								   strings ? TEXTOID : INT4OID, -1,
								   COERCION_PLPGSQL, COERCE_IMPLICIT_CAST,
								   exprLocation(arg));
	if (result == NULL)
		ereport(ERROR,
				(errcode(ERRCODE_DATATYPE_MISMATCH),
				 errmsg("type %s cannot be used as a collection subscript",
						format_type_be(argtype)),
				 parser_errposition(pstate, exprLocation(arg))));

	return result;
}

/*
 * Does a function call have nothing but this number of ordinary arguments?
 */
static bool
call_has_args(FuncCall *call, int nargs)
{
	return list_length(call->args) == nargs &&
		(nargs == 0 || !IsA(linitial(call->args), NamedArgExpr)) &&
		call->agg_order == NIL && call->agg_filter == NULL &&
		call->over == NULL && !call->agg_within_group && !call->agg_star &&
		!call->agg_distinct && !call->func_variadic;
}

static void
path_subscript(ParseState *pstate, PathExpr *path, FuncCall *call,
			   int location)
{
	PLiSQL_tbl_type *tbltype = path->type->tbltype;
	Node	   *subscript = transform_subscript(pstate, path, call);
	Node	   *coll = path_collection(path);

	path->type = plisql_element_type(tbltype);
	path->internal = (path->type->tbltype != NULL);
	if (path->internal)
	{
		path->outer = coll;
		path->subscript = subscript;
		path->node = (Node *)
			makeFuncExpr(tbltype->tbl_kind == PLISQL_TBL_ASSOC_STRING ?
						 F_PLISQL_COLL_GET_COLL_STRING_INTERNAL :
						 F_PLISQL_COLL_GET_COLL_INTERNAL,
						 PLISQL_COLLECTIONOID, list_make2(subscript, coll),
						 InvalidOid, InvalidOid, COERCE_EXPLICIT_CALL);
	}
	else
		path->node = make_element_call(subscript, coll, tbltype, location);
}

/*
 * Returns false if there is no such field, or if that is not known.
 */
static bool
path_field(PathExpr *path, const char *fieldname)
{
	PLiSQL_type *fieldtype;
	TupleDesc	tupdesc;
	FieldSelect *fselect = NULL;

	fieldtype = plisql_field_type(path->type, fieldname);
	if (fieldtype == NULL)
		return false;
	tupdesc = lookup_rowtype_tupdesc_noerror(path->type->typoid,
											 path->type->atttypmod, true);
	if (tupdesc == NULL)
		return false;

	for (int i = 0; i < tupdesc->natts; i++)
	{
		Form_pg_attribute attr = TupleDescAttr(tupdesc, i);

		if (attr->attisdropped ||
			strcmp(NameStr(attr->attname), fieldname) != 0)
			continue;
		fselect = makeNode(FieldSelect);
		fselect->arg = (Expr *) path->node;
		fselect->fieldnum = attr->attnum;
		fselect->resulttype = attr->atttypid;
		fselect->resulttypmod = attr->atttypmod;
		fselect->resultcollid = attr->attcollation;
		break;
	}
	ReleaseTupleDesc(tupdesc);
	if (fselect == NULL)
		return false;

	path->node = (Node *) fselect;
	path->type = fieldtype;
	path->internal = false;
	return true;
}

/*
 * Translate a method of the collection that the path leads to.  call has the
 * argument, if any.  Returns NULL if it isn't one that has a value.
 */
static Node *
path_method(ParseState *pstate, PathExpr *path, const char *name,
			FuncCall *call, int location)
{
	static const struct
	{
		const char *name;
		int			nargs;
		Oid			funcid;
		Oid			string_funcid;
	}			methods[] = {
		{"count", 0, F_PLISQL_COLL_COUNT_INTERNAL, F_PLISQL_COLL_COUNT_INTERNAL},
		{"limit", 0, F_PLISQL_COLL_LIMIT_INTERNAL, F_PLISQL_COLL_LIMIT_INTERNAL},
		{"first", 0, F_PLISQL_COLL_FIRST_INTERNAL, F_PLISQL_COLL_FIRST_STRING_INTERNAL},
		{"last", 0, F_PLISQL_COLL_LAST_INTERNAL, F_PLISQL_COLL_LAST_STRING_INTERNAL},
		{"exists", 1, F_PLISQL_COLL_EXISTS_INTERNAL, F_PLISQL_COLL_EXISTS_STRING_INTERNAL},
		{"next", 1, F_PLISQL_COLL_NEXT_INTERNAL, F_PLISQL_COLL_NEXT_STRING_INTERNAL},
		{"prior", 1, F_PLISQL_COLL_PRIOR_INTERNAL, F_PLISQL_COLL_PRIOR_STRING_INTERNAL},
	};
	bool		strings = (path->type->tbltype->tbl_kind == PLISQL_TBL_ASSOC_STRING);

	for (int i = 0; i < lengthof(methods); i++)
	{
		List	   *args = NIL;
		FuncExpr   *result;
		Oid			funcid;
		Oid			rettype;

		if (pg_strcasecmp(name, methods[i].name) != 0)
			continue;
		if (call == NULL ? methods[i].nargs != 0 :
			!call_has_args(call, methods[i].nargs))
			ereport(ERROR,
					(errcode(ERRCODE_SYNTAX_ERROR),
					 errmsg("wrong number of arguments in call to collection method \"%s\"",
							name),
					 parser_errposition(pstate, location)));

		funcid = strings ? methods[i].string_funcid : methods[i].funcid;
		rettype = get_func_rettype(funcid);
		if (methods[i].nargs == 1)
			args = list_make1(transform_subscript(pstate, path, call));
		args = lappend(args, path_collection(path));
		result = makeFuncExpr(funcid, rettype, args, InvalidOid, InvalidOid,
							  COERCE_EXPLICIT_CALL);
		result->location = location;
		return (Node *) result;
	}

	return NULL;
}

/*
 * Follow a path as far as possible.  items is what comes next: a String for a
 * field or method, and a FuncCall for a subscript or for the argument of a
 * method.
 *
 * Returns the value, and the number of items that it stands for in *nresolved,
 * or NULL if there is none.
 */
static Node *
follow_path(ParseState *pstate, PathExpr *path, List *items, int location,
			int *nresolved)
{
	int			nitems = list_length(items);
	int			done = 0;
	Node	   *result = NULL;

	while (done < nitems && result == NULL)
	{
		Node	   *item = (Node *) list_nth(items, done);
		Node	   *next = done + 1 < nitems ?
			(Node *) list_nth(items, done + 1) : NULL;

		if (path->type->tbltype == NULL)
		{
			if (!IsA(item, String))
				break;

			/* Here it would be taken for a call of count() */
			if (OidIsValid(get_element_type(path->type->typoid)) &&
				plisql_is_collection_method(strVal(item)))
				ereport(ERROR,
						(errcode(ERRCODE_INDETERMINATE_DATATYPE),
						 errmsg("the type of the collection that method \"%s\" is applied to is not known",
								strVal(item)),
						 errhint("Assign the collection to a variable first."),
						 parser_errposition(pstate, location)));
			if (!path_field(path, strVal(item)))
				break;
		}
		else if (IsA(item, FuncCall))
		{
			if (!call_has_args((FuncCall *) item, 1))
				break;
			path_subscript(pstate, path, (FuncCall *) item, location);
		}
		else if (IsA(item, String))
		{
			FuncCall   *call = next != NULL && IsA(next, FuncCall) ?
				(FuncCall *) next : NULL;

			result = path_method(pstate, path, strVal(item), call, location);
			if (result == NULL)
				break;
			if (call != NULL)
				done++;
		}
		else
			break;
		done++;
	}

	*nresolved = done;
	if (done == 0)
		return NULL;
	return result != NULL ? result : finish_path(pstate, path, location);
}

/*
 * Translate a path that starts with these names.  Returns NULL if they don't
 * mean such a path, or if that goes on with something else within the first
 * nrequired items.
 */
static Node *
transform_path(ParseState *pstate, List *names, List *items, int nrequired,
			   int location, int *nresolved)
{
	PLiSQL_expr *expr = (PLiSQL_expr *) pstate->p_ref_hook_state;
	PLiSQL_execstate *estate = expr->func->cur_estate;
	PathExpr	path = {0};
	Node	   *result;
	int			nnames;
	int			nfields;
	int			dno;

	/*
	 * Like resolve_column_ref(), look for fields in the function's own copy of
	 * the record: a nested subprogram has other fields of an outer variable.
	 */
	nnames = plisql_lookup_path_base(expr->ns, expr->func->datums, names, &dno);
	if (nnames == 0)
		return NULL;
	path.type = plisql_datum_type(estate->datums[dno], estate->datums);
	if (path.type == NULL ||
		(path.type->tbltype == NULL && !type_is_rowtype(path.type->typoid)))
		return NULL;

	/* the names that are not part of the variable are the first items */
	nfields = list_length(names) - nnames;
	items = list_concat(list_copy_tail(names, nnames), items);
	if (items == NIL)
		return NULL;

	path.internal = (path.type->tbltype != NULL);
	path.node = make_datum_param(expr, dno, location,
								 path.internal ? PLISQL_PARAM_COLLECTION_VALUE :
								 PLISQL_PARAM_SQL_VALUE);
	result = follow_path(pstate, &path, items, location, nresolved);
	if (*nresolved < nfields + nrequired)
		return NULL;
	*nresolved -= nfields;
	return result;
}

/*
 * If the path at this position of a CALL or EXECUTE stands for a hidden
 * variable, return that.  See PLiSQL_element_target.
 */
Node *
plisql_element_target_param(ParseState *pstate, int location)
{
	PLiSQL_expr *expr = (PLiSQL_expr *) pstate->p_ref_hook_state;

	foreach_ptr(PLiSQL_element_target, target, expr->element_targets)
	{
		if (target->location == location && !target->is_input)
			return make_datum_param(expr, target->varno, location,
									PLISQL_PARAM_SQL_VALUE);
	}
	return NULL;
}

/*
 * Parser hook for a function call
 */
Node *
plisql_pre_funccall(ParseState *pstate, FuncCall *fn)
{
	PLiSQL_expr *expr = (PLiSQL_expr *) pstate->p_ref_hook_state;
	Node	   *result;
	int			nresolved;

	result = plisql_element_target_param(pstate, fn->location);
	if (result == NULL && fn->funcname != NIL)
		result = transform_path(pstate, fn->funcname, list_make1(fn), 1,
								fn->location, &nresolved);
	if (result == NULL && expr->func->trigrefs != NULL)
		result = plisql_trigger_funccall_hook(pstate, fn);

	return result;
}

/*
 * Parser hook for a function call, or :new or :old, that is followed by
 * something
 */
Node *
plisql_pre_indirection(ParseState *pstate, A_Indirection *ind, int *nresolved)
{
	FuncCall   *fn;
	Node	   *result;
	PathExpr	path = {0};

	/* :new and :old */
	if (IsA(ind->arg, OraParamRef) && pstate->p_bindname_hook != NULL)
	{
		OraParamRef *pref = (OraParamRef *) ind->arg;
		char	   *name = pstate->p_bindname_hook(pstate, pref->name);

		if (name == NULL || !IsA(linitial(ind->indirection), String))
			return NULL;
		result = transform_path(pstate,
								list_make2(makeString(name),
										   linitial(ind->indirection)),
								list_copy_tail(ind->indirection, 1), 0,
								pref->location, nresolved);
		if (result != NULL)
			*nresolved += 1;
		return result;
	}

	if (!IsA(ind->arg, FuncCall))
		return NULL;
	fn = (FuncCall *) ind->arg;

	result = plisql_element_target_param(pstate, fn->location);
	if (result != NULL)
	{
		*nresolved = list_length(ind->indirection);
		return result;
	}
	if (fn->funcname == NIL)
		return NULL;

	result = transform_path(pstate, fn->funcname,
							lcons(fn, list_copy(ind->indirection)), 1,
							fn->location, nresolved);
	if (result != NULL)
	{
		*nresolved -= 1;		/* without the call */
		return result;
	}

	/* the same for what a function returns */
	path.node = transformExpr(pstate, (Node *) fn, pstate->p_expr_kind);
	path.type = plisql_value_type(pstate, path.node);
	*nresolved = 0;
	result = path.type != NULL ?
		follow_path(pstate, &path, ind->indirection, fn->location, nresolved) :
		NULL;
	return result != NULL ? result : path.node;
}

/*
 * The same for a name that is not simply a variable or a field of one.
 */
Node *
plisql_transform_column_path(ParseState *pstate, ColumnRef *cref)
{
	int			nresolved;

	if (!IsA(llast(cref->fields), String))
		return NULL;
	return transform_path(pstate, cref->fields, NIL, 0, cref->location,
						  &nresolved);
}
