/*-------------------------------------------------------------------------
 *
 * nls_locale_data.c
 *	  The function behind the views NLS_LOCALE_DATA and V$NLS_VALID_VALUES
 *
 * Portions Copyright (c) 2026-2027, IvorySQL Global Development Team
 *
 * IDENTIFICATION
 *	  contrib/ivorysql_ora/src/builtin_functions/nls_locale_data.c
 *
 *-------------------------------------------------------------------------
 */
#include "postgres.h"

#include "fmgr.h"
#include "funcapi.h"
#include "utils/builtins.h"
#include "utils/ora_nls.h"
#include "utils/tuplestore.h"

PG_FUNCTION_INFO_V1(ora_nls_locale_data);

/* value is in UTF-8, and can be NULL */
static void
add_row(ReturnSetInfo *rsinfo, const char *kind, const char *name,
		const char *field, const char *value, const char *source)
{
	Datum		values[5];
	bool		nulls[5] = {0};

	/* NULL, too, if the encoding of the database doesn't have all characters */
	if (value != NULL)
		value = ora_nls_from_utf8(value);

	values[0] = CStringGetTextDatum(kind);
	values[1] = CStringGetTextDatum(name);
	values[2] = CStringGetTextDatum(field);
	if (value != NULL)
		values[3] = CStringGetTextDatum(value);
	else
		nulls[3] = true;
	values[4] = CStringGetTextDatum(source);
	tuplestore_putvalues(rsinfo->setResult, rsinfo->setDesc, values, nulls);
}

/*
 * sys._ora_nls_locale_data() -> SETOF (kind, name, field, value, source)
 *
 * The values of all languages and territories.  Languages that the encoding of
 * the database can't write are left out, since they can't be set either.  For
 * an obsolete name, the field "replaced_by" has the new one.  The values of
 * NLS_SORT are there, too.
 */
Datum
ora_nls_locale_data(PG_FUNCTION_ARGS)
{
	ReturnSetInfo *rsinfo = (ReturnSetInfo *) fcinfo->resultinfo;
	const char *field;
	const char *source;
	char	   *value;

	InitMaterializedSRF(fcinfo, 0);

	for (int i = 0; i < ora_language_count(); i++)
	{
		const OraLanguage *language = ora_get_language(i);

		if (!ora_language_fits_encoding(language))
			continue;
		for (int j = 0; ora_language_field(language, j, &field, &value, &source); j++)
		{
			if (value != NULL)
				add_row(rsinfo, "LANGUAGE", language->name, field, value, source);
		}
	}
	for (int i = 0; i < ora_language_alias_count; i++)
	{
		const OraNlsAlias *alias = &ora_language_aliases[i];

		if (ora_language_fits_encoding(ora_find_language(alias->replacement)))
			add_row(rsinfo, "LANGUAGE", alias->name, "replaced_by",
					alias->replacement, "DOCUMENTED");
	}

	for (int i = 0; i < ora_territory_count(); i++)
	{
		const OraTerritory *territory = ora_get_territory(i);

		for (int j = 0; ora_territory_field(territory, j, &field, &value, &source); j++)
			add_row(rsinfo, "TERRITORY", territory->name, field, value, source);
	}
	for (int i = 0; i < ora_territory_alias_count; i++)
		add_row(rsinfo, "TERRITORY", ora_territory_aliases[i].name, "replaced_by",
				ora_territory_aliases[i].replacement, "DOCUMENTED");

	for (int i = 0; ora_get_sort(i) != NULL; i++)
	{
		if (i == 0 || ora_sort_supported())
			add_row(rsinfo, "SORT", ora_get_sort(i), "name", ora_get_sort(i), "DOCUMENTED");
	}

	return (Datum) 0;
}
