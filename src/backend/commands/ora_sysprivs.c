/*-------------------------------------------------------------------------
 *
 * ora_sysprivs.c
 *	  Oracle's system privileges in GRANT and REVOKE
 *
 * GRANT CREATE SESSION TO u, without ON, grants a system privilege in Oracle.
 * There are no such privileges here.  Those with a safe equivalent are mapped
 * to it, and all others are errors:
 *
 * - CREATE SESSION, and Oracle's role CONNECT, are the privilege CONNECT on the
 *   current database.
 * - CREATE TABLE and the like, and Oracle's role RESOURCE, are the privilege
 *   CREATE on the schema of the user.  The user owns it, and so normally has the
 *   privilege already.
 * - CREATE PUBLIC SYNONYM is a predefined role.
 * - ALTER SESSION and UNLIMITED TABLESPACE are what everybody has.
 *
 * Who may grant is decided by the code for the native commands.
 *
 * Portions Copyright (c) 2026, IvorySQL Global Development Team
 *
 * IDENTIFICATION
 *	  src/backend/commands/ora_sysprivs.c
 *
 *-------------------------------------------------------------------------
 */
#include "postgres.h"

#include "access/htup_details.h"
#include "access/xact.h"
#include "catalog/pg_auth_members.h"
#include "catalog/pg_authid.h"
#include "catalog/pg_database.h"
#include "catalog/pg_namespace.h"
#include "catalog/namespace.h"
#include "commands/dbcommands.h"
#include "commands/defrem.h"
#include "commands/event_trigger.h"
#include "commands/ora_sysprivs.h"
#include "miscadmin.h"
#include "utils/acl.h"
#include "utils/builtins.h"
#include "utils/catcache.h"
#include "utils/formatting.h"
#include "utils/lsyscache.h"
#include "utils/syscache.h"

typedef enum
{
	SYSPRIV_ROLE,				/* not a system privilege, but a role */
	SYSPRIV_SESSION,			/* CONNECT on the database */
	SYSPRIV_CREATE,				/* CREATE on the schema of the user */
	SYSPRIV_EVERYBODY,			/* everybody has it */
	SYSPRIV_PUBLIC_SYNONYM,		/* pg_create_public_synonym */
	SYSPRIV_UNSUPPORTED,
} SysPrivKind;

typedef struct
{
	const char *name;
	SysPrivKind kind;
} SysPriv;

static const SysPriv system_privileges[] =
{
	{"create session", SYSPRIV_SESSION},
	{"create table", SYSPRIV_CREATE},
	{"create view", SYSPRIV_CREATE},
	{"create materialized view", SYSPRIV_CREATE},
	{"create procedure", SYSPRIV_CREATE},
	{"create sequence", SYSPRIV_CREATE},
	{"create trigger", SYSPRIV_CREATE},
	{"create type", SYSPRIV_CREATE},
	{"create synonym", SYSPRIV_CREATE},
	{"create public synonym", SYSPRIV_PUBLIC_SYNONYM},
	{"alter session", SYSPRIV_EVERYBODY},
	{"unlimited tablespace", SYSPRIV_EVERYBODY},
};

/* Roles that every Oracle database has, unless there is a role of that name */
static const SysPriv oracle_roles[] =
{
	{"connect", SYSPRIV_SESSION},
	{"resource", SYSPRIV_CREATE},
	{"dba", SYSPRIV_UNSUPPORTED},
	{"sysdba", SYSPRIV_UNSUPPORTED},
	{"sysoper", SYSPRIV_UNSUPPORTED},
	{"sysasm", SYSPRIV_UNSUPPORTED},
	{"sysbackup", SYSPRIV_UNSUPPORTED},
	{"sysdg", SYSPRIV_UNSUPPORTED},
	{"syskm", SYSPRIV_UNSUPPORTED},
	{"sysrac", SYSPRIV_UNSUPPORTED},
	{"select_catalog_role", SYSPRIV_UNSUPPORTED},
	{"execute_catalog_role", SYSPRIV_UNSUPPORTED},
	{"exp_full_database", SYSPRIV_UNSUPPORTED},
	{"imp_full_database", SYSPRIV_UNSUPPORTED},
	{"datapump_exp_full_database", SYSPRIV_UNSUPPORTED},
	{"datapump_imp_full_database", SYSPRIV_UNSUPPORTED},
};


