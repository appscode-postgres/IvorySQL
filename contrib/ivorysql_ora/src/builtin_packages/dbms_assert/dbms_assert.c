/*-------------------------------------------------------------------------
 *
 * dbms_assert.c
 *
 * The functions of the DBMS_ASSERT package, which check the parts of dynamic
 * SQL.
 *
 * Portions Copyright (c) 2023-2026, IvorySQL Global Development Team
 *
 * contrib/ivorysql_ora/src/builtin_packages/dbms_assert/dbms_assert.c
 *
 *-------------------------------------------------------------------------
 */
#include "postgres.h"

#include "access/htup_details.h"
#include "catalog/namespace.h"
#include "catalog/pg_authid.h"
#include "catalog/pg_class.h"
#include "catalog/pg_index.h"
#include "catalog/pg_namespace.h"
#include "catalog/pg_package.h"
#include "catalog/pg_proc.h"
#include "catalog/pg_synonym.h"
#include "catalog/pg_type.h"
#include "commands/packagecmds.h"
#include "common/unicode_category.h"
#include "fmgr.h"
#include "mb/pg_wchar.h"
#include "miscadmin.h"
#include "parser/scansup.h"
#include "utils/acl.h"
#include "utils/builtins.h"
#include "utils/catcache.h"
#include "utils/guc.h"
#include "utils/lsyscache.h"
#include "utils/ora_compatible.h"
#include "utils/ora_errnum.h"
#include "utils/syscache.h"

PG_FUNCTION_INFO_V1(ora_assert_simple_sql_name);
PG_FUNCTION_INFO_V1(ora_assert_qualified_sql_name);
PG_FUNCTION_INFO_V1(ora_assert_enquote_name);
PG_FUNCTION_INFO_V1(ora_assert_enquote_literal);
PG_FUNCTION_INFO_V1(ora_assert_schema_name);
PG_FUNCTION_INFO_V1(ora_assert_sql_object_name);

/* The longest VARCHAR2 in PL/SQL */
#define MAX_PLSQL_VARCHAR2	32767

/*
 * Is the character at p a letter?  In the database encoding, a character that
 * isn't ASCII can only be classified after the conversion to Unicode.
 */
static bool
is_letter(const char *p, int len)
{
	char	   *utf8 = unconstify(char *, p);

	if (!IS_HIGHBIT_SET(*p))
		return (*p >= 'a' && *p <= 'z') || (*p >= 'A' && *p <= 'Z');
	if (GetDatabaseEncoding() != PG_UTF8)
		utf8 = pg_server_to_any(p, len, PG_UTF8);
	if (!IS_HIGHBIT_SET(*utf8))
		return false;			/* there is no conversion, as in SQL_ASCII */
	return pg_u_isalpha(utf8_to_unicode((unsigned char *) utf8));
}

/*
 * Return the end of the simple name at p, or NULL if there is none.
 *
 * As in Oracle, a name in double quotes can't contain a double quote, not even
 * one that is doubled.  The scanner accepts the letters of is_letter() and
 * more, so what we accept is always a single token.
 */
static const char *
skip_simple_name(const char *p, const char *end)
{
	const char *start = p;

	if (p < end && *p == '"')
	{
		p = memchr(p + 1, '"', end - p - 1);
		return p != NULL ? p + 1 : NULL;
	}

	while (p < end)
	{
		int			len = pg_mblen_range(p, end);

		if (!is_letter(p, len) &&
			(p == start || !((*p >= '0' && *p <= '9') ||
							 *p == '_' || *p == '$' || *p == '#')))
			break;
		p += len;
	}
	return p > start ? p : NULL;
}

/*
 * Parse a list of simple names with dots between them, which are added to
 * *names.  Return the end or NULL.
 */
static const char *
skip_dotted_name(const char *p, const char *end, List **names)
{
	for (;;)
	{
		const char *start = p;

		p = skip_simple_name(p, end);
		if (p == NULL)
			return NULL;
		*names = lappend(*names, pnstrdup(start, p - start));
		if (p == end || *p != '.')
			return p;
		p++;
	}
}

static void
trim_whitespace(const char **p, const char **end)
{
	while (*p < *end && scanner_isspace(**p))
		(*p)++;
	while (*p < *end && scanner_isspace((*end)[-1]))
		(*end)--;
}

