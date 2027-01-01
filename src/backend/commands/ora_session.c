/*-------------------------------------------------------------------------
 *
 * ora_session.c
 *	  Oracle's ALTER SESSION SET command
 *
 * Oracle has names of its own for some settings, and a few of them have more
 * than one effect.  What is not known here is the name of a configuration
 * parameter of the server.
 *
 * Portions Copyright (c) 2026, IvorySQL Global Development Team
 *
 * IDENTIFICATION
 *	  src/backend/commands/ora_session.c
 *
 *-------------------------------------------------------------------------
 */
#include "postgres.h"

#include <ctype.h>

#include "access/htup_details.h"
#include "access/xact.h"
#include "catalog/namespace.h"
#include "catalog/pg_collation.h"
#include "catalog/pg_database.h"
#include "catalog/pg_namespace.h"
#include "commands/ora_session.h"
#include "commands/trigger.h"
#include "miscadmin.h"
#include "pgtime.h"
#include "utils/acl.h"
#include "utils/builtins.h"
#include "utils/formatting.h"
#include "utils/guc.h"
#include "utils/snapmgr.h"
#include "utils/syscache.h"

/* Settings that NLS_TERRITORY gives the default of the territory */
typedef struct TerritoryDefaults
{
	const char *territory;
	const char *date_format;
	const char *timestamp_format;
	const char *timestamp_tz_format;
	const char *currency;
} TerritoryDefaults;

/*
 * Only territories that write numbers as 1,234.5, as NUMBER values are always
 * converted that way.
 */
static const TerritoryDefaults territories[] = {
	{"AMERICA", "DD-MON-RR", "DD-MON-RR HH.MI.SSXFF AM",
	"DD-MON-RR HH.MI.SSXFF AM TZR", "$"},
	/* the currency is left alone: not every encoding has the sign */
	{"CHINA", "DD-MON-RR", "DD-MON-RR HH.MI.SSXFF AM",
	"DD-MON-RR HH.MI.SSXFF AM TZR", NULL},
};

/*
 * Settings of Oracle that can't change a result.  They are for the optimizer,
 * for memory, for tracing and the like, and are accepted without an effect.
 * From the list of parameters that ALTER SESSION can set in the Database
 * Reference, and from the SQL Reference; the last ones are of older releases.
 *
 * None of these may be the name of a configuration parameter of the server.
 */
static const char *const settings_without_effect[] = {
	"commit_logging", "commit_wait", "commit_write", "create_stored_outlines",
	"cursor_bind_capture_destination", "cursor_invalidation", "cursor_sharing",
	"db_create_file_dest", "db_file_multiblock_read_count",
	"db_index_compression_inheritance", "db_securefile",
	"db_unrecoverable_scn_tracking", "ddl_lock_timeout",
	"deferred_segment_creation", "enable_ddl_logging", "events",
	"hash_area_size", "heat_map", "inmemory_clause_default",
	"inmemory_query", "instance", "java_jit_enabled", "max_dump_file_size",
	"object_cache_max_size_percent", "object_cache_optimal_size",
	"olap_page_pool_size", "optimizer_adaptive_plans",
	"optimizer_adaptive_reporting_only", "optimizer_adaptive_statistics",
	"optimizer_capture_sql_plan_baselines", "optimizer_capture_sql_quarantine",
	"optimizer_dynamic_sampling", "optimizer_features_enable",
	"optimizer_ignore_hints", "optimizer_ignore_parallel_hints",
	"optimizer_index_caching", "optimizer_index_cost_adj",
	"optimizer_inmemory_aware", "optimizer_mode",
	"optimizer_real_time_statistics", "optimizer_session_type",
	"optimizer_use_invisible_indexes", "optimizer_use_pending_statistics",
	"optimizer_use_sql_plan_baselines", "optimizer_use_sql_quarantine",
	"parallel_degree_limit", "parallel_degree_policy", "parallel_force_local",
	"parallel_instance_group", "parallel_min_degree", "parallel_min_percent",
	"parallel_min_time_threshold", "plscope_settings", "plsql_code_type",
	"plsql_debug", "plsql_optimize_level", "plsql_warnings",
	"query_rewrite_enabled", "query_rewrite_integrity",
	"remote_dependencies_mode", "result_cache_mode",
	"result_cache_remote_expiration", "resumable_timeout",
	"session_cached_cursors", "session_exit_on_package_state_error",
	"skip_unusable_indexes", "sort_area_retained_size", "sort_area_size",
	"spatial_vector_acceleration", "sql_trace", "sqltune_category",
	"star_transformation_enabled", "statistics_level", "temp_undo_enabled",
	"timed_os_statistics", "timed_statistics", "tracefile_identifier",
	"use_private_outlines", "use_stored_outlines", "workarea_size_policy",

	"hash_join_enabled", "optimizer_adaptive_features", "optimizer_goal",
	"optimizer_max_permutations",
};

