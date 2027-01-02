/*-------------------------------------------------------------------------
 *
 * parse_ora_condcomp.c
 *	  Conditional compilation of PL/iSQL, as in Oracle
 *
 * This works on the source text, before it is parsed:
 *
 *		$IF condition $THEN text $ELSIF condition $THEN text $ELSE text $END
 *		$ERROR message $END
 *		$$name
 *
 * The directives and the text that is not selected are replaced by blanks, so
 * that the offsets and line numbers of the rest stay the same.  Only $$name
 * is replaced by a literal, which can be longer.
 *
 * The source is kept as it is in the catalogs, and processed each time it is
 * compiled.  The SQL parser does the same with the statement that creates the
 * unit, because it has to find the end of the unit.
 *
 * Conditions are static expressions: they consist of literals, $$name and the
 * constants of packages.  They are evaluated here without running any code.
 *
 * Portions Copyright (c) 2026, IvorySQL Global Development Team
 *
 * IDENTIFICATION
 *	  src/backend/parser/parse_ora_condcomp.c
 *
 *-------------------------------------------------------------------------
 */
#include "postgres.h"

#include "catalog/namespace.h"
#include "common/int.h"
#include "lib/stringinfo.h"
#include "mb/pg_wchar.h"
#include "miscadmin.h"
#include "nodes/value.h"
#include "parser/parse_ora_condcomp.h"
#include "parser/scansup.h"
#include "utils/builtins.h"
#include "utils/guc.h"
#include "utils/ora_compatible.h"

/* What DBMS_DB_VERSION says, the same as V$VERSION */
#define ORA_DB_VERSION	19
#define ORA_DB_RELEASE	0

typedef enum CondTokenType
{
	TOKEN_EOF,
	TOKEN_OTHER,				/* anything without a meaning here */
	TOKEN_DIRECTIVE,			/* $IF and so on */
	TOKEN_INQUIRY,				/* $$name */
	TOKEN_IDENT,
	TOKEN_QUOTED_IDENT,
	TOKEN_NUMBER,
	TOKEN_STRING,				/* '...' */
	TOKEN_OPERATOR
} CondTokenType;

typedef struct CondToken
{
	CondTokenType type;
	int			start;
	int			end;
} CondToken;

/* Reads tokens from the source, or from the expression of a constant */
typedef struct CondReader
{
	OraCondComp *cc;
	const char *text;
	int			pos;
	bool		in_condition;
	CondToken	token;			/* the current one, if in a condition */
	void	   *scope;			/* see constant_expr */
	int			location;		/* of the constant, or -1 in the source */
} CondReader;

typedef enum CondValueType
{
	VALUE_NULL,
	VALUE_UNKNOWN,				/* only with offsets_only */
	VALUE_BOOLEAN,
	VALUE_INTEGER,
	VALUE_STRING
} CondValueType;

typedef struct CondValue
{
	CondValueType type;
	bool		boolean;
	int32		integer;
	char	   *string;
} CondValue;

/* A $IF whose $END has not been found yet */
typedef struct CondLevel
{
	int			location;
	bool		outer_selected; /* is the text around it selected? */
	bool		found;			/* has a branch been selected? */
	bool		selected;		/* is the current branch? */
	bool		has_else;
	struct CondLevel *outer;
} CondLevel;

static const char *const known_inquiries[] = {
	"nls_length_semantics", "permit_92_wrap_format", "plscope_settings",
	"plsql_ccflags", "plsql_code_type", "plsql_debug", "plsql_line",
	"plsql_optimize_level", "plsql_unit", "plsql_unit_owner",
	"plsql_unit_type", "plsql_warnings"
};

/* The VER_LE_... constants of DBMS_DB_VERSION that are false */
static const char *const older_versions[] = {
	"9", "9_1", "9_2", "10", "10_1", "10_2", "11", "11_1", "11_2",
	"12", "12_1", "12_2", "18"
};

static CondValue eval_or(CondReader *reader);

static bool
is_ident_start(char c)
{
	return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '_' ||
		IS_HIGHBIT_SET(c);
}

static bool
is_digit(char c)
{
	return c >= '0' && c <= '9';
}

