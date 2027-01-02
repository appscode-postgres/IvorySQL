/*-------------------------------------------------------------------------
 * Copyright 2026 IvorySQL Global Development Team
 *
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *     http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 *
 * ivy_guc.c
 *
 * Support for grand unified configuration scheme(for ivorysql), including SET
 * command, configuration file, and command line options
 *
 * Authored by lanke@highgo.com, 20220819.
 *
 * Copyright (c) 2022-2026, IvorySQL Global Development Team
 *
 * IDENTIFICATION
 *        src/backend/utils/misc/ivy_guc.c
 *
 *-------------------------------------------------------------------------
 */
#ifdef IVY_GUC_VAR_DEFINE
#define ISLOADIVORYSQL_ORA pg_transform_merge_stmt_hook

int			identifier_case_switch = INTERCHANGE;
bool		identifier_case_from_pg_dump = false;
bool		enable_case_switch = true;

bool		enable_emptystring_to_NULL = false;

int			database_mode = DB_PG;
int			compatible_db = PG_PARSER;

bool		allow_out_parameter_const = false;
bool		out_parameter_column_position = false;

bool		seq_scale_fixed = false;
bool		internal_warning = false;

bool		default_with_rowids = true;
bool		create_rowid_index = true;

int			expression_names = EXPRESSION_NAMES_ORACLE;
int			integer_types = INTEGER_TYPES_ORACLE;
bool		exact_view_definitions = false;
int			rowid_seq_cache = 20;

#endif

#ifdef IVY_GUC_VAR_STRUCT

/* The comments shown as below define the
 * value range of guc parameters "database_mode"
 * and "compatible_db".
 */
static const struct config_enum_entry db_mode_options[] = {
	{"pg", DB_PG, false},
	{"oracle", DB_ORACLE, false},
	{"0", DB_PG, false},
	{"1", DB_ORACLE, false},
	{NULL, 0, false}
};

static const struct config_enum_entry db_parser_options[] = {
	{"pg", PG_PARSER, false},
	{"oracle", ORA_PARSER, false},
	{NULL, 0, false}

};


static const struct config_enum_entry case_conversion_mode[] = {
	{"normal", NORMAL, false},
	{"interchange", INTERCHANGE, false},
	{"lowercase", LOWERCASE, false},
	{"0", NORMAL, false},
	{"1", INTERCHANGE, false},
	{"2", LOWERCASE, false},
	{NULL, 0, false}
};

static const struct config_enum_entry expression_names_options[] = {
	{"oracle", EXPRESSION_NAMES_ORACLE, false},
	{"postgres", EXPRESSION_NAMES_POSTGRES, false},
	{NULL, 0, false}
};

static const struct config_enum_entry integer_types_options[] = {
	{"oracle", INTEGER_TYPES_ORACLE, false},
	{"postgres", INTEGER_TYPES_POSTGRES, false},
	{NULL, 0, false}
};

static const struct config_enum_entry session_constraints_options[] = {
	{"default", ORA_CONSTRAINTS_DEFAULT, false},
	{"immediate", ORA_CONSTRAINTS_IMMEDIATE, false},
	{"deferred", ORA_CONSTRAINTS_DEFERRED, false},
	{NULL, 0, false}
};

static const struct config_enum_entry schema_object_owner_options[] = {
	{"schema_user", SCHEMA_OBJECT_OWNER_SCHEMA_USER, false},
	{"creator", SCHEMA_OBJECT_OWNER_CREATOR, false},
	{NULL, 0, false}
};

static const struct config_enum_entry nls_length_options[] = {
	{"byte", NLS_LENGTH_BYTE, false},
	{"char", NLS_LENGTH_CHAR, false},
	{NULL, 0, false}
};

static const struct config_enum_entry iso_datetime_io_options[] = {
	{"off", ISO_DATETIME_OFF, false},
	{"on", ISO_DATETIME_ON, false},
	{"gmt", ISO_DATETIME_GMT, false},
	{NULL, 0, false}
};

static const struct config_enum_entry nls_comp_options[] = {
	{"BINARY", ORA_COMP_BINARY, false},
	{"LINGUISTIC", ORA_COMP_LINGUISTIC, false},
	{NULL, 0, false}
};

/* The names must be those in ora_calendars[] */
static const struct config_enum_entry nls_calendar_options[] = {
	{"GREGORIAN", ORA_GREGORIAN, false},
	{"Japanese Imperial", ORA_JAPANESE_IMPERIAL, false},
	{"ROC Official", ORA_ROC_OFFICIAL, false},
	{"Thai Buddha", ORA_THAI_BUDDHA, false},
	{"Persian", ORA_PERSIAN, false},
	{"Arabic Hijrah", ORA_ARABIC_HIJRAH, false},
	{"English Hijrah", ORA_ENGLISH_HIJRAH, false},
	{"Ethiopian", ORA_ETHIOPIAN, false},
	{NULL, 0, false}
};

