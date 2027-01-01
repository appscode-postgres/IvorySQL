/*-------------------------------------------------------------------------
 *
 * ora_system_event.c
 *	  The event functions of triggers ON SCHEMA and ON DATABASE, such as
 *	  ORA_SYSEVENT
 *
 * They tell about the command for which a trigger runs, see
 * commands/ora_system_trigger.c, and return NULL if there is none.  Names are
 * shown as in the data dictionary, see ora_dict_name().
 *
 * Portions Copyright (c) 2026-2027, IvorySQL Global Development Team
 *
 * IDENTIFICATION
 *	  contrib/ivorysql_ora/src/builtin_functions/ora_system_event.c
 *
 *-------------------------------------------------------------------------
 */
#include "postgres.h"

#include "catalog/pg_namespace.h"
#include "commands/ora_system_trigger.h"
#include "fmgr.h"
#include "mb/pg_wchar.h"
#include "miscadmin.h"
#include "parser/scansup.h"
#include "utils/acl.h"
#include "utils/builtins.h"
#include "utils/formatting.h"
#include "utils/lsyscache.h"

#include "../include/ivorysql_ora.h"

/* ORA_SQL_TXT returns the command in pieces of this size, as Oracle does */
#define SQL_TEXT_PIECE	64

PG_FUNCTION_INFO_V1(ora_event_attribute);
PG_FUNCTION_INFO_V1(ora_event_list_item);
PG_FUNCTION_INFO_V1(ora_event_column);
PG_FUNCTION_INFO_V1(ora_event_with_grant_option);
PG_FUNCTION_INFO_V1(ora_system_trigger_is_active);

static List *get_event_list(const char *kind);
static List *split_text(const char *text);

static char *
dictionary_name(const char *name)
{
	return name ? identifier_case_transform(name, strlen(name)) : NULL;
}

/*
 * The functions that return a string: the argument tells which one it is.
 */
Datum
ora_event_attribute(PG_FUNCTION_ARGS)
{
	char	   *which = text_to_cstring(PG_GETARG_TEXT_PP(0));
	const OraSystemEvent *event = ora_system_event;
	const char *result = NULL;

	if (strcmp(which, "login_user") == 0)
		result = dictionary_name(GetUserNameFromId(GetAuthenticatedUserId(), true));
	else if (strcmp(which, "database_name") == 0)
		result = dictionary_name(get_database_name(MyDatabaseId));
	else if (event == NULL)
		PG_RETURN_NULL();
	else if (strcmp(which, "sysevent") == 0)
		result = event->sysevent;
	else if (strcmp(which, "dict_obj_type") == 0)
		result = event->objtype;
	else if (strcmp(which, "dict_obj_name") == 0)
		result = dictionary_name(event->objname);
	else if (strcmp(which, "dict_obj_owner") == 0)
	{
		if (event->objnamespace == PG_SYS_NAMESPACE)
			result = "SYS";
		else if (OidIsValid(event->objowner))
			result = dictionary_name(GetUserNameFromId(event->objowner, true));
	}
	else
		elog(ERROR, "unrecognized event attribute \"%s\"", which);

	if (result == NULL)
		PG_RETURN_NULL();
	PG_RETURN_TEXT_P(cstring_to_text(result));
}

/*
 * The functions that return a list of strings.  This returns one of them, and
 * NULL after the last one.
 */
Datum
ora_event_list_item(PG_FUNCTION_ARGS)
{
	List	   *list = get_event_list(text_to_cstring(PG_GETARG_TEXT_PP(0)));
	int			n = PG_GETARG_INT32(1);

	if (n < 1 || n > list_length(list))
		PG_RETURN_NULL();
	PG_RETURN_TEXT_P(cstring_to_text((char *) list_nth(list, n - 1)));
}