static bool
is_known_inquiry(const char *name, int len)
{
	for (int i = 0; i < lengthof(known_inquiries); i++)
	{
		if (strlen(known_inquiries[i]) == len &&
			pg_strncasecmp(known_inquiries[i], name, len) == 0)
			return true;
	}
	return false;
}

/* Get the length of the word at s, without $ and #, which names can have. */
static int
word_length(const char *s)
{
	int			len = 0;

	if (is_ident_start(s[0]))
	{
		while (is_ident_start(s[len]) || is_digit(s[len]))
			len++;
	}
	return len;
}

static bool
token_is(const CondReader *reader, CondTokenType type, const char *word)
{
	const CondToken *token = &reader->token;

	return token->type == type &&
		token->end - token->start == strlen(word) &&
		pg_strncasecmp(reader->text + token->start, word, strlen(word)) == 0;
}

/*
 * Could the source contain something to process?  This is meant to be fast,
 * because it is called for each statement.
 */
bool
OraHasConditionalText(const char *source)
{
	for (const char *s = strchr(source, '$'); s != NULL; s = strchr(s + 1, '$'))
	{
		int			len = word_length(s + 1);

		if ((len == 2 && pg_strncasecmp(s + 1, "if", 2) == 0) ||
			(len == 5 && pg_strncasecmp(s + 1, "error", 5) == 0))
			return true;
		if (s[1] == '$' && is_known_inquiry(s + 2, word_length(s + 2)))
			return true;
	}
	return false;
}

/*
 * Get the offset in the source for an offset in the result.
 */
int
OraCondSourceOffset(const OraCondShift *shifts, int nshifts, int location)
{
	for (int i = nshifts - 1; i >= 0; i--)
	{
		if (location >= shifts[i].end)
			return location - shifts[i].end + shifts[i].source_end;
		if (location >= shifts[i].start)
			return shifts[i].source_start;
	}
	return location;
}

static int
error_position(CondReader *reader, int location)
{
	if (reader->location >= 0)
		location = reader->location;
	reader->cc->error_position(location, reader->cc->error_arg);
	return 0;
}

/*
 * Find the end of a string whose opening quote is at pos.
 */
static int
skip_quoted(const char *text, int pos, char quote, bool backslash)
{
	for (pos++; text[pos] != '\0'; pos++)
	{
		if (backslash && text[pos] == '\\' && text[pos + 1] != '\0')
			pos++;
		else if (text[pos] == quote)
		{
			if (text[pos + 1] != quote)
				return pos + 1;
			pos++;
		}
	}
	return pos;
}

/*
 * Find the end of q'[...]', where pos is that of the quote.
 */
static int
skip_q_quoted(const char *text, int pos)
{
	const char *open = text + pos + 1;
	int			len = (*open == '\0') ? 0 : pg_mblen_cstr(open);
	const char *close = open;

	switch (*open)
	{
		case '(':
			close = ")";
			break;
		case '[':
			close = "]";
			break;
		case '{':
			close = "}";
			break;
		case '<':
			close = ">";
			break;
	}

	for (pos += 1 + len; text[pos] != '\0'; pos++)
	{
		if (strncmp(text + pos, close, len) == 0 && text[pos + len] == '\'')
			return pos + len + 1;
	}
	return pos;
}

/*
 * Read the next token.  This must divide the text in the same way as
 * ora_scan.l, but it only has to get those tokens right that matter here.
 * Text with errors is left to the scanner, unless it is not selected.
 */
