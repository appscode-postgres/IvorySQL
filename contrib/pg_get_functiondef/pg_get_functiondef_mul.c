/*
    pg_get_functiondef_mul.c
        The implementation of pg_get_functiondef(oid, oid, ...)
*/
#include "postgres.h"
#include "fmgr.h"
#include "access/htup_details.h"
#include "utils/array.h"
#include "utils/builtins.h"
#include "utils/fmgroids.h"
#include "catalog/pg_type_d.h"
#include "funcapi.h"

PG_FUNCTION_INFO_V1(pg_get_functiondef_mul);

Datum pg_get_functiondef_mul(PG_FUNCTION_ARGS)
{
    FuncCallContext *funcctx;
    Oid *oids;

    /* First Call */
    if (SRF_IS_FIRSTCALL())
    {
        MemoryContext old_context;
        TupleDesc tuple_desc;
        Datum *elems = NULL;
        int count = 0;

        funcctx = SRF_FIRSTCALL_INIT();
        old_context = MemoryContextSwitchTo(funcctx->multi_call_memory_ctx);

        /* If can't return composite type, end the work */
        if (get_call_result_type(fcinfo, NULL, &tuple_desc) != TYPEFUNC_COMPOSITE)
            ereport(ERROR, (errcode(ERRCODE_FEATURE_NOT_SUPPORTED), errmsg("function returning non-composite called in context that cannot accept type non-composite")));
        funcctx->tuple_desc = BlessTupleDesc(tuple_desc);

        /* Get user input, store to oids[] */
        if (!PG_ARGISNULL(1))
            deconstruct_array_builtin(PG_GETARG_ARRAYTYPE_P(1), OIDOID, &elems, NULL, &count);
        oids = palloc_array(Oid, count + 1);
        oids[0] = PG_ARGISNULL(0) ? InvalidOid : PG_GETARG_OID(0);
        for (int i = 0; i < count; i++)
            oids[i + 1] = DatumGetObjectId(elems[i]);
        funcctx->user_fctx = oids;
        funcctx->max_calls = count + 1;
        MemoryContextSwitchTo(old_context);
    }

    funcctx = SRF_PERCALL_SETUP();
    oids = (Oid *) funcctx->user_fctx;
    if (funcctx->call_cntr < funcctx->max_calls)
    {
        LOCAL_FCINFO(defcinfo, 1);
        FmgrInfo flinfo;
        Datum def;
        Datum values[2];
        bool nulls[2] = {false, false};

        /* The result is null if there is no such function */
        fmgr_info(F_PG_GET_FUNCTIONDEF, &flinfo);
        InitFunctionCallInfoData(*defcinfo, &flinfo, 1, InvalidOid, NULL, NULL);
        values[0] = ObjectIdGetDatum(oids[funcctx->call_cntr]);
        defcinfo->args[0].value = values[0];
        defcinfo->args[0].isnull = false;
        def = FunctionCallInvoke(defcinfo);
        values[1] = CStringGetDatum(defcinfo->isnull ? "" : TextDatumGetCString(def));
        SRF_RETURN_NEXT(funcctx, HeapTupleGetDatum(heap_form_tuple(funcctx->tuple_desc, values, nulls)));
    }
    SRF_RETURN_DONE(funcctx);
}