/*
 * Get what Oracle's role of this name is here.  A role that exists is always
 * that role.  The name can be in upper case if it was quoted.
 */
static SysPrivKind
oracle_role_kind(const char *name)
{
	char	   *upper = asc_toupper(name, strlen(name));

	if (OidIsValid(get_role_oid(name, true)))
		return SYSPRIV_ROLE;

	for (int i = 0; i < lengthof(oracle_roles); i++)
	{
		if (strcmp(name, oracle_roles[i].name) == 0 ||
			(strcmp(name, upper) == 0 &&
			 pg_strcasecmp(name, oracle_roles[i].name) == 0))
			return oracle_roles[i].kind;
	}
	return SYSPRIV_ROLE;
}

static SysPrivKind
system_privilege_kind(const char *name)
{
	for (int i = 0; i < lengthof(system_privileges); i++)
	{
		if (strcmp(name, system_privileges[i].name) == 0)
			return system_privileges[i].kind;
	}
	return SYSPRIV_UNSUPPORTED;
}

/* Complain about a privilege that has no safe equivalent. */
static void
unsupported_privilege(const AccessPriv *priv, const char *upper)
{
	const char *name = priv->priv_name;
	const char *hint = NULL;

	if (!priv->is_system)
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("the role or administrative privilege %s of Oracle is not supported",
						upper),
				 errhint("Grant the privileges that are needed.")));

	if (strcmp(name, "select any table") == 0 ||
		strcmp(name, "read any table") == 0)
		hint = "Use GRANT SELECT ON ALL TABLES IN SCHEMA.";
	else if (strcmp(name, "insert any table") == 0 ||
			 strcmp(name, "update any table") == 0 ||
			 strcmp(name, "delete any table") == 0)
		hint = "Use GRANT INSERT, UPDATE or DELETE ON ALL TABLES IN SCHEMA.";
	else if (strcmp(name, "select any sequence") == 0)
		hint = "Use GRANT SELECT ON ALL SEQUENCES IN SCHEMA.";
	else if (strcmp(name, "execute any procedure") == 0)
		hint = "Use GRANT EXECUTE ON ALL ROUTINES IN SCHEMA, and ON ALL PACKAGES IN SCHEMA.";
	else if (strncmp(name, "create any ", strlen("create any ")) == 0)
		hint = "Use GRANT CREATE ON SCHEMA for the schemas that are needed.";

	ereport(ERROR,
			(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
			 errmsg("system privilege %s is not supported", upper),
			 hint ? errhint("%s", hint) : 0));
}

/* Append a name to a list of names in a message. */
static void
append_name(StringInfo buf, const char *name)
{
	if (buf->len > 0)
		appendStringInfoString(buf, ", ");
	appendStringInfoString(buf, name);
}

/* Make the native command for one privilege on the current database or a schema. */
static GrantStmt *
make_grant(const GrantRoleStmt *stmt, ObjectType objtype, const char *object,
		   const char *privilege, List *grantees)
{
	GrantStmt  *grant = makeNode(GrantStmt);
	AccessPriv *priv = makeNode(AccessPriv);

	priv->priv_name = pstrdup(privilege);

	grant->is_grant = stmt->is_grant;
	grant->targtype = ACL_TARGET_OBJECT;
	grant->objtype = objtype;
	grant->objects = list_make1(makeString(pstrdup(object)));
	grant->privileges = list_make1(priv);
	grant->grantees = grantees;
	grant->grantor = stmt->grantor;
	grant->behavior = stmt->behavior;
	return grant;
}

/*
 * After REVOKE CREATE SESSION, tell if that did not have the effect that it has
 * in Oracle.
 */
