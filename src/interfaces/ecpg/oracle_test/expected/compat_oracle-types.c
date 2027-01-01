/* Processed by ecpg (regression mode) */
/* These include files are added by the preprocessor */
#include <ecpglib.h>
#include <ecpgerrno.h>
#include <sqlca.h>
/* End of automatic include section */
#define ECPGdebug(X,Y) ECPGdebug((X)+100,(Y))

#line 1 "types.pgc"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>


#line 1 "regression.h"






#line 5 "types.pgc"


#line 1 "sqlda.h"
#ifndef ECPG_SQLDA_H
#define ECPG_SQLDA_H

#ifdef _ECPG_INFORMIX_H

#include "sqlda-compat.h"
typedef struct sqlvar_compat sqlvar_t;
typedef struct sqlda_compat sqlda_t;

#else

#include "sqlda-native.h"
typedef struct sqlvar_struct sqlvar_t;
typedef struct sqlda_struct sqlda_t;

#endif

#endif							/* ECPG_SQLDA_H */

#line 6 "types.pgc"


#line 1 "pgtypes_numeric.h"
#ifndef PGTYPES_NUMERIC
#define PGTYPES_NUMERIC

#include <pgtypes.h>

#define NUMERIC_POS						0x0000
#define NUMERIC_NEG						0x4000
#define NUMERIC_NAN						0xC000
#define NUMERIC_NULL						0xF000
#define NUMERIC_MAX_PRECISION			1000
#define NUMERIC_MAX_DISPLAY_SCALE		NUMERIC_MAX_PRECISION
#define NUMERIC_MIN_DISPLAY_SCALE		0
#define NUMERIC_MIN_SIG_DIGITS			16

#define DECSIZE 30

typedef unsigned char NumericDigit;
typedef struct
{
	int			ndigits;		/* number of digits in digits[] - can be 0! */
	int			weight;			/* weight of first digit */
	int			rscale;			/* result scale */
	int			dscale;			/* display scale */
	int			sign;			/* NUMERIC_POS, NUMERIC_NEG, or NUMERIC_NAN */
	NumericDigit *buf;			/* start of alloc'd space for digits[] */
	NumericDigit *digits;		/* decimal digits */
} numeric;

typedef struct
{
	int			ndigits;		/* number of digits in digits[] - can be 0! */
	int			weight;			/* weight of first digit */
	int			rscale;			/* result scale */
	int			dscale;			/* display scale */
	int			sign;			/* NUMERIC_POS, NUMERIC_NEG, or NUMERIC_NAN */
	NumericDigit digits[DECSIZE];	/* decimal digits */
} decimal;

#ifdef __cplusplus
extern "C"
{
#endif

numeric    *PGTYPESnumeric_new(void);
decimal    *PGTYPESdecimal_new(void);
void		PGTYPESnumeric_free(numeric *var);
void		PGTYPESdecimal_free(decimal *var);
numeric    *PGTYPESnumeric_from_asc(char *str, char **endptr);
char	   *PGTYPESnumeric_to_asc(numeric *num, int dscale);
int			PGTYPESnumeric_add(numeric *var1, numeric *var2, numeric *result);
int			PGTYPESnumeric_sub(numeric *var1, numeric *var2, numeric *result);
int			PGTYPESnumeric_mul(numeric *var1, numeric *var2, numeric *result);
int			PGTYPESnumeric_div(numeric *var1, numeric *var2, numeric *result);
int			PGTYPESnumeric_cmp(numeric *var1, numeric *var2);
int			PGTYPESnumeric_from_int(signed int int_val, numeric *var);
int			PGTYPESnumeric_from_long(signed long int long_val, numeric *var);
int			PGTYPESnumeric_copy(numeric *src, numeric *dst);
int			PGTYPESnumeric_from_double(double d, numeric *dst);
int			PGTYPESnumeric_to_double(numeric *nv, double *dp);
int			PGTYPESnumeric_to_int(numeric *nv, int *ip);
int			PGTYPESnumeric_to_long(numeric *nv, long *lp);
int			PGTYPESnumeric_to_decimal(numeric *src, decimal *dst);
int			PGTYPESnumeric_from_decimal(decimal *src, numeric *dst);

#ifdef __cplusplus
}
#endif

#endif							/* PGTYPES_NUMERIC */

#line 7 "types.pgc"


/* Oracle's data types in SQL descriptors and in an SQLDA */

static void
dump_sqlda(sqlda_t *sqlda)
{
	for (int i = 0; i < sqlda->sqld; i++)
	{
		sqlvar_t   *v = &sqlda->sqlvar[i];

		printf("%s: ", v->sqlname.data);
		if (v->sqlind && *v->sqlind == -1)
			printf("type %d, null\n", v->sqltype);
		else if (v->sqltype == ECPGt_numeric)
		{
			char	   *val = PGTYPESnumeric_to_asc((numeric *) v->sqldata, -1);

			printf("numeric %s\n", val);
			PGTYPESchar_free(val);
		}
		else if (v->sqltype == ECPGt_double)
			printf("double %g\n", *(double *) v->sqldata);
		else if (v->sqltype == ECPGt_float)
			printf("float %g\n", *(float *) v->sqldata);
		else if (v->sqltype == ECPGt_char)
			printf("char '%s'\n", v->sqldata);
		else
			printf("type %d\n", v->sqltype);
	}
}

