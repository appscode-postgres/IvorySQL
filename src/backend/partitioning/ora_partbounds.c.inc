/*-------------------------------------------------------------------------
 *
 * ora_partbounds.c.inc
 *	  Partition bounds for SPLIT PARTITION and MERGE PARTITIONS
 *
 * PostgreSQL 19 was going to have ALTER TABLE ... SPLIT PARTITION and MERGE
 * PARTITIONS, but this was removed before the release.  Oracle has these
 * commands, so they are kept for Oracle mode.  This file has the code as it was
 * before it was removed, plus what ora_partition.c needs, and partbounds.c
 * includes it.  That way the files that come from PostgreSQL are almost
 * unchanged.
 *
 * Only ora_gram.y makes these commands, so they don't exist in PostgreSQL
 * mode.  Partitions with properties that would be lost are refused; see
 * CheckPartitionReplaceable() in ora_partition.c.
 *
 * Portions Copyright (c) 1996-2026, PostgreSQL Global Development Group
 * Portions Copyright (c) 1994, Regents of the University of California
 * Portions Copyright (c) 2026, IvorySQL Global Development Team
 *
 * IDENTIFICATION
 *	  src/backend/partitioning/ora_partbounds.c.inc
 *
 *-------------------------------------------------------------------------
 */

/*
 * check_two_partitions_bounds_range
 *
 * (function for BY RANGE partitioning)
 *
 * This is a helper function for check_partitions_for_split() and
 * calculate_partition_bound_for_merge().  This function compares the upper
 * bound of first_bound and the lower bound of second_bound.  These bounds
 * should be equal except when "defaultPart == true" (this means that one of
 * the split partitions is DEFAULT).  In this case, the upper bound of
 * first_bound can be less than the lower bound of second_bound because
 * the space between these bounds will be included in the DEFAULT partition.
 *
 * parent:			partitioned table
 * first_name:		name of the first partition
 * first_bound:		bound of the first partition
 * second_name:		name of the second partition
 * second_bound:	bound of the second partition
 * defaultPart:		true if one of the new partitions is DEFAULT
 * is_merge:		true indicates the operation is MERGE PARTITIONS;
 * 					false indicates the operation is SPLIT PARTITION.
 * pstate:			pointer to ParseState struct for determining error position
 */
static void
check_two_partitions_bounds_range(Relation parent,
								  RangeVar *first_name,
								  PartitionBoundSpec *first_bound,
								  RangeVar *second_name,
								  PartitionBoundSpec *second_bound,
								  bool defaultPart,
								  bool is_merge,
								  ParseState *pstate)
{
	PartitionKey key = RelationGetPartitionKey(parent);
	PartitionRangeBound *first_upper;
	PartitionRangeBound *second_lower;
	int			cmpval;

	Assert(key->strategy == PARTITION_STRATEGY_RANGE);

	first_upper = make_one_partition_rbound(key, -1, first_bound->upperdatums, false);
	second_lower = make_one_partition_rbound(key, -1, second_bound->lowerdatums, true);

	/*
	 * lower1 argument of partition_rbound_cmp() is set to false for the
	 * correct comparison result of the lower and upper bounds.
	 */
	cmpval = partition_rbound_cmp(key->partnatts,
								  key->partsupfunc,
								  key->partcollation,
								  second_lower->datums, second_lower->kind,
								  false, first_upper);
	if ((!defaultPart && cmpval) || (defaultPart && cmpval < 0))
	{
		PartitionRangeDatum *datum = linitial(second_bound->lowerdatums);

		if (is_merge)
			ereport(ERROR,
					errcode(ERRCODE_INVALID_OBJECT_DEFINITION),
					errmsg("cannot merge partition \"%s\" together with partition \"%s\"",
						   second_name->relname, first_name->relname),
					errdetail("The lower bound of partition \"%s\" is not equal to the upper bound of partition \"%s\".",
							  second_name->relname, first_name->relname),
					errhint("ALTER TABLE ... MERGE PARTITIONS requires the partition bounds to be adjacent."),
					parser_errposition(pstate, datum->location));
		else
			ereport(ERROR,
					errcode(ERRCODE_INVALID_OBJECT_DEFINITION),
					errmsg("cannot split to partition \"%s\" together with partition \"%s\"",
						   second_name->relname, first_name->relname),
					errdetail("The lower bound of partition \"%s\" is not equal to the upper bound of partition \"%s\".",
							  second_name->relname, first_name->relname),
					errhint("ALTER TABLE ... SPLIT PARTITION requires the partition bounds to be adjacent."),
					parser_errposition(pstate, datum->location));
	}
}

