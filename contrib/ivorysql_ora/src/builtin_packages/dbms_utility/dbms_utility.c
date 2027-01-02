/*-------------------------------------------------------------------------
 * Copyright 2025 IvorySQL Global Development Team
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
 * dbms_utility.c
 *
 * Implementation of Oracle's DBMS_UTILITY package functions.
 * This module is part of ivorysql_ora extension but calls the PL/iSQL
 * API to access exception context information.
 *
 * Portions Copyright (c) 2025-2026, IvorySQL Global Development Team
 *
 * contrib/ivorysql_ora/src/builtin_packages/dbms_utility/dbms_utility.c
 *
 *-------------------------------------------------------------------------
 */

#include "postgres.h"

#include <ctype.h>
#include <sys/resource.h>

#include "catalog/pg_type.h"
#include "common/hashfn.h"
#include "fmgr.h"
#include "portability/instr_time.h"
#include "utils/array.h"
#include "utils/builtins.h"
#include "utils/errcodes.h"
#include "utils/guc.h"
#include "utils/numeric.h"
#include "utils/ora_compatible.h"
#include "parser/scansup.h"
#include "port.h"
#include "varatt.h"

#ifndef WIN32
#include <dlfcn.h>
#endif

PG_FUNCTION_INFO_V1(ora_format_error_backtrace);
PG_FUNCTION_INFO_V1(ora_format_error_stack);
PG_FUNCTION_INFO_V1(ora_format_call_stack);
PG_FUNCTION_INFO_V1(ora_get_time);
PG_FUNCTION_INFO_V1(ora_get_cpu_time);
PG_FUNCTION_INFO_V1(ora_get_endianness);
PG_FUNCTION_INFO_V1(ora_get_hash_value);
PG_FUNCTION_INFO_V1(ora_comma_to_table);

/*
 * Function pointer types for plisql API functions.
 * We use dynamic lookup to avoid link-time dependency on plisql.so.
 */
typedef bool (*plisql_get_exception_fn)(int level, const char **text,
										const char **backtrace,
										bool *with_handler);
typedef char *(*plisql_get_call_stack_fn)(void);

/*
 * Cached function pointers for plisql functions.
 * Looked up once on first use.
 */
static plisql_get_exception_fn get_exception_fn = NULL;
static plisql_get_call_stack_fn get_call_stack_fn = NULL;
static bool lookup_attempted = false;

/*
 * Look up the plisql API functions dynamically.
 * All lookups are attempted once and cached.
 */
static void
lookup_plisql_functions(void)
{
	if (lookup_attempted)
		return;

	lookup_attempted = true;

#ifndef WIN32
	{
		/*
		* Use RTLD_DEFAULT to search all loaded shared objects.
		* plisql.so should already be loaded when these functions are called
		* from within a PL/iSQL context.
		*/
		void *fn = dlsym(RTLD_DEFAULT, "plisql_get_current_exception");
		if (fn != NULL)
			get_exception_fn = (plisql_get_exception_fn) fn;

		fn = dlsym(RTLD_DEFAULT, "plisql_get_call_stack");
		if (fn != NULL)
			get_call_stack_fn = (plisql_get_call_stack_fn) fn;
	}
#endif
	/* On Windows, function pointers remain NULL - features require plisql */
}

/*
 * Return a copy of ident cased to match ivorysql.identifier_case_switch,
 * mirroring the rules applied to double-quoted identifiers at every other
 * identifier_case_switch call site in the tree (ora_scan.l, varlena.c,
 * ri_triggers.c, backend_startup.c):
 *
 *   LOWERCASE:   an all-uppercase ident is downcased; anything else
 *                (already lowercase, or mixed case) is left unchanged.
 *   INTERCHANGE: an all-uppercase ident is downcased and an all-lowercase
 *                ident is upcased (the two cases are "interchanged");
 *                mixed-case idents are left unchanged.
 *   NORMAL, or ivorysql.enable_case_switch off: unchanged (standard
 *   PostgreSQL rules already give ident its real stored case there).
 */
