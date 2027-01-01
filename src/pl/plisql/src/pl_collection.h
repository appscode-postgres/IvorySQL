/*-------------------------------------------------------------------------
 *
 * pl_collection.h
 *		Runtime interface for Oracle collections ("TYPE ... IS TABLE OF /
 *		VARRAY").
 *
 * This is the boundary that Oracle collection semantics live behind.  The
 * compiler (pl_gram.y, pl_comp.c, pl_subproc_function.c) recognizes
 * collection syntax and emits calls to the operations declared here; it
 * does not know how a collection is stored, and it no longer reconstructs
 * SQL text to get at it.  Storage may therefore change -- dense array
 * adapter today, sparse entry vector next, something else later -- without
 * touching parser contracts or every method implementation.
 *
 * WHY SPARSE
 *
 * An Oracle nested table is a sparse collection: DELETE(i) removes index i
 * and leaves a hole, EXISTS(i) reports whether an index is present, and
 * NEXT/PRIOR walk the present indexes across holes.  A dense Postgres array
 * cannot represent that.  The earlier array-backed implementation therefore
 * had to reject DELETE of any but the last element -- not a missing feature
 * but a wrong answer to the defining operation of a nested table, which is
 * why the representation is what changed.
 *
 * A VARRAY stays dense and bounded by declaration; it is modelled here as a
 * nested table whose present indexes happen to be contiguous, with
 * varray_limit enforced by the EXTEND and set paths.  Associative arrays
 * (INDEX BY) are deliberately NOT modelled here: string keys need a
 * different key representation and different initialization/iteration rules.
 * They should share operation *concepts* with this interface, not
 * necessarily its storage, and are expected to arrive as a sibling
 * implementation behind a common dispatch rather than as extra cases bolted
 * into this one.
 *
 * TWO BOUNDARIES, NOT ONE
 *
 * Sparse state is NOT merely a runtime-local detail that may be discarded
 * whenever a value leaves a variable.  There are two distinct boundaries and
 * they behave differently:
 *
 *	1. plisql-to-plisql transfer -- assignment from one collection variable
 *	   to another, arguments to a nested plisql routine, RETURN from one
 *	   plisql routine to another, package variables and cached function
 *	   state.  These MUST preserve holes.  A DELETE(2) followed by passing
 *	   the collection to another plisql function must not silently densify
 *	   it.  Use plisql_collection_get_expanded(), or, where the value has to
 *	   have the declared type elem[], plisql_collection_flatten_sql(), whose
 *	   result carries the subscripts of a sparse collection.
 *
 *	2. The SQL datum boundary -- assignment to a column, an argument to an
 *	   ordinary SQL function, a value crossing into generic executor code.
 *	   Here the value is flattened: present elements are written in ascending
 *	   index order into a contiguous 1-based array and holes are dropped.
 *	   Use plisql_collection_flatten_sql().
 *
 * Densification at (2) is the documented compatibility behavior, not a
 * limitation: Oracle renumbers a nested table's subscripts densely when it
 * is stored to and read back from a database column.  CONFIRM THIS AGAINST
 * THE COMPATIBILITY TARGET before it becomes load-bearing.
 *
 * THE IN-MEMORY COLLECTION IS NOT AN ARRAY TYPE
 *
 * An earlier design kept elem[] as the type of the in-memory value too, on
 * the theory that any generic consumer would simply flatten it and so degrade
 * to a dense array -- lossy but never wrong.  That theory is FALSE and the
 * mistake is worth recording, because the code reads plausibly either way.
 *
 * PostgreSQL's array code reaches an expanded datum on the strength of its
 * DECLARED TYPE alone: array_get_element_expanded() casts straight to
 * ExpandedArrayHeader and only asserts ea_magic (arrayfuncs.c), never
 * consulting eoh_methods.  A collection typed elem[] therefore gets read as
 * an expanded array by something as ordinary as "v[i]" -- an abort in a
 * cassert build, and silent garbage in a production one.  Flattening never
 * enters into it, because a consumer holding an expanded pointer does not
 * flatten at all.
 *
 * Hence the in-memory collection carries its own dedicated, non-array type,
 * and the array machinery cannot name it.  Which makes flatten_into() the
 * INTERNAL form rather than the SQL one: PostgreSQL may flatten an expanded
 * datum whenever it wants a flat one, and such an implicit flattening must
 * not change the value, so the internal flat form is self-describing and
 * PRESERVES HOLES.  Only the explicit plisql_collection_flatten_sql() --
 * boundary (2) above -- densifies.
 *
 * THE COMPILER CONTRACT
 *
 * A collection datum must never be exposed as an elem[] Param.  Ordinary SQL
 * references to a collection variable (RETURN v, passing v to a SQL function,
 * column assignment, ordinary operators) receive a flattened elem[]
 * conversion.  Collection-aware operations -- coll(i), COUNT, EXISTS, NEXT,
 * PRIOR, mutation, and plisql collection-to-collection assignment -- take the
 * internal collection type and must not pass through ordinary array
 * expression machinery or ordinary SQL function resolution.
 *
 * "Internal" means specifically: no collection declaration resolves to it as
 * its SQL argument or return type; no public overload resolution uses it; no
 * ordinary SQL expression can obtain it accidentally; only compiler-generated
 * paths use it.  Its input function rejects direct SQL input -- the supported
 * way in is plisql_collection_from_datum(), which imports the elem[] form.
 *
 * ATOMICALLY NULL VERSUS EMPTY
 *
 * Oracle distinguishes an atomically NULL collection ("v tab_t;", never
 * initialized) from an initialized but empty one ("v tab_t := tab_t();").
 * They are not the same value and most methods treat them differently.
 *
 * This interface represents that distinction by EXISTENCE OF THE OBJECT: a
 * PLiSQL_expanded_collection always denotes an INITIALIZED collection, and
 * an atomically NULL collection is a NULL PLiSQL_expanded_collection *.
 * Every operation below therefore accepts a NULL coll and defines its own
 * answer for that case, so the behavior stays defined in one place per
 * operation rather than being re-derived at each call site:
 *
 *		get, set				ERRCODE for "reference to uninitialized
 *								collection" (Oracle ORA-06531)
 *		delete, delete_all		likewise
 *		count					likewise
 *		first, last, next, prior	likewise
 *		extend, trim			likewise
 *		exists					FALSE, never an error
 *
 * EXISTS is the documented exception in Oracle: it is defined to be safe on
 * an atomically null collection precisely so it can be used to probe before
 * touching one.
 *
 * These were deliberate tightenings against the earlier array-backed
 * implementation, which reported COUNT as 0 for a NULL collection and raised
 * a subscript error rather than an uninitialized-collection error for
 * coll(i).  The Oracle answers above are the ones that stand.
 *
 * VALID SUBSCRIPTS
 *
 * A nested-table subscript is an integer in 1 .. 2147483647; a VARRAY
 * subscript is in 1 .. varray_limit.  Zero and negative subscripts are not
 * valid for either.  get, set and delete raise on an invalid subscript;
 * exists returns FALSE, because Oracle's EXISTS is defined never to raise
 * (that is what makes it usable as a guard).
 *
 * An associative array is indexed by any 32-bit integer or by strings.  It is
 * never atomically null, and no subscript of it is out of bounds: reading one
 * that does not exist is NO_DATA_FOUND, and assigning to it creates it.
 *
 * Portions Copyright (c) 2026, IvorySQL Global Development Team
 *
 * IDENTIFICATION
 *	  src/pl/plisql/src/pl_collection.h
 *
 *-------------------------------------------------------------------------
 */