/*
 * get_partition_bound_spec
 *
 * Returns the PartitionBoundSpec for the partition with the given OID partOid.
 */
static PartitionBoundSpec *
get_partition_bound_spec(Oid partOid)
{
	HeapTuple	tuple;
	Datum		datum;
	bool		isnull;
	PartitionBoundSpec *boundspec = NULL;

	/* Try fetching the tuple from the catcache, for speed. */
	tuple = SearchSysCache1(RELOID, ObjectIdGetDatum(partOid));
	if (!HeapTupleIsValid(tuple))
		elog(ERROR, "cache lookup failed for relation %u", partOid);

	datum = SysCacheGetAttr(RELOID, tuple,
							Anum_pg_class_relpartbound,
							&isnull);
	if (isnull)
		elog(ERROR, "partition bound for relation %u is null",
			 partOid);

	boundspec = stringToNode(TextDatumGetCString(datum));

	if (!IsA(boundspec, PartitionBoundSpec))
		elog(ERROR, "expected PartitionBoundSpec for relation %u",
			 partOid);

	ReleaseSysCache(tuple);
	return boundspec;
}

/*
 * calculate_partition_bound_for_merge
 *
 * Calculates the bound of the merged partition "spec" by using the bounds of
 * the partitions to be merged.
 *
 * parent:			partitioned table
 * partNames:		names of partitions to be merged
 * partOids:		Oids of partitions to be merged
 * spec (out):		bounds specification of the merged partition
 * pstate:			pointer to ParseState struct to determine error position
 */
void
calculate_partition_bound_for_merge(Relation parent,
									List *partNames,
									List *partOids,
									PartitionBoundSpec *spec,
									ParseState *pstate)
{
	PartitionKey key = RelationGetPartitionKey(parent);
	PartitionBoundSpec *bound;

	Assert(!spec->is_default);

	switch (key->strategy)
	{
		case PARTITION_STRATEGY_RANGE:
			{
				int			i;
				PartitionRangeBound **lower_bounds;
				int			nparts = list_length(partOids);
				List	   *bounds = NIL;

				lower_bounds = palloc0_array(PartitionRangeBound *, nparts);

				/*
				 * Create an array of lower bounds and a list of
				 * PartitionBoundSpec.
				 */
				foreach_oid(partoid, partOids)
				{
					bound = get_partition_bound_spec(partoid);
					i = foreach_current_index(partoid);

					lower_bounds[i] = make_one_partition_rbound(key, i, bound->lowerdatums, true);
					bounds = lappend(bounds, bound);
				}

				/* Sort the array of lower bounds. */
				qsort_arg(lower_bounds, nparts, sizeof(PartitionRangeBound *),
						  qsort_partition_rbound_cmp, key);

				/* Ranges of partitions should be adjacent. */
				for (i = 1; i < nparts; i++)
				{
					int			index = lower_bounds[i]->index;
					int			prev_index = lower_bounds[i - 1]->index;

					check_two_partitions_bounds_range(parent,
													  (RangeVar *) list_nth(partNames, prev_index),
													  (PartitionBoundSpec *) list_nth(bounds, prev_index),
													  (RangeVar *) list_nth(partNames, index),
													  (PartitionBoundSpec *) list_nth(bounds, index),
													  false,
													  true,
													  pstate);
				}

				/*
				 * The lower bound of the first partition is the lower bound
				 * of the merged partition.
				 */
				spec->lowerdatums =
					((PartitionBoundSpec *) list_nth(bounds, lower_bounds[0]->index))->lowerdatums;

				/*
				 * The upper bound of the last partition is the upper bound of
				 * the merged partition.
				 */
				spec->upperdatums =
					((PartitionBoundSpec *) list_nth(bounds, lower_bounds[nparts - 1]->index))->upperdatums;

				pfree(lower_bounds);
				list_free(bounds);
				break;
			}

		case PARTITION_STRATEGY_LIST:
			{
				/* Consolidate bounds for all partitions in the list. */
				foreach_oid(partoid, partOids)
				{
					bound = get_partition_bound_spec(partoid);
					spec->listdatums = list_concat(spec->listdatums, bound->listdatums);
				}
				break;
			}

		default:
			elog(ERROR, "unexpected partition strategy: %d",
				 (int) key->strategy);
	}
}

/*
 * partitions_listdatum_intersection
 *
 * (function for BY LIST partitioning)
 *
 * Function compares lists of values for different partitions.
 * Return a list that contains *one* cell that is present in both list1 and
 * list2.  The returned list is freshly allocated via palloc(), but the
 * cells themselves point to the same objects as the cells of the
 * input lists.
 *
 * Currently, there is no need to collect all common partition datums from the
 * two lists.
 */