static char *
apply_identifier_case_switch(const char *ident)
{
	size_t		len = strlen(ident);

	if (!enable_case_switch)
		return pstrdup(ident);

	if (identifier_case_switch == LOWERCASE)
	{
		if (identifier_is_upper(ident, len))
			return downcase_identifier(ident, len, false, false);
		return pstrdup(ident);
	}
	else if (identifier_case_switch == INTERCHANGE)
		return identifier_case_transform(ident, len);

	return pstrdup(ident);
}

/*
 * Transform a single line from PostgreSQL error context format to Oracle format.
 *
 * PostgreSQL format examples:
 *   "PL/pgSQL function test_level3() line 3 at RAISE"
 *   "PL/iSQL function test_level3() line 3 at RAISE"
 *   "PL/iSQL function inline_code_block line 5 at CALL"
 *   "SQL statement \"CALL test_level3()\""
 *
 * Oracle format:
 *   "ORA-06512: at \"SCHEMA.TEST_LEVEL3\", line 3"
 *   "ORA-06512: at line 5"
 *
 * Returns true if line was transformed and appended, false if line should be skipped.
 */
static bool
transform_and_append_line(StringInfo result, const char *line)
{
	const char *p = line;
	const char *func_start;
	const char *func_end;
	const char *line_num_start;
	const char *line_marker;
	int line_num;
	char *func_name;
	char *schema_name;
	char *func_cased;
	char *schema_cased;

	/* Skip SQL statement lines */
	if (strncmp(line, "SQL statement", 13) == 0)
		return false;

	/* Look for "PL/pgSQL function" or "PL/iSQL function" */
	if (strncmp(p, "PL/pgSQL function ", 18) == 0)
		p += 18;
	else if (strncmp(p, "PL/iSQL function ", 17) == 0)
		p += 17;
	else
		return false;	/* Unknown format, skip */

	func_start = p;

	/* Find the end of the function name (before the opening parenthesis or space for inline blocks) */
	func_end = strchr(p, '(');
	if (!func_end)
	{
		/* No parenthesis - might be inline_code_block which has format "inline_code_block line N" */
		func_end = strstr(p, " line ");
		if (!func_end)
			return false;
	}

	/* Extract function name */
	func_name = pnstrdup(func_start, func_end - func_start);

	/* Check if this is an inline/anonymous block */
	if (strcmp(func_name, "inline_code_block") == 0)
	{
		/* For anonymous blocks, just show line number */
		/* Find " line " */
		line_marker = strstr(func_end, " line ");
		if (!line_marker)
		{
			pfree(func_name);
			return false;
		}

		line_num_start = line_marker + 6; /* Skip " line " */
		line_num = atoi(line_num_start);

		appendStringInfo(result, "ORA-06512: at line %d\n", line_num);
		pfree(func_name);
		return true;
	}

	/* For named functions/procedures, lookup schema */
	/* Find " line " */
	line_marker = strstr(func_end, " line ");
	if (!line_marker)
	{
		pfree(func_name);
		return false;
	}

	line_num_start = line_marker + 6; /* Skip " line " */
	line_num = atoi(line_num_start);

	func_cased = apply_identifier_case_switch(func_name);

	if (strchr(func_name, '.') != NULL)
	{
		/*
		 * Already schema- (or schema.package-) qualified: either a
		 * top-level routine called with an explicit schema, or a package
		 * member (whose context line is schema.package.routine -- see
		 * plisql_package_qualified_signature() in pl_exec.c). Use as-is;
		 * prepending another schema below would double it up.
		 */
		appendStringInfo(result, "ORA-06512: at \"%s\", line %d\n",
						 func_cased, line_num);
	}
	else
	{
		/*
		 * Unqualified: the routine was visible via search_path, so we
		 * don't actually know its owning schema here.
		 * TODO: look up the real schema from pg_proc instead of assuming
		 * public.
		 *
		 * Use the real (lowercase) catalog spelling here, not "PUBLIC" --
		 * apply_identifier_case_switch() expects its input already in
		 * genuine stored-identifier case, same as func_name above.
		 */
		schema_name = pstrdup("public");
		schema_cased = apply_identifier_case_switch(schema_name);

		/* Format: ORA-06512: at "SCHEMA.FUNCTION", line N */
		appendStringInfo(result, "ORA-06512: at \"%s.%s\", line %d\n",
						 schema_cased, func_cased, line_num);

		pfree(schema_cased);
		pfree(schema_name);
	}

	pfree(func_name);
	pfree(func_cased);

	return true;
}

