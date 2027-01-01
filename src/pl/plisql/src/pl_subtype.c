/*-------------------------------------------------------------------------
 *
 * pl_subtype.c		- subtypes, and the constraints of declared types
 *
 * "SUBTYPE name IS type" gives a type another name, and can add a range or
 * NOT NULL.  PostgreSQL's type system knows nothing of that, so these
 * constraints are part of the PLiSQL_type and are checked whenever a variable,
 * a field or an element that has been declared with it gets a value.  The
 * fields of a "TYPE ... IS RECORD" and the elements of a collection can have
 * constraints, too.
 *
 * Portions Copyright (c) 2026, IvorySQL Global Development Team
 *
 * IDENTIFICATION
 *	  src/pl/plisql/src/pl_subtype.c
 *
 *-------------------------------------------------------------------------
 */
#include "postgres.h"

#include "plisql.h"

#include "access/htup_details.h"
#include "catalog/pg_type.h"
#include "miscadmin.h"
#include "utils/array.h"
#include "utils/lsyscache.h"
#include "utils/memutils.h"

static void check_record_datum(const PLiSQL_row * rectype, Datum value,
							   bool isnull);
static void check_array_elements(const PLiSQL_tbl_type * tbltype, Datum value);


/*
 * Make a copy that can be changed.  A type that was found by way of a variable
 * or another declaration is shared with that.
 */
PLiSQL_type *
plisql_copy_type(const PLiSQL_type * type)
{
	PLiSQL_type *result = palloc_object(PLiSQL_type);

	*result = *type;
	return result;
}

/*
 * Build the PLiSQL_type of a variable declared with a type that is a
 * "TYPE ... IS RECORD" declaration.
 *
 * The typmod of the registered row type lets such a variable be instantiated
 * without a prior assignment of a whole row.
 */
PLiSQL_type *
plisql_build_record_datatype(PLiSQL_row * rectype)
{
	PLiSQL_type *result;

	result = plisql_build_datatype(RECORDOID,
								   rectype->rowtupdesc != NULL ?
								   rectype->rowtupdesc->tdtypmod : -1,
								   InvalidOid, NULL);
	result->rectype = rectype;
	return result;
}

/*
 * Get one of the subtypes that Oracle's package STANDARD declares, or NULL if
 * there is none with that name.
 */
PLiSQL_type *
plisql_predefined_subtype(const char *name)
{
	static const struct
	{
		const char *name;
		int32		low;
		int32		high;
		bool		notnull;
	}			subtypes[] =
	{
		{"natural", 0, PG_INT32_MAX, false},
		{"naturaln", 0, PG_INT32_MAX, true},
		{"positive", 1, PG_INT32_MAX, false},
		{"positiven", 1, PG_INT32_MAX, true},
		{"signtype", -1, 1, false},
		{"simple_integer", PG_INT32_MIN, PG_INT32_MAX, true},
	};

	for (int i = 0; i < lengthof(subtypes); i++)
	{
		if (strcmp(name, subtypes[i].name) == 0)
		{
			PLiSQL_type *result;

			result = plisql_build_datatype(INT4OID, -1, InvalidOid, NULL);
			result->is_subtype = true;
			result->notnull = subtypes[i].notnull;
			result->has_range = true;
			result->range_low = subtypes[i].low;
			result->range_high = subtypes[i].high;
			return result;
		}
	}
	return NULL;
}

/*
 * Get the type of a parameter or a result from the declared one.
 *
 * It has the range of a subtype and whether that is NOT NULL, but not its
 * length, precision and scale.
 */
PLiSQL_type *
plisql_parameter_type(PLiSQL_type * type)
{
	PLiSQL_type *result;

	if (!type->is_subtype || type->ttype != PLISQL_TTYPE_SCALAR ||
		type->atttypmod < 0)
		return type;

	result = plisql_copy_type(type);
	result->atttypmod = -1;
	return result;
}

/*
 * Does assigning a value of its PostgreSQL type to something of this type need
 * a check?
 */
bool
plisql_type_has_constraints(const PLiSQL_type * type)
{
	return type->notnull || type->has_range ||
		(type->rectype != NULL && type->rectype->constrained) ||
		(type->tbltype != NULL && type->tbltype->row.constrained);
}

/*
 * Do variables of this type start with something else than NULL?
 */
bool
plisql_type_has_defaults(const PLiSQL_type * type)
{
	return type->rectype != NULL && type->rectype->has_defaults;
}

/*
 * Check a new value.
 *
 * The value must have been cast to the type.  The errors are those that
 * VALUE_ERROR stands for.
 */
