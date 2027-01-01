/*-------------------------------------------------------------------------
 *
 * pl_condcomp.c		- conditional compilation of PL/iSQL units
 *
 * The work is done by the backend's parse_ora_condcomp.c.  This supplies what
 * depends on the unit that is compiled, and the constants of packages.
 *
 * Portions Copyright (c) 2026, IvorySQL Global Development Team
 *
 * IDENTIFICATION
 *	  src/pl/plisql/src/pl_condcomp.c
 *
 *-------------------------------------------------------------------------
 */
#include "postgres.h"

#include "plisql.h"
#include "pl_package.h"

#include "access/htup_details.h"
#include "catalog/namespace.h"
#include "catalog/pg_package.h"
#include "commands/packagecmds.h"
#include "miscadmin.h"
#include "parser/parse_package.h"
#include "parser/scansup.h"
#include "utils/lsyscache.h"
#include "utils/syscache.h"

/* The specifications of packages that are being processed */
static List *current_specs = NIL;

/* The packages whose constants have been used for the current unit */
static List *used_packages = NIL;

static PkgVar *lookup_for_package(List *names, Oid pkgoid);
static char *get_constant_expr(List *names, void **scope);
static void condcomp_error_position(int location, void *arg);


/*
 * Process the directives for conditional compilation in the source of a unit,
 * which scanner has been made for.  Returns the scanner for the result, which
 * is the same one if there are no directives.
 *
 * schema is that of the unit, or InvalidOid for an anonymous block.  If this
 * is the specification of a package, then specoid is its OID.
 *
 * This has to be called before anything else of the unit is compiled, but
 * after the error context has been set up.  The caller must call
 * plisql_reference_condition_packages() once the unit has a PLiSQL_function.
 */
yyscan_t
plisql_conditional_compile(const char *source, yyscan_t scanner,
						   const char *name, const char *type,
						   Oid schema, Oid specoid)
{
	OraCondComp cc = {0};
	List	   *save_specs = current_specs;

	used_packages = NIL;
	if (!OraHasConditionalText(source))
		return scanner;

	cc.source = source;
	cc.unit_type = type;
	if (OidIsValid(schema))
	{
		char	   *nspname = get_namespace_name(schema);

		cc.unit_name = identifier_case_transform(name, strlen(name));
		cc.unit_owner = identifier_case_transform(nspname, strlen(nspname));
	}
	cc.constant_expr = get_constant_expr;
	cc.error_position = condcomp_error_position;
	cc.error_arg = scanner;

	if (OidIsValid(specoid) && list_member_oid(current_specs, specoid))
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("conditional compilation of the specification of package \"%s\" depends on itself",
						name)));
	if (OidIsValid(specoid))
		current_specs = lappend_oid(list_copy(current_specs), specoid);

	/*
	 * This can compile the packages with the constants.  The compiler's state
	 * is kept for the caller, but so far it has nothing about this unit.
	 */
	plisql_push_idle_compile_global_proper();
	PG_TRY();
	{
		OraConditionalCompile(&cc);
	}
	PG_FINALLY();
	{
		plisql_pop_compile_global_proper();
		current_specs = save_specs;
	}
	PG_END_TRY();

	plisql_scanner_finish(scanner);
	return plisql_scanner_init_processed(cc.result, source,
										 cc.shifts, cc.nshifts);
}

/*
 * Make sure that a unit is compiled again if one of the packages has changed
 * whose constants it uses.
 */
void
plisql_reference_condition_packages(PLiSQL_function *func)
{
	foreach_ptr(PackageCacheItem, item, used_packages)
		plisql_addpackage_references(func, item);
	used_packages = NIL;
}

/*
 * Look up a constant that the specification of a package refers to, as the
 * compilation of that package does.
 */
static PkgVar *
lookup_for_package(List *names, Oid pkgoid)
{
	PkgVar	   *volatile result = NULL;
	HeapTuple	pkgTup;
	Oid			owner;
	RoutineSchemaFrame schemaframe;
	Oid			save_userid;
	int			save_sec_context;

	pkgTup = SearchSysCache1(PKGOID, ObjectIdGetDatum(pkgoid));
	if (!HeapTupleIsValid(pkgTup))
		elog(ERROR, "cache lookup failed for package %u", pkgoid);
	owner = ((Form_pg_package) GETSTRUCT(pkgTup))->pkgowner;
	ReleaseSysCache(pkgTup);

	GetUserIdAndSecContext(&save_userid, &save_sec_context);
	EnterRoutineSchema(&schemaframe, get_package_namespace(pkgoid));
	PG_TRY();
	{
		SetUserIdAndSecContext(owner,
							   save_sec_context | SECURITY_LOCAL_USERID_CHANGE);
		result = LookupPkgVarByvarnames(names, true);
	}
	PG_FINALLY();
	{
		SetUserIdAndSecContext(save_userid, save_sec_context);
		LeaveRoutineSchema(&schemaframe);
	}
	PG_END_TRY();

	return result;
}

/*
 * Get the expression of a constant that the specification of a package
 * declares.  The names in that expression can be those of the same package,
 * so *scope is the package.
 */
static char *
get_constant_expr(List *names, void **scope)
{
	List	   *save_used = used_packages;
	PLiSQL_var *var = NULL;
	PackageCacheItem *item = NULL;

	if (list_length(names) == 1)
	{
		PLiSQL_package *psource;
		PLiSQL_nsitem *nse;

		if (*scope == NULL)
			return NULL;
		item = (PackageCacheItem *) *scope;
		psource = (PLiSQL_package *) item->source;
		nse = plisql_ns_lookup(psource->special_cur, true,
							   strVal(linitial(names)), NULL, NULL, NULL);
		if (nse != NULL && nse->itemtype == PLISQL_NSTYPE_VAR)
			var = (PLiSQL_var *) psource->source.datums[nse->itemno];
	}
	else
	{
		PkgVar	   *pkgvar;

		if (*scope == NULL)
			pkgvar = LookupPkgVarByvarnames(names, true);
		else
			pkgvar = lookup_for_package(names, ((PackageCacheItem *) *scope)->pkey);
		if (pkgvar != NULL)
		{
			item = pkgvar->item;
			var = (PLiSQL_var *) pkgvar->value;
		}
	}

	/* This can have been changed by the compilation of another package. */
	used_packages = save_used;
	if (var == NULL || var->dtype != PLISQL_DTYPE_VAR || !var->isconst ||
		var->default_val == NULL)
		return NULL;

	used_packages = list_append_unique_ptr(used_packages, item);
	*scope = item;
	return pstrdup(var->default_val->query);
}

/* Report the position of an error, and the line for the error context. */
static void
condcomp_error_position(int location, void *arg)
{
	(void) plisql_location_to_lineno(location, (yyscan_t) arg);
	plisql_scanner_errposition(location, (yyscan_t) arg);
}