/*
 * Append the lines "ORA-06512: at ..." for the way of an error, from where it
 * was raised to the routine with the handler, and that one only if wanted.
 */
static void
append_backtrace(StringInfo result, const char *backtrace, bool with_handler)
{
	char	   *context;
	char	   *line;
	char	   *saveptr;
	int			last_line = result->len;

	if (backtrace == NULL)
		return;

	context = pstrdup(backtrace);
	for (line = strtok_r(context, "\n", &saveptr); line != NULL;
		 line = strtok_r(NULL, "\n", &saveptr))
	{
		int			start = result->len;

		if (transform_and_append_line(result, line))
			last_line = start;
	}
	pfree(context);

	if (!with_handler)
	{
		result->len = last_line;
		result->data[last_line] = '\0';
	}
}

/*
 * ora_format_error_backtrace - FORMAT_ERROR_BACKTRACE implementation
 *
 * Returns formatted error backtrace string in Oracle format.
 * Returns NULL if not in exception handler context.
 */
Datum
ora_format_error_backtrace(PG_FUNCTION_ARGS)
{
	const char *text;
	const char *backtrace;
	bool		with_handler;
	StringInfoData result;

	/* Look up the PL/iSQL functions dynamically */
	lookup_plisql_functions();
	if (get_exception_fn == NULL)
	{
		/* plisql not loaded or function not found */
		PG_RETURN_NULL();
	}

	initStringInfo(&result);
	for (int i = 0; get_exception_fn(i, &text, &backtrace, &with_handler); i++)
		append_backtrace(&result, backtrace, i == 0 || with_handler);
	if (result.len == 0)
		PG_RETURN_NULL();

	PG_RETURN_TEXT_P(cstring_to_text_with_len(result.data, result.len));
}

/*
 * ora_format_error_stack - FORMAT_ERROR_STACK implementation
 *
 * Returns formatted error stack string in Oracle format.
 * Returns NULL if not in exception handler context.
 *
 * Oracle format example:
 *   ORA-06510: PL/SQL: unhandled user-defined exception
 *   ORA-06512: at "SCOTT.TEST_PROC", line 5
 *
 * The second line is only there if the error comes out of another routine.  If
 * it was raised in an exception handler, the error that this one was for
 * follows in the same form, and so on.
 */
Datum
ora_format_error_stack(PG_FUNCTION_ARGS)
{
	const char *text;
	const char *backtrace;
	bool		with_handler;
	StringInfoData result;

	/* Look up the PL/iSQL functions dynamically */
	lookup_plisql_functions();
	if (get_exception_fn == NULL)
	{
		/* plisql not loaded or function not found */
		PG_RETURN_NULL();
	}

	initStringInfo(&result);
	for (int i = 0; get_exception_fn(i, &text, &backtrace, &with_handler); i++)
	{
		appendStringInfo(&result, "%s\n", text);
		append_backtrace(&result, backtrace, with_handler);
	}

	/* Not in an exception handler */
	if (result.len == 0)
		PG_RETURN_NULL();

	PG_RETURN_TEXT_P(cstring_to_text_with_len(result.data, result.len));
}