void
plisql_check_type_constraints(const PLiSQL_type * type, Datum value,
							  bool isnull, PLiSQL_target_kind kind,
							  const char *name)
{
	if (isnull)
	{
		if (type->notnull)
		{
			switch (kind)
			{
				case PLISQL_TARGET_VARIABLE:
					ereport(ERROR,
							(errcode(ERRCODE_NULL_VALUE_NOT_ALLOWED),
							 errmsg("null value cannot be assigned to variable \"%s\" declared NOT NULL",
									name)));
					break;
				case PLISQL_TARGET_FIELD:
					ereport(ERROR,
							(errcode(ERRCODE_NULL_VALUE_NOT_ALLOWED),
							 errmsg("null value cannot be assigned to record field \"%s\" declared NOT NULL",
									name)));
					break;
				case PLISQL_TARGET_ELEMENT:
					ereport(ERROR,
							(errcode(ERRCODE_NULL_VALUE_NOT_ALLOWED),
							 errmsg("null value cannot be assigned to an element of collection type \"%s\", whose elements are NOT NULL",
									name)));
					break;
				case PLISQL_TARGET_SUBSCRIPT:
					elog(ERROR, "unexpected null subscript");
					break;
				case PLISQL_TARGET_RESULT:
					ereport(ERROR,
							(errcode(ERRCODE_NULL_VALUE_NOT_ALLOWED),
							 errmsg("function %s cannot return a null value, since its result type is NOT NULL",
									name)));
					break;
			}
		}
	}
	else if (type->has_range)
	{
		int32		number = DatumGetInt32(value);

		if (number < type->range_low || number > type->range_high)
			ereport(ERROR,
					(errcode(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE),
					 kind == PLISQL_TARGET_VARIABLE ?
					 errmsg("value %d is out of range for variable \"%s\"",
							number, name) :
					 kind == PLISQL_TARGET_FIELD ?
					 errmsg("value %d is out of range for record field \"%s\"",
							number, name) :
					 kind == PLISQL_TARGET_ELEMENT ?
					 errmsg("value %d is out of range for an element of collection type \"%s\"",
							number, name) :
					 kind == PLISQL_TARGET_SUBSCRIPT ?
					 errmsg("subscript %d is out of range for collection \"%s\"",
							number, name) :
					 errmsg("value %d is out of range for the result of function %s",
							number, name),
					 errdetail("The value must be between %d and %d.",
							   type->range_low, type->range_high)));
	}

	if (type->rectype != NULL && type->rectype->constrained)
		check_record_datum(type->rectype, value, isnull);
	if (type->tbltype != NULL && type->tbltype->row.constrained && !isnull)
		check_array_elements(type->tbltype, value);
}

/*
 * Check the values of all fields of a record.
 */
void
plisql_check_record_fields(const PLiSQL_row * rectype, const Datum *values,
						   const bool *nulls)
{
	for (int i = 0; i < rectype->nfields; i++)
		plisql_check_type_constraints(rectype->fieldtypes[i], values[i],
									  nulls[i], PLISQL_TARGET_FIELD,
									  rectype->fieldnames[i]);
}

/*
 * Check a record.  A record that is NULL as a whole is one whose fields are
 * all NULL.
 */
static void
check_record_datum(const PLiSQL_row * rectype, Datum value, bool isnull)
{
	Datum	   *values = palloc0_array(Datum, rectype->nfields);
	bool	   *nulls = palloc_array(bool, rectype->nfields);

	/* there can be records in records */
	check_stack_depth();

	if (isnull)
		memset(nulls, true, rectype->nfields * sizeof(bool));
	else
	{
		HeapTupleHeader td = DatumGetHeapTupleHeader(value);
		HeapTupleData tuple;

		tuple.t_len = HeapTupleHeaderGetDatumLength(td);
		ItemPointerSetInvalid(&tuple.t_self);
		tuple.t_tableOid = InvalidOid;
		tuple.t_data = td;
		heap_deform_tuple(&tuple, rectype->rowtupdesc, values, nulls);
	}
	plisql_check_record_fields(rectype, values, nulls);

	pfree(values);
	pfree(nulls);
}

/*
 * Check the elements of a collection, which has the form of an array or, if it
 * is an element of another collection, can have its internal form.
 */
static void
check_array_elements(const PLiSQL_tbl_type * tbltype, Datum value)
{
	ArrayType  *array;
	Datum	   *elems;
	bool	   *nulls;
	int			nelems;
	int16		typlen;
	bool		typbyval;
	char		typalign;

	check_stack_depth();

	if (DatumIsExpandedCollection(value))
	{
		PLiSQL_expanded_collection *coll;

		coll = (PLiSQL_expanded_collection *) DatumGetEOHP(value);
		for (int i = 0; i < coll->nentries; i++)
			plisql_check_type_constraints(tbltype->elemtype,
										  coll->entries[i].value,
										  coll->entries[i].isnull,
										  PLISQL_TARGET_ELEMENT,
										  tbltype->row.refname);
		return;
	}
	if (tbltype->elemtypoid == PLISQL_COLLECTIONOID)
	{
		MemoryContext cxt = AllocSetContextCreate(CurrentMemoryContext,
												  "PL/iSQL collection check",
												  ALLOCSET_SMALL_SIZES);
		PLiSQL_expanded_collection *coll;
		PLiSQL_coll_meta meta;

		/* an array of these has collections in their flat form */
		plisql_coll_meta_from_tbltype(tbltype, &meta);
		coll = plisql_collection_from_datum(value, false, &meta, cxt);
		check_array_elements(tbltype, EOHPGetRODatum(&coll->hdr));
		MemoryContextDelete(cxt);
		return;
	}

	array = DatumGetArrayTypeP(value);
	get_typlenbyvalalign(tbltype->elemtypoid, &typlen, &typbyval, &typalign);
	deconstruct_array(array, tbltype->elemtypoid, typlen, typbyval, typalign,
					  &elems, &nulls, &nelems);
	for (int i = 0; i < nelems; i++)
		plisql_check_type_constraints(tbltype->elemtype, elems[i], nulls[i],
									  PLISQL_TARGET_ELEMENT,
									  tbltype->row.refname);
	pfree(elems);
	pfree(nulls);
}