#ifndef PL_COLLECTION_H
#define PL_COLLECTION_H

/*
 * This header deliberately does NOT include plisql.h.  The runtime behind
 * this interface must not depend on the compiler's data structures -- that
 * is what lets the runtime be compiled and tested standalone, and what keeps
 * the boundary from leaking back the other way.  Only expandeddatum.h (and
 * what postgres.h already provides) is needed here; PLiSQL_tbl_kind is
 * therefore defined below rather than in plisql.h, which includes this file.
 */
#include "utils/array.h"
#include "utils/expandeddatum.h"
#include "utils/expandedrecord.h"

/*
 * SQLSTATEs of Oracle's predefined collection exceptions.  These need
 * utils/ora_errnum.h.
 */
#define ERRCODE_COLLECTION_IS_NULL	errnum_to_oracle_class_sqlstate(-6531)
#define ERRCODE_SUBSCRIPT_OUTSIDE_LIMIT errnum_to_oracle_class_sqlstate(-6532)
#define ERRCODE_SUBSCRIPT_BEYOND_COUNT	errnum_to_oracle_class_sqlstate(-6533)

/* Highest legal nested-table subscript, per Oracle */
#define PLISQL_COLL_MAX_INDEX	2147483647

/*
 * Kind of an Oracle collection type declaration.
 */