/* Settings that can only have the value that the server behaves like */
static const struct
{
	const char *name;
	const char *value;
}			fixed_settings[] = {
	{"error_on_overlap_time", "FALSE"},
	{"flagger", "OFF"},
	{"global_names", "FALSE"},
	{"nls_calendar", "GREGORIAN"},
	{"nls_comp", "BINARY"},
	{"nls_date_language", "AMERICAN"},
	{"nls_dual_currency", "$"},
	{"nls_language", "AMERICAN"},
	{"nls_nchar_conv_excp", "FALSE"},
	{"nls_numeric_characters", ".,"},
	{"nls_sort", "BINARY"},
	/* there are no types that would use these two */
	{"nls_time_format", "HH.MI.SSXFF AM"},
	{"nls_time_tz_format", "HH.MI.SSXFF AM TZR"},
	{"plsql_v2_compatibility", "FALSE"},
	{"recyclebin", "OFF"},
	{"standby_max_data_delay", "NONE"},
};

/* ivorysql.session_constraints */
int			ora_session_constraints = ORA_CONSTRAINTS_DEFAULT;

static void
set_option(const char *name, const char *value)
{
	(void) set_config_option(name, value,
							 (superuser() ? PGC_SUSET : PGC_USERSET),
							 PGC_S_SESSION, GUC_ACTION_SET, true, 0, false);
}

/* The only value of a setting, as a string */
static char *
single_value(VariableSetStmt *stmt)
{
	if (stmt->kind == VAR_SET_VALUE && list_length(stmt->args) == 1 &&
		IsA(linitial(stmt->args), A_Const))
	{
		A_Const    *con = linitial_node(A_Const, stmt->args);

		switch (nodeTag(&con->val))
		{
			case T_String:
				return pstrdup(strVal(&con->val));
			case T_Integer:
				return psprintf("%d", intVal(&con->val));
			case T_Float:
				return pstrdup(castNode(Float, &con->val)->fval);
			default:
				break;
		}
	}
	ereport(ERROR,
			(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
			 errmsg("ALTER SESSION SET %s takes one value", stmt->name)));
	return NULL;				/* keep compiler quiet */
}

/*
 * TIME_ZONE = '+hh:mm', a region, LOCAL or DBTIMEZONE
 *
 * The server would read '+02:00' as a POSIX time zone, which is west of
 * Greenwich, and take things like 'foo5' for one, too.  Don't let it.
 */