int
main(void)
{
	sqlda_t    *sqlda = NULL;

	/* exec sql begin declare section */
				
				
				
			
			
	    
	
#line 45 "types.pgc"
 int count ;
 
#line 46 "types.pgc"
 int type ;
 
#line 47 "types.pgc"
 int code ;
 
#line 48 "types.pgc"
 char name [ 20 ] ;
 
#line 49 "types.pgc"
 double d [ 2 ] ;
 
#line 50 "types.pgc"
 numeric * num ;
/* exec sql end declare section */
#line 51 "types.pgc"


	ECPGdebug(1, stderr);
	/* exec sql whenever sqlerror  stop ; */
#line 54 "types.pgc"


	{ ECPGconnect(__LINE__, 3, "ecpg1_regression" , NULL, NULL , NULL, 0); 
#line 56 "types.pgc"

if (sqlca.sqlcode < 0) exit (1);}
#line 56 "types.pgc"

	{ ECPGdo(__LINE__, 3, 1, NULL, 0, ECPGst_normal, "set nls_date_format to 'YYYY-MM-DD HH24:MI:SS'", ECPGt_EOIT, ECPGt_EORT);
#line 57 "types.pgc"

if (sqlca.sqlcode < 0) exit (1);}
#line 57 "types.pgc"

	{ ECPGdo(__LINE__, 3, 1, NULL, 0, ECPGst_normal, "set nls_timestamp_format to 'YYYY-MM-DD HH24:MI:SS.FF3'", ECPGt_EOIT, ECPGt_EORT);
#line 58 "types.pgc"

if (sqlca.sqlcode < 0) exit (1);}
#line 58 "types.pgc"

	{ ECPGdo(__LINE__, 3, 1, NULL, 0, ECPGst_normal, "create table ora_types ( n number , n2 numeric ( 5 , 2 ) , i integer , f float , bf binary_float , bd binary_double , vc varchar2 ( 10 ) , c char ( 3 ) , d date , ts timestamp ( 3 ) )", ECPGt_EOIT, ECPGt_EORT);
#line 61 "types.pgc"

if (sqlca.sqlcode < 0) exit (1);}
#line 61 "types.pgc"

	{ ECPGdo(__LINE__, 3, 1, NULL, 0, ECPGst_normal, "insert into ora_types values ( 0.1 , 1.255 , 3 , 0.25 , 1.5 , 2.5 , 'abc' , 'x' , to_date ( '2024-02-29 12:30:00' , 'YYYY-MM-DD HH24:MI:SS' ) , to_timestamp ( '2024-02-29 12:30:00.125' , 'YYYY-MM-DD HH24:MI:SS.FF3' ) )", ECPGt_EOIT, ECPGt_EORT);
#line 64 "types.pgc"

if (sqlca.sqlcode < 0) exit (1);}
#line 64 "types.pgc"

	{ ECPGdo(__LINE__, 3, 1, NULL, 0, ECPGst_normal, "insert into ora_types ( n ) values ( 12345678901234567890 )", ECPGt_EOIT, ECPGt_EORT);
#line 65 "types.pgc"

if (sqlca.sqlcode < 0) exit (1);}
#line 65 "types.pgc"


	/* host variables */
	num = PGTYPESnumeric_new();
	{ ECPGdo(__LINE__, 3, 1, NULL, 0, ECPGst_normal, "select n from ora_types order by n", ECPGt_EOIT, 
	ECPGt_double,(d),(long)1,(long)2,sizeof(double), 
	ECPGt_NO_INDICATOR, NULL , 0L, 0L, 0L, ECPGt_EORT);
#line 69 "types.pgc"

if (sqlca.sqlcode < 0) exit (1);}
#line 69 "types.pgc"

	printf("array of NUMBER: %g %g\n", d[0], d[1]);
	{ ECPGdo(__LINE__, 3, 1, NULL, 0, ECPGst_normal, "select n2 from ora_types where n2 > 0", ECPGt_EOIT, 
	ECPGt_numeric,&(num),(long)1,(long)0,sizeof(numeric), 
	ECPGt_NO_INDICATOR, NULL , 0L, 0L, 0L, ECPGt_EORT);
#line 71 "types.pgc"

if (sqlca.sqlcode < 0) exit (1);}
#line 71 "types.pgc"

	printf("digits after the point: %d\n", num->dscale);
	PGTYPESnumeric_free(num);

	/* SQLDA */
	{ ECPGprepare(__LINE__, NULL, 0, "st", "SELECT * FROM ora_types ORDER BY n");
#line 76 "types.pgc"

if (sqlca.sqlcode < 0) exit (1);}
#line 76 "types.pgc"

	/* declare cur cursor for $1 */
#line 77 "types.pgc"

	{ ECPGdo(__LINE__, 3, 1, NULL, 0, ECPGst_normal, "declare cur cursor for $1", 
	ECPGt_char_variable,(ECPGprepared_statement(NULL, "st", __LINE__)),(long)1,(long)1,(1)*sizeof(char), 
	ECPGt_NO_INDICATOR, NULL , 0L, 0L, 0L, ECPGt_EOIT, ECPGt_EORT);
#line 78 "types.pgc"

if (sqlca.sqlcode < 0) exit (1);}
#line 78 "types.pgc"

	{ ECPGdo(__LINE__, 3, 1, NULL, 0, ECPGst_normal, "fetch 1 from cur", ECPGt_EOIT, 
	ECPGt_sqlda, &sqlda, 0L, 0L, 0L, 
	ECPGt_NO_INDICATOR, NULL , 0L, 0L, 0L, ECPGt_EORT);
#line 79 "types.pgc"

if (sqlca.sqlcode < 0) exit (1);}
#line 79 "types.pgc"

	dump_sqlda(sqlda);
	{ ECPGdo(__LINE__, 3, 1, NULL, 0, ECPGst_normal, "fetch 1 from cur", ECPGt_EOIT, 
	ECPGt_sqlda, &sqlda, 0L, 0L, 0L, 
	ECPGt_NO_INDICATOR, NULL , 0L, 0L, 0L, ECPGt_EORT);
#line 81 "types.pgc"

if (sqlca.sqlcode < 0) exit (1);}
#line 81 "types.pgc"

	dump_sqlda(sqlda);
	free(sqlda);

	/* SQL descriptor */
	ECPGallocate_desc(__LINE__, "descr");
#line 86 "types.pgc"

if (sqlca.sqlcode < 0) exit (1);
#line 86 "types.pgc"

	{ ECPGdo(__LINE__, 3, 1, NULL, 0, ECPGst_normal, "move backward all in cur", ECPGt_EOIT, ECPGt_EORT);
#line 87 "types.pgc"

if (sqlca.sqlcode < 0) exit (1);}
#line 87 "types.pgc"

	{ ECPGdo(__LINE__, 3, 1, NULL, 0, ECPGst_normal, "fetch 1 from cur", ECPGt_EOIT, 
	ECPGt_descriptor, "descr", 1L, 1L, 1L, 
	ECPGt_NO_INDICATOR, NULL , 0L, 0L, 0L, ECPGt_EORT);
#line 88 "types.pgc"

if (sqlca.sqlcode < 0) exit (1);}
#line 88 "types.pgc"

	{ ECPGget_desc_header(__LINE__, "descr", &(count));

#line 89 "types.pgc"

if (sqlca.sqlcode < 0) exit (1);}
#line 89 "types.pgc"

	for (int i = 1; i <= count; i++)
	{
		/* exec sql begin declare section */
					  
		
#line 93 "types.pgc"
 int item = i ;
/* exec sql end declare section */
#line 94 "types.pgc"


		{ ECPGget_desc(__LINE__, "descr", item,ECPGd_di_code,
	ECPGt_int,&(code),(long)1,(long)1,sizeof(int), ECPGd_type,
	ECPGt_int,&(type),(long)1,(long)1,sizeof(int), ECPGd_name,
	ECPGt_char,(name),(long)20,(long)1,(20)*sizeof(char), ECPGd_EODT);

#line 97 "types.pgc"

if (sqlca.sqlcode < 0) exit (1);}
#line 97 "types.pgc"

		printf("%s: type %d, code %d\n", name, type, code);
	}
	ECPGdeallocate_desc(__LINE__, "descr");
#line 100 "types.pgc"

if (sqlca.sqlcode < 0) exit (1);
#line 100 "types.pgc"

	{ ECPGdo(__LINE__, 3, 1, NULL, 0, ECPGst_normal, "close cur", ECPGt_EOIT, ECPGt_EORT);
#line 101 "types.pgc"

if (sqlca.sqlcode < 0) exit (1);}
#line 101 "types.pgc"


	{ ECPGdo(__LINE__, 3, 1, NULL, 0, ECPGst_normal, "drop table ora_types", ECPGt_EOIT, ECPGt_EORT);
#line 103 "types.pgc"

if (sqlca.sqlcode < 0) exit (1);}
#line 103 "types.pgc"

	{ ECPGtrans(__LINE__, NULL, "commit");
#line 104 "types.pgc"

if (sqlca.sqlcode < 0) exit (1);}
#line 104 "types.pgc"

	{ ECPGdisconnect(__LINE__, "CURRENT");
#line 105 "types.pgc"

if (sqlca.sqlcode < 0) exit (1);}
#line 105 "types.pgc"


	return 0;
}