static List *
partitions_listdatum_intersection(FmgrInfo *partsupfunc, Oid *partcollation,
								  const List *list1, const List *list2)
{
	List	   *result = NIL;

	if (list1 == NIL || list2 == NIL)
		return result;

	foreach_node(Const, val1, list1)
	{
		bool		isnull1 = val1->constisnull;

		foreach_node(Const, val2, list2)
		{
			if (val2->constisnull)
			{
				if (isnull1)
				{
					result = lappend(result, val1);
					return result;
				}
				continue;
			}
			else if (isnull1)
				continue;

			/* Compare two datum values. */
			if (DatumGetInt32(FunctionCall2Coll(&partsupfunc[0],
												partcollation[0],
												val1->constvalue,
												val2->constvalue)) == 0)
			{
				result = lappend(result, val1);
				return result;
			}
		}
	}

	return result;
}

/*
 * check_partitions_not_overlap_list
 *
 * (function for BY LIST partitioning)
 *
 * This is a helper function for check_partitions_for_split().
 * Checks that the values of the new partitions do not overlap.
 *
 * parent:	partitioned table
 * parts:	array of SinglePartitionSpec structs with info about split partitions
 * nparts:	size of array "parts"
 */
static void
check_partitions_not_overlap_list(Relation parent,
								  SinglePartitionSpec **parts,
								  int nparts,
								  ParseState *pstate)
{
	PartitionKey key PG_USED_FOR_ASSERTS_ONLY = RelationGetPartitionKey(parent);
	int			i,
				j;
	SinglePartitionSpec *sps1,
			   *sps2;
	List	   *overlap;

	Assert(key->strategy == PARTITION_STRATEGY_LIST);

	for (i = 0; i < nparts; i++)
	{
		sps1 = parts[i];

		for (j = i + 1; j < nparts; j++)
		{
			sps2 = parts[j];

			overlap = partitions_listdatum_intersection(&key->partsupfunc[0],
														key->partcollation,
														sps1->bound->listdatums,
														sps2->bound->listdatums);
			if (list_length(overlap) > 0)
			{
				Const	   *val = (Const *) linitial_node(Const, overlap);

				ereport(ERROR,
						errcode(ERRCODE_INVALID_OBJECT_DEFINITION),
						errmsg("new partition \"%s\" would overlap with another new partition \"%s\"",
							   sps1->name->relname, sps2->name->relname),
						parser_errposition(pstate, exprLocation((Node *) val)));
			}
		}
	}
}

/*
 * check_partition_bounds_for_split_range
 *
 * (function for BY RANGE partitioning)
 *
 * Checks that bounds of new partition "spec" are inside bounds of split
 * partition (with Oid splitPartOid). If first=true (this means that "spec" is
 * the first of the new partitions), then the lower bound of "spec" should be
 * equal (or greater than or equal in case defaultPart=true) to the lower
 * bound of the split partition. If last=true (this means that "spec" is the
 * last of the new partitions), then the upper bound of "spec" should be
 * equal (or less than or equal in case defaultPart=true) to the upper bound
 * of the split partition.
 *
 * parent:			partitioned table
 * relname:			name of the new partition
 * spec:			bounds specification of the new partition
 * splitPartOid:	split partition Oid
 * first:			true iff the new partition "spec" is the first of the
 *					new partitions
 * last:			true iff the new partition "spec" is the last of the
 *					new partitions
 * defaultPart:		true iff new partitions contain the DEFAULT partition
 * pstate:			pointer to ParseState struct to determine error position
 */