/*
 * ora_format_call_stack - FORMAT_CALL_STACK implementation
 *
 * Returns formatted call stack string in Oracle format.
 * Returns NULL if not in any PL/iSQL function.
 *
 * Oracle format example:
 *   ----- PL/SQL Call Stack -----
 *     object      line  object
 *     handle    number  name
 *   0x7f8b0c0     5  procedure SCOTT.INNER_PROC
 *   0x7f8b0a0     3  procedure SCOTT.OUTER_PROC
 *   0x7f8b080     2  anonymous block
 */
Datum
ora_format_call_stack(PG_FUNCTION_ARGS)
{
	char *raw_stack;
	char *stack_copy;
	char *line;
	char *saveptr;
	StringInfoData result;
	int frame_count = 0;
	bool found_any = false;

	/* Look up the PL/iSQL functions dynamically */
	lookup_plisql_functions();
	if (get_call_stack_fn == NULL)
	{
		/* plisql not loaded or function not found */
		PG_RETURN_NULL();
	}

	/* Get the current call stack from PL/iSQL */
	raw_stack = get_call_stack_fn();

	/* If no call stack (not in any PL/iSQL function), return NULL */
	if (raw_stack == NULL)
		PG_RETURN_NULL();

	initStringInfo(&result);

	/* Add Oracle-style header */
	appendStringInfo(&result, "----- PL/SQL Call Stack -----\n");
	appendStringInfo(&result, "  object      line  object\n");
	appendStringInfo(&result, "  handle    number  name\n");

	/*
	 * Parse the raw stack returned by plisql_get_call_stack.
	 * Format from plisql: "handle\tlineno\tsignature" per line
	 *
	 * Skip the first frame which is the FORMAT_CALL_STACK package function.
	 */
	stack_copy = pstrdup(raw_stack);
	line = strtok_r(stack_copy, "\n", &saveptr);

	while (line != NULL)
	{
		char *handle_str;
		char *lineno_str;
		char *signature;
		char *tab1;
		char *tab2;
		char *func_cased;

		frame_count++;

		/* Skip the first frame (FORMAT_CALL_STACK itself) */
		if (frame_count == 1)
		{
			line = strtok_r(NULL, "\n", &saveptr);
			continue;
		}

		/* Parse: handle\tlineno\tsignature */
		tab1 = strchr(line, '\t');
		if (!tab1)
		{
			line = strtok_r(NULL, "\n", &saveptr);
			continue;
		}

		handle_str = pnstrdup(line, tab1 - line);
		tab2 = strchr(tab1 + 1, '\t');
		if (!tab2)
		{
			pfree(handle_str);
			line = strtok_r(NULL, "\n", &saveptr);
			continue;
		}

		lineno_str = pnstrdup(tab1 + 1, tab2 - tab1 - 1);
		signature = tab2 + 1;

		func_cased = apply_identifier_case_switch(signature);

		/* Format each stack frame */
		appendStringInfo(&result, "%s  %5s  function %s\n",
						 handle_str, lineno_str, func_cased);
		found_any = true;

		pfree(handle_str);
		pfree(lineno_str);
		pfree(func_cased);

		line = strtok_r(NULL, "\n", &saveptr);
	}

	pfree(stack_copy);
	pfree(raw_stack);

	/* If we only had the FORMAT_CALL_STACK frame, return NULL */
	if (!found_any)
	{
		pfree(result.data);
		PG_RETURN_NULL();
	}

	PG_RETURN_TEXT_P(cstring_to_text(result.data));
}

/* Hundredths of a second, as 32 bits that start with the lowest number again */
static int32
hundredths(int64 microseconds)
{
	return (int32) (uint32) (microseconds / 10000);
}

/*
 * DBMS_UTILITY.GET_TIME: only the difference of two values has a meaning
 */
Datum
ora_get_time(PG_FUNCTION_ARGS)
{
	instr_time	now;

	INSTR_TIME_SET_CURRENT(now);
	PG_RETURN_INT32(hundredths((int64) INSTR_TIME_GET_MICROSEC(now)));
}