typedef enum PLiSQL_tbl_kind
{
	PLISQL_TBL_NESTED_TABLE = 'n',	/* TYPE t IS TABLE OF elem (unbounded) */
	PLISQL_TBL_VARRAY = 'v',	/* TYPE t IS VARRAY(n) OF elem (bounded) */
	PLISQL_TBL_ASSOC_INT = 'i', /* TYPE t IS TABLE OF elem INDEX BY integer */
	PLISQL_TBL_ASSOC_STRING = 's'	/* TYPE t IS TABLE OF elem INDEX BY string */
}			PLiSQL_tbl_kind;

#define PLISQL_TBL_IS_ASSOC(kind) \
	((kind) == PLISQL_TBL_ASSOC_INT || (kind) == PLISQL_TBL_ASSOC_STRING)

/*
 * Static, per-declaration properties of a collection type, copied out of the
 * PLiSQL_tbl_type the variable was declared from so the runtime never has to
 * reach back into compiler data structures.
 *
 * The first five fields are also the type identity checked when adopting an
 * already-expanded collection; see plisql_collection_from_datum().
 */
typedef struct PLiSQL_coll_meta
{
	Oid			elemtypoid;		/* element type OID */
	int32		elemtypmod;
	Oid			elemcollation;
	char		tbl_kind;		/* a PLiSQL_tbl_kind value */
	int32		varray_limit;	/* declared max size for VARRAY, else -1 */

	Oid			arraytypoid;	/* elem[]: the flat/SQL-visible type */
	/* element storage properties, from get_typlenbyvalalign() */
	int16		elmlen;
	bool		elmbyval;
	char		elmalign;

	/*
	 * What the elements are like, if they are collections themselves.  It can
	 * be NULL for elements of type plisql_collection, which describe
	 * themselves.
	 */
	const struct PLiSQL_coll_meta *elemmeta;
}			PLiSQL_coll_meta;

/* Are the elements collections? */
#define PLISQL_COLL_IS_NESTED(meta) \
	((meta)->elemmeta != NULL || (meta)->elemtypoid == PLISQL_COLLECTIONOID)

/*
 * A subscript.  Which field applies depends on the kind of the collection.
 */
typedef struct PLiSQL_coll_key
{
	int32		index;
	text	   *string;			/* for PLISQL_TBL_ASSOC_STRING */
}			PLiSQL_coll_key;

/*
 * One present element: its subscript, value and null flag kept together.
 *
 * Deliberately one array of entries rather than three parallel arrays, so
 * that the memmove() done by an insertion or a middle DELETE moves index,
 * value and null flag atomically and the three can never drift out of
 * alignment.  The cost is padding (32 bytes per entry on 64-bit against 21
 * packed) and a wider stride for the binary searches below; that is accepted
 * knowingly, because at the collection sizes nested tables actually reach
 * the search advantage of a compact index vector is theoretical while the
 * misalignment hazard would be permanent.
 */
typedef struct PLiSQL_collection_entry
{
	int32		index;
	bool		isnull;
	text	   *string;			/* string subscript, else NULL */
	struct PLiSQL_lobs *lobs;	/* LOBs of tables in value, see pl_lob.c */
	Datum		value;
}			PLiSQL_collection_entry;

/*
 * An expanded collection value.  Its existence means "initialized"; see
 * "ATOMICALLY NULL VERSUS EMPTY" above.
 *
 * entries[0 .. nentries-1] is sorted strictly ascending by .index.  Sorted
 * order is what gives:
 *
 *		FIRST / LAST				O(1)
 *		EXISTS						O(log n)	binary search
 *		NEXT / PRIOR				O(log n)	binary search
 *		EXTEND						amortized O(1)	append plus vector growth
 *		set at an existing index	O(log n)
 *		set at a new index			O(n)		insertion memmove
 *		DELETE of a middle index	O(n)		compaction memmove
 *		DELETE of the last index	O(1)
 *
 * A vector rather than a tree is a deliberate starting choice: the whole
 * object lives in its own memory context, so one contiguous allocation beats
 * per-node allocation at these sizes.  If mutation volume ever justifies a
 * tree, it replaces the entries/nentries/maxentries fields and nothing above
 * this header changes -- which is the reason this interface exists.
 *
 * ELEMENT OWNERSHIP
 *
 * The object owns its elements.  A pass-by-reference element Datum handed to
 * plisql_collection_set() may point into a shorter-lived context, into a
 * detoasted temporary, or into another expanded object, so it MUST be copied
 * into ec_context according to meta.elmlen / meta.elmbyval / meta.elmalign
 * (datumCopy() with those parameters) rather than retained by pointer.  The
 * same applies when importing from a flat array: deconstruct_array() hands
 * back pointers into the source varlena, which the caller may free.
 * Pass-by-value elements are stored directly.  Nothing in ec_context may
 * point outside it, so that deleting the object is a single context delete
 * and transferring it is a single context reparent.
 *
 * NESTED COLLECTIONS
 *
 * An element that is a collection is an expanded collection, too, whose
 * context is a child of ec_context, and the entry has a read-only pointer to
 * it.  So "coll(i)(j) := x" changes one element, whatever the size of coll(i).
 * In the elem[] form of the outer collection the inner ones are flat:
 *
 *	- for a collection type made by CREATE TYPE, elem is that type, and the
 *	  inner values are arrays as well
 *	- SQL knows nothing of a type declared in PL/iSQL and has no arrays of
 *	  arrays; there, elem is plisql_collection and the inner values have the
 *	  internal flat form
 *
 * An associative array is never null, and so neither is one that is an
 * element.
 *
 * Invariants:
 *	- entries[] is strictly ascending by .index
 *	- every index is a valid subscript for meta.tbl_kind
 *	- for a VARRAY, indexes are contiguous and 1-based, nentries <= limit
 *	- every pass-by-reference value lives in ec_context
 */