static void
next_token(CondReader *reader)
{
	const char *text = reader->text;
	CondToken  *token = &reader->token;
	int			pos = reader->pos;
	int			len;
	char		c;

	/* white space and comments */
	for (;;)
	{
		if (scanner_isspace(text[pos]))
			pos++;
		else if (text[pos] == '-' && text[pos + 1] == '-')
			pos += strcspn(text + pos, "\n\r");
		else if (text[pos] == '/' && text[pos + 1] == '*')
		{
			const char *end = strstr(text + pos + 2, "*/");

			pos = end ? end + 2 - text : pos + strlen(text + pos);
		}
		else
			break;
	}

	token->start = pos;
	token->type = TOKEN_OTHER;
	c = text[pos];

	if (c == '\0')
		token->type = TOKEN_EOF;
	else if (c == '\'')
	{
		pos = skip_quoted(text, pos, c, false);
		token->type = TOKEN_STRING;
	}
	else if (c == '"')
	{
		pos = skip_quoted(text, pos, c, false);
		token->type = TOKEN_QUOTED_IDENT;
	}
	else if (c == '$' && text[pos + 1] == '$' &&
			 (len = word_length(text + pos + 2)) > 0 &&
			 (reader->in_condition ||
			  (is_known_inquiry(text + pos + 2, len) &&
			   text[pos + 2 + len] != '$')))
	{
		pos += 2 + len;
		token->type = TOKEN_INQUIRY;
	}
	else if (c == '$')
	{
		len = word_length(text + pos + 1);
		if (text[pos + 1 + len] == '$' && !reader->in_condition)
		{
			/* a dollar-quoted string */
			char	   *quote = pnstrdup(text + pos, len + 2);
			const char *end = strstr(text + pos + len + 2, quote);

			pos = end ? end + len + 2 - text : pos + strlen(text + pos);
			pfree(quote);
		}
		else
		{
			static const char *const directives[] = {
				"if", "then", "elsif", "else", "end", "error"
			};

			for (int i = 0; i < lengthof(directives); i++)
			{
				if (len == strlen(directives[i]) &&
					pg_strncasecmp(text + pos + 1, directives[i], len) == 0)
					token->type = TOKEN_DIRECTIVE;
			}
			pos += 1 + len;
		}
	}
	else if (is_ident_start(c))
	{
		if (text[pos + 1] == '\'' && strchr("eE", c))
			pos = skip_quoted(text, pos + 1, '\'', true);
		else if (text[pos + 1] == '\'' && strchr("qQ", c) &&
				 !scanner_isspace(text[pos + 2]))
			pos = skip_q_quoted(text, pos + 1);
		else
		{
			while (is_ident_start(text[pos]) || is_digit(text[pos]) ||
				   text[pos] == '$' || text[pos] == '#')
				pos++;
			token->type = TOKEN_IDENT;
		}
	}
	else if (is_digit(c))
	{
		while (is_digit(text[pos]) || is_ident_start(text[pos]))
			pos++;
		token->type = TOKEN_NUMBER;
	}
	else
	{
		static const char *const operators[] = {
			"<>", "!=", "~=", "^=", "<=", ">=", "||"
		};

		for (int i = 0; i < lengthof(operators); i++)
		{
			if (strncmp(text + pos, operators[i], 2) == 0)
				pos++;
		}
		pos++;
		token->type = TOKEN_OPERATOR;
	}

	token->end = pos;
	reader->pos = pos;
}

static pg_noreturn void
condition_syntax_error(CondReader *reader)
{
	const CondToken *token = &reader->token;

	if (token->type == TOKEN_EOF)
		ereport(ERROR,
				(errcode(ERRCODE_SYNTAX_ERROR),
				 errmsg("static expression ends unexpectedly"),
				 error_position(reader, token->start)));
	ereport(ERROR,
			(errcode(ERRCODE_SYNTAX_ERROR),
			 errmsg("syntax error in static expression at or near \"%.*s\"",
					pg_mbcliplen(reader->text + token->start,
								 token->end - token->start, 60),
					reader->text + token->start),
			 errdetail("Conditional compilation supports only literals, inquiry directives, constants of packages, and simple operators."),
			 error_position(reader, token->start)));
}

static bool
accept_token(CondReader *reader, CondTokenType type, const char *word)
{
	if (!token_is(reader, type, word))
		return false;
	next_token(reader);
	return true;
}

static void
expect_token(CondReader *reader, CondTokenType type, const char *word)
{
	if (!accept_token(reader, type, word))
		condition_syntax_error(reader);
}

static void
check_type(CondReader *reader, CondValue value, CondValueType type, int location)
{
	if (value.type != type && value.type != VALUE_NULL &&
		value.type != VALUE_UNKNOWN)
		ereport(ERROR,
				(errcode(ERRCODE_DATATYPE_MISMATCH),
				 errmsg("static expression has the wrong type"),
				 type == VALUE_BOOLEAN ?
				 errdetail("A value of type BOOLEAN is expected.") :
				 type == VALUE_INTEGER ?
				 errdetail("A value of type PLS_INTEGER is expected.") :
				 errdetail("A value of type VARCHAR2 is expected."),
				 error_position(reader, location)));
}