/*
 * Parse a qualified name: simple names with dots, and optionally a database
 * link, which can have a connection qualifier after another "@".  Return the
 * names before the link, or NIL if this isn't a qualified name.
 */
static List *
parse_qualified_name(const text *str, bool *has_link)
{
	const char *p = VARDATA_ANY(str);
	const char *end = p + VARSIZE_ANY_EXHDR(str);
	List	   *names = NIL;
	List	   *link = NIL;

	trim_whitespace(&p, &end);
	p = skip_dotted_name(p, end, &names);
	*has_link = (p != NULL && p < end && *p == '@');
	if (*has_link)
	{
		p = skip_dotted_name(p + 1, end, &link);
		if (p != NULL && p < end && *p == '@')
			p = skip_simple_name(p + 1, end);
	}
	return p == end ? names : NIL;
}

/*
 * The name in the catalogs that the scanner would take for str, which is the
 * inside of a name in double quotes or a name without them; see ora_scan.l.
 */
static char *
catalog_name(const char *str, int len, bool quoted)
{
	char	   *result = pnstrdup(str, len);

	if (!quoted ||
		(enable_case_switch && identifier_case_switch == LOWERCASE &&
		 identifier_is_upper(result, len)))
		result = downcase_identifier(result, len, false, false);
	else if (enable_case_switch && identifier_case_switch == INTERCHANGE)
		result = identifier_case_transform(result, len);
	truncate_identifier(result, strlen(result), false);
	return result;
}

static text *
check_simple_sql_name(const text *str)
{
	const char *p = str != NULL ? VARDATA_ANY(str) : NULL;
	const char *end = str != NULL ? p + VARSIZE_ANY_EXHDR(str) : NULL;

	if (str != NULL)
		trim_whitespace(&p, &end);
	if (str == NULL || skip_simple_name(p, end) != end)
		ereport(ERROR,
				(ora_errcode(-44003),
				 errmsg("ORA-44003: invalid SQL name")));
	return cstring_to_text_with_len(p, end - p);
}

/*
 * SIMPLE_SQL_NAME: the name without the white space around it
 */
Datum
ora_assert_simple_sql_name(PG_FUNCTION_ARGS)
{
	PG_RETURN_TEXT_P(check_simple_sql_name(PG_ARGISNULL(0) ? NULL :
										   PG_GETARG_TEXT_PP(0)));
}

/*
 * QUALIFIED_SQL_NAME
 */
Datum
ora_assert_qualified_sql_name(PG_FUNCTION_ARGS)
{
	bool		has_link;

	if (PG_ARGISNULL(0) ||
		parse_qualified_name(PG_GETARG_TEXT_PP(0), &has_link) == NIL)
		ereport(ERROR,
				(ora_errcode(-44004),
				 errmsg("ORA-44004: invalid qualified SQL name")));
	PG_RETURN_DATUM(PG_GETARG_DATUM(0));
}

/*
 * ENQUOTE_NAME(str, capitalize)
 *
 * A name without quotes gets the letters that stand for the name that it is
 * without them.  These are capital letters, unless
 * ivorysql.identifier_case_switch is normal.
 */
Datum
ora_assert_enquote_name(PG_FUNCTION_ARGS)
{
	text	   *str = PG_ARGISNULL(0) ? NULL : PG_GETARG_TEXT_PP(0);
	bool		capitalize = !PG_ARGISNULL(1) && PG_GETARG_BOOL(1);
	char	   *name;

	if (str != NULL && VARSIZE_ANY_EXHDR(str) > 0 && *VARDATA_ANY(str) == '"')
		PG_RETURN_TEXT_P(check_simple_sql_name(str));

	name = str != NULL ? text_to_cstring(str) : "";
	if (capitalize)
	{
		if (enable_case_switch && identifier_case_switch != NORMAL)
			name = upcase_identifier(name, strlen(name), false, false);
		else
			name = downcase_identifier(name, strlen(name), false, false);
	}
	PG_RETURN_TEXT_P(check_simple_sql_name(cstring_to_text(psprintf("\"%s\"", name))));
}

/*
 * ENQUOTE_LITERAL
 *
 * Single quotes inside have to be doubled already.
 */