static void
check_partition_bounds_for_split_range(Relation parent,
									   char *relname,
									   PartitionBoundSpec *spec,
									   Oid splitPartOid,
									   bool first,
									   bool last,
									   bool defaultPart,
									   ParseState *pstate)
{
	PartitionKey key = RelationGetPartitionKey(parent);
	PartitionRangeBound *lower,
			   *upper;
	int			cmpval;

	Assert(key->strategy == PARTITION_STRATEGY_RANGE);
	Assert(spec->strategy == PARTITION_STRATEGY_RANGE);

	lower = make_one_partition_rbound(key, -1, spec->lowerdatums, true);
	upper = make_one_partition_rbound(key, -1, spec->upperdatums, false);

	/*
	 * First, check if the resulting range would be empty with the specified
	 * lower and upper bounds.  partition_rbound_cmp cannot return zero here,
	 * since the lower-bound flags are different.
	 */
	cmpval = partition_rbound_cmp(key->partnatts,
								  key->partsupfunc,
								  key->partcollation,
								  lower->datums, lower->kind,
								  true, upper);
	Assert(cmpval != 0);
	if (cmpval > 0)
	{
		/* Point to the problematic key in the lower datums list. */
		PartitionRangeDatum *datum = list_nth(spec->lowerdatums, cmpval - 1);

		ereport(ERROR,
				errcode(ERRCODE_INVALID_OBJECT_DEFINITION),
				errmsg("empty range bound specified for partition \"%s\"",
					   relname),
				errdetail("Specified lower bound %s is greater than or equal to upper bound %s.",
						  get_range_partbound_string(spec->lowerdatums),
						  get_range_partbound_string(spec->upperdatums)),
				parser_errposition(pstate, exprLocation((Node *) datum)));
	}

	/*
	 * Need to check first and last partitions (from the set of new
	 * partitions)
	 */
	if (first || last)
	{
		PartitionBoundSpec *split_spec = get_partition_bound_spec(splitPartOid);
		PartitionRangeDatum *datum;

		if (first)
		{
			PartitionRangeBound *split_lower;

			split_lower = make_one_partition_rbound(key, -1, split_spec->lowerdatums, true);

			cmpval = partition_rbound_cmp(key->partnatts,
										  key->partsupfunc,
										  key->partcollation,
										  lower->datums, lower->kind,
										  true, split_lower);
			if (cmpval != 0)
				datum = list_nth(spec->lowerdatums, abs(cmpval) - 1);

			/*
			 * The lower bound of "spec" must equal the lower bound of the
			 * split partition.  However, if one of the new partitions is
			 * DEFAULT, then it is ok for the new partition's lower bound to
			 * be greater than that of the split partition.
			 */
			if (!defaultPart)
			{
				if (cmpval != 0)
					ereport(ERROR,
							errcode(ERRCODE_INVALID_OBJECT_DEFINITION),
							errmsg("lower bound of partition \"%s\" is not equal to lower bound of split partition \"%s\"",
								   relname,
								   get_rel_name(splitPartOid)),
							errhint("%s requires the combined bounds of the new partitions to exactly match the bound of the split partition.",
									"ALTER TABLE ... SPLIT PARTITION"),
							parser_errposition(pstate, exprLocation((Node *) datum)));
			}
			else if (cmpval < 0)
				ereport(ERROR,
						errcode(ERRCODE_INVALID_OBJECT_DEFINITION),
						errmsg("lower bound of partition \"%s\" is less than lower bound of split partition \"%s\"",
							   relname,
							   get_rel_name(splitPartOid)),
						errhint("Explicit partition bounds must be contained within the bounds of the split partition when a DEFAULT partition is specified."),
						parser_errposition(pstate, exprLocation((Node *) datum)));
		}

		if (last)
		{
			PartitionRangeBound *split_upper;

			split_upper = make_one_partition_rbound(key, -1, split_spec->upperdatums, false);

			cmpval = partition_rbound_cmp(key->partnatts,
										  key->partsupfunc,
										  key->partcollation,
										  upper->datums, upper->kind,
										  false, split_upper);
			if (cmpval != 0)
				datum = list_nth(spec->upperdatums, abs(cmpval) - 1);

			/*
			 * The upper bound of "spec" must equal the upper bound of the
			 * split partition.  However, if one of the new partitions is
			 * DEFAULT, then it is ok for the new partition's upper bound to
			 * be less than that of the split partition.
			 */
			if (!defaultPart)
			{
				if (cmpval != 0)
					ereport(ERROR,
							errcode(ERRCODE_INVALID_OBJECT_DEFINITION),
							errmsg("upper bound of partition \"%s\" is not equal to upper bound of split partition \"%s\"",
								   relname,
								   get_rel_name(splitPartOid)),
							errhint("%s requires the combined bounds of the new partitions to exactly match the bound of the split partition.",
									"ALTER TABLE ... SPLIT PARTITION"),
							parser_errposition(pstate, exprLocation((Node *) datum)));
			}
			else if (cmpval > 0)
				ereport(ERROR,
						errcode(ERRCODE_INVALID_OBJECT_DEFINITION),
						errmsg("upper bound of partition \"%s\" is greater than upper bound of split partition \"%s\"",
							   relname,
							   get_rel_name(splitPartOid)),
						errhint("Explicit partition bounds must be contained within the bounds of the split partition when a DEFAULT partition is specified."),
						parser_errposition(pstate, exprLocation((Node *) datum)));
		}
	}
}

/*
 * check_partition_bounds_for_split_list
 *
 * (function for BY LIST partitioning)
 *
 * Checks that the bounds of the new partition are inside the bounds of the
 * split partition (with Oid splitPartOid).
 *
 * parent:			partitioned table
 * relname:			name of the new partition
 * spec:			bounds specification of the new partition
 * splitPartOid:	split partition Oid
 * pstate:			pointer to ParseState struct to determine error position
 */