static void
set_time_zone(const char *value)
{
	const char *p = value;
	pg_tz	   *tz;
	bool		is_posix = false;

	if (pg_strcasecmp(value, "local") == 0)
	{
		/* the one that the session started with */
		SetPGVariable("TimeZone", NIL, false);
		return;
	}
	if (pg_strcasecmp(value, "dbtimezone") == 0)
	{
		value = GetConfigOption("ivorysql.dbtimezone", true, false);
		if (value == NULL || pg_strcasecmp(value, "dbtimezone") == 0 ||
			pg_strcasecmp(value, "local") == 0)
			value = "+00:00";
		p = value;
	}

	if (*p == '+' || *p == '-' || isdigit((unsigned char) *p))
	{
		bool		negative = (*p == '-');
		int			hours = 0;
		int			minutes = 0;
		int			ndigits;

		if (*p == '+' || *p == '-')
			p++;
		for (ndigits = 0; isdigit((unsigned char) *p) && ndigits < 2; ndigits++)
			hours = hours * 10 + (*p++ - '0');
		if (ndigits == 0 || *p++ != ':')
			goto invalid;
		for (ndigits = 0; isdigit((unsigned char) *p) && ndigits < 2; ndigits++)
			minutes = minutes * 10 + (*p++ - '0');
		if (ndigits != 2 || *p != '\0' || minutes > 59)
			goto invalid;
		minutes += hours * 60;
		if (minutes > (negative ? 12 * 60 : 14 * 60))
			ereport(ERROR,
					(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
					 errmsg("time zone displacement \"%s\" is out of range", value),
					 errdetail("It must be between -12:00 and +14:00.")));
		/* POSIX counts the other way round; the name in <> is what is shown */
		set_option("TimeZone",
				   psprintf("<%c%02d:%02d>%c%02d:%02d",
							negative ? '-' : '+', minutes / 60, minutes % 60,
							negative ? '+' : '-', minutes / 60, minutes % 60));
		return;
	}

	/* Regions with digits are few; everything else with digits is POSIX */
	if (strpbrk(value, "<>,") != NULL)
		is_posix = true;
	else if (strpbrk(value, "0123456789") != NULL &&
			 pg_strncasecmp(value, "Etc/", 4) != 0 &&
			 pg_strncasecmp(value, "SystemV/", 8) != 0 &&
			 pg_strcasecmp(value, "EST5EDT") != 0 &&
			 pg_strcasecmp(value, "CST6CDT") != 0 &&
			 pg_strcasecmp(value, "MST7MDT") != 0 &&
			 pg_strcasecmp(value, "PST8PDT") != 0 &&
			 pg_strcasecmp(value, "GMT0") != 0 &&
			 pg_strcasecmp(value, "GMT+0") != 0 &&
			 pg_strcasecmp(value, "GMT-0") != 0)
		is_posix = true;

	tz = is_posix || *value == '\0' ? NULL : pg_tzset(value);
	if (tz == NULL || !pg_tz_acceptable(tz))
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("time zone region \"%s\" not found", value)));
	set_option("TimeZone", value);
	return;

invalid:
	ereport(ERROR,
			(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
			 errmsg("invalid time zone displacement \"%s\"", value),
			 errhint("Write it as '+hh:mm' or '-hh:mm'.")));
}

/*
 * CURRENT_SCHEMA = name
 *
 * Names are looked up in this schema and in public, as in a routine with
 * owner's rights.  It gives no rights on the objects.
 *
 * search_path skips a schema that doesn't exist or that the user can't use.
 * Then the names would silently mean objects in public, and new tables would
 * get there, so that is an error here.
 */
static void
set_current_schema(const char *name)
{
	Oid			nspid = get_namespace_oid(name, true);
	AclResult	aclresult;

	if (!OidIsValid(nspid))
		ereport(ERROR,
				(errcode(ERRCODE_UNDEFINED_SCHEMA),
				 errmsg("schema \"%s\" does not exist", name)));
	if (isAnyTempNamespace(nspid))
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("a temporary schema cannot be the current schema")));
	aclresult = object_aclcheck(NamespaceRelationId, nspid, GetUserId(), ACL_USAGE);
	if (aclresult != ACLCHECK_OK)
		aclcheck_error(aclresult, OBJECT_SCHEMA, name);

	SetCurrentSchema(nspid == PG_PUBLIC_NAMESPACE ? "public" :
					 psprintf("%s, public", quote_identifier(name)));
}

