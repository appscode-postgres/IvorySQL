/*-------------------------------------------------------------------------
 *
 * parse_param.h
 *	  handle parameters in parser
 *
 * Portions Copyright (c) 1996-2026, PostgreSQL Global Development Group
 * Portions Copyright (c) 1994, Regents of the University of California
 *
 * src/include/parser/parse_param.h
 *
 *-------------------------------------------------------------------------
 */
#ifndef PARSE_PARAM_H
#define PARSE_PARAM_H

#include "parser/parse_node.h"

extern void setup_parse_fixed_parameters(ParseState *pstate,
										 const Oid *paramTypes, int numParams);
extern void setup_parse_variable_parameters(ParseState *pstate,
											Oid **paramTypes, int *numParams);
extern void check_variable_parameters(ParseState *pstate, Query *query);
extern bool query_contains_extern_params(Query *query);

/*
 * The oid type has a total of 32 bits, and the highest 3 bits are used as:
 * first is arg of '{? = call}',
 * second means OUT mode, 
 * third means IN modes. 
 * left 29 bits for value of type.
 */
#define IsLeftCall(typeoid) ((typeoid) & 0x80000000)
#define IsModeOut(typeoid) ((typeoid) & 0x40000000)
#define SetModeOut(typeoid) ((typeoid) |= 0x40000000)
#define UnSetModeOut(typeoid) ((typeoid) &= 0x1FFFFFFF)
#define IsModeIn(typeoid) ((typeoid) & 0x20000000)
#define SetModeIn(typeoid) ((typeoid) |= 0x20000000)
#define FirstOidWithModeBits	0x20000000

extern Node *ParseParamVariable(Node *arg);
extern void ParseVarParamState(void *arg, Node *param, bool *isOut,
				bool *isIn, bool *isLeftCall);
extern void GetParamMode(Oid *paramTypes, int numParams, char *modes);

extern void SetVarParamState(void *arg, Param *param, int index);

/*
 * The bind variables (:x) of a dynamic SQL statement or an anonymous block.
 * They get their numbers in the order in which the names first appear.
 *
 * Like error_context_stack, the current scope is a pointer to a local variable
 * of the function that started it, which has to set it back to "prev".  Whoever
 * catches an error must restore the scope that was current before.  There is
 * none while a stored routine or a package is compiled or runs, because these
 * can't refer to bind variables.
 */
typedef struct OraParamScope
{
	struct OraParamScope *prev;
	MemoryContext mcontext;		/* where the names are kept */
	char	  **names;			/* the variable names[i] has the number i + 1 */
	int			nnames;
	int			maxnames;
	bool		has_pgparam;	/* are there parameters like $1, too? */
	bool		bind_by_name;	/* is the caller going to bind by name? */
} OraParamScope;

extern PGDLLIMPORT OraParamScope *CurrentOraParamScope;

extern void EnterOraParamScope(OraParamScope *scope, MemoryContext mcontext);
extern void calculate_oraparamnumbers(List *parsetree_list);
extern int	calculate_oraparamnumber(const char *name);
extern void check_variables_does_match(int variables);
extern void set_haspgparam(void);
extern bool get_bindByName(void);
extern int calculate_oraparamname(char ***paramnames);
extern int calculate_oraparamname_position(Node *parsetree, char ***paramnames);

#endif							/* PARSE_PARAM_H */