typedef struct PLiSQL_expanded_collection
{
	ExpandedObjectHeader hdr;
	int			ec_magic;		/* PLISQL_EC_MAGIC; identifies the
								 * implementation, NOT the collection type --
								 * see from_datum() on why that is not
								 * sufficient for adoption */

	PLiSQL_coll_meta meta;

	PLiSQL_collection_entry *entries;	/* ascending by .index */
	int			nentries;		/* number of present elements */
	int			maxentries;		/* allocated length of entries[] */

	/*
	 * Highest subscript ever allocated in this collection and not since
	 * removed from the end; 0 when nothing has been.
	 *
	 * This exists solely so that reading a missing subscript can tell "was
	 * here and was DELETEd" (NO_DATA_FOUND) from "never was here"
	 * (subscript out of bounds).  The surviving entries cannot answer that:
	 * once the first or last element is the one deleted, the deleted
	 * subscript falls outside the range of what remains and is
	 * indistinguishable from one that was never allocated.
	 *
	 * DELETE(i) deliberately does NOT lower it -- that is the hole it is
	 * supposed to leave.  TRIM does, because Oracle makes trimmed
	 * subscripts genuinely beyond the collection again, and so does
	 * DELETE with no argument, which clears the collection outright.
	 */
	int32		ec_maxindex;

	int			nopened;		/* how many open records were made, see
								 * plisql_collection_open_entry() */

	/* Can "lobs" be set in any entry, or in those of nested collections? */
	bool		has_lobs;

	MemoryContext ec_context;	/* all of the above lives here */

	/*
	 * Two different flattenings, cached lazily and both invalidated by any
	 * mutation.  They are not interchangeable:
	 *
	 * fvalue is the DENSIFIED elem[] handed across the SQL boundary by
	 * plisql_collection_flatten_sql(); holes are dropped and the survivors
	 * renumbered from 1.
	 *
	 * fflat is the INTERNAL flat form produced by the expanded-object
	 * flatten_into() method, which PostgreSQL may invoke at any time it
	 * needs a flat datum of the collection type.  It is self-describing and
	 * PRESERVES HOLES, because an implicit flattening must not silently
	 * change the value -- unlike the SQL boundary, which is an explicit,
	 * documented densification.
	 */
	ArrayType  *fvalue;
	struct varlena *fflat;
}			PLiSQL_expanded_collection;

/*
 * Internal flat form: a self-describing header, then the present subscripts,
 * then the present values as a dense 1-based array.  Holes survive because
 * the subscript vector is carried explicitly.
 *
 * Laid out as:
 *		PLiSQL_coll_flat_header
 *		int32 index[nentries]
 *		(MAXALIGN padding)
 *		ArrayType of the nentries present values, dense and 1-based
 */
typedef struct PLiSQL_coll_flat_header
{
	int32		vl_len_;		/* varlena header (do not touch directly) */
	int32		version;		/* PLISQL_COLL_FLAT_VERSION */
	Oid			elemtypoid;
	int32		elemtypmod;
	Oid			elemcollation;
	int32		varray_limit;
	int32		tbl_kind;		/* a PLiSQL_tbl_kind value, widened for
								 * alignment */
	int32		nentries;
	int32		maxindex;		/* see PLiSQL_expanded_collection.ec_maxindex;
								 * carried explicitly because it is not
								 * derivable from the present subscripts once
								 * the highest one has been deleted */
}			PLiSQL_coll_flat_header;

