/*-------------------------------------------------------------------------
 *
 * ident_fold.h
 *	  Upper and lower case of the letters in names, in Oracle mode
 *
 * Portions Copyright (c) 2026-2027, IvorySQL Global Development Team
 *
 * src/include/common/ident_fold.h
 *
 *-------------------------------------------------------------------------
 */
#ifndef IDENT_FOLD_H
#define IDENT_FOLD_H

extern char32_t ident_fold_char(char32_t c, bool upper);
extern int	ident_fold_utf8(char *str, int len, bool upper);

#endif							/* IDENT_FOLD_H */
