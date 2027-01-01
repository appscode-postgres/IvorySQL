/*-------------------------------------------------------------------------
 *
 * pl_goto.c
 *	  Labels of statements, and GOTO
 *
 * GOTO can only lead to a statement of a list that contains the GOTO itself,
 * directly or in a statement of the list.  So at run time it is a return code
 * that statements pass on to the one around them, until the list with the
 * target is found.  Where the target is can only be decided when the whole
 * routine is parsed, because the label can come later.
 *
 * Portions Copyright (c) 2026-2027, IvorySQL Global Development Team
 *
 * IDENTIFICATION
 *	  src/pl/plisql/src/pl_goto.c
 *
 *-------------------------------------------------------------------------
 */
#include "postgres.h"

#include "plisql.h"

/* The lists of statements that we are in, innermost first */
typedef struct StmtScope
{
	struct StmtScope *outer;
	List	   *stmts;
	PLiSQL_stmt_block *routine;
}			StmtScope;

static void resolve_list(List *stmts, StmtScope * outer,
						 PLiSQL_stmt_block * routine, yyscan_t yyscanner);

/*
 * The lists of statements in a statement, as a list of lists.
 */
static List *
inner_lists(PLiSQL_stmt * stmt)
{
	List	   *result = NIL;

	switch (stmt->cmd_type)
	{
		case PLISQL_STMT_BLOCK:
			{
				PLiSQL_stmt_block *block = (PLiSQL_stmt_block *) stmt;

				result = list_make1(block->body);
				if (block->exceptions != NULL)
				{
					foreach_ptr(PLiSQL_exception, exc, block->exceptions->exc_list)
						result = lappend(result, exc->action);
				}
				break;
			}
		case PLISQL_STMT_IF:
			{
				PLiSQL_stmt_if *ifstmt = (PLiSQL_stmt_if *) stmt;

				result = list_make2(ifstmt->then_body, ifstmt->else_body);
				foreach_ptr(PLiSQL_if_elsif, elif, ifstmt->elsif_list)
					result = lappend(result, elif->stmts);
				break;
			}
		case PLISQL_STMT_CASE:
			{
				PLiSQL_stmt_case *casestmt = (PLiSQL_stmt_case *) stmt;

				result = list_make1(casestmt->else_stmts);
				foreach_ptr(PLiSQL_case_when, when, casestmt->case_when_list)
					result = lappend(result, when->stmts);
				break;
			}
		case PLISQL_STMT_LOOP:
			return list_make1(((PLiSQL_stmt_loop *) stmt)->body);
		case PLISQL_STMT_WHILE:
			return list_make1(((PLiSQL_stmt_while *) stmt)->body);
		case PLISQL_STMT_FORI:
			return list_make1(((PLiSQL_stmt_fori *) stmt)->body);
		case PLISQL_STMT_FORS:
			return list_make1(((PLiSQL_stmt_fors *) stmt)->body);
		case PLISQL_STMT_FORC:
			return list_make1(((PLiSQL_stmt_forc *) stmt)->body);
		case PLISQL_STMT_DYNFORS:
			return list_make1(((PLiSQL_stmt_dynfors *) stmt)->body);
		case PLISQL_STMT_FOREACH_A:
			return list_make1(((PLiSQL_stmt_foreach_a *) stmt)->body);
		default:
			break;
	}

	return result;
}

/*
 * Does a statement have this label?  It can have several ones.
 */
static bool
has_label(PLiSQL_stmt * stmt, const char *label)
{
	const char *own = NULL;

	while (stmt->cmd_type == PLISQL_STMT_LABEL)
	{
		PLiSQL_stmt_label *labelstmt = (PLiSQL_stmt_label *) stmt;

		if (strcmp(labelstmt->label, label) == 0)
			return true;
		if (labelstmt->body == NIL)
			return false;
		stmt = (PLiSQL_stmt *) linitial(labelstmt->body);
	}

	switch (stmt->cmd_type)
	{
		case PLISQL_STMT_BLOCK:
			own = ((PLiSQL_stmt_block *) stmt)->label;
			break;
		case PLISQL_STMT_LOOP:
			own = ((PLiSQL_stmt_loop *) stmt)->label;
			break;
		case PLISQL_STMT_WHILE:
			own = ((PLiSQL_stmt_while *) stmt)->label;
			break;
		case PLISQL_STMT_FORI:
			own = ((PLiSQL_stmt_fori *) stmt)->label;
			break;
		case PLISQL_STMT_FORS:
			own = ((PLiSQL_stmt_fors *) stmt)->label;
			break;
		case PLISQL_STMT_FORC:
			own = ((PLiSQL_stmt_forc *) stmt)->label;
			break;
		case PLISQL_STMT_DYNFORS:
			own = ((PLiSQL_stmt_dynfors *) stmt)->label;
			break;
		case PLISQL_STMT_FOREACH_A:
			own = ((PLiSQL_stmt_foreach_a *) stmt)->label;
			break;
		default:
			break;
	}

	return own != NULL && strcmp(own, label) == 0;
}