static void
check_session_revoked(const GrantRoleStmt *stmt, bool connect_role)
{
	StringInfoData names;
	int			count = 0;
	char	   *dbname = get_database_name(MyDatabaseId);

	CommandCounterIncrement();

	initStringInfo(&names);
	foreach_node(RoleSpec, grantee, stmt->grantee_roles)
	{
		Oid			roleid;

		if (grantee->roletype == ROLESPEC_PUBLIC)
			continue;
		roleid = get_rolespec_oid(grantee, false);
		if (object_aclcheck(DatabaseRelationId, MyDatabaseId, roleid,
							ACL_CONNECT) == ACLCHECK_OK)
		{
			append_name(&names, psprintf("\"%s\"", GetUserNameFromId(roleid, false)));
			count++;
		}
	}

	if (count > 0)
	{
		bool		public_has = object_aclcheck(DatabaseRelationId, MyDatabaseId,
												 ACL_ID_PUBLIC,
												 ACL_CONNECT) == ACLCHECK_OK;

		ereport(WARNING,
				(errmsg_plural("role %s can still connect to database \"%s\"",
							   "roles %s can still connect to database \"%s\"",
							   count, names.data, dbname),
				 public_has ?
				 errdetail("CREATE SESSION and CONNECT are the privilege CONNECT on the database, which PUBLIC has.") :
				 errdetail("CREATE SESSION and CONNECT are the privilege CONNECT on the database, which can also come from a role, another grantor, or the ownership of the database."),
				 public_has ?
				 errhint("To allow only users with CREATE SESSION, use REVOKE CONNECT ON DATABASE %s FROM PUBLIC.",
						 quote_identifier(dbname)) : 0));
	}
	else if (connect_role)
		ereport(NOTICE,
				(errmsg("REVOKE CONNECT also revokes CREATE SESSION"),
				 errdetail("Both are the privilege CONNECT on the database.")));
	pfree(names.data);
}

/*
 * Grant the privilege to create objects in the schema of the user.
 *
 * Returns false if nothing had to be granted.
 */
static bool
grant_create(const GrantRoleStmt *stmt, RoleSpec *grantee)
{
	Oid			roleid = get_rolespec_oid(grantee, false);
	char	   *name = GetUserNameFromId(roleid, false);
	Oid			nspoid = get_namespace_oid(name, true);
	bool		has_schema;

	has_schema = OidIsValid(nspoid) &&
		object_ownercheck(NamespaceRelationId, nspoid, roleid);

	if (has_schema &&
		object_aclcheck(NamespaceRelationId, nspoid, roleid,
						ACL_CREATE) != ACLCHECK_OK)
	{
		GrantStmt  *grant = make_grant(stmt, OBJECT_SCHEMA, name, "create",
									   list_make1(grantee));
		bool		needCleanup = EventTriggerBeginCompleteQuery();

		PG_TRY();
		{
			EventTriggerDDLCommandStart((Node *) grant);
			ExecuteGrantStmt(grant);
			EventTriggerDDLCommandEnd((Node *) grant);
		}
		PG_FINALLY();
		{
			if (needCleanup)
				EventTriggerEndCompleteQuery();
		}
		PG_END_TRY();

		/* the same user can be in the list twice */
		CommandCounterIncrement();
		return true;
	}

	if (!has_schema && !superuser_arg(roleid))
	{
		HeapTuple	tuple = SearchSysCache1(AUTHOID, ObjectIdGetDatum(roleid));
		bool		canlogin;

		if (!HeapTupleIsValid(tuple))
			elog(ERROR, "cache lookup failed for role %u", roleid);
		canlogin = ((Form_pg_authid) GETSTRUCT(tuple))->rolcanlogin;
		ReleaseSysCache(tuple);

		if (canlogin)
			ereport(ERROR,
					(errcode(ERRCODE_UNDEFINED_SCHEMA),
					 errmsg("user \"%s\" has no schema of their own in this database",
							name),
					 errdetail("The privilege is for creating objects in a schema that has the name of the user and belongs to the user."),
					 errhint("Use CREATE SCHEMA %s AUTHORIZATION %s.",
							 quote_identifier(name), quote_identifier(name))));
	}
	return false;
}

/*
 * GrantOraSystemPrivileges
 *		Execute the part of GRANT and REVOKE that is about system privileges
 *
 * Returns the list of the roles in the statement, as AccessPriv nodes, for the
 * caller to grant or revoke.
 */
