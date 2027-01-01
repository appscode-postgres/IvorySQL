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
#include "access/parallel.h"
#include "access/xact.h"
#include "catalog/namespace.h"
#include "catalog/pg_collation.h"
#include "catalog/pg_database.h"
#include "catalog/pg_namespace.h"
#include "commands/extension.h"
#include "commands/ora_session.h"
#include "commands/ora_system_trigger.h"
#include "commands/trigger.h"
#include "libpq/libpq-be.h"
#include "miscadmin.h"
#include "pgtime.h"
#include "utils/acl.h"
#include "utils/builtins.h"
#include "utils/formatting.h"
#include "utils/guc.h"
#include "utils/guc_hooks.h"
#include "utils/ora_nls.h"
#include "utils/snapmgr.h"
#include "utils/syscache.h"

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
	{"nls_nchar_conv_excp", "FALSE"},
	{"plsql_v2_compatibility", "FALSE"},
	{"recyclebin", "OFF"},
	{"standby_max_data_delay", "NONE"},
};

/*
 * The languages and territories of the Globalization Support Guide, without
 * those that are supported.  Clients send those of the computer that they run
 * on when they connect, so these must not be an error.
 */
static const char *const other_languages[] = {
	"ALBANIAN", "AMHARIC", "ARABIC", "ARMENIAN", "ASSAMESE", "AZERBAIJANI",
	"BANGLA", "BASQUE", "BELARUSIAN", "BRAZILIAN PORTUGUESE", "BULGARIAN",
	"CANADIAN FRENCH", "CATALAN", "CROATIAN", "CYRILLIC KAZAKH",
	"CYRILLIC SERBIAN", "CYRILLIC UZBEK", "CZECH", "DANISH", "DARI", "DIVEHI",
	"DUTCH", "EGYPTIAN", "ESTONIAN", "FINNISH", "FRENCH", "GERMAN DIN",
	"GERMAN", "GREEK", "GUJARATI", "HEBREW", "HINDI", "HUNGARIAN",
	"ICELANDIC", "INDONESIAN", "IRISH", "ITALIAN", "JAPANESE", "KANNADA",
	"KHMER", "KOREAN", "LAO", "LATIN AMERICAN SPANISH", "LATIN BOSNIAN",
	"LATIN SERBIAN", "LATIN UZBEK", "LATVIAN", "LITHUANIAN", "MACEDONIAN",
	"MALAY", "MALAYALAM", "MALTESE", "MARATHI", "MEXICAN SPANISH", "NEPALI",
	"NORWEGIAN", "ORIYA", "PERSIAN", "POLISH", "PORTUGUESE", "PUNJABI",
	"ROMANIAN", "RUSSIAN", "SIMPLIFIED CHINESE", "SINHALA", "SLOVAK",
	"SLOVENIAN", "SPANISH", "SWAHILI", "SWEDISH", "TAMIL", "TELUGU", "THAI",
	"TRADITIONAL CHINESE", "TURKISH", "TURKMEN", "UKRAINIAN", "URDU",
	"VIETNAMESE",
};

