# Copyright (c) 2022-2024, PostgreSQL Global Development Group
# Portions Copyright (c) 2023-2026, IvorySQL Global Development Team

ivorysql_ora_sources = files(
  'src/ivorysql_ora.c',
  'src/guc/guc.c',
  'src/datatype/oracharchar.c',
  'src/datatype/oracharbyte.c',
  'src/datatype/oravarcharchar.c',
  'src/datatype/oravarcharbyte.c',
  'src/datatype/oradate.c',
  'src/datatype/oratimestamp.c',
  'src/datatype/oratimestamptz.c',
  'src/datatype/oratimestampltz.c',
  'src/datatype/yminterval.c',
  'src/datatype/dsinterval.c',
  'src/datatype/compatible_oracle_precedence.c',
  'src/datatype/common_datatypes.c',
  'src/datatype/number.c',
  'src/datatype/raw_long.c',
  'src/datatype/binary_float.c',
  'src/datatype/binary_double.c',
  'src/builtin_functions/character_datatype_functions.c',
  'src/builtin_functions/datetime_datatype_functions.c',
  'src/builtin_functions/numeric_datatype_functions.c',
  'src/builtin_functions/number_math_functions.c',
  'src/builtin_functions/misc_functions.c',
  'src/builtin_functions/sys_context.c',
  'src/builtin_functions/conversion_functions.c',
  'src/builtin_functions/aggregate_functions.c',
  'src/builtin_packages/dbms_output/dbms_output.c',
  'src/builtin_packages/utl_file/utl_file.c',
  'src/merge/ora_merge.c',
  'src/sysview/sysview_functions.c',
  'src/xml_functions/ora_xml_functions.c',
  'src/builtin_packages/dbms_utility/dbms_utility.c',
  'src/builtin_packages/dbms_lock/dbms_lock.c',
  'src/builtin_packages/utl_raw/utl_raw.c',
  'src/builtin_packages/utl_encode/utl_encode.c',
  'src/builtin_packages/utl_url/utl_url.c',
  'src/builtin_packages/dbms_session/dbms_session.c',
  'src/builtin_packages/dbms_transaction/dbms_transaction.c',
  'src/builtin_packages/dbms_random/dbms_random.c',
  'src/builtin_packages/utl_match/utl_match.c',
  'src/builtin_packages/dbms_scheduler/dbms_scheduler.c',
  'src/builtin_packages/dbms_scheduler/scheduler_calendar.c',
  'src/builtin_packages/dbms_scheduler/scheduler_launcher.c',
  'src/builtin_packages/dbms_scheduler/scheduler_worker.c',
  'src/builtin_packages/dbms_lob/dbms_lob.c'
)

if host_system == 'windows'
  ivorysql_ora_sources += rc_lib_gen.process(win32ver_rc, extra_args: [
    '--NAME', 'ivorysql_ora',
    '--FILEDESC', 'ivorysql_ora - Oracle Compatible extension on Postgres Database',])
endif

ivorysql_ora_sql_dependencies = {
  '1.0': [],
  '1.0--1.1': files(
    'src/builtin_functions/builtin_functions--1.0--1.1.sql',
    'src/sysview/sysview--1.0--1.1.sql',
    'src/sysview/dual--1.0--1.1.sql',
  ),
  '1.1--1.2': files(
    'src/datatype/datatype--1.1--1.2.sql',
    'src/builtin_functions/builtin_functions--1.1--1.2.sql',
    'src/sysview/sysview--1.1--1.2.sql',
    'src/sysview/dictionary--1.1--1.2.sql',
    'src/builtin_packages/dbms_session/dbms_session--1.1--1.2.sql',
    'src/builtin_packages/dbms_lob/dbms_lob--1.1--1.2.sql',
    'src/builtin_packages/utl_raw/utl_raw--1.1--1.2.sql',
    'src/builtin_packages/dbms_db_version/dbms_db_version--1.1--1.2.sql',
    'src/sysview/view_security--1.1--1.2.sql',
  ),
}

foreach version, dependencies : ivorysql_ora_sql_dependencies
  custom_target('ivorysql_ora--' + version + '.sql',
    output: 'ivorysql_ora--' + version + '.sql',
    command: [perl, '../contrib/ivorysql_ora/gensql.pl', 'meson', version],
    depend_files: dependencies,
    capture: true,
    install: true,
    install_dir: contrib_data_args['install_dir'],
  )
endforeach

ivorysql_ora = shared_module('ivorysql_ora',
  ivorysql_ora_sources,
  kwargs: contrib_mod_args,
)
contrib_targets += ivorysql_ora

install_data(
  'ivorysql_ora.control',
  kwargs: contrib_data_args,
)

install_data(
  'preload_ora_misc.sql',
  install_dir: dir_data,
)

tests += {
  'name': 'ivorysql_ora',
  'sd': meson.current_source_dir(),
  'bd': meson.current_build_dir(),
  'oracle': true,
  'regress': {
    'sql': [
      'ora_character',
      'ora_datetime',
      'ora_interval',
      'ora_number',
      'ora_number_output',
      'ora_number_functions',
      'ora_division',
      'ora_function_results',
      'ora_statement_time',
      'ora_to_number_hex',
      'ora_binary_float',
      'ora_binary_double',
      'ora_nanvl',
      'ora_binary_float_format',
      'ora_raw_long',
      'ora_raw_hex',
      'ora_conversion_functions',
      'ora_character_datatype_functions',
      'ora_regexp_like',
      'ora_regexp_instr',
      'ora_replace',
      'ora_minmax',
      'ora_substr',
      'ora_datetime_datatype_functions',
      'ora_misc_functions',
      'ora_vsize',
      'ora_merge',
      'datatype_and_func_bugs',
      'ora_sysview',
      'ora_view_security',
      'ora_dictionary',
      'ora_arguments',
      'ora_like_operator',
      'ora_like_char',
      'ora_char_blanks',
      'ora_like_bigint',
      'ora_xml_functions',
      'dbms_utility',
      'ora_dbms_output',
      'ora_ascii',
      'ora_stragg',
      'dbms_lock',
      'utl_file',
      'utl_file_putf',
      'utl_raw',
      'utl_encode',
      'utl_url',
      'dbms_session',
      'dbms_transaction',
      'dbms_random',
      'utl_match',
      'dbms_scheduler',
      'dbms_lob',
      'dbms_lob_table',
      'dbms_db_version',
      'alter_session',
      'client_login',
      'ora_context',
      'nls_german_french',
      'ora_number_text',
      'ora_package_search_path',
    ],
    # the tests of UTL_URL convert between character sets
    'regress_args': ['--encoding=UTF8'],
  },
  'tap': {
    'tests': [
      't/001_dbms_scheduler.pl',
      't/002_role_upgrade.pl',
      't/003_number_upgrade.pl',
      't/004_division_dump.pl',
      't/005_char_upgrade.pl',
      't/006_dictionary_upgrade.pl',
      't/007_rowid_tables.pl',
    ],
  },
}
