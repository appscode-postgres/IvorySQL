/*-------------------------------------------------------------------------
 *
 * dbms_application_info.c
 *	  What a program tells about itself and its work: module, action, client
 *	  identifier and client info, and the progress of long operations.
 *
 * DBMS_APPLICATION_INFO and DBMS_SESSION.SET_IDENTIFIER set these, or a gateway
 * that gets them from the driver of a client with a request.  SYS_CONTEXT and
 * the view V$SESSION show them.  They don't belong to a transaction, so a
 * ROLLBACK doesn't bring back the old values.
 *
 * Each session has a slot in shared memory that only it writes.  Who may read
 * it is decided as for pg_stat_activity: the user of the session, and members
 * of pg_read_all_stats.  That is why application_name doesn't show the module:
 * everybody can read it in pg_stat_activity.
 *
 * Portions Copyright (c) 2026-2027, IvorySQL Global Development Team
 *
 * contrib/ivorysql_ora/src/builtin_packages/dbms_application_info/dbms_application_info.c
 *
 *-------------------------------------------------------------------------
 */
#include "postgres.h"

#include "access/htup_details.h"
#include "access/parallel.h"
#include "catalog/pg_authid.h"
#include "fmgr.h"
#include "funcapi.h"
#include "mb/pg_wchar.h"
#include "miscadmin.h"
#include "pgstat.h"
#include "storage/dsm_registry.h"
#include "storage/ipc.h"
#include "storage/proc.h"
#include "storage/spin.h"
#include "utils/acl.h"
#include "utils/backend_status.h"
#include "utils/builtins.h"
#include "utils/guc.h"
#include "utils/timestamp.h"
#include "utils/tuplestore.h"

#include "../../include/ivorysql_ora.h"

#define VALUE_LENGTH	64		/* in bytes, as the columns of V$SESSION */
#define TARGET_LENGTH	32

/* Lines of V$SESSION_LONGOPS; the oldest one makes room for a new operation */
#define LONGOPS_COUNT	256

typedef enum
{
	INFO_MODULE,
	INFO_ACTION,
	INFO_CLIENT_IDENTIFIER,
	INFO_CLIENT_INFO,
#define INFO_COUNT (INFO_CLIENT_INFO + 1)
} InfoKind;

static const char *const info_names[INFO_COUNT] =
{
	[INFO_MODULE] = "MODULE",
	[INFO_ACTION] = "ACTION",
	[INFO_CLIENT_IDENTIFIER] = "CLIENT_IDENTIFIER",
	[INFO_CLIENT_INFO] = "CLIENT_INFO",
};

typedef struct SessionInfo
{
	char		values[INFO_COUNT][VALUE_LENGTH + 1];
	bool		has_module;		/* otherwise it is the name of the program */
} SessionInfo;

typedef struct SessionSlot
{
	slock_t		mutex;
	int			pid;			/* 0 if the slot is not in use */
	TimestampTz start;
	Oid			roleid;
	int			encoding;
	SessionInfo info;
} SessionSlot;

typedef struct LongOperation
{
	int			pid;			/* 0 if the line was never used */
	TimestampTz start;			/* of the session */
	Oid			roleid;
	int			encoding;
	int			number;			/* SLNO, different for each operation */
	char		name[VALUE_LENGTH + 1];
	char		target_desc[TARGET_LENGTH + 1];
	char		units[TARGET_LENGTH + 1];
	int			target;
	int			context;
	double		sofar;
	double		totalwork;
	TimestampTz begin;
	TimestampTz last_update;
} LongOperation;

typedef struct ApplicationInfoShared
{
	slock_t		mutex;			/* for the operations */
	int			next_number;
	LongOperation operations[LONGOPS_COUNT];
	SessionSlot sessions[FLEXIBLE_ARRAY_MEMBER];
} ApplicationInfoShared;

static ApplicationInfoShared *shared = NULL;
static SessionInfo my_info;
static bool exit_registered = false;

PG_FUNCTION_INFO_V1(ora_set_session_info);
PG_FUNCTION_INFO_V1(ora_get_session_info);
PG_FUNCTION_INFO_V1(ora_session_info_list);
PG_FUNCTION_INFO_V1(ora_set_session_longops);
PG_FUNCTION_INFO_V1(ora_session_longops_list);

static void
init_shared(void *ptr, void *arg)
{
	ApplicationInfoShared *new = ptr;

	memset(new, 0, offsetof(ApplicationInfoShared, sessions) +
		   MaxBackends * sizeof(SessionSlot));
	SpinLockInit(&new->mutex);
	for (int i = 0; i < MaxBackends; i++)
		SpinLockInit(&new->sessions[i].mutex);
}

static void
attach_shared(void)
{
	bool		found;

	if (shared == NULL)
		shared = GetNamedDSMSegment("ivorysql_ora application info",
									offsetof(ApplicationInfoShared, sessions) +
									MaxBackends * sizeof(SessionSlot),
									init_shared, &found, NULL);
}

static void
release_slot(int code, Datum arg)
{
	SessionSlot *slot = &shared->sessions[MyProcNumber];

	SpinLockAcquire(&slot->mutex);
	slot->pid = 0;
	SpinLockRelease(&slot->mutex);
}