static CondValue
make_boolean(bool value)
{
	return (CondValue) {.type = VALUE_BOOLEAN,.boolean = value};
}

static CondValue
make_integer(int32 value)
{
	return (CondValue) {.type = VALUE_INTEGER,.integer = value};
}

/* As everywhere in Oracle, the empty string is NULL. */
static CondValue
make_string(char *value)
{
	if (value == NULL || value[0] == '\0')
		return (CondValue) {.type = VALUE_NULL};
	return (CondValue) {.type = VALUE_STRING,.string = value};
}

/* Combine the types of the operands of an operator that isn't AND or OR. */
static CondValueType
operand_type(CondValue left, CondValue right)
{
	if (left.type == VALUE_UNKNOWN || right.type == VALUE_UNKNOWN)
		return VALUE_UNKNOWN;
	if (left.type == VALUE_NULL || right.type == VALUE_NULL)
		return VALUE_NULL;
	return left.type;
}

/*
 * Get the value of $$name.  Names that are not known have no value, as in
 * Oracle if PLSQL_CCFLAGS does not define them.
 */
static CondValue
get_inquiry(CondReader *reader)
{
	OraCondComp *cc = reader->cc;
	const char *name = reader->text + reader->token.start + 2;
	int			len = reader->token.end - reader->token.start - 2;

#define INQUIRY_IS(s) (len == strlen(s) && pg_strncasecmp(name, s, len) == 0)
	if (INQUIRY_IS("plsql_optimize_level"))
		return make_integer(2);
	if (INQUIRY_IS("plsql_code_type"))
		return make_string("INTERPRETED");
	if (INQUIRY_IS("plsql_debug"))
		return make_boolean(false);
	if (INQUIRY_IS("nls_length_semantics"))
		return make_string(nls_length_semantics == NLS_LENGTH_CHAR ?
						   "CHAR" : "BYTE");

	if (INQUIRY_IS("plsql_line") || INQUIRY_IS("plsql_unit") ||
		INQUIRY_IS("plsql_unit_owner") || INQUIRY_IS("plsql_unit_type"))
	{
		if (cc->offsets_only)
			return (CondValue) {.type = VALUE_UNKNOWN};
		if (INQUIRY_IS("plsql_unit"))
			return make_string(unconstify(char *, cc->unit_name));
		if (INQUIRY_IS("plsql_unit_owner"))
			return make_string(unconstify(char *, cc->unit_owner));
		if (INQUIRY_IS("plsql_unit_type"))
			return make_string(unconstify(char *, cc->unit_type));
		else
		{
			int			end = reader->location >= 0 ? reader->location :
				reader->token.start;
			int			line = 1;

			for (int i = 0; i < end; i++)
			{
				if (cc->source[i] == '\n')
					line++;
			}
			return make_integer(line);
		}
	}
#undef INQUIRY_IS

	return (CondValue) {.type = VALUE_NULL};
}

/*
 * Get the value of a constant of DBMS_DB_VERSION.  Returns false if it is
 * not one of them.
 */
static bool
get_version_constant(List *names, CondValue *value)
{
	const char *name = strVal(llast(names));

	if (list_length(names) == 3 && strcmp(strVal(linitial(names)), "sys") == 0)
		names = list_copy_tail(names, 1);
	if (list_length(names) != 2 ||
		strcmp(strVal(linitial(names)), "dbms_db_version") != 0)
		return false;

	if (strcmp(name, "version") == 0)
		*value = make_integer(ORA_DB_VERSION);
	else if (strcmp(name, "release") == 0)
		*value = make_integer(ORA_DB_RELEASE);
	else if (strcmp(name, "ver_le_" CppAsString2(ORA_DB_VERSION)) == 0)
		*value = make_boolean(true);
	else if (strncmp(name, "ver_le_", 7) == 0)
	{
		for (int i = 0; i < lengthof(older_versions); i++)
		{
			if (strcmp(name + 7, older_versions[i]) == 0)
			{
				*value = make_boolean(false);
				return true;
			}
		}
		return false;
	}
	else
		return false;

	return true;
}

/*
 * Get the name that a quoted identifier stands for, see ora_scan.l.
 */
