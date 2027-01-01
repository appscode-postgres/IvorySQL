/*-------------------------------------------------------------------------
 *
 * ora_split_merge_utilcmd.c.inc
 *	  Parse analysis of ALTER TABLE ... SPLIT PARTITION and MERGE PARTITIONS
 *
 * PostgreSQL 19 was going to have ALTER TABLE ... SPLIT PARTITION and MERGE
 * PARTITIONS, but this was removed before the release.  Oracle has these
 * commands, so they are kept for Oracle mode.  This file has the code as it was
 * before it was removed, plus what ora_partition.c needs, and parse_utilcmd.c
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
 *	  src/backend/parser/ora_split_merge_utilcmd.c.inc
 *
 *-------------------------------------------------------------------------
 */

/*
 * checkPartition
 * Check whether partRelOid is a leaf partition of the parent table (rel).
 * isMerge: true indicates the operation is "ALTER TABLE ... MERGE PARTITIONS";
 * false indicates the operation is "ALTER TABLE ... SPLIT PARTITION".
 */
static void
checkPartition(Relation rel, Oid partRelOid, bool isMerge)
{
	Relation	partRel;

	partRel = table_open(partRelOid, NoLock);

	if (partRel->rd_rel->relkind != RELKIND_RELATION)
		ereport(ERROR,
				errcode(ERRCODE_WRONG_OBJECT_TYPE),
				errmsg("\"%s\" is not a table", RelationGetRelationName(partRel)),
				isMerge
				? errhint("ALTER TABLE ... MERGE PARTITIONS can only merge partitions that don't have sub-partitions.")
				: errhint("ALTER TABLE ... SPLIT PARTITION can only split partitions that don't have sub-partitions."));

	if (!partRel->rd_rel->relispartition)
		ereport(ERROR,
				errcode(ERRCODE_WRONG_OBJECT_TYPE),
				errmsg("\"%s\" is not a partition of partitioned table \"%s\"",
					   RelationGetRelationName(partRel), RelationGetRelationName(rel)),
				isMerge
				? errhint("ALTER TABLE ... MERGE PARTITIONS can only merge partitions that don't have sub-partitions.")
				: errhint("ALTER TABLE ... SPLIT PARTITION can only split partitions that don't have sub-partitions."));

	if (get_partition_parent(partRelOid, false) != RelationGetRelid(rel))
		ereport(ERROR,
				errcode(ERRCODE_OBJECT_NOT_IN_PREREQUISITE_STATE),
				errmsg("relation \"%s\" is not a partition of relation \"%s\"",
					   RelationGetRelationName(partRel), RelationGetRelationName(rel)),
				isMerge
				? errhint("ALTER TABLE ... MERGE PARTITIONS can only merge partitions that don't have sub-partitions.")
				: errhint("ALTER TABLE ... SPLIT PARTITION can only split partitions that don't have sub-partitions."));

	table_close(partRel, NoLock);
}

/*
 * transformPartitionCmdForSplit -
 *		analyze the ALTER TABLE ... SPLIT PARTITION command
 *
 * For each new partition, sps->bound is set to the transformed value of bound.
 * Does checks for bounds of new partitions.
 */