#define PLISQL_COLL_FLAT_VERSION	2

#define PLISQL_EC_MAGIC 0x7C011EC7

/*
 * EOH method table; flatten_into() produces the internal flat form, which
 * PRESERVES HOLES -- densification only ever happens at the explicit
 * plisql_collection_flatten_sql() boundary, never implicitly here.
 */
extern const ExpandedObjectMethods plisql_collection_methods;

/* "lobs" of the element that an expression read last */
extern const struct PLiSQL_lobs *plisql_element_lobs;
extern uint64 plisql_element_lobs_read;
extern void plisql_note_element_lobs(Node *node);

extern PLiSQL_collection_entry *plisql_collection_find_entry(PLiSQL_expanded_collection *coll,
															 const PLiSQL_coll_key *key);

/*
 * Is this Datum an expanded collection?
 *
 * The centralized form of the check every caller needs, so that "is this the
 * internal representation" is asked in one way rather than several.  Note it
 * tests eoh_methods, NOT merely VARATT_IS_EXTERNAL_EXPANDED -- the whole
 * reason collections need their own type is that PostgreSQL's array code
 * omits exactly this check (see "THE IN-MEMORY COLLECTION IS NOT AN ARRAY
 * TYPE" above).
 *
 * Callers must have established the Datum is non-NULL first.
 */
static inline bool
DatumIsExpandedCollection(Datum d)
{
	void	   *p = DatumGetPointer(d);

	if (p == NULL || !VARATT_IS_EXTERNAL_EXPANDED(p))
		return false;
	return DatumGetEOHP(d)->eoh_methods == &plisql_collection_methods;
}

/*
 * Construction and import.
 */

/*
 * Validate and render an internal flat collection value.  Deterministic and
 * diagnostic: it shows subscripts alongside values, so the sparse shape is
 * visible and the rendering can never be confused with the densified elem[]
 * form.  Used by the internal type's output function, which must not densify.
 */

/*
 * Import a value of the INTERNAL collection type (expanded or flat),
 * preserving holes.  Distinct from plisql_collection_from_datum() below,
 * which imports the SQL-visible elem[] form: the caller always knows which
 * declared type it holds, and conflating them would decode garbage rather
 * than raise.
 */
extern PLiSQL_expanded_collection *plisql_collection_from_internal(Datum value,
																   bool isnull,
																   const PLiSQL_coll_meta *meta,
																   MemoryContext parentcontext);

extern PLiSQL_expanded_collection *plisql_collection_new(const PLiSQL_coll_meta *meta,
														 MemoryContext parentcontext);

/*
 * Bring a Datum into the runtime.
 *
 * isnull says whether the source datum is SQL NULL, which is how an
 * atomically NULL collection arrives; this returns NULL in that case, and
 * callers pass that NULL straight to the operations below rather than
 * inventing an empty collection.  That is the whole reason isnull is a
 * parameter: without it an uninitialized collection and an initialized empty
 * one would both arrive as nentries == 0 and every method that distinguishes
 * them would be wrong.
 *
 * If value is already an expanded collection, it is adopted WITH its holes
 * intact.  Adoption is guarded by more than ec_magic, which identifies only
 * the implementation: elemtypoid, elemtypmod, elemcollation, tbl_kind and
 * varray_limit must all match meta, or this raises.  Otherwise a collection
 * expanded from NUMBER[] could be adopted where VARCHAR[] or a bounded
 * VARRAY is expected.  A mismatch is an internal error -- the compiler
 * should never emit such a transfer -- not a user-facing one.
 *
 * If value is a flat or expanded ARRAY arriving from SQL, it is imported
 * densely.  This is the single point at which a foreign array value enters
 * the runtime, and therefore the one place the one-dimensional invariant has
 * to be enforced: there is no such thing as a multidimensional expanded
 * collection.
 */
extern PLiSQL_expanded_collection *plisql_collection_from_datum(Datum value,
																bool isnull,
																const PLiSQL_coll_meta *meta,
																MemoryContext parentcontext);

/*
 * Datum boundaries.  See "TWO BOUNDARIES, NOT ONE" above -- picking the
 * wrong one of these is how sparse state gets silently lost.
 */