static char *
quoted_identifier(const char *name, int len)
{
	if (enable_case_switch && !identifier_case_from_pg_dump)
	{
		if (identifier_case_switch == LOWERCASE && identifier_is_upper(name, len))
			return downcase_identifier(name, len, true, true);
		if (identifier_case_switch == INTERCHANGE)
			return identifier_case_transform(name, len);
	}
	return pnstrdup(name, len);
}

/*
 * Get the value of a constant, whose name begins with the current token.
 */
static CondValue
eval_constant(CondReader *reader)
{
	OraCondComp *cc = reader->cc;
	int			location = reader->token.start;
	List	   *names = NIL;
	CondValue	value;
	CondReader	expr = {0};

	for (;;)
	{
		const CondToken *token = &reader->token;
		const char *name = reader->text + token->start;
		int			len = token->end - token->start;

		if (token->type == TOKEN_IDENT)
			names = lappend(names,
							makeString(downcase_truncate_identifier(name, len, true)));
		else if (token->type == TOKEN_QUOTED_IDENT && len > 2)
			names = lappend(names,
							makeString(quoted_identifier(name + 1, len - 2)));
		else
			condition_syntax_error(reader);
		next_token(reader);
		if (!accept_token(reader, TOKEN_OPERATOR, "."))
			break;
	}

	if (get_version_constant(names, &value))
		return value;
	if (cc->offsets_only)
		return (CondValue) {.type = VALUE_UNKNOWN};

	check_stack_depth();
	expr.cc = cc;
	expr.scope = reader->scope;
	expr.in_condition = true;
	expr.location = reader->location >= 0 ? reader->location : location;
	expr.text = cc->constant_expr(names, &expr.scope);
	if (expr.text == NULL)
		ereport(ERROR,
				(errcode(ERRCODE_UNDEFINED_OBJECT),
				 errmsg("\"%s\" is not a constant of a package",
						NameListToString(names)),
				 errhint("Conditional compilation can use constants that the specification of a package declares, as package_name.constant_name."),
				 error_position(reader, location)));

	next_token(&expr);
	value = eval_or(&expr);
	if (expr.token.type != TOKEN_EOF)
		condition_syntax_error(&expr);
	return value;
}

static CondValue
eval_primary(CondReader *reader)
{
	CondToken	token = reader->token;
	CondValue	value;

	switch (token.type)
	{
		case TOKEN_INQUIRY:
			value = get_inquiry(reader);
			next_token(reader);
			return value;

		case TOKEN_NUMBER:
			{
				char	   *number = pnstrdup(reader->text + token.start,
											  token.end - token.start);

				if (strspn(number, "0123456789") != strlen(number) ||
					reader->text[token.end] == '.')
					condition_syntax_error(reader);
				value = make_integer(pg_strtoint32(number));
				next_token(reader);
				return value;
			}

		case TOKEN_STRING:
			{
				StringInfoData buf;

				initStringInfo(&buf);
				for (int i = token.start + 1; i < token.end - 1; i++)
				{
					appendStringInfoChar(&buf, reader->text[i]);
					if (reader->text[i] == '\'')
						i++;	/* it is doubled */
				}
				next_token(reader);
				return make_string(buf.data);
			}

		case TOKEN_IDENT:
			if (accept_token(reader, TOKEN_IDENT, "true"))
				return make_boolean(true);
			if (accept_token(reader, TOKEN_IDENT, "false"))
				return make_boolean(false);
			if (accept_token(reader, TOKEN_IDENT, "null"))
				return (CondValue) {.type = VALUE_NULL};
			if (accept_token(reader, TOKEN_IDENT, "to_char"))
			{
				expect_token(reader, TOKEN_OPERATOR, "(");
				value = eval_or(reader);
				check_type(reader, value, VALUE_INTEGER, token.start);
				expect_token(reader, TOKEN_OPERATOR, ")");
				if (value.type == VALUE_INTEGER)
					return make_string(psprintf("%d", value.integer));
				return value;
			}
			return eval_constant(reader);

		case TOKEN_QUOTED_IDENT:
			return eval_constant(reader);

		default:
			expect_token(reader, TOKEN_OPERATOR, "(");
			value = eval_or(reader);
			expect_token(reader, TOKEN_OPERATOR, ")");
			return value;
	}
}