static List *
get_event_list(const char *kind)
{
	const OraSystemEvent *event = ora_system_event;
	List	   *result = NIL;
	List	   *roles = NIL;
	List	   *privileges = NIL;
	bool		is_grant = false;
	bool		for_objects = false;

	if (event == NULL)
		return NIL;
	if (strcmp(kind, "sql_txt") == 0)
		return split_text(event->sqltext);

	if (event->stmt != NULL && IsA(event->stmt, GrantStmt))
	{
		GrantStmt  *stmt = (GrantStmt *) event->stmt;

		is_grant = stmt->is_grant;
		roles = stmt->grantees;
		privileges = stmt->privileges;
		for_objects = true;
	}
	else if (event->stmt != NULL && IsA(event->stmt, GrantRoleStmt))
	{
		GrantRoleStmt *stmt = (GrantRoleStmt *) event->stmt;

		is_grant = stmt->is_grant;
		roles = stmt->grantee_roles;
		privileges = stmt->granted_roles;
	}
	else
		return NIL;

	if (strcmp(kind, "privilege_list") == 0)
	{
		if (for_objects && privileges == NIL)
			return list_make1("ALL");
		foreach_node(AccessPriv, priv, privileges)
		{
			if (priv->priv_name == NULL)
				result = lappend(result, "ALL");
			else if (for_objects)
				result = lappend(result, asc_toupper(priv->priv_name,
													 strlen(priv->priv_name)));
			else
				result = lappend(result, dictionary_name(priv->priv_name));
		}
	}
	else if (strcmp(kind, is_grant ? "grantee" : "revokee") == 0)
	{
		foreach_node(RoleSpec, role, roles)
			result = lappend(result, role->roletype == ROLESPEC_PUBLIC ? "PUBLIC" :
							 dictionary_name(get_rolespec_name(role)));
	}
	return result;
}

static List *
split_text(const char *text)
{
	List	   *result = NIL;
	int			len;

	if (text == NULL)
		return NIL;
	for (len = strlen(text); len > 0;)
	{
		int			piece = pg_mbcliplen(text, len, SQL_TEXT_PIECE);

		result = lappend(result, pnstrdup(text, piece));
		text += piece;
		len -= piece;
	}
	return result;
}

/*
 * Does the command change a column, or drop it?
 */
Datum
ora_event_column(PG_FUNCTION_ARGS)
{
	char	   *colname = text_to_cstring(PG_GETARG_TEXT_PP(0));
	bool		dropped = PG_GETARG_BOOL(1);
	const OraSystemEvent *event = ora_system_event;

	if (event == NULL || event->stmt == NULL ||
		!IsA(event->stmt, AlterTableStmt))
		PG_RETURN_BOOL(false);

	foreach_node(AlterTableCmd, cmd, ((AlterTableStmt *) event->stmt)->cmds)
	{
		switch (cmd->subtype)
		{
			case AT_DropColumn:
				if (!dropped)
					continue;
				break;
			case AT_ColumnDefault:
			case AT_DropNotNull:
			case AT_SetNotNull:
			case AT_SetExpression:
			case AT_DropExpression:
			case AT_SetStatistics:
			case AT_SetOptions:
			case AT_ResetOptions:
			case AT_SetStorage:
			case AT_SetCompression:
			case AT_AlterColumnType:
			case AT_AlterColumnGenericOptions:
			case AT_AddIdentity:
			case AT_SetIdentity:
			case AT_DropIdentity:
			case AT_DropInvisible:
			case AT_SetInvisible:
				if (dropped)
					continue;
				break;
			default:
				continue;
		}
		if (cmd->name != NULL && strcmp(dictionary_name(cmd->name), colname) == 0)
			PG_RETURN_BOOL(true);
	}
	PG_RETURN_BOOL(false);
}

Datum
ora_event_with_grant_option(PG_FUNCTION_ARGS)
{
	const OraSystemEvent *event = ora_system_event;

	PG_RETURN_BOOL(event != NULL && event->stmt != NULL &&
				   IsA(event->stmt, GrantStmt) &&
				   ((GrantStmt *) event->stmt)->is_grant &&
				   ((GrantStmt *) event->stmt)->grant_option);
}

/* For the data dictionary */
Datum
ora_system_trigger_is_active(PG_FUNCTION_ARGS)
{
	PG_RETURN_BOOL(SystemTriggerIsActive(PG_GETARG_OID(0)));
}