static void
check_partition_bounds_for_split_list(Relation parent, char *relname,
									  PartitionBoundSpec *spec,
									  Oid splitPartOid,
									  ParseState *pstate)
{
	PartitionKey key = RelationGetPartitionKey(parent);
	PartitionDesc partdesc = RelationGetPartitionDesc(parent, false);
	PartitionBoundInfo boundinfo = partdesc->boundinfo;
	int			with = -1;
	bool		overlap = false;
	int			overlap_location = -1;

	Assert(key->strategy == PARTITION_STRATEGY_LIST);
	Assert(spec->strategy == PARTITION_STRATEGY_LIST);
	Assert(boundinfo && boundinfo->strategy == PARTITION_STRATEGY_LIST);

	/*
	 * Search each value of the new partition "spec" in the existing
	 * partitions.  All of them should be in the split partition (with Oid
	 * splitPartOid).
	 */
	foreach_node(Const, val, spec->listdatums)
	{
		overlap_location = exprLocation((Node *) val);
		if (!val->constisnull)
		{
			int			offset;
			bool		equal;

			offset = partition_list_bsearch(&key->partsupfunc[0],
											key->partcollation,
											boundinfo,
											val->constvalue,
											&equal);
			if (offset >= 0 && equal)
			{
				with = boundinfo->indexes[offset];
				if (partdesc->oids[with] != splitPartOid)
				{
					overlap = true;
					break;
				}
			}
			else
				ereport(ERROR,
						errcode(ERRCODE_INVALID_OBJECT_DEFINITION),
						errmsg("new partition \"%s\" cannot have this value because split partition \"%s\" does not have it",
							   relname,
							   get_rel_name(splitPartOid)),
						parser_errposition(pstate, overlap_location));
		}
		else if (partition_bound_accepts_nulls(boundinfo))
		{
			with = boundinfo->null_index;
			if (partdesc->oids[with] != splitPartOid)
			{
				overlap = true;
				break;
			}
		}
		else
			ereport(ERROR,
					errcode(ERRCODE_INVALID_OBJECT_DEFINITION),
					errmsg("new partition \"%s\" cannot have NULL value because split partition \"%s\" does not have it",
						   relname,
						   get_rel_name(splitPartOid)),
					parser_errposition(pstate, overlap_location));
	}

	if (overlap)
	{
		Assert(with >= 0);
		ereport(ERROR,
				errcode(ERRCODE_INVALID_OBJECT_DEFINITION),
				errmsg("new partition \"%s\" would overlap with another (not split) partition \"%s\"",
					   relname, get_rel_name(partdesc->oids[with])),
				parser_errposition(pstate, overlap_location));
	}
}

/*
 * find_value_in_new_partitions_list
 *
 * (function for BY LIST partitioning)
 *
 * Function returns true iff any of the new partitions contains the value
 * "value".
 *
 * partsupfunc:		information about the comparison function associated with
 *					the partition key
 * partcollation:	partitioning collation
 * parts:			pointer to an array with new partition descriptions
 * nparts:			number of new partitions
 * value:			the value that we are looking for
 * isnull:			true if the value that we are looking for is NULL
 */
static bool
find_value_in_new_partitions_list(FmgrInfo *partsupfunc,
								  Oid *partcollation,
								  SinglePartitionSpec **parts,
								  int nparts,
								  Datum value,
								  bool isnull)
{
	for (int i = 0; i < nparts; i++)
	{
		SinglePartitionSpec *sps = parts[i];

		foreach_node(Const, val, sps->bound->listdatums)
		{
			if (isnull && val->constisnull)
				return true;

			if (!isnull && !val->constisnull)
			{
				if (DatumGetInt32(FunctionCall2Coll(&partsupfunc[0],
													partcollation[0],
													val->constvalue,
													value)) == 0)
					return true;
			}
		}
	}
	return false;
}

/*
 * check_parent_values_in_new_partitions
 *
 * (function for BY LIST partitioning)
 *
 * Checks that all values of split partition (with Oid partOid) are contained
 * in new partitions.
 *
 * parent:	partitioned table
 * partOid:	split partition Oid
 * parts:	pointer to an array with new partition descriptions
 * nparts:	number of new partitions
 * pstate:	pointer to ParseState struct to determine error position
 */