List *
GrantOraSystemPrivileges(GrantRoleStmt *stmt)
{
	List	   *roles = NIL;
	bool		session = false;
	bool		connect_role = false;
	bool		create = false;
	bool		need_user = false;
	bool		found = false;
	bool		admin = false;
	StringInfoData create_names;
	StringInfoData everybody_names;
	const char *first = NULL;	/* one that is neither a role nor session */

	initStringInfo(&create_names);
	initStringInfo(&everybody_names);

	foreach_node(AccessPriv, priv, stmt->granted_roles)
	{
		SysPrivKind kind;
		char	   *upper;

		if (priv->priv_name == NULL || priv->cols != NIL)
		{
			roles = lappend(roles, priv);	/* the caller complains */
			continue;
		}

		upper = asc_toupper(priv->priv_name, strlen(priv->priv_name));
		kind = priv->is_system ? system_privilege_kind(priv->priv_name) :
			oracle_role_kind(priv->priv_name);

		switch (kind)
		{
			case SYSPRIV_ROLE:
				roles = lappend(roles, priv);
				continue;
			case SYSPRIV_PUBLIC_SYNONYM:
				{
					AccessPriv *role = makeNode(AccessPriv);

					role->priv_name = pstrdup("pg_create_public_synonym");
					roles = lappend(roles, role);
					continue;
				}
			case SYSPRIV_UNSUPPORTED:
				unsupported_privilege(priv, upper);
				break;
			case SYSPRIV_SESSION:
				session = true;
				if (!priv->is_system)
					connect_role = true;
				break;
			case SYSPRIV_CREATE:
				create = true;
				need_user = true;
				append_name(&create_names, upper);
				break;
			case SYSPRIV_EVERYBODY:
				need_user = true;
				append_name(&everybody_names, upper);
				break;
		}
		found = true;
		if (first == NULL && kind != SYSPRIV_SESSION)
			first = upper;
	}

	if (!found)
		return roles;

	/* ADMIN is the only option that makes sense for a system privilege */
	foreach_node(DefElem, opt, stmt->opt)
	{
		if (strcmp(opt->defname, "admin") != 0)
			ereport(ERROR,
					(errcode(ERRCODE_INVALID_GRANT_OPERATION),
					 errmsg("option %s cannot be used with a system privilege",
							asc_toupper(opt->defname, strlen(opt->defname)))));
		if (stmt->is_grant)
			admin = defGetBoolean(opt);
		else
			admin = true;		/* REVOKE ADMIN OPTION FOR */
	}

	if (need_user)
	{
		if (!stmt->is_grant)
			ereport(ERROR,
					(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
					 errmsg("cannot revoke %s", first),
					 create ?
					 errdetail("Every user can create objects in the schema that belongs to them, with or without this privilege.") :
					 errdetail("Every user has this privilege.")));
		if (admin)
			ereport(ERROR,
					(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
					 errmsg("WITH ADMIN OPTION is not supported for %s", first)));
		if (stmt->grantor)
			ereport(ERROR,
					(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
					 errmsg("GRANTED BY is not supported for %s", first)));
		foreach_node(RoleSpec, grantee, stmt->grantee_roles)
		{
			if (grantee->roletype == ROLESPEC_PUBLIC)
				ereport(ERROR,
						(errcode(ERRCODE_INVALID_GRANT_OPERATION),
						 errmsg("cannot grant %s to PUBLIC", first)));
		}
	}

	if (session)
	{
		GrantStmt  *grant;

		grant = make_grant(stmt, OBJECT_DATABASE,
						   get_database_name(MyDatabaseId), "connect",
						   stmt->grantee_roles);
		grant->grant_option = admin;
		ExecuteGrantStmt(grant);
		if (!stmt->is_grant && !admin)
			check_session_revoked(stmt, connect_role);
	}

	if (need_user)
	{
		bool		create_unneeded = false;
		StringInfoData names;

		foreach_node(RoleSpec, grantee, stmt->grantee_roles)
		{
			Oid			roleid = get_rolespec_oid(grantee, false);
			bool		granted = create && grant_create(stmt, grantee);

			if (create && !granted)
				create_unneeded = true;

			/*
			 * Nothing is granted, but do not tell somebody who may not do
			 * anything about this user that it worked.
			 */
			if ((!granted || everybody_names.len > 0) &&
				!is_admin_of_role(GetUserId(), roleid))
				ereport(ERROR,
						(errcode(ERRCODE_INSUFFICIENT_PRIVILEGE),
						 errmsg("permission denied to grant %s", first),
						 errdetail("Only roles with the %s option on role \"%s\" may grant it a system privilege.",
								   "ADMIN", GetUserNameFromId(roleid, false))));
		}

		/* say once what had no effect */
		initStringInfo(&names);
		if (create_unneeded)
			append_name(&names, create_names.data);
		if (everybody_names.len > 0)
			append_name(&names, everybody_names.data);
		if (names.len > 0)
			ereport(NOTICE,
					(errmsg("no change was needed to grant %s", names.data),
					 !create_unneeded ?
					 errdetail("Every user has this privilege.") :
					 everybody_names.len == 0 ?
					 errdetail("Every user can create objects in the schema that belongs to them.") :
					 errdetail("Every user has these privileges, and can create objects in the schema that belongs to them.")));
		pfree(names.data);
	}

	return roles;
}

