/*-------------------------------------------------------------------------
 *
 * Utility routines for SQL dumping
 *
 * Basically this is stuff that is useful in both pg_dump and pg_dumpall.
 *
 *
 * Portions Copyright (c) 1996-2026, PostgreSQL Global Development Group
 * Portions Copyright (c) 1994, Regents of the University of California
 *
 * src/bin/pg_dump/dumputils.h
 *
 *-------------------------------------------------------------------------
 */
#ifndef DUMPUTILS_H
#define DUMPUTILS_H

#include "libpq-fe.h"
#include "pqexpbuffer.h"

/*
 * Preferred strftime(3) format specifier for printing timestamps in pg_dump
 * and friends.
 *
 * We don't print the timezone on Windows, because the names are long and
 * localized, which means they may contain characters in various random
 * encodings; this has been seen to cause encoding errors when reading the
 * dump script.  One could now possibly get around that by using %z, but %z
 * was previously not portable to pre-C99 systems, and also previously %z
 * didn't actually act differently from %Z on Windows.  But of these problems
 * might be obsolete now.
 */
#ifndef WIN32
#define PGDUMP_STRFTIME_FMT  "%Y-%m-%d %H:%M:%S %Z"
#else
#define PGDUMP_STRFTIME_FMT  "%Y-%m-%d %H:%M:%S"
#endif

/*
 * Query that makes the output of Oracle's datetime types exact.
 *
 * Their text format depends on these settings, and the default for DATE leaves
 * out the time of day.  SYYYY rather than YYYY keeps the sign of years BC.
 * ivorysql.iso_datetime_io is for TIMESTAMP WITH TIME ZONE, whose values have
 * both the offset and the region then.  An older server doesn't show it, and
 * with "on" the other formats can be read, too.
 *
 * Literals for numbers and dates also depend on the other settings.  A
 * dump must be restored with the same formats, so this query is also put into
 * the archive.  Servers that don't know the settings are left alone.
 */
#define SET_EXACT_NLS_FORMATS_SQL \
	"SELECT pg_catalog.set_config(s.name, f.format, false) " \
	"FROM pg_catalog.pg_settings s JOIN (VALUES " \
	"('ivorysql.iso_datetime_io', 'on'), " \
	"('nls_calendar', 'GREGORIAN'), " \
	"('nls_comp', 'BINARY'), " \
	"('nls_date_format', 'SYYYY-MM-DD HH24:MI:SS'), " \
	"('nls_date_language', 'AMERICAN'), " \
	"('nls_numeric_characters', '.,'), " \
	"('nls_sort', 'BINARY'), " \
	"('nls_territory', 'AMERICA'), " \
	"('nls_timestamp_format', 'SYYYY-MM-DD HH24:MI:SS.FF6'), " \
	"('nls_timestamp_tz_format', 'SYYYY-MM-DD HH24:MI:SS.FF6 TZH:TZM')) " \
	"f(name, format) ON s.name = f.name"

/*
 * Is this an Oracle-mode cluster, i.e. one made by initdb -m oracle?  Returns
 * no row if the server doesn't know the parameter.
 */
#define DATABASE_MODE_SQL \
	"SELECT setting FROM pg_catalog.pg_settings " \
	"WHERE name = 'ivorysql.database_mode'"

/*
 * Commands that give a session the settings on which the definitions in an
 * Oracle-mode cluster depend.
 *
 * The port decides which grammar a session starts with, and the statements
 * for synonyms, packages and the like exist in Oracle's only.  With these
 * settings a dump is the same whichever port it is taken from, and can be
 * restored through either.  They must come before the search_path is set,
 * because Oracle mode would turn the empty string into NULL.
 */
#define SET_ORACLE_MODE_SQL \
	"SET ivorysql.compatible_mode = oracle;\n" \
	"SET ivorysql.enable_emptystring_to_NULL = off;\n" \
	"SET nls_length_semantics = byte;\n"

extern char *sanitize_line(const char *str, bool want_hyphen);
extern bool buildACLCommands(const char *name, const char *subname, const char *nspname,
							 const char *type, const char *acls, const char *baseacls,
							 const char *owner, const char *prefix, int remoteVersion,
							 PQExpBuffer sql);
extern bool buildDefaultACLCommands(const char *type, const char *nspname,
									const char *acls, const char *acldefault,
									const char *owner,
									int remoteVersion,
									PQExpBuffer sql);

extern void quoteAclUserName(PQExpBuffer output, const char *input);

extern void buildShSecLabelQuery(const char *catalog_name,
								 Oid objectId, PQExpBuffer sql);
extern void emitShSecLabels(PGconn *conn, PGresult *res,
							PQExpBuffer buffer, const char *objtype, const char *objname);

extern bool variable_is_guc_list_quote(const char *name);

extern void makeAlterConfigCommand(PGconn *conn, const char *configitem,
								   const char *type, const char *name,
								   const char *type2, const char *name2,
								   PQExpBuffer buf);
extern void create_or_open_dir(const char *dirname);

extern char *generate_restrict_key(void);
extern bool valid_restrict_key(const char *restrict_key);

#endif							/* DUMPUTILS_H */