static void
check_parent_values_in_new_partitions(Relation parent,
									  Oid partOid,
									  SinglePartitionSpec **parts,
									  int nparts,
									  ParseState *pstate)
{
	PartitionKey key = RelationGetPartitionKey(parent);
	PartitionDesc partdesc = RelationGetPartitionDesc(parent, false);
	PartitionBoundInfo boundinfo = partdesc->boundinfo;
	int			i;
	bool		found = true;
	Datum		datum = PointerGetDatum(NULL);

	Assert(key->strategy == PARTITION_STRATEGY_LIST);

	/*
	 * Special processing for NULL value. Search for a NULL value if the split
	 * partition (partOid) contains it.
	 */
	if (partition_bound_accepts_nulls(boundinfo) &&
		partdesc->oids[boundinfo->null_index] == partOid)
	{
		if (!find_value_in_new_partitions_list(&key->partsupfunc[0],
											   key->partcollation, parts, nparts, datum, true))
			found = false;
	}

	if (!found)
		ereport(ERROR,
				errcode(ERRCODE_INVALID_OBJECT_DEFINITION),
				errmsg("new partitions' combined partition bounds do not contain value (%s) but split partition \"%s\" does",
					   "NULL",
					   get_rel_name(partOid)),
				errhint("%s requires the combined bounds of the new partitions to exactly match the bound of the split partition.",
						"ALTER TABLE ... SPLIT PARTITION"));

	/*
	 * Search all values of split partition with partOid in the PartitionDesc
	 * of partitioned table.
	 */
	for (i = 0; i < boundinfo->ndatums; i++)
	{
		if (partdesc->oids[boundinfo->indexes[i]] == partOid)
		{
			/* We found the value that the split partition contains. */
			datum = boundinfo->datums[i][0];
			if (!find_value_in_new_partitions_list(&key->partsupfunc[0],
												   key->partcollation, parts, nparts, datum, false))
			{
				found = false;
				break;
			}
		}
	}

	if (!found)
	{
		Const	   *notFoundVal;

		/*
		 * Make a Const for getting the string representation of the missing
		 * value.
		 */
		notFoundVal = makeConst(key->parttypid[0],
								key->parttypmod[0],
								key->parttypcoll[0],
								key->parttyplen[0],
								datum,
								false,	/* isnull */
								key->parttypbyval[0]);

		ereport(ERROR,
				errcode(ERRCODE_INVALID_OBJECT_DEFINITION),
				errmsg("new partitions' combined partition bounds do not contain value (%s) but split partition \"%s\" does",
					   deparse_expression((Node *) notFoundVal, NIL, false, false),
					   get_rel_name(partOid)),
				errhint("%s requires the combined bounds of the new partitions to exactly match the bound of the split partition.",
						"ALTER TABLE ... SPLIT PARTITION"));
	}
}

/*
 * split_partition_values_contained_in_new_part
 *
 * (function for BY LIST partitioning)
 *
 * Returns true if all values in the LIST bound of the partition being split
 * are contained in the specified non-DEFAULT replacement partition's bound.
 *
 * The caller must already have verified containment in the other direction,
 * so this check is sufficient to prove that the two LIST bounds are equal.
 */
static bool
split_partition_values_contained_in_new_part(Relation parent,
											 Oid splitPartOid,
											 SinglePartitionSpec *part)
{
	PartitionKey key = RelationGetPartitionKey(parent);
	PartitionDesc partdesc = RelationGetPartitionDesc(parent, false);
	PartitionBoundInfo boundinfo = partdesc->boundinfo;
	SinglePartitionSpec *parts[1];
	Datum		datum = PointerGetDatum(NULL);

	Assert(key->strategy == PARTITION_STRATEGY_LIST);

	parts[0] = part;

	/*
	 * Special processing for NULL value.  Search for a NULL value if the
	 * split partition contains it.
	 */
	if (partition_bound_accepts_nulls(boundinfo) &&
		partdesc->oids[boundinfo->null_index] == splitPartOid)
	{
		if (!find_value_in_new_partitions_list(&key->partsupfunc[0],
											   key->partcollation, parts, 1,
											   datum, true))
			return false;
	}

	/*
	 * Search all values of the split partition in the single non-DEFAULT
	 * replacement partition.
	 */
	for (int i = 0; i < boundinfo->ndatums; i++)
	{
		if (partdesc->oids[boundinfo->indexes[i]] == splitPartOid)
		{
			datum = boundinfo->datums[i][0];

			if (!find_value_in_new_partitions_list(&key->partsupfunc[0],
												   key->partcollation, parts, 1,
												   datum, false))
				return false;
		}
	}

	return true;
}