/* Calculate with integers, in the range of PLS_INTEGER. */
static CondValue
calculate(CondReader *reader, char op, CondValue left, CondValue right,
		  int location)
{
	CondValueType type = operand_type(left, right);
	int32		result = 0;
	bool		overflow = false;

	check_type(reader, left, VALUE_INTEGER, location);
	check_type(reader, right, VALUE_INTEGER, location);
	if (type != VALUE_INTEGER)
		return (CondValue) {.type = type};

	switch (op)
	{
		case '+':
			overflow = pg_add_s32_overflow(left.integer, right.integer, &result);
			break;
		case '-':
			overflow = pg_sub_s32_overflow(left.integer, right.integer, &result);
			break;
		case '*':
			overflow = pg_mul_s32_overflow(left.integer, right.integer, &result);
			break;
	}
	if (overflow)
		ereport(ERROR,
				(errcode(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE),
				 errmsg("integer out of range"),
				 error_position(reader, location)));
	return make_integer(result);
}

static CondValue
eval_factor(CondReader *reader)
{
	int			location = reader->token.start;

	if (accept_token(reader, TOKEN_OPERATOR, "-"))
		return calculate(reader, '-', make_integer(0), eval_factor(reader),
						 location);
	if (accept_token(reader, TOKEN_OPERATOR, "+"))
		return calculate(reader, '+', make_integer(0), eval_factor(reader),
						 location);
	return eval_primary(reader);
}

static CondValue
eval_term(CondReader *reader)
{
	CondValue	value = eval_factor(reader);

	for (;;)
	{
		int			location = reader->token.start;

		if (!accept_token(reader, TOKEN_OPERATOR, "*"))
			return value;
		value = calculate(reader, '*', value, eval_factor(reader), location);
	}
}

static CondValue
eval_sum(CondReader *reader)
{
	CondValue	value = eval_term(reader);

	for (;;)
	{
		int			location = reader->token.start;

		if (accept_token(reader, TOKEN_OPERATOR, "+"))
			value = calculate(reader, '+', value, eval_term(reader), location);
		else if (accept_token(reader, TOKEN_OPERATOR, "-"))
			value = calculate(reader, '-', value, eval_term(reader), location);
		else if (accept_token(reader, TOKEN_OPERATOR, "||"))
		{
			CondValue	right = eval_term(reader);

			if (value.type == VALUE_INTEGER)
				value = make_string(psprintf("%d", value.integer));
			if (right.type == VALUE_INTEGER)
				right = make_string(psprintf("%d", right.integer));
			check_type(reader, value, VALUE_STRING, location);
			check_type(reader, right, VALUE_STRING, location);
			if (operand_type(value, right) == VALUE_UNKNOWN)
				value.type = VALUE_UNKNOWN;
			else
				value = make_string(psprintf("%s%s",
											 value.string ? value.string : "",
											 right.string ? right.string : ""));
		}
		else
			return value;
	}
}

static CondValue
eval_comparison(CondReader *reader)
{
	static const struct
	{
		const char *name;
		bool		less,
					equal,
					greater;
	}			operators[] = {
		{"=", false, true, false},
		{"<>", true, false, true},
		{"!=", true, false, true},
		{"~=", true, false, true},
		{"^=", true, false, true},
		{"<", true, false, false},
		{"<=", true, true, false},
		{">", false, false, true},
		{">=", false, true, true}
	};
	CondValue	left = eval_sum(reader);
	int			location = reader->token.start;

	if (accept_token(reader, TOKEN_IDENT, "is"))
	{
		bool		negate = accept_token(reader, TOKEN_IDENT, "not");

		expect_token(reader, TOKEN_IDENT, "null");
		if (left.type == VALUE_UNKNOWN)
			return left;
		return make_boolean((left.type == VALUE_NULL) != negate);
	}

	for (int i = 0; i < lengthof(operators); i++)
	{
		if (accept_token(reader, TOKEN_OPERATOR, operators[i].name))
		{
			CondValue	right = eval_sum(reader);
			CondValueType type = operand_type(left, right);
			int			cmp = 0;

			if (type == VALUE_UNKNOWN || type == VALUE_NULL)
				return (CondValue) {.type = type};
			check_type(reader, right, type, location);
			if (type == VALUE_INTEGER)
				cmp = pg_cmp_s32(left.integer, right.integer);
			else if (type == VALUE_BOOLEAN)
				cmp = (int) left.boolean - (int) right.boolean;
			else
				cmp = strcmp(left.string, right.string);
			return make_boolean(cmp < 0 ? operators[i].less :
								cmp > 0 ? operators[i].greater :
								operators[i].equal);
		}
	}

	return left;
}