static void
transformPartitionCmdForSplit(CreateStmtContext *cxt, PartitionCmd *partcmd)
{
	Relation	parent = cxt->rel;
	PartitionKey key;
	char		strategy;
	Oid			splitPartOid;
	Oid			defaultPartOid;
	int			default_index = -1;
	bool		isSplitPartDefault;
	ListCell   *listptr,
			   *listptr2;
	List	   *splitlist;

	splitlist = partcmd->partlist;
	if (list_length(splitlist) < 2)
		ereport(ERROR,
				errcode(ERRCODE_INVALID_OBJECT_DEFINITION),
				errmsg("list of new partitions must contain at least two partitions"));

	key = RelationGetPartitionKey(parent);
	strategy = get_partition_strategy(key);
	defaultPartOid = get_default_oid_from_partdesc(RelationGetPartitionDesc(parent, true));

	/* Transform partition bounds for all partitions in the list: */
	foreach_node(SinglePartitionSpec, sps, splitlist)
	{
		sps->bound = transformPartitionBound(cxt->pstate, parent, sps->bound);
	}

	/*
	 * Open and lock the partition, check ownership along the way. We need to
	 * use AccessExclusiveLock here because this split partition will be
	 * detached, then dropped in ATExecSplitPartition.
	 */
	splitPartOid = RangeVarGetRelidExtended(partcmd->name, AccessExclusiveLock,
											0, RangeVarCallbackOwnsRelation,
											NULL);

	checkPartition(parent, splitPartOid, false);
	CheckPartitionReplaceable(parent, splitPartOid,
							  linitial_node(SinglePartitionSpec, splitlist)->options);

	switch (strategy)
	{
		case PARTITION_STRATEGY_LIST:
		case PARTITION_STRATEGY_RANGE:
			{
				foreach_node(SinglePartitionSpec, sps, splitlist)
				{
					if (sps->bound->is_default)
					{
						if (default_index != -1)
							ereport(ERROR,
									errcode(ERRCODE_INVALID_OBJECT_DEFINITION),
									errmsg("cannot specify more than one DEFAULT partition"),
									parser_errposition(cxt->pstate, sps->name->location));

						default_index = foreach_current_index(sps);
					}
				}
			}
			break;

		case PARTITION_STRATEGY_HASH:
			ereport(ERROR,
					errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
					errmsg("partition of hash-partitioned table cannot be split"));
			break;

		default:
			elog(ERROR, "unexpected partition strategy: %d",
				 (int) key->strategy);
			break;
	}

	/* isSplitPartDefault: is the being split partition a DEFAULT partition? */
	isSplitPartDefault = (defaultPartOid == splitPartOid);

	if (isSplitPartDefault && default_index == -1)
		ereport(ERROR,
				errcode(ERRCODE_INVALID_OBJECT_DEFINITION),
				errmsg("cannot split DEFAULT partition \"%s\"",
					   get_rel_name(splitPartOid)),
				errhint("To split a DEFAULT partition, one of the new partitions must be DEFAULT."));

	/*
	 * If the partition being split is not the DEFAULT partition, but the
	 * DEFAULT partition exists, then none of the resulting split partitions
	 * can be the DEFAULT.
	 */
	if (!isSplitPartDefault && (default_index != -1) && OidIsValid(defaultPartOid))
	{
		SinglePartitionSpec *spsDef =
			(SinglePartitionSpec *) list_nth(splitlist, default_index);

		ereport(ERROR,
				errcode(ERRCODE_INVALID_OBJECT_DEFINITION),
				errmsg("cannot split non-DEFAULT partition \"%s\"",
					   get_rel_name(splitPartOid)),
				errdetail("New partition cannot be DEFAULT because DEFAULT partition \"%s\" already exists.",
						  get_rel_name(defaultPartOid)),
				parser_errposition(cxt->pstate, spsDef->name->location));
	}

	foreach(listptr, splitlist)
	{
		Oid			nspid;
		SinglePartitionSpec *sps = (SinglePartitionSpec *) lfirst(listptr);
		RangeVar   *name = sps->name;

		nspid = RangeVarGetCreationNamespace(sps->name);

		/* Partitions in the list should have different names. */
		for_each_cell(listptr2, splitlist, lnext(splitlist, listptr))
		{
			Oid			nspid2;
			SinglePartitionSpec *sps2 = (SinglePartitionSpec *) lfirst(listptr2);
			RangeVar   *name2 = sps2->name;

			if (equal(name, name2))
				ereport(ERROR,
						errcode(ERRCODE_DUPLICATE_TABLE),
						errmsg("partition with name \"%s\" is already used", name->relname),
						parser_errposition(cxt->pstate, name2->location));

			nspid2 = RangeVarGetCreationNamespace(sps2->name);

			if (nspid2 == nspid && strcmp(name->relname, name2->relname) == 0)
				ereport(ERROR,
						errcode(ERRCODE_DUPLICATE_TABLE),
						errmsg("partition with name \"%s\" is already used", name->relname),
						parser_errposition(cxt->pstate, name2->location));
		}
	}

	/* Then we should check partitions with transformed bounds. */
	check_partitions_for_split(parent, splitPartOid, splitlist, cxt->pstate);
}