#endif

#ifdef IVY_GUC_FUNC_DECLARE

static bool check_nls_length_semantics(int *newval, void **extra, GucSource source);

static bool check_compatible_mode(int *newval, void **extra, GucSource source);
static bool check_database_mode(int *newval, void **extra, GucSource source);
void		assign_compatible_mode(int newval, void *extra);

#endif


#ifdef IVY_GUC_FUNC_DEFINE

static bool
check_nls_length_semantics(int *newval, void **extra, GucSource source)
{
	if (source >= PGC_S_INTERACTIVE &&
		IsUnderPostmaster && DB_PG == database_mode)
	{
		GUC_check_errcode(ERRCODE_FEATURE_NOT_SUPPORTED);
		GUC_check_errmsg("Do not use this GUC variable in the current cluster (PG).");
		return false;
	}

	return true;
}


static bool
check_compatible_mode(int *newval, void **extra, GucSource source)
{
	int			newmode = *newval;

	if (DB_PG == database_mode && newmode == ORA_PARSER)
	{
		GUC_check_errcode(ERRCODE_CANT_CHANGE_RUNTIME_PARAM);
		GUC_check_errmsg("parameter ivorysql.compatible_mode cannot be changed in native PG mode.");
		return false;
	}

	if (DB_ORACLE == database_mode
		&& (IsNormalProcessingMode() || (IsUnderPostmaster && MyProcPort)))
	{
		if (newmode == ORA_PARSER)
		{
			if (ora_raw_parser == NULL)
			{
				GUC_check_errcode(ERRCODE_SYSTEM_ERROR);
				GUC_check_errmsg("liboracle_parser not found!");
				GUC_check_errhint("You must load liboracle_parser to use oracle parser.");
				return false;
			}
			if (!ISLOADIVORYSQL_ORA)
			{
				GUC_check_errcode(ERRCODE_SYSTEM_ERROR);
				GUC_check_errmsg("IVORYSQL_ORA library not found!");
				GUC_check_errhint("You must load IVORYSQL_ORA to use oracle parser.");
				return false;
			}
		}
	}
	return true;
}

static bool
check_database_mode(int *newval, void **extra, GucSource source)
{
	int			newmode = *newval;

	if (source >= PGC_S_INTERACTIVE &&
		DB_PG == database_mode && DB_ORACLE == newmode)
	{
		GUC_check_errcode(ERRCODE_CANT_CHANGE_RUNTIME_PARAM);
		GUC_check_errmsg("parameter ivorysql.database_mode cannot be changed");
		return false;
	}

	return true;
}

void
assign_compatible_mode(int newval, void *extra)
{
	if (DB_ORACLE == database_mode
		&& (IsNormalProcessingMode() || (IsUnderPostmaster && MyProcPort)))
	{
		if (newval == ORA_PARSER)
		{
			sql_raw_parser = ora_raw_parser;


			pg_transform_merge_stmt_hook = ora_transform_merge_stmt_hook;
			pg_exec_merge_matched_hook = ora_exec_merge_matched_hook;

			assign_search_path(NULL, NULL);
		}
		else if (newval == PG_PARSER)
		{
			sql_raw_parser = standard_raw_parser;


			pg_transform_merge_stmt_hook = transformMergeStmt;
			pg_exec_merge_matched_hook = ExecMergeMatched;

			assign_search_path(NULL, NULL);
		}
	}
}

/*
 * PL/iSQL code and packages are always in the language of Oracle mode, while the
 * mode belongs to the session.  They can also be called in PostgreSQL mode by a
 * trigger, a constraint, an index, a default value or a view.  That is the case in
 * every process without a client, such as those of logical replication and
 * autovacuum, as well as in a session of the PostgreSQL port.
 *
 * So switch to Oracle mode as long as this code runs.  Returns what
 * leave_oracle_mode needs; after an error, the end of the transaction or
 * subtransaction restores the mode.
 */
int
enter_oracle_mode(void)
{
	int			nestlevel;

	if (compatible_db == ORA_PARSER)
		return -1;

	nestlevel = NewGUCNestLevel();
	(void) set_config_option("ivorysql.compatible_mode", "oracle",
							 PGC_USERSET, PGC_S_SESSION,
							 GUC_ACTION_SAVE, true, 0, false);
	return nestlevel;
}

void
leave_oracle_mode(int nestlevel)
{
	if (nestlevel > 0)
		AtEOXact_GUC(true, nestlevel);
}
#endif