/* NLS_TERRITORY also sets the formats that are usual there */
static void
set_territory(const char *value)
{
	for (int i = 0; i < lengthof(territories); i++)
	{
		const TerritoryDefaults *t = &territories[i];

		if (pg_strcasecmp(value, t->territory) != 0)
			continue;
		set_option("nls_territory", t->territory);
		set_option("nls_iso_currency", t->territory);
		if (t->currency != NULL)
			set_option("nls_currency", t->currency);
		set_option("nls_date_format", t->date_format);
		set_option("nls_timestamp_format", t->timestamp_format);
		set_option("nls_timestamp_tz_format", t->timestamp_tz_format);
		return;
	}
	ereport(ERROR,
			(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
			 errmsg("NLS_TERRITORY \"%s\" is not supported", value),
			 errhint("Use AMERICA or CHINA, and set the formats that you need, such as NLS_DATE_FORMAT.")));
}

/*
 * Is this one of the fixed settings?  If so, complain about other values.
 * *is_order is set to true for those that ask for the binary order of strings,
 * which the database may not have.
 */
static bool
check_fixed_setting(VariableSetStmt *stmt, bool *is_order)
{
	for (int i = 0; i < lengthof(fixed_settings); i++)
	{
		const char *name = fixed_settings[i].name;
		const char *value;

		if (pg_strcasecmp(stmt->name, name) != 0)
			continue;

		value = single_value(stmt);
		if (pg_strcasecmp(value, fixed_settings[i].value) != 0 &&
			!(pg_strcasecmp(value, "ENGLISH") == 0 &&
			  strcmp(fixed_settings[i].value, "AMERICAN") == 0))
			ereport(ERROR,
					(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
					 errmsg("value \"%s\" of %s is not supported",
							value, asc_toupper(name, strlen(name))),
					 errdetail("The only supported value is \"%s\".",
							   fixed_settings[i].value)));
		if (strcmp(name, "nls_sort") == 0 || strcmp(name, "nls_comp") == 0)
			*is_order = true;
		return true;
	}
	return false;
}

/*
 * Is this a setting without an effect?  Names that start with an underscore
 * are Oracle's hidden parameters.  The grammar makes names with a blank of
 * ALTER SESSION ENABLE and the like.
 */
static bool
is_without_effect(VariableSetStmt *stmt)
{
	bool		found = stmt->name[0] == '_';

	if (strchr(stmt->name, ' ') != NULL)
		return true;
	for (int i = 0; i < lengthof(settings_without_effect) && !found; i++)
		found = pg_strcasecmp(stmt->name, settings_without_effect[i]) == 0;

	if (found && stmt->kind == VAR_SET_VALUE)
	{
		foreach_node(A_Const, value, stmt->args)
		{
			if (IsA(&value->val, String) &&
				strspn(strVal(&value->val), " ") == strlen(strVal(&value->val)))
				ereport(ERROR,
						(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
						 errmsg("ALTER SESSION SET %s needs a value",
								asc_toupper(stmt->name, strlen(stmt->name)))));
		}
	}
	return found;
}

/*
 * ISOLATION_LEVEL = SERIALIZABLE or READ COMMITTED
 *
 * Oracle's SERIALIZABLE is what REPEATABLE READ is here: a transaction sees one
 * snapshot, and can't change what others have changed since.
 */
static void
set_isolation_level(const char *value)
{
	const char *level;

	if (pg_strcasecmp(value, "serializable") == 0)
		level = "repeatable read";
	else if (pg_strcasecmp(value, "read committed") == 0)
		level = "read committed";
	else
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("invalid value \"%s\" of ISOLATION_LEVEL", value),
				 errhint("Use SERIALIZABLE or READ COMMITTED.")));
	set_option("default_transaction_isolation", level);

	/* The client may have begun the transaction already */
	if (!FirstSnapshotSet && !IsSubTransaction())
		(void) set_config_option("transaction_isolation", level, PGC_USERSET,
								 PGC_S_SESSION, GUC_ACTION_LOCAL, true, 0, false);
}

/*
 * CONSTRAINTS = IMMEDIATE, DEFERRED or DEFAULT
 *
 * This is like SET CONSTRAINTS ALL at the beginning of each transaction, and in
 * the current one.
 */