/*
 * CheckOraDefaultRole
 *		Check ALTER USER ... DEFAULT ROLE
 *
 * The default roles are those that are enabled at login.  Here, these are all
 * roles that the user has, unless they were granted WITH INHERIT FALSE.  So the
 * clause is only accepted if it asks for just that.  It changes nothing.
 *
 * def->arg is a list of names, or NULL for ALL.
 */
void
CheckOraDefaultRole(Oid roleid, DefElem *def)
{
	List	   *names = (List *) def->arg;
	List	   *granted = NIL;
	List	   *enabled = NIL;
	List	   *wanted = NIL;
	char	   *username = GetUserNameFromId(roleid, false);
	CatCList   *memlist;

	memlist = SearchSysCacheList1(AUTHMEMMEMROLE, ObjectIdGetDatum(roleid));
	for (int i = 0; i < memlist->n_members; i++)
	{
		Form_pg_auth_members member =
			(Form_pg_auth_members) GETSTRUCT(&memlist->members[i]->tuple);

		granted = list_append_unique_oid(granted, member->roleid);
		if (member->inherit_option)
			enabled = list_append_unique_oid(enabled, member->roleid);
	}
	ReleaseSysCacheList(memlist);

	foreach_node(String, name, names)
	{
		Oid			role;

		if (oracle_role_kind(strVal(name)) == SYSPRIV_SESSION ||
			oracle_role_kind(strVal(name)) == SYSPRIV_CREATE)
			continue;			/* CONNECT and RESOURCE */
		role = get_role_oid(strVal(name), false);
		if (!list_member_oid(granted, role))
			ereport(ERROR,
					(errcode(ERRCODE_INVALID_GRANT_OPERATION),
					 errmsg("default role \"%s\" is not granted to user \"%s\"",
							strVal(name), username)));
		wanted = lappend_oid(wanted, role);
	}

	foreach_oid(role, granted)
	{
		bool		want = names == NIL || list_member_oid(wanted, role);

		/* this one is a system privilege in Oracle */
		if (role == ROLE_PG_CREATE_PUBLIC_SYNONYM && !list_member_oid(wanted, role))
			continue;

		if (want && !list_member_oid(enabled, role))
			ereport(ERROR,
					(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
					 errmsg("DEFAULT ROLE cannot enable role \"%s\" for user \"%s\"",
							GetUserNameFromId(role, false), username),
					 errdetail("The role was granted WITH INHERIT FALSE."),
					 errhint("Use GRANT %s TO %s WITH INHERIT TRUE.",
							 quote_identifier(GetUserNameFromId(role, false)),
							 quote_identifier(username))));
		if (!want && list_member_oid(enabled, role))
			ereport(ERROR,
					(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
					 errmsg("DEFAULT ROLE without role \"%s\" of user \"%s\" is not supported",
							GetUserNameFromId(role, false), username),
					 errdetail("All roles of a user are enabled at login."),
					 errhint("Use GRANT %s TO %s WITH INHERIT FALSE to have the role enabled only by SET ROLE.",
							 quote_identifier(GetUserNameFromId(role, false)),
							 quote_identifier(username))));
	}
}
