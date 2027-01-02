/*
 *	identifier_names.c
 *
 *	Names that need double quotes after the upgrade, in Oracle mode
 *
 *	Without double quotes, only the letters A to Z of a name used to be converted,
 *	so that GRÖßE was stored as grÖße.  Now all letters are, and GRÖßE and Größe
 *	are größe.  The name that is stored doesn't change in the upgrade, but then it
 *	is only found in double quotes.  If there is also the name größe, two different
 *	names have become the same.
 *
 *	Portions Copyright (c) 2026-2027, IvorySQL Global Development Team
 *
 *	src/bin/pg_upgrade/identifier_names.c
 */
#include "postgres_fe.h"

#include "common/ident_fold.h"
#include "mb/pg_wchar.h"
#include "pg_upgrade.h"

/*
 * All names with characters outside ASCII that don't have letters A to Z: names
 * with these were made in double quotes and always needed them.  "scope" is what a
 * name must be unique in.
 */
static const char *const names_query =
"SELECT kind, scope, name, pg_catalog.pg_encoding_to_char(d.encoding) AS encoding FROM ("
"  SELECT 'schema' AS kind, '' AS scope, nspname::pg_catalog.text AS name FROM pg_catalog.pg_namespace"
"  UNION ALL"
"  SELECT 'relation', n.nspname, c.relname"
"    FROM pg_catalog.pg_class c JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace"
"  UNION ALL"
"  SELECT 'column', n.nspname || '.' || c.relname, a.attname"
"    FROM pg_catalog.pg_attribute a JOIN pg_catalog.pg_class c ON c.oid = a.attrelid"
"      JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace"
"    WHERE a.attnum > 0 AND NOT a.attisdropped AND c.relkind IN ('r', 'p', 'v', 'm', 'f', 'c')"
"  UNION ALL"
"  SELECT DISTINCT 'function', n.nspname, p.proname"
"    FROM pg_catalog.pg_proc p JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace"
"  UNION ALL"
"  SELECT 'type', n.nspname, t.typname"
"    FROM pg_catalog.pg_type t JOIN pg_catalog.pg_namespace n ON n.oid = t.typnamespace"
"    WHERE t.typtype <> 'c' AND t.typcategory <> 'A'"
"  UNION ALL"
"  SELECT 'trigger', n.nspname || '.' || c.relname, t.tgname"
"    FROM pg_catalog.pg_trigger t JOIN pg_catalog.pg_class c ON c.oid = t.tgrelid"
"      JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace"
"    WHERE NOT t.tgisinternal"
"  UNION ALL"
"  SELECT 'database', '', datname FROM pg_catalog.pg_database"
"    WHERE pg_catalog.current_database() = 'template1'"
"  UNION ALL"
"  SELECT 'role', '', rolname FROM pg_catalog.pg_roles"
"    WHERE pg_catalog.current_database() = 'template1'"
") s, pg_catalog.pg_database d "
"WHERE d.datname = pg_catalog.current_database() AND d.encoding <> 0 AND"
"  name ~ '[^\\x01-\\x7F]' AND name !~ '[A-Z]' "
"ORDER BY kind COLLATE \"C\", scope COLLATE \"C\", name COLLATE \"C\"";

static char *
fold_name(const char *name)
{
	char	   *result = pg_strdup(name);

	result[ident_fold_utf8(result, strlen(result), false)] = '\0';
	return result;
}

static void
process_names(DbInfo *dbinfo, PGresult *res, void *arg)
{
	UpgradeTaskReport *report = (UpgradeTaskReport *) arg;
	int			ntups = PQntuples(res);
	bool		db_used = false;
	bool		utf8;
	char	  **folded;
	int			first = 0;		/* of this kind and scope */

	if (ntups == 0)
		return;
	utf8 = strcmp(PQgetvalue(res, 0, 3), "UTF8") == 0;
	folded = pg_malloc_array(char *, ntups);
	for (int i = 0; i < ntups; i++)
		folded[i] = fold_name(PQgetvalue(res, i, 2));

	for (int i = 0; i < ntups; i++)
	{
		const char *scope = PQgetvalue(res, i, 1);
		const char *name = PQgetvalue(res, i, 2);
		const char *other = NULL;

		if (strcmp(PQgetvalue(res, first, 0), PQgetvalue(res, i, 0)) != 0 ||
			strcmp(PQgetvalue(res, first, 1), scope) != 0)
			first = i;

		/* In other encodings, it isn't known here which letters these are. */
		if (utf8)
		{
			if (strcmp(folded[i], name) == 0)
				continue;
			for (int j = first; j < ntups && other == NULL; j++)
			{
				if (strcmp(PQgetvalue(res, j, 0), PQgetvalue(res, i, 0)) != 0 ||
					strcmp(PQgetvalue(res, j, 1), scope) != 0)
					break;
				if (j != i && strcmp(folded[j], folded[i]) == 0)
					other = PQgetvalue(res, j, 2);
			}
		}

		if (report->file == NULL &&
			(report->file = fopen_priv(report->path, "w")) == NULL)
			pg_fatal("could not open file \"%s\": %m", report->path);
		if (!db_used)
			fprintf(report->file, "In database: %s\n", dbinfo->db_name);
		db_used = true;
		fprintf(report->file, "  %s %s%s%s", PQgetvalue(res, i, 0),
				scope, scope[0] ? "." : "", name);
		if (other)
			fprintf(report->file, " (now the same name as %s)", other);
		fputc('\n', report->file);
	}

	for (int i = 0; i < ntups; i++)
		pg_free(folded[i]);
	pg_free(folded);
}

/*
 * check_for_identifier_names()
 *
 * This is only a warning, as nothing is lost: the names can be changed before or
 * after the upgrade.
 */
void
check_for_identifier_names(ClusterInfo *cluster)
{
	UpgradeTaskReport report;
	UpgradeTask *task;

	if (!cluster->controldata.database_mode_is_oracle ||
		cluster->controldata.cat_ver >= IDENTIFIER_FOLDING_CAT_VER)
		return;

	prep_status("Checking for names with letters outside ASCII");

	report.file = NULL;
	/* not in log_opts.basedir, which is removed if there is nothing but warnings */
	strlcpy(report.path, "identifier_names.txt", sizeof(report.path));
	if (unlink(report.path) != 0 && errno != ENOENT)
		pg_fatal("could not remove file \"%s\": %m", report.path);

	task = upgrade_task_create();
	upgrade_task_add_step(task, names_query, process_names, true, &report);
	upgrade_task_run(task, cluster);
	upgrade_task_free(task);

	if (report.file)
	{
		fclose(report.file);
		report_status(PG_WARNING, "warning");
		pg_log(PG_WARNING, "Your installation contains names with upper case letters outside ASCII that\n"
			   "may have been made without double quotes.  The new server converts these\n"
			   "letters, too, and finds such a name only in double quotes, unless you rename\n"
			   "it.  A list of these names is in the file:\n"
			   "    %s", report.path);
	}
	else
		check_ok();
}