/*
 * transformPartitionCmdForMerge -
 *		analyze the ALTER TABLE ... MERGE PARTITIONS command
 *
 * Does simple checks for merged partitions. Calculates bound of the resulting
 * partition.
 */
static void
transformPartitionCmdForMerge(CreateStmtContext *cxt, PartitionCmd *partcmd)
{
	Oid			defaultPartOid;
	Oid			partOid;
	Relation	parent = cxt->rel;
	PartitionKey key;
	char		strategy;
	ListCell   *listptr,
			   *listptr2;
	bool		isDefaultPart = false;
	List	   *partOids = NIL;

	if (list_length(partcmd->partlist) < 2)
		ereport(ERROR,
				errcode(ERRCODE_INVALID_OBJECT_DEFINITION),
				errmsg("list of partitions to be merged should include at least two partitions"));

	key = RelationGetPartitionKey(parent);
	strategy = get_partition_strategy(key);

	if (strategy == PARTITION_STRATEGY_HASH)
		ereport(ERROR,
				errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				errmsg("partition of hash-partitioned table cannot be merged"));

	/* Does the partitioned table (parent) have a default partition? */
	defaultPartOid = get_default_oid_from_partdesc(RelationGetPartitionDesc(parent, true));

	foreach(listptr, partcmd->partlist)
	{
		RangeVar   *name = (RangeVar *) lfirst(listptr);

		/* Partitions in the list should have different names. */
		for_each_cell(listptr2, partcmd->partlist, lnext(partcmd->partlist, listptr))
		{
			RangeVar   *name2 = (RangeVar *) lfirst(listptr2);

			if (equal(name, name2))
				ereport(ERROR,
						errcode(ERRCODE_DUPLICATE_TABLE),
						errmsg("partition with name \"%s\" is already used", name->relname),
						parser_errposition(cxt->pstate, name2->location));
		}

		/*
		 * Search the DEFAULT partition in the list. Open and lock partitions
		 * before calculating the boundary for resulting partition, we also
		 * check for ownership along the way.  We need to use
		 * AccessExclusiveLock here, because these merged partitions will be
		 * detached and then dropped in ATExecMergePartitions.
		 */
		partOid = RangeVarGetRelidExtended(name, AccessExclusiveLock, 0,
										   RangeVarCallbackOwnsRelation,
										   NULL);
		/* Is the current partition a DEFAULT partition? */
		if (partOid == defaultPartOid)
			isDefaultPart = true;

		/*
		 * Extended check because the same partition can have different names
		 * (for example, "part_name" and "public.part_name").
		 */
		foreach(listptr2, partOids)
		{
			Oid			curOid = lfirst_oid(listptr2);

			if (curOid == partOid)
				ereport(ERROR,
						errcode(ERRCODE_DUPLICATE_TABLE),
						errmsg("partition with name \"%s\" is already used", name->relname),
						parser_errposition(cxt->pstate, name->location));
		}

		checkPartition(parent, partOid, true);
		CheckPartitionReplaceable(parent, partOid, partcmd->options);

		partOids = lappend_oid(partOids, partOid);
	}

	/* Allocate the bound of the resulting partition. */
	Assert(partcmd->bound == NULL);
	partcmd->bound = makeNode(PartitionBoundSpec);

	/* Fill the partition bound. */
	partcmd->bound->strategy = strategy;
	partcmd->bound->location = -1;
	partcmd->bound->is_default = isDefaultPart;
	if (!isDefaultPart)
		calculate_partition_bound_for_merge(parent, partcmd->partlist,
											partOids, partcmd->bound,
											cxt->pstate);
}