/* DBMS_UTILITY.GET_CPU_TIME: the same for the processor time of this session */
Datum
ora_get_cpu_time(PG_FUNCTION_ARGS)
{
	struct rusage usage;

	getrusage(RUSAGE_SELF, &usage);
	PG_RETURN_INT32(hundredths(((int64) usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) * 1000000 +
							   usage.ru_utime.tv_usec + usage.ru_stime.tv_usec));
}

/* DBMS_UTILITY.GET_ENDIANNESS: 1 is big-endian and 2 little-endian */
Datum
ora_get_endianness(PG_FUNCTION_ARGS)
{
#ifdef WORDS_BIGENDIAN
	PG_RETURN_INT32(1);
#else
	PG_RETURN_INT32(2);
#endif
}

/*
 * DBMS_UTILITY.GET_HASH_VALUE: a number from base to base + hash_size - 1.  It is
 * another one than in Oracle, whose function isn't documented.
 */
Datum
ora_get_hash_value(PG_FUNCTION_ARGS)
{
	text	   *name = PG_GETARG_TEXT_PP(0);
	int64		base = DatumGetInt64(DirectFunctionCall1(numeric_int8, PG_GETARG_DATUM(1)));
	int64		size = DatumGetInt64(DirectFunctionCall1(numeric_int8, PG_GETARG_DATUM(2)));
	uint64		hash;

	if (size < 1 || size > PG_INT32_MAX || base < PG_INT32_MIN || base > PG_INT32_MAX)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("invalid argument of DBMS_UTILITY.GET_HASH_VALUE"),
				 errdetail("The size must be from 1 to %d.", PG_INT32_MAX)));
	hash = DatumGetUInt64(hash_any_extended((const unsigned char *) VARDATA_ANY(name),
											VARSIZE_ANY_EXHDR(name), 0));
	PG_RETURN_DATUM(NumericGetDatum(int64_to_numeric(base + (int64) (hash % (uint64) size))));
}

/* Skip an identifier, which can be in double quotes.  Returns NULL if there is none. */
static const char *
skip_identifier(const char *p)
{
	if (*p == '"')
	{
		const char *end = strchr(p + 1, '"');

		return end != NULL && end > p + 1 ? end + 1 : NULL;
	}
	if (!isalpha((unsigned char) *p) && !IS_HIGHBIT_SET(*p))
		return NULL;
	while (isalnum((unsigned char) *p) || IS_HIGHBIT_SET(*p) ||
		   *p == '_' || *p == '$' || *p == '#')
		p++;
	return p;
}

/*
 * DBMS_UTILITY.COMMA_TO_TABLE: the names of a list.  They can have several parts
 * and a database link, and keep the blanks around them.  Commas in double quotes
 * belong to a name.
 */
Datum
ora_comma_to_table(PG_FUNCTION_ARGS)
{
	char	   *list = PG_ARGISNULL(0) ? "" : text_to_cstring(PG_GETARG_TEXT_PP(0));
	const char *p = list;
	ArrayBuildState *state = NULL;

	for (;;)
	{
		const char *start = p;
		const char *end;

		while (isspace((unsigned char) *p))
			p++;
		for (;;)
		{
			end = skip_identifier(p);
			if (end == NULL || (*end != '.' && *end != '@'))
				break;
			p = end + 1;
		}
		if (end != NULL)
		{
			while (isspace((unsigned char) *end))
				end++;
		}
		if (end == NULL || (*end != ',' && *end != '\0'))
			ereport(ERROR,
					(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
					 errmsg("ORA-20001: comma-separated list invalid near %s", start)));
		state = accumArrayResult(state,
								 PointerGetDatum(cstring_to_text_with_len(start, end - start)),
								 false, TEXTOID, CurrentMemoryContext);
		if (*end == '\0')
			break;
		p = end + 1;
	}
	PG_RETURN_DATUM(makeArrayResult(state, CurrentMemoryContext));
}