/* Copy a string, and cut it off after "length" bytes, but not in a character */
static void
copy_value(char *dest, const char *value, int length)
{
	int			len = strlen(value);

	if (len > length)
		len = pg_mbcliplen(value, len, length);
	memcpy(dest, value, len);
	dest[len] = '\0';
}

static char *
text_or_empty(FunctionCallInfo fcinfo, int arg)
{
	return PG_ARGISNULL(arg) ? "" : text_to_cstring(PG_GETARG_TEXT_PP(arg));
}

static void
publish(void)
{
	SessionSlot *slot;

	attach_shared();
	if (!exit_registered)
	{
		before_shmem_exit(release_slot, 0);
		exit_registered = true;
	}

	slot = &shared->sessions[MyProcNumber];
	SpinLockAcquire(&slot->mutex);
	slot->pid = MyProcPid;
	slot->start = MyStartTimestamp;
	slot->roleid = GetAuthenticatedUserId();
	slot->encoding = GetDatabaseEncoding();
	slot->info = my_info;
	SpinLockRelease(&slot->mutex);
}

/*
 * ora_set_session_info(name, value)
 *
 * NULL or an empty string clears the value.  A longer one is cut off, except
 * the client identifier: two clients must not get the same one.
 */
Datum
ora_set_session_info(PG_FUNCTION_ARGS)
{
	char	   *name = text_or_empty(fcinfo, 0);

	if (IsParallelWorker())
		elog(ERROR, "cannot set information about the session in a parallel worker");

	for (int kind = 0; kind < INFO_COUNT; kind++)
	{
		char	   *value = text_or_empty(fcinfo, 1);

		if (pg_strcasecmp(name, info_names[kind]) != 0)
			continue;
		if (kind == INFO_CLIENT_IDENTIFIER && strlen(value) > VALUE_LENGTH)
			ereport(ERROR,
					(errcode(ERRCODE_STRING_DATA_RIGHT_TRUNCATION),
					 errmsg("ORA-28264: client identifier is too long"),
					 errdetail("It can have up to %d bytes.", VALUE_LENGTH)));
		copy_value(my_info.values[kind], value, VALUE_LENGTH);
		if (kind == INFO_MODULE)
			my_info.has_module = true;
		publish();
		PG_RETURN_VOID();
	}
	ereport(ERROR,
			(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
			 errmsg("unknown information about the session: \"%s\"", name),
			 errhint("Use MODULE, ACTION, CLIENT_IDENTIFIER or CLIENT_INFO.")));
}

/*
 * One value of this session, or NULL.  As in Oracle, SYS_CONTEXT shows the name
 * of the program as long as no module was set, but READ_MODULE doesn't.
 */
char *
ora_session_info(const char *name, bool or_program)
{
	for (int kind = 0; kind < INFO_COUNT; kind++)
	{
		if (pg_strcasecmp(name, info_names[kind]) != 0)
			continue;
		if (or_program && kind == INFO_MODULE && !my_info.has_module &&
			application_name != NULL && *application_name != '\0')
		{
			char	   *result = palloc(VALUE_LENGTH + 1);

			copy_value(result, application_name, VALUE_LENGTH);
			return result;
		}
		return my_info.values[kind][0] ? pstrdup(my_info.values[kind]) : NULL;
	}
	return NULL;
}

Datum
ora_get_session_info(PG_FUNCTION_ARGS)
{
	char	   *value = ora_session_info(text_or_empty(fcinfo, 0), false);

	if (value == NULL)
		PG_RETURN_NULL();
	PG_RETURN_TEXT_P(cstring_to_text(value));
}

/* For DISCARD ALL */
void
ora_session_info_reset(void)
{
	if (shared == NULL)
		return;
	for (int kind = 0; kind < INFO_COUNT; kind++)
		my_info.values[kind][0] = '\0';
	my_info.has_module = false;
	publish();
}

/*
 * A value of a session, which can belong to a database with another encoding.
 * Then only ASCII characters are certain to be right.
 */
static Datum
value_datum(char *value, int encoding, bool *isnull)
{
	*isnull = (*value == '\0');
	if (encoding != GetDatabaseEncoding())
	{
		for (char *p = value; *p; p++)
			if (IS_HIGHBIT_SET(*p))
				*p = '?';
	}
	return CStringGetTextDatum(value);
}

static bool
may_see(Oid roleid)
{
	return has_privs_of_role(GetUserId(), ROLE_PG_READ_ALL_STATS) ||
		has_privs_of_role(GetUserId(), roleid);
}

/*
 * The sessions that have set something, for V$SESSION: process ID, start of the
 * session, the four values, and whether the module was set
 */
