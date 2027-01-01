/*-------------------------------------------------------------------------
 *
 * parse_ora_condcomp.h
 *	  Conditional compilation of PL/iSQL, as in Oracle
 *
 * Portions Copyright (c) 2026, IvorySQL Global Development Team
 *
 * src/include/parser/parse_ora_condcomp.h
 *
 *-------------------------------------------------------------------------
 */
#ifndef PARSE_ORA_CONDCOMP_H
#define PARSE_ORA_CONDCOMP_H

#include "nodes/pg_list.h"

/*
 * A part of the result that is longer than what it replaces in the source.
 * All are offsets in bytes; the ends are exclusive.
 */
typedef struct OraCondShift
{
	int			start;
	int			end;
	int			source_start;
	int			source_end;
} OraCondShift;

typedef struct OraCondComp
{
	/* These are set by the caller. */
	const char *source;

	/*
	 * If true, this is only to find out where the unit ends.  Each character
	 * of the result is at the same offset as in the source, and conditions
	 * whose value isn't known yet are not an error.
	 */
	bool		offsets_only;

	/* Values of the inquiry directives; NULL if they have none */
	const char *unit_name;
	const char *unit_owner;
	const char *unit_type;

	/*
	 * Get the expression that a constant is declared with, or NULL if there
	 * is no such constant.  *scope is NULL for a name in the source, or what
	 * this function has set it to for a name in the expression of a constant.
	 */
	char	   *(*constant_expr) (List *names, void **scope);

	/* Report the position of an error, to be used within ereport() */
	void		(*error_position) (int location, void *arg);
	void	   *error_arg;

	/* These are the results. */
	char	   *result;
	OraCondShift *shifts;
	int			nshifts;
	List	   *unknown;		/* int list, offsets of unknown conditions */
} OraCondComp;

extern bool OraHasConditionalText(const char *source);
extern void OraConditionalCompile(OraCondComp *cc);
extern int	OraCondSourceOffset(const OraCondShift *shifts, int nshifts,
								int location);

#endif							/* PARSE_ORA_CONDCOMP_H */