/*
 * The statement without its labels, or NULL if that is the statement NULL
 */
static PLiSQL_stmt *
skip_labels(PLiSQL_stmt * stmt)
{
	while (stmt != NULL && stmt->cmd_type == PLISQL_STMT_LABEL)
	{
		List	   *body = ((PLiSQL_stmt_label *) stmt)->body;

		stmt = body != NIL ? (PLiSQL_stmt *) linitial(body) : NULL;
	}
	return stmt;
}

/*
 * Is there such a label anywhere in the statements?
 */
static bool
label_exists(List *stmts, const char *label)
{
	foreach_ptr(PLiSQL_stmt, stmt, stmts)
	{
		PLiSQL_stmt *inner = skip_labels(stmt);

		if (has_label(stmt, label))
			return true;
		if (inner == NULL)
			continue;
		foreach_ptr(List, list, inner_lists(inner))
		{
			if (label_exists(list, label))
				return true;
		}
	}
	return false;
}

static void
resolve_goto(PLiSQL_stmt_goto * stmt, StmtScope * scope, yyscan_t yyscanner)
{
	PLiSQL_stmt_block *routine = scope->routine;

	for (; scope != NULL; scope = scope->outer)
	{
		foreach_ptr(PLiSQL_stmt, candidate, scope->stmts)
		{
			if (!has_label(candidate, stmt->label))
				continue;
			if (stmt->target != NULL)
				ereport(ERROR,
						(errcode(ERRCODE_SYNTAX_ERROR),
						 errmsg("label \"%s\" of GOTO is not unique", stmt->label),
						 plisql_scanner_errposition(stmt->location, yyscanner)));
			stmt->target = candidate;
		}
		if (stmt->target != NULL)
			return;
	}

	foreach_ptr(List, list, inner_lists((PLiSQL_stmt *) routine))
	{
		if (label_exists(list, stmt->label))
			ereport(ERROR,
					(errcode(ERRCODE_SYNTAX_ERROR),
					 errmsg("GOTO cannot lead to label \"%s\"", stmt->label),
					 errdetail("The label is in a block, loop, exception handler, or branch of an IF or CASE statement that the GOTO is not in."),
					 plisql_scanner_errposition(stmt->location, yyscanner)));
	}
	ereport(ERROR,
			(errcode(ERRCODE_SYNTAX_ERROR),
			 errmsg("label \"%s\" does not exist", stmt->label),
			 plisql_scanner_errposition(stmt->location, yyscanner)));
}

static void
resolve_list(List *stmts, StmtScope * outer, PLiSQL_stmt_block * routine,
			 yyscan_t yyscanner)
{
	StmtScope	scope = {.outer = outer,.stmts = stmts,.routine = routine};

	foreach_ptr(PLiSQL_stmt, item, stmts)
	{
		PLiSQL_stmt *stmt = skip_labels(item);

		if (stmt == NULL)
			continue;
		if (stmt->cmd_type == PLISQL_STMT_GOTO)
			resolve_goto((PLiSQL_stmt_goto *) stmt, &scope, yyscanner);
		foreach_ptr(List, list, inner_lists(stmt))
			resolve_list(list, &scope, routine, yyscanner);
	}
}

/*
 * Find the targets of all GOTO statements in the block of a routine.
 */
void
plisql_resolve_gotos(PLiSQL_stmt_block * block, yyscan_t yyscanner)
{
	foreach_ptr(List, list, inner_lists((PLiSQL_stmt *) block))
		resolve_list(list, NULL, block, yyscanner);
}