Datum
ora_session_info_list(PG_FUNCTION_ARGS)
{
	ReturnSetInfo *rsinfo = (ReturnSetInfo *) fcinfo->resultinfo;

	InitMaterializedSRF(fcinfo, 0);
	attach_shared();
	for (int i = 0; i < MaxBackends; i++)
	{
		SessionSlot *slot = &shared->sessions[i];
		SessionSlot copy;
		Datum		values[7];
		bool		nulls[7] = {0};

		SpinLockAcquire(&slot->mutex);
		copy = *slot;
		SpinLockRelease(&slot->mutex);

		if (copy.pid == 0 || !may_see(copy.roleid))
			continue;
		values[0] = Int32GetDatum(copy.pid);
		values[1] = TimestampTzGetDatum(copy.start);
		for (int kind = 0; kind < INFO_COUNT; kind++)
			values[2 + kind] = value_datum(copy.info.values[kind], copy.encoding,
										   &nulls[2 + kind]);
		values[6] = BoolGetDatum(copy.info.has_module);
		tuplestore_putvalues(rsinfo->setResult, rsinfo->setDesc, values, nulls);
	}
	return (Datum) 0;
}

/*
 * ora_set_session_longops(rindex, slno, op_name, target, context, sofar,
 *						   totalwork, target_desc, units)
 *
 * Returns rindex and slno for the next call about the same operation.  If they
 * don't belong to an operation of this session, a new one begins.
 */
Datum
ora_set_session_longops(PG_FUNCTION_ARGS)
{
	int			index = PG_ARGISNULL(0) ? -1 : PG_GETARG_INT32(0);
	int			number = PG_ARGISNULL(1) ? 0 : PG_GETARG_INT32(1);
	LongOperation new = {0};
	LongOperation *operation = NULL;
	TupleDesc	tupdesc;
	Datum		values[2];
	bool		nulls[2] = {0};

	if (get_call_result_type(fcinfo, NULL, &tupdesc) != TYPEFUNC_COMPOSITE)
		elog(ERROR, "return type must be a row type");

	new.pid = MyProcPid;
	new.start = MyStartTimestamp;
	new.roleid = GetAuthenticatedUserId();
	new.encoding = GetDatabaseEncoding();
	copy_value(new.name, text_or_empty(fcinfo, 2), VALUE_LENGTH);
	new.target = PG_ARGISNULL(3) ? 0 : PG_GETARG_INT32(3);
	new.context = PG_ARGISNULL(4) ? 0 : PG_GETARG_INT32(4);
	new.sofar = PG_ARGISNULL(5) ? 0 : PG_GETARG_FLOAT8(5);
	new.totalwork = PG_ARGISNULL(6) ? 0 : PG_GETARG_FLOAT8(6);
	copy_value(new.target_desc, text_or_empty(fcinfo, 7), TARGET_LENGTH);
	copy_value(new.units, text_or_empty(fcinfo, 8), TARGET_LENGTH);
	new.begin = new.last_update = GetCurrentTimestamp();

	attach_shared();
	SpinLockAcquire(&shared->mutex);
	if (index >= 0 && index < LONGOPS_COUNT)
	{
		operation = &shared->operations[index];
		if (operation->pid != MyProcPid || operation->start != MyStartTimestamp ||
			operation->number != number)
			operation = NULL;
	}
	if (operation != NULL)
	{
		new.begin = operation->begin;
		new.number = number;
	}
	else
	{
		new.number = ++shared->next_number;
		index = (uint32) new.number % LONGOPS_COUNT;
		operation = &shared->operations[index];
	}
	*operation = new;
	SpinLockRelease(&shared->mutex);

	values[0] = Int32GetDatum(index);
	values[1] = Int32GetDatum(new.number);
	PG_RETURN_DATUM(HeapTupleGetDatum(heap_form_tuple(BlessTupleDesc(tupdesc), values, nulls)));
}

/* For V$SESSION_LONGOPS */
Datum
ora_session_longops_list(PG_FUNCTION_ARGS)
{
	ReturnSetInfo *rsinfo = (ReturnSetInfo *) fcinfo->resultinfo;

	InitMaterializedSRF(fcinfo, 0);
	attach_shared();
	for (int i = 0; i < LONGOPS_COUNT; i++)
	{
		LongOperation copy;
		Datum		values[12];
		bool		nulls[12] = {0};

		SpinLockAcquire(&shared->mutex);
		copy = shared->operations[i];
		SpinLockRelease(&shared->mutex);

		if (copy.pid == 0 || !may_see(copy.roleid))
			continue;
		values[0] = Int32GetDatum(copy.pid);
		values[1] = TimestampTzGetDatum(copy.start);
		values[2] = ObjectIdGetDatum(copy.roleid);
		values[3] = value_datum(copy.name, copy.encoding, &nulls[3]);
		values[4] = Int32GetDatum(copy.target);
		values[5] = value_datum(copy.target_desc, copy.encoding, &nulls[5]);
		values[6] = Float8GetDatum(copy.sofar);
		values[7] = Float8GetDatum(copy.totalwork);
		values[8] = value_datum(copy.units, copy.encoding, &nulls[8]);
		values[9] = TimestampTzGetDatum(copy.begin);
		values[10] = TimestampTzGetDatum(copy.last_update);
		values[11] = Int32GetDatum(copy.context);
		tuplestore_putvalues(rsinfo->setResult, rsinfo->setDesc, values, nulls);
	}
	return (Datum) 0;
}