/*
 * check_split_partition_not_same_bound
 *
 * Reject splitting a non-DEFAULT partition into one non-DEFAULT partition
 * with the original bound plus a DEFAULT partition.  That form does not
 * perform a real split; it merely adds a DEFAULT partition to the parent
 * table through the split-partition path.  Users should use
 * CREATE TABLE ... PARTITION OF ... DEFAULT or ALTER TABLE ... ATTACH
 * PARTITION ... DEFAULT for that.
 *
 * Must be called after the per-partition bound validation in
 * check_partitions_for_split() so that containment of new bounds within the
 * split partition is already established.  Given containment, RANGE bounds
 * are equal iff their lower and upper rbounds match; LIST bound sets are
 * equal iff the split partition's values are also contained in the new
 * partition (the containment is then bidirectional).  Both checks go
 * through the partition operator family (partition_rbound_cmp /
 * find_value_in_new_partitions_list) rather than byte equality, so e.g.
 * -0.0 and 0.0 -- which have different bit patterns but compare equal
 * under float8 -- are correctly recognised as the same bound.
 */
static void
check_split_partition_not_same_bound(Relation parent,
									 Oid splitPartOid,
									 SinglePartitionSpec **parts,
									 int nparts,
									 ParseState *pstate)
{
	PartitionKey key = RelationGetPartitionKey(parent);
	PartitionBoundSpec *new_spec;
	PartitionBoundSpec *split_spec;

	if (nparts != 1)
		return;

	new_spec = parts[0]->bound;
	split_spec = get_partition_bound_spec(splitPartOid);

	Assert(new_spec->strategy == split_spec->strategy);

	if (key->strategy == PARTITION_STRATEGY_RANGE)
	{
		PartitionRangeBound *new_lower;
		PartitionRangeBound *new_upper;
		PartitionRangeBound *split_lower;
		PartitionRangeBound *split_upper;

		new_lower = make_one_partition_rbound(key, -1, new_spec->lowerdatums, true);
		new_upper = make_one_partition_rbound(key, -1, new_spec->upperdatums, false);
		split_lower = make_one_partition_rbound(key, -1, split_spec->lowerdatums, true);
		split_upper = make_one_partition_rbound(key, -1, split_spec->upperdatums, false);

		if (partition_rbound_cmp(key->partnatts, key->partsupfunc,
								 key->partcollation,
								 new_lower->datums, new_lower->kind, true,
								 split_lower) != 0)
			return;
		if (partition_rbound_cmp(key->partnatts, key->partsupfunc,
								 key->partcollation,
								 new_upper->datums, new_upper->kind, false,
								 split_upper) != 0)
			return;
	}
	else
	{
		Assert(key->strategy == PARTITION_STRATEGY_LIST);

		if (!split_partition_values_contained_in_new_part(parent, splitPartOid,
														  parts[0]))
			return;
	}

	ereport(ERROR,
			errcode(ERRCODE_INVALID_OBJECT_DEFINITION),
			errmsg("cannot split partition \"%s\" only to add a DEFAULT partition",
				   get_rel_name(splitPartOid)),
			errdetail("The non-DEFAULT partition would keep the same partition bound."),
			errhint("Use CREATE TABLE ... PARTITION OF ... DEFAULT to add a DEFAULT partition."),
			parser_errposition(pstate, parts[0]->name->location));
}

/*
 * check_partitions_for_split
 *
 * Checks new partitions for the SPLIT PARTITION command:
 * 1. Bounds of new partitions should not overlap with new and existing
 *	  partitions.
 * 2. In the case when new or existing partitions contain the DEFAULT
 *	  partition, new partitions can have any bounds inside the split partition
 *	  bound (can be spaces between partition bounds).
 * 3. In case new partitions don't contain the DEFAULT partition and the
 *	  partitioned table does not have the DEFAULT partition, the following
 *	  should be true: the sum of the bounds of new partitions should be equal
 *	  to the bound of the split partition.
 *
 * parent:			partitioned table
 * splitPartOid:	split partition Oid
 * partlist:		list of new partitions after partition split
 * pstate:			pointer to ParseState struct for determine error position
 */