static void
set_constraints(const char *value)
{
	if (pg_strcasecmp(value, "default") != 0 &&
		pg_strcasecmp(value, "immediate") != 0 &&
		pg_strcasecmp(value, "deferred") != 0)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("invalid value \"%s\" of CONSTRAINTS", value),
				 errhint("Use IMMEDIATE, DEFERRED or DEFAULT.")));
	set_option("ivorysql.session_constraints", value);

	if (pg_strcasecmp(value, "default") != 0)
	{
		ConstraintsSetStmt *stmt = makeNode(ConstraintsSetStmt);

		stmt->deferred = pg_strcasecmp(value, "deferred") == 0;
		AfterTriggerSetState(stmt);
	}
}

/*
 * Does the database sort strings by their bytes?  The view
 * NLS_SESSION_PARAMETERS must give the same answer.
 */
static bool
database_order_is_binary(void)
{
	HeapTuple	tup = SearchSysCache1(DATABASEOID, ObjectIdGetDatum(MyDatabaseId));
	char		provider;
	char	   *collate;
	bool		result;

	if (!HeapTupleIsValid(tup))
		elog(ERROR, "cache lookup failed for database %u", MyDatabaseId);
	provider = ((Form_pg_database) GETSTRUCT(tup))->datlocprovider;
	collate = TextDatumGetCString(SysCacheGetAttrNotNull(DATABASEOID, tup,
														 Anum_pg_database_datcollate));
	result = provider == COLLPROVIDER_BUILTIN ||
		(provider == COLLPROVIDER_LIBC &&
		 (strcmp(collate, "C") == 0 || strcmp(collate, "POSIX") == 0 ||
		  pg_strcasecmp(collate, "C.UTF-8") == 0 ||
		  pg_strcasecmp(collate, "C.UTF8") == 0));
	ReleaseSysCache(tup);
	return result;
}

/*
 * ALTER SESSION SET name = value [name = value ...]
 *
 * settings is a list of VariableSetStmt nodes.
 */
void
ExecAlterSession(List *settings)
{
	bool		is_order = false;
	StringInfoData ignored;

	initStringInfo(&ignored);

	/* This changes other settings, and those in the same command win */
	foreach_node(VariableSetStmt, stmt, settings)
	{
		if (pg_strcasecmp(stmt->name, "nls_territory") == 0)
			set_territory(single_value(stmt));
	}

	foreach_node(VariableSetStmt, stmt, settings)
	{
		if (pg_strcasecmp(stmt->name, "nls_territory") == 0)
			continue;
		else if (pg_strcasecmp(stmt->name, "time_zone") == 0)
			set_time_zone(single_value(stmt));
		else if (pg_strcasecmp(stmt->name, "current_schema") == 0)
			set_current_schema(single_value(stmt));
		else if (pg_strcasecmp(stmt->name, "isolation_level") == 0)
			set_isolation_level(single_value(stmt));
		else if (pg_strcasecmp(stmt->name, "constraints") == 0)
			set_constraints(stmt->kind == VAR_SET_DEFAULT ? "default" : single_value(stmt));
		else if (check_fixed_setting(stmt, &is_order))
			continue;
		else if (is_without_effect(stmt))
		{
			if (ignored.len > 0)
				appendStringInfoString(&ignored, ", ");
			appendStringInfoString(&ignored, asc_toupper(stmt->name, strlen(stmt->name)));
		}
		else
			SetPGVariable(stmt->name,
						  stmt->kind == VAR_SET_VALUE ? stmt->args : NIL,
						  false);
	}

	/* Not a WARNING, as batch programs send these all the time */
	if (ignored.len > 0)
		ereport(NOTICE,
				(errmsg("ALTER SESSION has no effect here for %s", ignored.data)));

	/*
	 * Clients send this when they connect, without anybody having thought
	 * about it, so an error would only keep them out.
	 */
	if (is_order && !database_order_is_binary())
		ereport(WARNING,
				(errmsg("strings are sorted and compared by the locale of the database, not in binary order"),
				 errhint("Use COLLATE \"C\" where the order matters, or create the database with the locale C.")));
}
