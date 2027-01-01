/*-------------------------------------------------------------------------
 *
 * view.h
 *
 *
 *
 * Portions Copyright (c) 1996-2026, PostgreSQL Global Development Group
 * Portions Copyright (c) 1994, Regents of the University of California
 *
 * src/include/commands/view.h
 *
 *-------------------------------------------------------------------------
 */
#ifndef VIEW_H
#define VIEW_H

#include "catalog/objectaddress.h"
#include "nodes/parsenodes.h"

extern bool no_view_compilation;

extern ObjectAddress DefineView(ViewStmt *stmt, const char *queryString,
								int stmt_location, int stmt_len);

extern void StoreViewQuery(Oid viewOid, Query *viewParse, bool replace);

extern void StoreForceViewQuery(Oid viewOid, bool replace, char ident_case, const char *queryString);
extern void DeleteForceView(Oid forceviewid);
extern bool rel_is_force_view(Oid relid);
extern char *get_force_view_def(Oid viewoid);
extern bool compile_force_view(Oid viewoid);
extern void compile_view_for_use(Oid viewoid, Oid userid);
extern void compile_view_for_type(Oid relid);
extern bool make_view_invalid(Oid viewid);
extern bool invalidate_view_of_rule(Oid ruleid);
extern void invalidate_views_of_routine(Oid classid, Oid objid);
extern void invalidate_views_of_package_types(Oid pkgoid);
extern bool make_view_valid(List *tlist, Oid viewOid, List *options, Query *viewParse);

#endif							/* VIEW_H */