static const char *const other_territories[] = {
	"AFGHANISTAN", "ALBANIA", "ALGERIA", "ANGOLA", "ANTIGUA AND BARBUDA",
	"ARGENTINA", "ARMENIA", "ARUBA", "AUSTRALIA", "AUSTRIA", "AZERBAIJAN",
	"BAHAMAS", "BAHRAIN", "BANGLADESH", "BARBADOS", "BELARUS", "BELGIUM",
	"BELIZE", "BERMUDA", "BOLIVIA", "BOSNIA AND HERZEGOVINA", "BOTSWANA",
	"BRAZIL", "BULGARIA", "CAMBODIA", "CAMEROON", "CANADA", "CATALONIA",
	"CAYMAN ISLANDS", "CHILE", "COLOMBIA", "CONGO BRAZZAVILLE",
	"CONGO KINSHASA", "COSTA RICA", "CROATIA", "CURACAO", "CYPRUS",
	"CZECH REPUBLIC", "DENMARK", "DJIBOUTI", "DOMINICA", "DOMINICAN REPUBLIC",
	"ECUADOR", "EGYPT", "EL SALVADOR", "ESTONIA", "ETHIOPIA", "FINLAND",
	"FRANCE", "FYR MACEDONIA", "GABON", "GERMANY", "GHANA", "GREECE",
	"GRENADA", "GUATEMALA", "GUYANA", "HAITI", "HONDURAS", "HONG KONG",
	"HUNGARY", "ICELAND", "INDIA", "INDONESIA", "IRAN", "IRAQ", "IRELAND",
	"ISRAEL", "ITALY", "IVORY COAST", "JAMAICA", "JAPAN", "JORDAN",
	"KAZAKHSTAN", "KENYA", "KOREA", "KUWAIT", "LAOS", "LATVIA", "LEBANON",
	"LIBYA", "LIECHTENSTEIN", "LITHUANIA", "LUXEMBOURG", "MACAO", "MALAWI",
	"MALAYSIA", "MALDIVES", "MALTA", "MAURITANIA", "MAURITIUS", "MEXICO",
	"MOLDOVA", "MONTENEGRO", "MOROCCO", "MOZAMBIQUE", "NAMIBIA", "NEPAL",
	"NEW ZEALAND", "NICARAGUA", "NIGERIA", "NORWAY", "OMAN", "PAKISTAN",
	"PANAMA", "PARAGUAY", "PERU", "PHILIPPINES", "POLAND", "PORTUGAL",
	"PUERTO RICO", "QATAR", "ROMANIA", "RUSSIA", "SAINT KITTS AND NEVIS",
	"SAINT LUCIA", "SAUDI ARABIA", "SENEGAL", "SERBIA", "SIERRA LEONE",
	"SINGAPORE", "SLOVAKIA", "SLOVENIA", "SOMALIA", "SOUTH AFRICA",
	"SOUTH SUDAN", "SPAIN", "SRI LANKA", "SUDAN", "SURINAME", "SWAZILAND",
	"SWEDEN", "SWITZERLAND", "SYRIA", "TAIWAN", "TANZANIA", "THAILAND",
	"THE NETHERLANDS", "TRINIDAD AND TOBAGO", "TUNISIA", "TURKEY",
	"TURKMENISTAN", "UGANDA", "UKRAINE", "UNITED ARAB EMIRATES",
	"UNITED KINGDOM", "URUGUAY", "UZBEKISTAN", "VENEZUELA", "VIETNAM",
	"YEMEN", "ZAMBIA", "ZIMBABWE",
};

/* Names of the settings that the command has changed */
static List *changed_settings;

/* ivorysql.session_constraints */
int			ora_session_constraints = ORA_CONSTRAINTS_DEFAULT;

static void
set_option(const char *name, const char *value)
{
	(void) set_config_option(name, value,
							 (superuser() ? PGC_SUSET : PGC_USERSET),
							 PGC_S_SESSION, GUC_ACTION_SET, true, 0, false);
	changed_settings = lappend(changed_settings, pstrdup(name));
}

static bool
is_in_list(const char *value, const char *const *list, int length)
{
	for (int i = 0; i < length; i++)
	{
		if (pg_strcasecmp(value, list[i]) == 0)
			return true;
	}
	return false;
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
		changed_settings = lappend(changed_settings, "TimeZone");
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
 *
 * For the same reason the setting must not outlive the schema, or the right to
 * use it, if the transaction that made them is rolled back.  Then search_path
 * is an ordinary setting, which goes back to its old value.
 */
static void
set_current_schema(const char *name)
{
	Oid			nspid = get_namespace_oid(name, true);
	AclResult	aclresult;
	HeapTuple	tup;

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
					 psprintf("%s, public", quote_identifier_normal(name)));

	tup = SearchSysCache1(NAMESPACEOID, ObjectIdGetDatum(nspid));
	if (!HeapTupleIsValid(tup))
		elog(ERROR, "cache lookup failed for schema %u", nspid);
	if (!TransactionIdIsCurrentTransactionId(HeapTupleHeaderGetXmin(tup->t_data)))
		changed_settings = lappend(changed_settings, "search_path");
	ReleaseSysCache(tup);
}

/* NLS_TERRITORY also sets what is usual there */
static void
set_territory(const char *value)
{
	const OraTerritory *territory = ora_find_territory(value);

	if (territory != NULL)
	{
		char	   *currency = ora_territory_currency(territory);

		set_option("nls_territory", territory->name);
		set_option("nls_iso_currency", territory->name);
		if (currency != NULL)
		{
			set_option("nls_currency", currency);
			set_option("nls_dual_currency", currency);
		}
		set_option("nls_numeric_characters", territory->numeric_characters);
		set_option("nls_date_format", territory->date_format);
		set_option("nls_timestamp_format", territory->timestamp_format);
		set_option("nls_timestamp_tz_format", territory->timestamp_tz_format);
		set_option("nls_time_format", territory->time_format);
		set_option("nls_time_tz_format", territory->time_tz_format);
		return;
	}
	if (!is_in_list(value, other_territories, lengthof(other_territories)))
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("unknown NLS_TERRITORY \"%s\"", value)));
	ereport(WARNING,
			(errmsg("the formats of NLS_TERRITORY \"%s\" are not supported, so the current ones stay in effect",
					value),
			 errhint("Set those that the application needs, such as NLS_DATE_FORMAT.")));
}