/*
 * plisql-to-plisql transfer: the expanded object as a Datum, preserving the
 * sparse representation.  For variable-to-variable assignment, nested plisql
 * call arguments, RETURN into a plisql caller, and package/cached state.
 *
 * OWNERSHIP: this returns a BORROWED read-write pointer (EOHPGetRWDatum).
 * It does NOT reparent the object, and the returned Datum is valid only as
 * long as coll's context is.  To move ownership, the caller applies the
 * standard Postgres API to the result:
 *
 *		TransferExpandedObject(plisql_collection_get_expanded(coll, &isnull),
 *							   new_parent);
 *
 * Sets *isnull when coll is NULL (an atomically NULL collection), in which
 * case the returned Datum is 0 and must not be dereferenced.
 */
extern Datum plisql_collection_get_expanded(PLiSQL_expanded_collection *coll,
											bool *isnull);

/*
 * The collection as a flat, contiguous, 1-based elem[].  Holes are dropped
 * and the remaining elements renumbered, as far as anyone else can see; but
 * the subscripts of a sparse collection go along, hidden from array code, so
 * that plisql_collection_from_datum() restores the holes when the value is
 * an argument or result passed between routines.  Sets *isnull when
 * coll is NULL; an initialized but empty collection flattens to an empty
 * array, which is exactly the distinction this preserves.
 */
extern Datum plisql_collection_flatten_sql(PLiSQL_expanded_collection *coll,
										   bool *isnull);

/*
 * Strip such hidden subscripts, for a value that came out of a query.
 */
extern Datum plisql_collection_array_densify(Datum value);

/*
 * Give value, converted from original to another element length, the hidden
 * subscripts of original.
 */
extern Datum plisql_collection_array_keep_subscripts(Datum value,
													 Datum original);

/*
 * Read-only expanded pointer, for handing a collection to an expression that
 * must not be able to mutate it in place.
 */
extern Datum plisql_collection_get_expanded_ro(PLiSQL_expanded_collection *coll,
											   bool *isnull);

/*
 * Borrow the collection behind an internal-type Datum without copying, for
 * read-only adapters.  Performs no type-identity check -- anything that keeps
 * or mutates the result must use plisql_collection_from_internal() instead.
 */
extern PLiSQL_expanded_collection *plisql_collection_ref(Datum value,
														 MemoryContext cxt);

/*
 * Copy a collection, for an adapter that was handed a read-only one and must
 * mutate.  Read-only is not advisory.
 */
extern PLiSQL_expanded_collection *plisql_collection_copy(PLiSQL_expanded_collection *src,
														  MemoryContext cxt);

/*
 * Release a collection and everything it owns.
 *
 * Ownership here is context ownership: the entries vector, every
 * pass-by-reference element, and any cached flat value all live in the
 * object's own context, so one delete releases the lot.  That includes the
 * Datum handed back by plisql_collection_flatten_sql(), which is why a
 * caller holding one must be done with it before calling this.
 *
 * Accepts NULL, meaning an atomically NULL collection, so callers need not
 * special-case it.
 */
extern void plisql_collection_free(PLiSQL_expanded_collection *coll);

/*
 * Nested collections: the value of an entry as elem, without copying; the
 * collection that is the element with the given subscript, or NULL if it is
 * null, with the errors of plisql_collection_get_key(); and a notice that the
 * caller is going to change one of these.
 */
extern Datum plisql_collection_entry_value(PLiSQL_expanded_collection *coll,
										   const PLiSQL_collection_entry *entry);
extern PLiSQL_expanded_collection *plisql_collection_get_child(PLiSQL_expanded_collection *coll,
															   const PLiSQL_coll_key *key);
extern void plisql_collection_child_changes(PLiSQL_expanded_collection *coll);

/*
 * What collections of a type made by CREATE TYPE are like, or NULL for any
 * other type.  This is in pl_collection.c.
 */
extern const PLiSQL_coll_meta *plisql_collection_type_meta(Oid typeoid);

/*
 * Validators, exposed so a caller that layers an additional rule on top of
 * an operation can still raise the operation's own errors first, in Oracle's
 * order.  exec_stmt_coll_assign() uses them for exactly that: an
 * uninitialized collection and an out-of-range subscript have to be reported
 * as such before "subscript beyond count" is even considered.
 */
extern void plisql_collection_check_initialized(PLiSQL_expanded_collection *coll,
												const char *method);
extern void plisql_collection_check_subscript(const PLiSQL_coll_meta *meta,
											  int32 idx);

