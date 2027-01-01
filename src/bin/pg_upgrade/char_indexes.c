/*
 *	char_indexes.c
 *
 *	Find indexes on character and interval columns that have to be built again
 *
 *	Equal values of the type character can differ in the blanks at the end, and
 *	equal intervals in the way that days and hours are stored.  Deduplication
 *	keeps only one of them, so an index-only scan could return another value
 *	than the one in the table.  New indexes don't use it for these types, but an
 *	index that was built before still does.
 *
 *	The order of intervals has changed, too: earlier versions compared those of
 *	more than 106751991 days, or about 296000 years, wrongly.  This concerns every
 *	kind of index that depends on the order.  The hash values are still the same.
 *
 *	Copyright (c) 2026-2027, IvorySQL Global Development Team
 *	src/bin/pg_upgrade/char_indexes.c
 */

#include "postgres_fe.h"

#include "catalog/pg_type_d.h"
#include "fe_utils/string_utils.h"
#include "oracle_fe_utils/ora_string_utils.h"
#include "pg_upgrade.h"

/*
 * Write a script with the REINDEX commands, or only warn if check_mode is set.
 */
void
check_for_char_indexes(ClusterInfo *cluster, bool check_mode)
{
	FILE	   *script = NULL;
	bool		found = false;
	const char *output_path = "reindex_char.sql";

	/* Deduplication was added in version 13. */
	if (GET_MAJOR_VERSION(old_cluster.major_version) < 1300 ||
		old_cluster.controldata.cat_ver >= CHAR_DEDUPLICATION_CAT_VER)
		return;

	prep_status("Checking for indexes on character and interval columns");

	for (int dbnum = 0; dbnum < cluster->dbarr.ndbs; dbnum++)
	{
		DbInfo	   *active_db = &cluster->dbarr.dbs[dbnum];
		PGconn	   *conn = connectToServer(cluster, active_db->db_name);
		PGresult   *res;
		bool		db_used = false;

		getDbCompatibleMode(conn);

		res = executeQueryOrDie(conn,
								"SELECT n.nspname, c.relname "
								"FROM pg_catalog.pg_index i "
								"JOIN pg_catalog.pg_class c ON c.oid OPERATOR(pg_catalog.=) i.indexrelid "
								"JOIN pg_catalog.pg_namespace n ON n.oid OPERATOR(pg_catalog.=) c.relnamespace "
								"WHERE c.relkind OPERATOR(pg_catalog.=) 'i' AND EXISTS ("
								"SELECT FROM pg_catalog.pg_opclass o "
								"JOIN pg_catalog.pg_am a ON a.oid OPERATOR(pg_catalog.=) o.opcmethod "
								"WHERE o.oid OPERATOR(pg_catalog.=) ANY (i.indclass) "
								"AND (a.amname OPERATOR(pg_catalog.=) 'btree' "
								"AND o.opcintype OPERATOR(pg_catalog.=) ANY "
								"('{%u,%u,%u}'::pg_catalog.oid[]) "
								"OR a.amname OPERATOR(pg_catalog.<>) 'hash' "
								"AND o.opcintype OPERATOR(pg_catalog.=) ANY "
								"('{%u,%u}'::pg_catalog.oid[]))) "
								"ORDER BY 1, 2",
								BPCHAROID, ORACHARCHAROID, ORACHARBYTEOID,
								YMINTERVALOID, DSINTERVALOID);

		for (int rowno = 0; rowno < PQntuples(res); rowno++)
		{
			found = true;
			if (check_mode)
				break;
			if (script == NULL && (script = fopen_priv(output_path, "w")) == NULL)
				pg_fatal("could not open file \"%s\": %m", output_path);
			if (!db_used)
			{
				PQExpBufferData connectbuf;

				initPQExpBuffer(&connectbuf);
				appendPsqlMetaConnect(&connectbuf, active_db->db_name);
				fputs(connectbuf.data, script);
				termPQExpBuffer(&connectbuf);
				db_used = true;
			}
			fprintf(script, "REINDEX INDEX %s.%s;\n",
					quote_identifier(PQgetvalue(res, rowno, 0)),
					quote_identifier(PQgetvalue(res, rowno, 1)));
		}

		PQclear(res);
		PQfinish(conn);
	}

	if (script)
		fclose(script);

	if (!found)
	{
		check_ok();
		return;
	}

	report_status(PG_WARNING, "warning");
	if (check_mode)
		pg_log(PG_WARNING, "\n"
			   "Your installation contains indexes on columns of the type character or\n"
			   "interval.  An index-only scan of these can return a value that differs from\n"
			   "the one in the table in the blanks at the end, or in the way that days and\n"
			   "hours are written, and very long intervals are in the wrong order.  They\n"
			   "should be reindexed with the REINDEX command.\n"
			   "After upgrading, you will be given REINDEX instructions.");
	else
		pg_log(PG_WARNING, "\n"
			   "Your installation contains indexes on columns of the type character or\n"
			   "interval.  An index-only scan of these can return a value that differs from\n"
			   "the one in the table in the blanks at the end, or in the way that days and\n"
			   "hours are written, and very long intervals are in the wrong order.  They\n"
			   "should be reindexed with the REINDEX command.\n"
			   "The file\n"
			   "    %s\n"
			   "when executed by psql by the database superuser will do that.",
			   output_path);
}