Datum
ora_assert_enquote_literal(PG_FUNCTION_ARGS)
{
	text	   *str = PG_ARGISNULL(0) ? cstring_to_text("") : PG_GETARG_TEXT_PP(0);
	const char *p = VARDATA_ANY(str);
	const char *end = p + VARSIZE_ANY_EXHDR(str);
	StringInfoData buf;

	if (end - p >= 2 && *p == '\'' && end[-1] == '\'')
	{
		p++;
		end--;
	}
	for (const char *c = p; c < end; c++)
	{
		/* A quote is never part of another character in a server encoding */
		if (*c != '\'')
			continue;
		if (++c == end || *c != '\'')
			ereport(ERROR,
					(errcode(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE),
					 errmsg("ORA-06502: PL/SQL: numeric or value error"),
					 errdetail("The string has a single quote that is not doubled.")));
	}
	if (end - p + 2 > MAX_PLSQL_VARCHAR2)
		ereport(ERROR,
				(errcode(ERRCODE_STRING_DATA_RIGHT_TRUNCATION),
				 errmsg("ORA-06502: PL/SQL: numeric or value error: character string buffer too small")));

	initStringInfo(&buf);
	appendStringInfoChar(&buf, '\'');
	appendBinaryStringInfo(&buf, p, end - p);
	appendStringInfoChar(&buf, '\'');
	PG_RETURN_TEXT_P(cstring_to_text_with_len(buf.data, buf.len));
}

/*
 * SCHEMA_NAME: the name as in the dictionary views.  Every user is a schema in
 * Oracle, so a user who has none here is accepted, too.
 */
Datum
ora_assert_schema_name(PG_FUNCTION_ARGS)
{
	bool		found = false;

	if (!PG_ARGISNULL(0))
	{
		text	   *str = PG_GETARG_TEXT_PP(0);

		if (VARSIZE_ANY_EXHDR(str) > 0 && VARSIZE_ANY_EXHDR(str) < NAMEDATALEN)
		{
			char	   *name = catalog_name(VARDATA_ANY(str),
											VARSIZE_ANY_EXHDR(str), true);

			found = OidIsValid(get_namespace_oid(name, true));
			if (!found)
			{
				HeapTuple	tuple = SearchSysCache1(AUTHNAME, CStringGetDatum(name));

				if (HeapTupleIsValid(tuple))
				{
					found = ((Form_pg_authid) GETSTRUCT(tuple))->rolcanlogin;
					ReleaseSysCache(tuple);
				}
			}
		}
	}
	if (!found)
		ereport(ERROR,
				(ora_errcode(-44001),
				 errmsg("ORA-44001: invalid schema")));
	PG_RETURN_DATUM(PG_GETARG_DATUM(0));
}

/* Has the current user any privilege on the relation? */
static bool
relation_is_visible(Oid relid)
{
	char		relkind = get_rel_relkind(relid);

	if (relkind == RELKIND_INDEX || relkind == RELKIND_PARTITIONED_INDEX)
	{
		HeapTuple	tuple = SearchSysCache1(INDEXRELID, ObjectIdGetDatum(relid));

		if (!HeapTupleIsValid(tuple))
			return false;
		relid = ((Form_pg_index) GETSTRUCT(tuple))->indrelid;
		ReleaseSysCache(tuple);
		relkind = get_rel_relkind(relid);
	}
	return pg_class_aclmask(relid, GetUserId(),
							relkind == RELKIND_SEQUENCE ?
							ACL_ALL_RIGHTS_SEQUENCE : ACL_ALL_RIGHTS_RELATION,
							ACLMASK_ANY) != 0 ||
		(relkind != RELKIND_SEQUENCE &&
		 pg_attribute_aclcheck_all(relid, GetUserId(),
								   ACL_SELECT | ACL_INSERT | ACL_UPDATE | ACL_REFERENCES,
								   ACLMASK_ANY) == ACLCHECK_OK);
}

/*
 * Is there an object of this name in the schema that the current user may use?
 * Functions and types that are built in are keywords in Oracle, and no objects,
 * so they don't count without the name of the schema.
 */
