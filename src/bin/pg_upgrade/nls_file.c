/*
 *	nls_file.c
 *
 *	In Oracle mode, the file ora_nls.conf in the data directory can define other
 *	values for languages and territories, and new ones.  Settings of databases and
 *	roles can have their names, and the new cluster doesn't accept these without
 *	the file.  So, unlike other configuration files, it is copied.
 *
 *	Copyright (c) 2026-2027, IvorySQL Global Development Team
 *
 *	src/bin/pg_upgrade/nls_file.c
 */
#include "postgres_fe.h"

#include "common/string.h"
#include "lib/stringinfo.h"
#include "pg_upgrade.h"

#define NLS_FILE		"ora_nls.conf"

/*
 * Get all definitions, each with the name of its section, without comments and
 * blanks around them.  The result is empty if there is no file.
 */
static char *
get_definitions(const ClusterInfo *cluster)
{
	char		path[MAXPGPATH];
	char		section[64] = "";
	FILE	   *file;
	StringInfoData line;
	StringInfoData result;

	initStringInfo(&result);
	snprintf(path, sizeof(path), "%s/%s", cluster->pgdata, NLS_FILE);
	if ((file = fopen(path, "r")) == NULL)
	{
		if (errno != ENOENT)
			pg_fatal("could not open file \"%s\": %m", path);
		return result.data;
	}

	initStringInfo(&line);
	while (pg_get_line_buf(file, &line))
	{
		char	   *start = line.data;
		char	   *end = line.data + line.len;

		if (strncmp(start, "\xef\xbb\xbf", 3) == 0)
			start += 3;
		while (isspace((unsigned char) *start))
			start++;
		while (end > start && isspace((unsigned char) end[-1]))
			*--end = '\0';

		if (*start == '[')
			strlcpy(section, start, sizeof(section));
		else if (*start != '\0' && *start != '#')
			appendStringInfo(&result, "%s %s\n", section, start);
	}
	if (ferror(file))
		pg_fatal("could not read file \"%s\": %m", path);
	fclose(file);
	pfree(line.data);
	return result.data;
}

/*
 * check_nls_file()
 *
 * The file can only be copied if the new cluster has no other definitions.
 */
void
check_nls_file(void)
{
	char	   *old_definitions;
	char	   *new_definitions;

	if (!old_cluster.controldata.database_mode_is_oracle)
		return;

	prep_status("Checking the file \"%s\"", NLS_FILE);

	old_definitions = get_definitions(&old_cluster);
	new_definitions = get_definitions(&new_cluster);
	if (*old_definitions != '\0' && *new_definitions != '\0' &&
		strcmp(old_definitions, new_definitions) != 0)
	{
		pg_log(PG_REPORT, "fatal");
		pg_fatal("The old and the new cluster have different definitions in the file\n"
				 "\"%s\" of their data directories:\n"
				 "    %s/%s\n"
				 "    %s/%s\n"
				 "pg_upgrade copies the file if that of the new cluster has only comments.\n"
				 "Put the definitions that you need into both files, in the same order, or\n"
				 "remove those of the new cluster, and restart the upgrade.",
				 NLS_FILE, old_cluster.pgdata, NLS_FILE,
				 new_cluster.pgdata, NLS_FILE);
	}
	pfree(old_definitions);
	pfree(new_definitions);
	check_ok();
}

/*
 * copy_nls_file()
 *
 * Copy the file, if the old cluster has definitions and the new one doesn't.  The
 * new server must not run, as it reads the file when it starts.
 */
void
copy_nls_file(void)
{
	char		old_path[MAXPGPATH];
	char		new_path[MAXPGPATH];
	char		buffer[8192];
	size_t		len;
	FILE	   *in;
	FILE	   *out;

	if (!old_cluster.controldata.database_mode_is_oracle ||
		*get_definitions(&old_cluster) == '\0' ||
		*get_definitions(&new_cluster) != '\0')
		return;

	prep_status("Copying the file \"%s\"", NLS_FILE);

	snprintf(old_path, sizeof(old_path), "%s/%s", old_cluster.pgdata, NLS_FILE);
	snprintf(new_path, sizeof(new_path), "%s/%s", new_cluster.pgdata, NLS_FILE);
	if ((in = fopen(old_path, PG_BINARY_R)) == NULL)
		pg_fatal("could not open file \"%s\": %m", old_path);
	if ((out = fopen(new_path, PG_BINARY_W)) == NULL)
		pg_fatal("could not open file \"%s\": %m", new_path);
	while ((len = fread(buffer, 1, sizeof(buffer), in)) > 0)
	{
		if (fwrite(buffer, 1, len, out) != len)
			pg_fatal("could not write file \"%s\": %m", new_path);
	}
	if (ferror(in))
		pg_fatal("could not read file \"%s\": %m", old_path);
	fclose(in);
	if (fclose(out) != 0)
		pg_fatal("could not write file \"%s\": %m", new_path);

	check_ok();
}