/* NLS_LANGUAGE also sets NLS_DATE_LANGUAGE */
static void
set_language(const char *value)
{
	const char *language = ora_find_language(value, NULL);

	if (language == NULL)
	{
		if (!is_in_list(value, other_languages, lengthof(other_languages)))
			ereport(ERROR,
					(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
					 errmsg("unknown NLS_LANGUAGE \"%s\"", value)));
		ereport(WARNING,
				(errmsg("NLS_LANGUAGE \"%s\" is not supported, so messages and the names of days and months stay English",
						value)));
		language = "AMERICAN";
	}
	set_option("nls_language", language);
	set_option("nls_date_language", language);
}

/*
 * NLS_SORT
 *
 * Strings are always sorted by the locale of the database.  Clients send this
 * setting when they connect, without anybody having thought about it, so for
 * the languages that we know it is only a warning if the order differs.
 */
static void
check_sort(const char *value, bool *is_binary, bool *warned)
{
	static const struct
	{
		const char *name;
		const char *locale;
	}			orders[] = {
		{"GERMAN", "de"},
		{"FRENCH", "fr"},
	};

	if (pg_strcasecmp(value, "BINARY") == 0)
	{
		*is_binary = true;
		return;
	}
	for (int i = 0; i < lengthof(orders); i++)
	{
		if (pg_strcasecmp(value, orders[i].name) == 0)
		{
			char	   *locale = OraDatabaseLocale();

			*warned = true;
			if (locale == NULL)
				ereport(WARNING,
						(errmsg("NLS_SORT \"%s\" is not supported, so strings are sorted in binary order",
								value),
						 errhint("Use COLLATE where the order matters.")));
			else if (pg_strncasecmp(locale, orders[i].locale, 2) != 0 ||
					 isalpha((unsigned char) locale[2]))
				ereport(WARNING,
						(errmsg("NLS_SORT \"%s\" is not supported, so strings are sorted by the locale of the database",
								value),
						 errhint("Use COLLATE where the order matters.")));
			return;
		}
	}
	ereport(ERROR,
			(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
			 errmsg("value \"%s\" of %s is not supported", value, "NLS_SORT"),
			 errdetail("The supported values are BINARY, GERMAN and FRENCH.")));
}

/*
 * Is this one of the fixed settings?  If so, complain about other values.
 * *is_order is set to true for NLS_COMP, which asks for the binary order of
 * strings, which the database may not have.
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
		if (pg_strcasecmp(value, fixed_settings[i].value) != 0)
			ereport(ERROR,
					(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
					 errmsg("value \"%s\" of %s is not supported",
							value, asc_toupper(name, strlen(name))),
					 errdetail("The only supported value is \"%s\".",
							   fixed_settings[i].value)));
		if (strcmp(name, "nls_comp") == 0)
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
 * A format with an unknown element must be an error now, and not where the next
 * date is read or written.  The format "pg" stands for PostgreSQL's syntax.
 */