static bool
object_in_schema(Oid namespaceId, const char *name, bool qualified)
{
	Oid			objid;
	bool		found = false;
	CatCList   *catlist;

	if (object_aclcheck(NamespaceRelationId, namespaceId, GetUserId(),
						ACL_USAGE) != ACLCHECK_OK)
		return false;

	objid = get_relname_relid(name, namespaceId);
	if (OidIsValid(objid) && relation_is_visible(objid))
		return true;
	objid = get_package_pkgid(name, namespaceId);
	if (OidIsValid(objid) &&
		object_aclcheck(PackageRelationId, objid, GetUserId(),
						ACL_EXECUTE) == ACLCHECK_OK)
		return true;

	if (!qualified &&
		(namespaceId == PG_CATALOG_NAMESPACE || namespaceId == PG_SYS_NAMESPACE))
		return false;

	objid = GetSysCacheOid2(TYPENAMENSP, Anum_pg_type_oid,
							CStringGetDatum(name), ObjectIdGetDatum(namespaceId));
	if (OidIsValid(objid) &&
		object_aclcheck(TypeRelationId, objid, GetUserId(),
						ACL_USAGE) == ACLCHECK_OK)
	{
		/* The row type of a table isn't an object of its own */
		char		relkind = get_rel_relkind(get_typ_typrelid(objid));

		if (relkind == '\0' || relkind == RELKIND_COMPOSITE_TYPE)
			return true;
	}

	catlist = SearchSysCacheList1(PROCNAMEARGSNSP, CStringGetDatum(name));
	for (int i = 0; i < catlist->n_members && !found; i++)
	{
		Form_pg_proc proc = (Form_pg_proc) GETSTRUCT(&catlist->members[i]->tuple);

		found = proc->pronamespace == namespaceId &&
			object_aclcheck(ProcedureRelationId, proc->oid, GetUserId(),
							ACL_EXECUTE) == ACLCHECK_OK;
	}
	ReleaseSysCacheList(catlist);
	return found;
}

/*
 * Is there an object of this name that the current user may use?  A synonym
 * only counts if it leads to an object.
 */
static bool
object_exists(const char *schemaname, const char *name)
{
	static const SynonymTargetKind kinds[] = {
		SYNONYM_TARGET_RELATION, SYNONYM_TARGET_PACKAGE,
		SYNONYM_TARGET_ROUTINE, SYNONYM_TARGET_TYPE
	};

	if (schemaname != NULL)
	{
		Oid			namespaceId = get_namespace_oid(schemaname, true);

		if (!OidIsValid(namespaceId) ||
			object_aclcheck(NamespaceRelationId, namespaceId, GetUserId(),
							ACL_USAGE) != ACLCHECK_OK)
			return false;
		if (object_in_schema(namespaceId, name, true))
			return true;
	}
	else
	{
		List	   *path = fetch_search_path(true);

		foreach_oid(namespaceId, path)
		{
			if (object_in_schema(namespaceId, name, false))
				return true;
		}
	}

	for (int i = 0; i < lengthof(kinds); i++)
	{
		SynonymTarget target;
		Oid			namespaceId;

		if (ResolveSynonym(schemaname, name, kinds[i], true, &target) != SYNONYM_RESOLVED)
			continue;
		namespaceId = get_namespace_oid(target.schemaname, true);
		return OidIsValid(namespaceId) &&
			object_in_schema(namespaceId, target.objname, true);
	}
	return false;
}

/*
 * SQL_OBJECT_NAME
 *
 * As in Oracle, a part of the object, such as a column of a table or a routine
 * of a package, can follow and isn't checked, and neither is an object of
 * another database.
 */
Datum
ora_assert_sql_object_name(PG_FUNCTION_ARGS)
{
	bool		found = false;
	bool		has_link = false;
	List	   *names = NIL;

	if (!PG_ARGISNULL(0))
		names = parse_qualified_name(PG_GETARG_TEXT_PP(0), &has_link);
	if (names != NIL && has_link)
		found = true;
	else if (names != NIL && list_length(names) <= 3)
	{
		ListCell   *lc;

		foreach(lc, names)
		{
			char	   *name = lfirst(lc);
			bool		quoted = (*name == '"');

			lfirst(lc) = catalog_name(quoted ? name + 1 : name,
									  strlen(name) - (quoted ? 2 : 0), quoted);
		}
		found = (list_length(names) > 1 &&
				 object_exists(linitial(names), lsecond(names))) ||
			object_exists(NULL, linitial(names));
	}
	if (!found)
		ereport(ERROR,
				(ora_errcode(-44002),
				 errmsg("ORA-44002: invalid object name")));
	PG_RETURN_DATUM(PG_GETARG_DATUM(0));
}