/*
 * Raise unless arr is one-dimensional (an empty, zero-dimensional array
 * passes).  A collection value is always one-dimensional; see the comment on
 * this check's only implementation, in pl_collection_runtime.c, for why.
 * Shared by every entry point a foreign array can arrive through --
 * plisql_collection_from_datum() and the SQL-callable constructors in
 * pl_collection.c -- so the error text and enforcement cannot drift apart.
 */
extern void plisql_collection_check_ndim(ArrayType *arr);

/*
 * True when idx names an element that WAS allocated and has since been
 * deleted, as opposed to one that was never allocated at all.  Both are
 * absent from the entries vector; only the high-water mark separates them.
 *
 * The rule lives here so that reads (NO_DATA_FOUND versus out of bounds)
 * and writes (a deleted slot cannot be reused, versus EXTEND would help)
 * cannot drift apart.
 */
extern bool plisql_collection_was_deleted(PLiSQL_expanded_collection *coll,
										  int32 idx);

/*
 * Operations.
 *
 * These are the whole Oracle-visible surface.  Each raises the Oracle-
 * appropriate error itself rather than returning a status the caller has to
 * translate, so that error text and SQLSTATE are defined in exactly one
 * place per operation.  Each accepts a NULL coll, meaning an atomically NULL
 * collection, and answers per the table at the top of this file.
 *
 * The idx_out-style operations return false for "no such index" instead of
 * raising, because FIRST/LAST/NEXT/PRIOR on an empty collection or at the
 * end of a run yield NULL in Oracle rather than an error.
 */

/*
 * Indexed read: raises on an absent or invalid index, like Oracle's coll(i).
 *
 * Returns the stored Datum, not a copy.  It is valid only until the next
 * mutation of coll, so a caller that runs any other code before it is done
 * with the value -- in particular, anything that hands it to SQL -- must
 * copy it first.
 */
extern Datum plisql_collection_get(PLiSQL_expanded_collection *coll,
								   int32 idx, bool *isnull);

/*
 * Indexed assignment.  Copies value into the collection's own context.
 *
 * Deliberately permissive: assigning to a subscript that is not currently
 * present INSERTS it, including one beyond LAST and one whose element was
 * DELETEd.
 *
 * A nested table and a VARRAY permit only the latter: Oracle raises ORA-06533
 * for a subscript beyond the allocated range, which exec_stmt_coll_assign()
 * enforces before calling this.
 */
extern void plisql_collection_set(PLiSQL_expanded_collection *coll,
								  int32 idx, Datum value, bool isnull);

/* Replace the value of the entry at a position, not a subscript */
extern void plisql_collection_set_entry(PLiSQL_expanded_collection *coll,
										int pos, Datum value);

/* Add an element after the last one */
extern void plisql_collection_set_lobs(PLiSQL_expanded_collection *coll,
									   PLiSQL_collection_entry *entry,
									   const struct PLiSQL_lobs *lobs);
extern void plisql_collection_append(PLiSQL_expanded_collection *coll,
									 Datum value, bool isnull);

/* Undo some of these calls: keep the first nkeep elements */
extern void plisql_collection_truncate(PLiSQL_expanded_collection *coll,
									   int nkeep);

/* EXISTS(i): present-or-not.  Never raises -- not on an invalid subscript,
 * not on an atomically NULL collection. */
extern bool plisql_collection_exists(PLiSQL_expanded_collection *coll,
									 int32 idx);

/* DELETE(i): remove one index, leaving a hole.  No-op if already absent. */
extern void plisql_collection_delete(PLiSQL_expanded_collection *coll,
									 int32 idx);

/* DELETE(m, n): remove a range of indexes */
extern void plisql_collection_delete_range(PLiSQL_expanded_collection *coll,
										   const PLiSQL_coll_key *first,
										   const PLiSQL_coll_key *last);

/* DELETE: remove every element */
extern void plisql_collection_delete_all(PLiSQL_expanded_collection *coll);

/* COUNT: number of PRESENT elements, not LAST - FIRST + 1 */
extern int32 plisql_collection_count(PLiSQL_expanded_collection *coll);

/* FIRST / LAST: lowest / highest present index; false if none */
extern bool plisql_collection_first(PLiSQL_expanded_collection *coll,
									int32 *idx_out);
extern bool plisql_collection_last(PLiSQL_expanded_collection *coll,
								   int32 *idx_out);

/*
 * NEXT / PRIOR: nearest present index strictly after / before idx, skipping
 * holes; false if there is none.  idx itself need not be present, matching
 * Oracle.
 */
extern bool plisql_collection_next(PLiSQL_expanded_collection *coll,
								   int32 idx, int32 *idx_out);