static CondValue
eval_not(CondReader *reader)
{
	int			location = reader->token.start;
	CondValue	value;

	if (!accept_token(reader, TOKEN_IDENT, "not"))
		return eval_comparison(reader);

	value = eval_not(reader);
	check_type(reader, value, VALUE_BOOLEAN, location);
	value.boolean = !value.boolean;
	return value;
}

/*
 * AND and OR: if an operand has the value "decisive", so has the result.
 */
static CondValue
combine(CondReader *reader, bool decisive, CondValue left, CondValue right,
		int location)
{
	check_type(reader, left, VALUE_BOOLEAN, location);
	check_type(reader, right, VALUE_BOOLEAN, location);

	if ((left.type == VALUE_BOOLEAN && left.boolean == decisive) ||
		(right.type == VALUE_BOOLEAN && right.boolean == decisive))
		return make_boolean(decisive);
	if (operand_type(left, right) != VALUE_BOOLEAN)
		return (CondValue) {.type = operand_type(left, right)};
	return make_boolean(!decisive);
}

static CondValue
eval_and(CondReader *reader)
{
	CondValue	value = eval_not(reader);

	for (;;)
	{
		int			location = reader->token.start;

		if (!accept_token(reader, TOKEN_IDENT, "and"))
			return value;
		value = combine(reader, false, value, eval_not(reader), location);
	}
}

static CondValue
eval_or(CondReader *reader)
{
	CondValue	value = eval_and(reader);

	for (;;)
	{
		int			location = reader->token.start;

		if (!accept_token(reader, TOKEN_IDENT, "or"))
			return value;
		value = combine(reader, true, value, eval_and(reader), location);
	}
}

/*
 * Read an expression of the given type, and the directive after it.  If it is
 * in text that isn't selected, then it isn't evaluated, and can be anything.
 */
static CondValue
read_expression(CondReader *reader, CondValueType type, const char *end,
				bool selected)
{
	CondValue	value = {.type = VALUE_NULL};
	int			location;

	reader->in_condition = true;
	next_token(reader);
	location = reader->token.start;
	if (selected)
	{
		value = eval_or(reader);
		check_type(reader, value, type, location);
		if (!token_is(reader, TOKEN_DIRECTIVE, end))
			condition_syntax_error(reader);
	}
	else
	{
		while (!token_is(reader, TOKEN_DIRECTIVE, end))
		{
			if (reader->token.type == TOKEN_EOF ||
				reader->token.type == TOKEN_DIRECTIVE)
				condition_syntax_error(reader);
			next_token(reader);
		}
	}
	reader->in_condition = false;

	return value;
}

/* Replace a part of the source by blanks, but keep the line breaks. */
static void
append_blanks(StringInfo result, const char *text, int start, int end)
{
	for (int i = start; i < end; i++)
		appendStringInfoChar(result,
							 text[i] == '\n' || text[i] == '\r' ? text[i] : ' ');
}

/*
 * Replace $$name by a literal.
 */
static void
append_inquiry(CondReader *reader, StringInfo result)
{
	OraCondComp *cc = reader->cc;
	CondToken  *token = &reader->token;
	int			start = result->len;
	int			len = token->end - token->start;
	CondValue	value;

	if (cc->offsets_only)
	{
		/* anything that is an expression */
		appendStringInfoString(result, "__");
		appendBinaryStringInfo(result, reader->text + token->start + 2, len - 2);
		return;
	}

	value = get_inquiry(reader);
	switch (value.type)
	{
		case VALUE_BOOLEAN:
			appendStringInfoString(result, value.boolean ? "TRUE" : "FALSE");
			break;
		case VALUE_INTEGER:
			appendStringInfo(result, "%d", value.integer);
			break;
		case VALUE_STRING:
			appendStringInfoString(result, quote_literal_cstr(value.string));
			break;
		default:
			appendStringInfoString(result, "NULL");
	}

	if (result->len - start <= len)
		appendStringInfoSpaces(result, len - (result->len - start));
	else
	{
		OraCondShift shift = {start, result->len, token->start, token->end};

		if (cc->nshifts == 0)
			cc->shifts = palloc_array(OraCondShift, 1);
		else
			cc->shifts = repalloc_array(cc->shifts, OraCondShift,
										cc->nshifts + 1);
		cc->shifts[cc->nshifts++] = shift;
	}
}

