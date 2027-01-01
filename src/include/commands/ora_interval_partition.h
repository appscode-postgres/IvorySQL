/*-------------------------------------------------------------------------
 *
 * ora_interval_partition.h
 *	  prototypes for ora_interval_partition.c.
 *
 *
 * Portions Copyright (c) 2026, IvorySQL Global Development Team
 *
 * src/include/commands/ora_interval_partition.h
 *
 *-------------------------------------------------------------------------
 */
#ifndef ORA_INTERVAL_PARTITION_H
#define ORA_INTERVAL_PARTITION_H

#include "nodes/parsenodes.h"
#include "utils/numeric.h"
#include "utils/partcache.h"

typedef enum OraPartitionIntervalKind
{
	ORA_INTERVAL_NUMBER,
	ORA_INTERVAL_MONTHS,
	ORA_INTERVAL_TIME,
} OraPartitionIntervalKind;

/* The interval between the partitions of a table */
typedef struct OraPartitionInterval
{
	OraPartitionIntervalKind kind;
	Numeric		number;			/* for numbers */
	int64		value;			/* number of months, or microseconds */
} OraPartitionInterval;

extern void ValidateOraPartitionInterval(const char *value);
extern void OraPartitionIntervalFromText(const char *value,
										 OraPartitionInterval *result);
extern void OraPartitionIntervalFromDatum(Datum value, Oid type,
										  OraPartitionInterval *result);
extern char *OraPartitionIntervalToText(const OraPartitionInterval *interval);
extern void OraCheckPartitionInterval(PartitionKey key,
									  const OraPartitionInterval *interval);
extern void OraCheckIntervalStart(PartitionKey key,
								  const OraPartitionInterval *interval,
								  Datum bound);
extern bool OraIntervalBounds(PartitionKey key,
							  const OraPartitionInterval *interval,
							  Datum start, Datum value,
							  PartitionRangeDatum **lower,
							  PartitionRangeDatum **upper);

#endif							/* ORA_INTERVAL_PARTITION_H */