extern bool plisql_collection_prior(PLiSQL_expanded_collection *coll,
									int32 idx, int32 *idx_out);

/*
 * EXTEND(n): append n NULL elements after ec_maxindex (or at 1 when empty),
 * i.e. after the collection's internal size, not merely its highest PRESENT
 * index -- a preceding DELETE(i) of the last element does not free up its
 * subscript for EXTEND to reuse.  Raises if a VARRAY's declared limit would
 * be exceeded.
 */
extern void plisql_collection_extend(PLiSQL_expanded_collection *coll,
									 int32 n);

/* EXTEND(n, i): append n copies of element i */
extern void plisql_collection_extend_copy(PLiSQL_expanded_collection *coll,
										  int32 n, int32 idx);

/*
 * TRIM(n): lower ec_maxindex by n and drop any PRESENT entries that fall
 * beyond the new value.  Oracle's TRIM works off the collection's internal
 * size, not the count of PRESENT elements, so a subscript DELETE(i) already
 * turned into a hole still counts toward n.
 */
extern void plisql_collection_trim(PLiSQL_expanded_collection *coll, int32 n);

/*
 * The operations above for either kind of subscript.  The last four return the
 * entry found or NULL; it is valid until the collection changes.
 */
extern Datum plisql_collection_get_key(PLiSQL_expanded_collection *coll,
									   const PLiSQL_coll_key *key,
									   bool *isnull);
extern void plisql_collection_set_key(PLiSQL_expanded_collection *coll,
									  const PLiSQL_coll_key *key,
									  Datum value, bool isnull);
extern bool plisql_collection_exists_key(PLiSQL_expanded_collection *coll,
										 const PLiSQL_coll_key *key);
extern void plisql_collection_delete_key(PLiSQL_expanded_collection *coll,
										 const PLiSQL_coll_key *key);
extern const PLiSQL_collection_entry *plisql_collection_first_entry(PLiSQL_expanded_collection *coll);
extern const PLiSQL_collection_entry *plisql_collection_last_entry(PLiSQL_expanded_collection *coll);
extern const PLiSQL_collection_entry *plisql_collection_next_entry(PLiSQL_expanded_collection *coll,
																   const PLiSQL_coll_key *key);
extern const PLiSQL_collection_entry *plisql_collection_prior_entry(PLiSQL_expanded_collection *coll,
																	const PLiSQL_coll_key *key);

/*
 * Open records, see pl_open_record.c
 *
 * An element of a collection can be one.  Its entry has a read-only pointer to
 * the expanded record, whose context is a child of ec_context.
 */
typedef struct PLiSQL_record_part
{
	PLiSQL_expanded_collection *coll;	/* at most one of these is set */
	struct PLiSQL_open_record *rec;
	bool		isnull;			/* still a NULL value for others */
}			PLiSQL_record_part;

typedef struct PLiSQL_open_record
{
	ExpandedRecordHeader *erh;
	PLiSQL_record_part *parts;	/* one for each field */
}			PLiSQL_open_record;

static inline Datum
plisql_open_record_datum(PLiSQL_open_record *rec)
{
	return EOHPGetRODatum(&rec->erh->hdr);
}

extern PLiSQL_open_record *plisql_datum_open_record(Datum value);
extern bool plisql_open_record_is_valid(PLiSQL_open_record *rec);
extern PLiSQL_open_record *plisql_open_record(Datum value, Oid typid,
											  int32 typmod,
											  MemoryContext parent);
extern Datum plisql_open_record_get(PLiSQL_open_record *rec, int fnumber,
									bool *isnull);
extern PLiSQL_expanded_collection *plisql_open_record_collection(PLiSQL_open_record *rec,
																 int fnumber,
																 const PLiSQL_coll_meta *meta);
extern PLiSQL_open_record *plisql_open_record_record(PLiSQL_open_record *rec,
													 int fnumber, Oid typid,
													 int32 typmod);
extern void plisql_open_record_change(PLiSQL_open_record *rec, int fnumber);
extern void plisql_open_record_changed(PLiSQL_open_record *rec, int fnumber);
extern void plisql_open_record_set(PLiSQL_open_record *rec, int fnumber,
								   Datum value, bool isnull);
extern void plisql_open_record_free(PLiSQL_open_record *rec);

/*
 * Get an element that is a record, and not NULL, as an open one, or NULL if it
 * is not worth opening.
 */
extern PLiSQL_open_record *plisql_collection_open_entry(PLiSQL_expanded_collection *coll,
														PLiSQL_collection_entry *entry);

#endif							/* PL_COLLECTION_H */