void
check_partitions_for_split(Relation parent,
						   Oid splitPartOid,
						   List *partlist,
						   ParseState *pstate)
{
	PartitionKey key;
	char		strategy;
	Oid			defaultPartOid;
	bool		isSplitPartDefault;
	bool		createDefaultPart = false;
	int			default_index = -1;
	int			i;
	SinglePartitionSpec **new_parts;
	SinglePartitionSpec *spsPrev = NULL;

	/*
	 * nparts counts the number of split partitions, but it exclude the
	 * default partition.
	 */
	int			nparts = 0;

	key = RelationGetPartitionKey(parent);
	strategy = get_partition_strategy(key);

	defaultPartOid =
		get_default_oid_from_partdesc(RelationGetPartitionDesc(parent, true));

	Assert(strategy == PARTITION_STRATEGY_RANGE ||
		   strategy == PARTITION_STRATEGY_LIST);

	/*
	 * Make an array new_parts with new partitions except the DEFAULT
	 * partition.
	 */
	new_parts = palloc0_array(SinglePartitionSpec *, list_length(partlist));

	/* isSplitPartDefault flag: is split partition a DEFAULT partition? */
	isSplitPartDefault = (defaultPartOid == splitPartOid);

	foreach_node(SinglePartitionSpec, sps, partlist)
	{
		if (sps->bound->is_default)
			default_index = foreach_current_index(sps);
		else
			new_parts[nparts++] = sps;
	}

	/* An indicator that the DEFAULT partition will be created. */
	if (default_index != -1)
	{
		createDefaultPart = true;
		Assert(nparts == list_length(partlist) - 1);
	}

	if (strategy == PARTITION_STRATEGY_RANGE)
	{
		PartitionRangeBound **lower_bounds;
		SinglePartitionSpec **tmp_new_parts;

		/*
		 * To simplify the check for ranges of new partitions, we need to sort
		 * all partitions in ascending order of their bounds (we compare the
		 * lower bound only).
		 */
		lower_bounds = palloc0_array(PartitionRangeBound *, nparts);

		/* Create an array of lower bounds. */
		for (i = 0; i < nparts; i++)
		{
			lower_bounds[i] = make_one_partition_rbound(key, i,
														new_parts[i]->bound->lowerdatums, true);
		}

		/* Sort the array of lower bounds. */
		qsort_arg(lower_bounds, nparts, sizeof(PartitionRangeBound *),
				  qsort_partition_rbound_cmp, (void *) key);

		/* Reorder the array of partitions. */
		tmp_new_parts = new_parts;
		new_parts = palloc0_array(SinglePartitionSpec *, nparts);
		for (i = 0; i < nparts; i++)
			new_parts[i] = tmp_new_parts[lower_bounds[i]->index];

		pfree(tmp_new_parts);
		pfree(lower_bounds);
	}

	for (i = 0; i < nparts; i++)
	{
		SinglePartitionSpec *sps = new_parts[i];

		if (isSplitPartDefault)
		{
			/*
			 * When the split partition is the DEFAULT partition, we can use
			 * any free ranges - as when creating a new partition.
			 */
			check_new_partition_bound(sps->name->relname, parent, sps->bound,
									  pstate);
		}
		else
		{
			/*
			 * Checks that the bounds of the current partition are inside the
			 * bounds of the split partition. For range partitioning: checks
			 * that the upper bound of the previous partition is equal to the
			 * lower bound of the current partition. For list partitioning:
			 * checks that the split partition contains all values of the
			 * current partition.
			 */
			if (strategy == PARTITION_STRATEGY_RANGE)
			{
				bool		first = (i == 0);
				bool		last = (i == (nparts - 1));

				check_partition_bounds_for_split_range(parent, sps->name->relname, sps->bound,
													   splitPartOid, first, last,
													   createDefaultPart, pstate);
			}
			else
				check_partition_bounds_for_split_list(parent, sps->name->relname,
													  sps->bound, splitPartOid, pstate);
		}

		/* Ranges of new partitions should not overlap. */
		if (strategy == PARTITION_STRATEGY_RANGE && spsPrev)
			check_two_partitions_bounds_range(parent, spsPrev->name, spsPrev->bound,
											  sps->name, sps->bound,
											  createDefaultPart,
											  false,
											  pstate);

		spsPrev = sps;
	}

	if (strategy == PARTITION_STRATEGY_LIST)
	{
		/* Values of new partitions should not overlap. */
		check_partitions_not_overlap_list(parent, new_parts, nparts,
										  pstate);

		/*
		 * Need to check that all values of the split partition are contained
		 * in the new partitions. Skip this check if the DEFAULT partition
		 * exists.
		 */
		if (!createDefaultPart)
			check_parent_values_in_new_partitions(parent, splitPartOid,
												  new_parts, nparts, pstate);
	}

	/*
	 * Reject the degenerate form where the single non-DEFAULT replacement
	 * partition keeps the bound of the split partition; the command then does
	 * nothing beyond adding a DEFAULT partition.  Containment was established
	 * by the per-partition validation above, so an equality check is enough.
	 */
	if (!isSplitPartDefault && createDefaultPart)
		check_split_partition_not_same_bound(parent, splitPartOid, new_parts,
											 nparts, pstate);

	pfree(new_parts);
}