static void
check_format_setting(VariableSetStmt *stmt)
{
	const char *value;

	if (stmt->kind != VAR_SET_VALUE ||
		(pg_strcasecmp(stmt->name, "nls_date_format") != 0 &&
		 pg_strcasecmp(stmt->name, "nls_timestamp_format") != 0 &&
		 pg_strcasecmp(stmt->name, "nls_timestamp_tz_format") != 0 &&
		 pg_strcasecmp(stmt->name, "nls_time_format") != 0 &&
		 pg_strcasecmp(stmt->name, "nls_time_tz_format") != 0))
		return;
	value = single_value(stmt);
	if (strcmp(value, "pg") != 0)
		ora_check_datetime_format(value);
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
	if (!FirstSnapshotSet && !IsInnerSubTransaction())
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
 * Get the locale that the database sorts and compares strings by, or NULL if
 * it does that in binary order.  The view _ora_database_order must give the
 * same answer.
 */
char *
OraDatabaseLocale(void)
{
	HeapTuple	tup = SearchSysCache1(DATABASEOID, ObjectIdGetDatum(MyDatabaseId));
	char		provider;
	char	   *result;
	Datum		datum;
	bool		isnull;

	if (!HeapTupleIsValid(tup))
		elog(ERROR, "cache lookup failed for database %u", MyDatabaseId);
	provider = ((Form_pg_database) GETSTRUCT(tup))->datlocprovider;
	result = TextDatumGetCString(SysCacheGetAttrNotNull(DATABASEOID, tup,
														Anum_pg_database_datcollate));
	if (provider == COLLPROVIDER_BUILTIN ||
		(provider == COLLPROVIDER_LIBC &&
		 (strcmp(result, "C") == 0 || strcmp(result, "POSIX") == 0 ||
		  pg_strcasecmp(result, "C.UTF-8") == 0 ||
		  pg_strcasecmp(result, "C.UTF8") == 0)))
		result = NULL;
	else
	{
		datum = SysCacheGetAttr(DATABASEOID, tup, Anum_pg_database_datlocale, &isnull);
		if (!isnull)
			result = TextDatumGetCString(datum);
	}
	ReleaseSysCache(tup);
	return result;
}

/*
 * ALTER SESSION SET name = value [name = value ...]
 *
 * settings is a list of VariableSetStmt nodes.
 *
 * In Oracle this isn't part of the transaction, so settings with one of Oracle's
 * names stay in effect after a rollback.  Those of the server itself, and those
 * that were made with SET, are restored as usual.
 */
void
ExecAlterSession(List *settings)
{
	bool		is_order = false;
	bool		sort_warned = false;
	StringInfoData ignored;

	initStringInfo(&ignored);
	changed_settings = NIL;

	/* These change other settings, and those in the same command win */
	foreach_node(VariableSetStmt, stmt, settings)
	{
		if (pg_strcasecmp(stmt->name, "nls_territory") == 0)
			set_territory(single_value(stmt));
		else if (pg_strcasecmp(stmt->name, "nls_language") == 0)
			set_language(single_value(stmt));
	}

	foreach_node(VariableSetStmt, stmt, settings)
	{
		if (pg_strcasecmp(stmt->name, "nls_territory") == 0 ||
			pg_strcasecmp(stmt->name, "nls_language") == 0)
			continue;
		else if (pg_strcasecmp(stmt->name, "nls_sort") == 0)
			check_sort(single_value(stmt), &is_order, &sort_warned);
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
		{
			check_format_setting(stmt);
			SetPGVariable(stmt->name,
						  stmt->kind == VAR_SET_VALUE ? stmt->args : NIL,
						  false);
			if (pg_strncasecmp(stmt->name, "nls_", 4) == 0)
				changed_settings = lappend(changed_settings, stmt->name);
		}
	}

	/*
	 * Nothing has failed, so this can't be half of the command.  Where a
	 * function runs on behalf of another user, as in CREATE INDEX, or in the
	 * script of an extension, the settings of the session must not change.  A
	 * trigger for an event restores them itself.
	 */
	if (!InSecurityRestrictedOperation() && !creating_extension &&
		!InSystemTrigger())
	{
		foreach_ptr(char, name, changed_settings)
			KeepGUCValue(name);
	}
	changed_settings = NIL;

	/* Not a WARNING, as batch programs send these all the time */
	if (ignored.len > 0)
		ereport(NOTICE,
				(errmsg("ALTER SESSION has no effect here for %s", ignored.data)));

	/*
	 * Clients send this when they connect, without anybody having thought
	 * about it, so an error would only keep them out.
	 */
	if (is_order && !sort_warned && OraDatabaseLocale() != NULL)
		ereport(WARNING,
				(errmsg("strings are sorted and compared by the locale of the database, not in binary order"),
				 errhint("Use COLLATE \"C\" where the order matters, or create the database with the locale C.")));
}

/*
 * check_hook for ivorysql.statement_rollback, see FinishStatement()
 *
 * Clients of the other port expect that an error ends the transaction.
 */
bool
check_ora_statement_rollback(bool *newval, void **extra, GucSource source)
{
	if (*newval && !InitializingParallelWorker &&
		(MyProcPort == NULL || MyProcPort->connmode != 'o'))
	{
		GUC_check_errcode(ERRCODE_FEATURE_NOT_SUPPORTED);
		GUC_check_errmsg("parameter \"%s\" can only be used on the port for Oracle",
						 "ivorysql.statement_rollback");
		return false;
	}
	return true;
}