/*
 * Process the directives in cc->source, and set the results in cc.
 */
void
OraConditionalCompile(OraCondComp *cc)
{
	CondReader	reader = {.cc = cc,.text = cc->source,.location = -1};
	CondToken  *token = &reader.token;
	CondLevel  *level = NULL;
	bool		selected = true;
	int			done = 0;		/* how much of the source is in the result */
	StringInfoData result;

	initStringInfo(&result);
	cc->shifts = NULL;
	cc->nshifts = 0;
	cc->unknown = NIL;

	for (;;)
	{
		CondValue	value;
		int			start;

		next_token(&reader);
		start = token->start;
		if (token->type != TOKEN_EOF && token->type != TOKEN_DIRECTIVE &&
			token->type != TOKEN_INQUIRY)
			continue;

		/* everything up to this token */
		if (selected)
			appendBinaryStringInfo(&result, cc->source + done, start - done);
		else
			append_blanks(&result, cc->source, done, start);
		done = start;

		if (token->type == TOKEN_EOF)
			break;

		if (token->type == TOKEN_INQUIRY)
		{
			if (selected)
			{
				append_inquiry(&reader, &result);
				done = reader.pos;
			}
			continue;
		}

		if (token_is(&reader, TOKEN_DIRECTIVE, "$error"))
		{
			value = read_expression(&reader, VALUE_STRING, "$end", selected);
			if (selected && !cc->offsets_only)
				ereport(ERROR,
						(errcode(ERRCODE_SYNTAX_ERROR),
						 errmsg("$ERROR: %s",
								value.type == VALUE_STRING ? value.string : ""),
						 error_position(&reader, start)));
		}
		else if (token_is(&reader, TOKEN_DIRECTIVE, "$if"))
		{
			CondLevel  *inner = palloc0_object(CondLevel);

			inner->location = start;
			inner->outer_selected = selected;
			inner->outer = level;
			level = inner;
		}
		else if (level == NULL || token_is(&reader, TOKEN_DIRECTIVE, "$then") ||
				 (level->has_else && !token_is(&reader, TOKEN_DIRECTIVE, "$end")))
			ereport(ERROR,
					(errcode(ERRCODE_SYNTAX_ERROR),
					 errmsg("syntax error at or near \"%.*s\"",
							token->end - start, cc->source + start),
					 error_position(&reader, start)));

		if (token_is(&reader, TOKEN_DIRECTIVE, "$if") ||
			token_is(&reader, TOKEN_DIRECTIVE, "$elsif"))
		{
			bool		evaluate = level->outer_selected && !level->found;

			value = read_expression(&reader, VALUE_BOOLEAN, "$then", evaluate);
			if (value.type == VALUE_UNKNOWN)
				cc->unknown = lappend_int(cc->unknown, start);

			/*
			 * If the value is unknown, take the first branch.  Each of them
			 * should be as good as the others for finding the end.
			 */
			level->selected = (value.type == VALUE_UNKNOWN ||
							   (value.type == VALUE_BOOLEAN && value.boolean));
			level->found |= level->selected;
			selected = level->selected;
		}
		else if (token_is(&reader, TOKEN_DIRECTIVE, "$else"))
		{
			level->has_else = true;
			selected = level->outer_selected && !level->found;
		}
		else if (level != NULL && start == token->start)
		{
			/* $END of $IF; that of $ERROR is not where we started */
			selected = level->outer_selected;
			level = level->outer;
		}

		append_blanks(&result, cc->source, done, reader.pos);
		done = reader.pos;
	}

	if (level != NULL)
		ereport(ERROR,
				(errcode(ERRCODE_SYNTAX_ERROR),
				 errmsg("$IF has no $END"),
				 error_position(&reader, level->location)));

	cc->result = result.data;
}
